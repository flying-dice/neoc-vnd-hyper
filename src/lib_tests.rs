//! Unit tests of the module as a whole (what the client tests in `client_tests.rs` do not say), run with Luau
//! embedded (`cargo test --lib --no-default-features`): the exact shapes a script sees, and what a native module
//! that blocks must still do. `neoc_module::module!` adds the declarations and doc-example tests.

use std::io::{Read, Write};
use std::net::{TcpListener, TcpStream};
use std::thread;

use neoc_module::mlua::prelude::*;

/// A Luau state with the module as the global `hyper`.
fn lua() -> Lua {
    let lua = neoc_module::testing::lua();
    lua.globals()
        .set("hyper", crate::hyper(&lua).unwrap())
        .unwrap();
    lua
}

/// Reads one request head from `stream`.
fn read_head(stream: &mut TcpStream) -> String {
    let mut data = Vec::new();
    let mut byte = [0_u8; 1];
    while !data.ends_with(b"\r\n\r\n") {
        if stream.read(&mut byte).unwrap_or(0) == 0 {
            break;
        }
        data.push(byte[0]);
    }
    String::from_utf8_lossy(&data).into_owned()
}

/// A loopback server on a thread of its own that answers each connection once with `reply`, or, with `None`, reads
/// the request and holds the connection until the client goes. Returns its port.
fn serve(reply: Option<&'static str>) -> u16 {
    let listener = TcpListener::bind("127.0.0.1:0").unwrap();
    let port = listener.local_addr().unwrap().port();
    thread::spawn(move || {
        for stream in listener.incoming() {
            let Ok(mut stream) = stream else { return };
            thread::spawn(move || {
                read_head(&mut stream);
                match reply {
                    Some(text) => {
                        let _ = stream.write_all(text.as_bytes());
                    }
                    None => while stream.read(&mut [0_u8; 16]).unwrap_or(0) > 0 {},
                }
            });
        }
    });
    port
}

#[test]
fn a_response_has_exactly_status_headers_body_and_url() {
    let port = serve(Some(
        "HTTP/1.1 201 Created\r\nContent-Length: 5\r\nX-Twice: a\r\nX-Twice: b\r\nConnection: close\r\n\r\nhello",
    ));
    let lua = lua();
    let out: String = lua
        .load(format!(
            r#"
            local r = assert(hyper.get("http://127.0.0.1:{port}/a/b?c=d"))
            local keys = {{}}
            for k in pairs(r) do table.insert(keys, k) end
            table.sort(keys)
            assert(table.concat(keys, ",") == "body,headers,status,url", table.concat(keys, ","))
            assert(r.status == 201 and r.body == "hello" and r.url == "http://127.0.0.1:{port}/a/b?c=d")
            assert(r.headers["x-twice"] == "a, b" and r.headers["content-length"] == "5")
            assert(type(r.headers) == "table" and type(r.body) == "string" and type(r.status) == "number")
            return "ok""#
        ))
        .eval()
        .unwrap();
    assert_eq!(out, "ok");
}

#[test]
fn a_4xx_or_5xx_is_a_response_not_an_error() {
    let port = serve(Some(
        "HTTP/1.1 503 Service Unavailable\r\nContent-Length: 4\r\nConnection: close\r\n\r\nbusy",
    ));
    let out: String = lua()
        .load(format!(
            r#"local r, e = hyper.get("http://127.0.0.1:{port}/")
               assert(e == nil and r.status == 503 and r.body == "busy")
               return "ok""#
        ))
        .eval()
        .unwrap();
    assert_eq!(out, "ok");
}

