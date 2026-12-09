//! Unit benches: instructions per call of the module's own functions, counted by callgrind (gungraun), with Luau
//! embedded. Deterministic, so a change of 1% shows. The neoc module kit runs them (`kit units`, and
//! `-- --save-baseline=NAME` / `-- --baseline=NAME` to compare).
//!
//! Two kinds. The refusals (`refuse_*`) go through the module's own code only: the arguments are read, the options
//! decoded and checked, and the typed error built for the script, before any socket is opened. The loopback calls
//! (`get`, `post_echo`) are whole requests to a server of this file on 127.0.0.1, one call after a warm-up call that
//! started the module's runtime and opened the pooled connection, so what is counted is the steady state of a
//! script that makes the same request again.
//!
//! The requests are bench/workloads.lua's, the ones the kit's bench times against Lute's client. Each bench builds
//! its Lua state, server and input in a setup that is not counted, and returns the state, so that dropping it is not
//! counted either.

use std::hint::black_box;
use std::io::{BufRead, BufReader, Read, Write};
use std::net::{TcpListener, TcpStream};
use std::sync::Arc;
use std::thread;

use gungraun::prelude::*;
use neoc_module::mlua::prelude::*;

/// A Lua state with bench/workloads.lua evaluated in it.
fn workloads() -> (Lua, LuaTable) {
    let lua = Lua::new();
    let workloads = lua
        .load(include_str!("../bench/workloads.lua"))
        .eval()
        .expect("workloads.lua runs");
    (lua, workloads)
}

/// One of bench/workloads.lua's sizes, by name.
fn size(name: &str) -> usize {
    let (_lua, workloads) = workloads();
    workloads
        .get::<LuaTable>("sizes")
        .unwrap()
        .get(name)
        .unwrap()
}

/// What bench/workloads.lua's `body(n)` is: the bytes `/body/<n>` answers. Computed in a setup, never while serving.
fn body(n: usize) -> Vec<u8> {
    let (_lua, workloads) = workloads();
    let text: LuaString = workloads
        .get::<LuaFunction>("body")
        .unwrap()
        .call(n)
        .unwrap();
    text.as_bytes().to_vec()
}

/// A complete `200 OK` answer with keep-alive.
fn answer(payload: &[u8]) -> Vec<u8> {
    let mut bytes = format!(
        "HTTP/1.1 200 OK\r\ncontent-type: application/octet-stream\r\ncontent-length: {}\r\n\r\n",
        payload.len()
    )
    .into_bytes();
    bytes.extend_from_slice(payload);
    bytes
}

/// What a fixture server answers: `GET path` with `get`, a whole answer built before the server starts, and
/// `POST /echo` with the request's body. Anything else is a 404, so a bench that asks the wrong thing fails.
struct Fixture {
    path: String,
    get: Vec<u8>,
}

/// Serves one connection as bench/server.py does, with keep-alive. Ends quietly when the client closes the connection,
/// at the request line, in the headers or in the body.
fn serve(stream: TcpStream, fixture: &Fixture) {
    let Ok(mut writer) = stream.try_clone() else {
        return;
    };
    let mut reader = BufReader::new(stream);
    let mut line = String::new();
    while reader.read_line(&mut line).is_ok_and(|n| n > 0) {
        let mut parts = line.split(' ');
        let method = parts.next().unwrap_or_default().to_owned();
        let path = parts.next().unwrap_or_default().to_owned();
        let mut length = 0;
        loop {
            line.clear();
            // no bytes (or an error) is the end of the stream: the client left before the end of the headers
            if !reader.read_line(&mut line).is_ok_and(|n| n > 0) {
                return;
            }
            if line == "\r\n" {
                break;
            }
            if let Some(value) = line.to_ascii_lowercase().strip_prefix("content-length:") {
                length = value.trim().parse().unwrap_or(0);
            }
        }
        let mut request_body = vec![0_u8; length];
        if reader.read_exact(&mut request_body).is_err() {
            return;
        }
        let written = if method == "POST" && path == "/echo" {
            writer.write_all(&answer(&request_body))
        } else if method == "GET" && path == fixture.path {
            writer.write_all(&fixture.get)
        } else {
            writer.write_all(b"HTTP/1.1 404 Not Found\r\ncontent-length: 0\r\n\r\n")
        };
        if written.is_err() {
            return;
        }
        line.clear();
    }
}

/// The base URL of a loopback server on a thread of its own, answering `GET path` with `payload`.
fn server(path: &str, payload: &[u8]) -> String {
    let listener = TcpListener::bind("127.0.0.1:0").unwrap();
    let port = listener.local_addr().unwrap().port();
    let fixture = Arc::new(Fixture {
        path: path.to_owned(),
        get: answer(payload),
    });
    thread::spawn(move || {
        for stream in listener.incoming().flatten() {
            let fixture = Arc::clone(&fixture);
            thread::spawn(move || serve(stream, &fixture));
        }
    });
    format!("http://127.0.0.1:{port}")
}

/// A function of the module, and a Lua state as neoc sets one up to call it in.
fn function(name: &str) -> (Lua, LuaFunction) {
    let lua = neoc_module::testing::lua();
    let function = hyper::hyper(&lua).unwrap().get(name).unwrap();
    (lua, function)
}

