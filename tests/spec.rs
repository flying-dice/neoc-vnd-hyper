//! The executable spec: the Gherkin features in `features/`, plus the standard ones neoc-module-spec ships (require,
//! types), run against the built module as a black box (`neoc-kit spec`, or `cargo test --test spec` with `NEOC` and
//! `SPEC_LIBRARY` set; see the README).
//!
//! Every request a scenario makes goes to a loopback server this file starts (127.0.0.1, a free port, one thread per
//! connection, answering a fixed set of routes), or to a loopback port nothing listens on. Nothing here reaches the
//! network.

use std::io::{Read, Write};
use std::net::{TcpListener, TcpStream};
use std::process::Output;
use std::sync::OnceLock;
use std::sync::atomic::{AtomicUsize, Ordering};
use std::thread;
use std::time::Duration;

use cucumber::{then, when};
use neoc_module_spec::Spec;

/// The fixture's port, started on first use and serving until the process ends.
fn fixture() -> u16 {
    static PORT: OnceLock<u16> = OnceLock::new();
    *PORT.get_or_init(|| {
        let listener = TcpListener::bind("127.0.0.1:0").expect("the fixture binds a loopback port");
        let port = listener.local_addr().expect("address").port();
        thread::spawn(move || {
            let accepted = AtomicUsize::new(0);
            for stream in listener.incoming().flatten() {
                let number = accepted.fetch_add(1, Ordering::Relaxed) + 1;
                thread::spawn(move || serve(stream, number));
            }
        });
        port
    })
}

/// A loopback port whose server reads what each connection sends first (a TLS hello), answers it with `bytes` and closes
/// it, or with `None` takes the connection and says nothing, ever (the connections are kept until the process ends).
fn raw_port(bytes: Option<&'static [u8]>) -> u16 {
    let listener = TcpListener::bind("127.0.0.1:0").expect("the fixture binds a loopback port");
    let port = listener.local_addr().expect("address").port();
    thread::spawn(move || {
        let mut held = Vec::new();
        for mut stream in listener.incoming().flatten() {
            match bytes {
                Some(bytes) => {
                    // what the client sent first (a request, or a TLS hello) is read, so closing is no reset
                    let _ = stream.read(&mut [0_u8; 4096]);
                    let _ = stream.write_all(bytes);
                }
                None => held.push(stream),
            }
        }
    });
    port
}

/// A loopback port whose server answers a TLS hello with something that is not TLS (the plain-HTTP counterpart is the
/// fixture's `/garbage` route, which reads the whole request first).
fn garbage_port() -> u16 {
    static PORT: OnceLock<u16> = OnceLock::new();
    *PORT.get_or_init(|| raw_port(Some(b"this is not http\r\n\r\n")))
}

/// A loopback port whose server accepts and never says a word.
fn silent_port() -> u16 {
    static PORT: OnceLock<u16> = OnceLock::new();
    *PORT.get_or_init(|| raw_port(None))
}

/// A loopback port nothing listens on.
fn closed_port() -> u16 {
    TcpListener::bind("127.0.0.1:0")
        .expect("bind")
        .local_addr()
        .expect("address")
        .port()
}