#[test]
fn an_error_has_exactly_the_kind_its_fields_a_message_and_the_operation() {
    let out: String = lua()
        .load(
            r#"
            local function keys(t) local k = {} for key in pairs(t) do table.insert(k, key) end table.sort(k) return table.concat(k, ",") end
            local r, e = hyper.get("http://127.0.0.1:1/", { connect_timeout = 2 })
            assert(r == nil and e.kind == "connect", e and e.kind)
            assert(keys(e) == "kind,message,op,reason", keys(e))
            assert(e.op == "hyper.get" and e.message == e.reason)
            assert(tostring(e) == "hyper.get: connect: " .. e.reason, tostring(e))
            local _, t = hyper.get("not a url")
            assert(t.kind == "invalid_url" and keys(t) == "kind,message,op,reason", keys(t))
            local _, m = hyper.get("http://127.0.0.1:1/", { max_body = 0 })
            assert(m.kind == "invalid_input" and m.op == "hyper.get")
            return "ok""#,
        )
        .eval()
        .unwrap();
    assert_eq!(out, "ok");
}

/// A call blocks its caller, but only that caller: two Lua states on two threads, one waiting on a server that never
/// answers and one on a server that does, each ends by its own limit.
#[test]
fn two_states_on_two_threads_end_on_their_own_limits() {
    let slow = serve(None);
    let fast = serve(Some(
        "HTTP/1.1 200 OK\r\nContent-Length: 4\r\nConnection: close\r\n\r\nfast",
    ));
    let waiting = thread::spawn(move || {
        let out: String = lua()
            .load(format!(
                r#"local r, e = hyper.get("http://127.0.0.1:{slow}/", {{ idle_timeout = 0.3 }})
                   assert(r == nil)
                   return e.kind .. ":" .. e.limit"#
            ))
            .eval()
            .unwrap();
        out
    });
    let answered = thread::spawn(move || {
        let out: String = lua()
            .load(format!(
                r#"return assert(hyper.get("http://127.0.0.1:{fast}/")).body"#
            ))
            .eval()
            .unwrap();
        out
    });
    assert_eq!(answered.join().unwrap(), "fast");
    assert_eq!(waiting.join().unwrap(), "timed_out:idle_timeout");
}

/// The whole-request `timeout` is what bounds a call that must end by a time: it ends a server that never answers,
/// and the error says which limit it was.
#[test]
fn timeout_ends_a_call_the_server_never_answers() {
    let port = serve(None);
    let started = std::time::Instant::now();
    let out: String = lua()
        .load(format!(
            r#"local r, e = hyper.get("http://127.0.0.1:{port}/", {{ timeout = 0.3 }})
               assert(r == nil)
               return e.kind .. ":" .. e.limit"#
        ))
        .eval()
        .unwrap();
    assert_eq!(out, "timed_out:timeout");
    assert!(
        started.elapsed() < std::time::Duration::from_secs(10),
        "the call ended by its limit"
    );
}

/// Invariant: each way the transport can fail, and each limit it can name, has its kind in the script's error: the
/// ones a script cannot provoke (the operating system's own time limit, and a WebSocket's kinds, which an HTTP
/// request never fails with) included.
#[test]
fn the_transports_failures_and_limits_have_their_own_kinds() {
    use crate::api::{HyperError, TimeLimit};
    use neoc_net::{NetError, TimeLimit as Net};

    for (net, ours) in [
        (Net::ConnectTimeout, TimeLimit::ConnectTimeout),
        (Net::IdleTimeout, TimeLimit::IdleTimeout),
        (Net::Timeout, TimeLimit::Timeout),
        (Net::System, TimeLimit::System),
    ] {
        assert_eq!(TimeLimit::from(net), ours);
    }
    let reason = || "why".to_owned();
    for (error, kind) in [
        (NetError::InvalidInput { reason: reason() }, "invalid_input"),
        (NetError::Tls { reason: reason() }, "tls"),
        (
            NetError::ConnectionLost { reason: reason() },
            "connection_lost",
        ),
        (NetError::BadResponse { reason: reason() }, "bad_response"),
        (NetError::Other { reason: reason() }, "other"),
        (
            NetError::Status {
                code: 101,
                body: String::new(),
            },
            "other",
        ),
        (NetError::Protocol { reason: reason() }, "other"),
    ] {
        let value = serde_json::to_value(HyperError::from(error)).unwrap();
        assert_eq!(value["kind"], kind);
    }
}