/// Every option of a request, set to a value the module accepts.
fn options(lua: &Lua) -> LuaTable {
    lua.load(
        r#"return {
            headers = { accept = "text/plain", ["x-probe"] = "yes" },
            connect_timeout = 5, idle_timeout = 30, timeout = 60,
            follow_redirects = true, max_redirects = 8, max_body = 1048576,
        }"#,
    )
    .eval()
    .unwrap()
}

/// What a bench of a call needs: the state, the function, the URL and the body, if any.
type Call = (Lua, LuaFunction, String, Option<LuaString>);

/// The module's function `name`, called once to `path` on a new server that answers a GET of it with `expected`, so
/// the module's runtime is running and the connection to the server is pooled; the call a bench counts is the second.
/// The warm-up call must succeed and answer a 200 with exactly `expected`: a bench of a call that fails would count
/// the cost of the failure.
fn warmed(name: &str, path: &str, body: Option<Vec<u8>>, expected: &[u8]) -> Call {
    let (lua, function) = function(name);
    let url = format!("{}{path}", server(path, expected));
    let body = body.map(|bytes| lua.create_string(bytes).unwrap());
    let result: LuaMultiValue = match &body {
        Some(body) => function.call((url.clone(), body.clone())).unwrap(),
        None => function.call(url.clone()).unwrap(),
    };
    let response = match result.front() {
        Some(LuaValue::Table(response)) => response,
        other => panic!(
            "the warm-up call of {name} to {url} did not answer a response: {result:?} ({other:?})"
        ),
    };
    assert_eq!(
        response.get::<u16>("status").unwrap(),
        200,
        "the warm-up call of {name} to {url}"
    );
    let answered: LuaString = response.get("body").unwrap();
    assert!(
        answered.as_bytes().as_ref() == expected,
        "the warm-up call of {name} to {url} answered {} bytes, not the {} expected",
        answered.as_bytes().len(),
        expected.len()
    );
    (lua, function, url, body)
}

fn getting(size_name: &'static str) -> Call {
    let expected = body(size(size_name));
    warmed("get", &format!("/body/{}", expected.len()), None, &expected)
}

fn posting() -> Call {
    let upload = body(size("upload"));
    warmed("post", "/echo", Some(upload.clone()), &upload)
}

fn refusing() -> (Lua, LuaFunction) {
    function("get")
}

fn refusing_with_options() -> (Lua, LuaFunction, LuaTable) {
    let (lua, get) = function("get");
    let opts = options(&lua);
    (lua, get, opts)
}

/// A call that succeeded: its first value is the response table, with a 200. Counted, but cheap beside the call.
fn answered(result: LuaMultiValue, what: &str) -> LuaTable {
    let Some(LuaValue::Table(response)) = result.front() else {
        panic!("{what} did not answer a response: {result:?}");
    };
    assert_eq!(response.get::<u16>("status").unwrap(), 200, "{what}");
    response.clone()
}

/// A call that was refused as it should be: `nil` and an error table of the kind `invalid_url`.
fn refused(result: LuaMultiValue, what: &str) {
    let mut values = result.iter();
    assert!(
        matches!(values.next(), Some(LuaValue::Nil)),
        "{what} did not answer nil: {result:?}"
    );
    let Some(LuaValue::Table(error)) = values.next() else {
        panic!("{what} did not answer an error table: {result:?}");
    };
    assert_eq!(
        error.get::<String>("kind").unwrap(),
        "invalid_url",
        "{what}"
    );
}

// A URL that is not one: the arguments are read and the typed error is built, with no socket.
#[library_benchmark]
#[bench::refused(setup = refusing)]
fn refuse_url((lua, get): (Lua, LuaFunction)) -> (Lua, LuaMultiValue) {
    let result: LuaMultiValue = black_box(&get).call(black_box("not a url")).unwrap();
    refused(result.clone(), "refuse_url");
    (lua, result)
}

// The same, with every option given: the options table is decoded and checked first.
#[library_benchmark]
#[bench::refused(setup = refusing_with_options)]
fn refuse_options((lua, get, opts): (Lua, LuaFunction, LuaTable)) -> (Lua, LuaMultiValue) {
    let result: LuaMultiValue = black_box(&get)
        .call((black_box("not a url"), black_box(opts)))
        .unwrap();
    refused(result.clone(), "refuse_options");
    (lua, result)
}

// A GET of the small body and of the large one, over the pooled connection.
#[library_benchmark]
#[bench::small(args = ("small"), setup = getting)]
#[bench::large(args = ("large"), setup = getting)]
fn get((lua, get, url, _): Call) -> (Lua, LuaTable) {
    let result: LuaMultiValue = black_box(&get).call(black_box(url.as_str())).unwrap();
    let response = answered(result, "get");
    (lua, response)
}

// A POST of the upload body, answered with the same bytes.
#[library_benchmark]
#[bench::upload(setup = posting)]
fn post_echo((lua, post, url, body): Call) -> (Lua, LuaTable) {
    let result: LuaMultiValue = black_box(&post)
        .call((black_box(url.as_str()), black_box(body)))
        .unwrap();
    let response = answered(result, "post_echo");
    (lua, response)
}

library_benchmark_group!(
    name = units,
    benchmarks = [refuse_url, refuse_options, get, post_echo]
);
main!(library_benchmark_groups = units);