/// Reads requests (head and a `content-length` body) and answers each by its path. A connection ends after its answer,
/// except for `/keep`, which keeps it for the next request and says which connection (by the order the fixture
/// accepted them) answered.
fn serve(mut stream: TcpStream, connection: usize) {
    loop {
        let mut data = Vec::new();
        let mut byte = [0_u8; 1];
        while !data.ends_with(b"\r\n\r\n") {
            if stream.read(&mut byte).unwrap_or(0) == 0 {
                return;
            }
            data.push(byte[0]);
        }
        let head = String::from_utf8_lossy(&data).into_owned();
        let length = head
            .lines()
            .find_map(|line| {
                line.to_ascii_lowercase()
                    .strip_prefix("content-length:")
                    .map(|v| v.trim().parse::<usize>().unwrap_or(0))
            })
            .unwrap_or(0);
        let mut body = vec![0_u8; length];
        if stream.read_exact(&mut body).is_err() {
            return;
        }
        let mut request_line = head.lines().next().unwrap_or_default().split(' ');
        let method = request_line.next().unwrap_or_default();
        let path = request_line.next().unwrap_or_default();
        let path = path.split('?').next().unwrap_or_default();
        let (status, headers, payload): (u16, Vec<(&str, String)>, Vec<u8>) = match path {
            "/hello" => (
                200,
                vec![("x-fixture", "neoc-hyper".into())],
                b"hello from the neoc-hyper fixture".to_vec(),
            ),
            "/echo" => (
                201,
                vec![("x-method", method.to_owned())],
                [b"echo:".as_slice(), &body].concat(),
            ),
            "/method" => (200, vec![], method.as_bytes().to_vec()),
            "/redirect" => (302, vec![("location", "/hello".into())], b"moved".to_vec()),
            "/loop" => (302, vec![("location", "/loop".into())], b"moved".to_vec()),
            "/big" => (200, vec![], vec![b'x'; 4096]),
            "/keep" => (
                200,
                vec![("x-connection", connection.to_string())],
                b"kept".to_vec(),
            ),
            "/truncated" => {
                // promises 100 bytes, sends ten, and closes
                let _ = stream.write_all(
                    b"HTTP/1.1 200 Fixture\r\ncontent-length: 100\r\nconnection: close\r\n\r\nonly ten b",
                );
                return;
            }
            "/garbage" => {
                // the request is read in full above, so closing after this is no reset: an invalid status line
                let _ = stream.write_all(b"this is not http\r\n\r\n");
                return;
            }
            "/slow" => {
                thread::sleep(Duration::from_secs(3));
                (200, vec![], b"late".to_vec())
            }
            "/headers" => (200, vec![], head.to_ascii_lowercase().into_bytes()),
            other => match other.strip_prefix("/status/").and_then(|n| n.parse().ok()) {
                Some(code) => (code, vec![], format!("status {code}").into_bytes()),
                None => (404, vec![], b"not found".to_vec()),
            },
        };
        let keep = path == "/keep";
        let mut out = format!(
            "HTTP/1.1 {status} Fixture\r\ncontent-length: {}\r\n{}",
            payload.len(),
            if keep { "" } else { "connection: close\r\n" }
        );
        for (name, value) in headers {
            out.push_str(&format!("{name}: {value}\r\n"));
        }
        out.push_str("\r\n");
        let _ = stream.write_all(out.as_bytes());
        let _ = stream.write_all(&payload);
        if !keep {
            return;
        }
    }
}

/// A script a scenario runs, and what it did.
#[derive(Default)]
struct Script(Option<Output>);

/// Runs `code` with `hyper` bound to the module (the v0.3.1 spec harness puts the library on `LUA_CPATH`, so it is required by its bare
/// name here; the consumer tests require it through its alias) and `{base}`, `{closed}`, `{garbage}` and `{silent}`
/// replaced: the fixture's base URL, a loopback port nothing listens on, one whose server answers a TLS hello with bytes
/// that are not TLS, and one that accepts and says nothing.
#[when(regex = r"^I run: (.+)$")]
fn run(world: &mut Spec, code: String) {
    let code = code
        .replace("{base}", &format!("http://127.0.0.1:{}", fixture()))
        .replace("{closed}", &closed_port().to_string())
        .replace("{garbage}", &garbage_port().to_string())
        .replace("{silent}", &silent_port().to_string());
    let script = format!("local hyper = require(\"hyper\")\n{code}\n");
    *world.state::<Script>() = Script(Some(neoc_module_spec::run_script(&script)));
}

#[then(regex = r"^the script succeeds$")]
fn succeeds(world: &mut Spec) {
    let output = world
        .state::<Script>()
        .0
        .take()
        .expect("a When step ran a script");
    assert!(
        output.status.success(),
        "the script failed:\n{}\n{}",
        String::from_utf8_lossy(&output.stdout),
        String::from_utf8_lossy(&output.stderr)
    );
}

fn main() {
    neoc_module_spec::run(env!("CARGO_MANIFEST_DIR"));
}
