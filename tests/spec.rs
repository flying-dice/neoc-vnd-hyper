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
            for stream in listener.incoming().flatten() {
                thread::spawn(move || serve(stream));
            }
        });
        port
    })
}

/// A loopback port nothing listens on.
fn closed_port() -> u16 {
    TcpListener::bind("127.0.0.1:0")
        .expect("bind")
        .local_addr()
        .expect("address")
        .port()
}

/// Reads one request (head and a `content-length` body) and answers it by its path, then closes.
fn serve(mut stream: TcpStream) {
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
    let mut out = format!(
        "HTTP/1.1 {status} Fixture\r\ncontent-length: {}\r\nconnection: close\r\n",
        payload.len()
    );
    for (name, value) in headers {
        out.push_str(&format!("{name}: {value}\r\n"));
    }
    out.push_str("\r\n");
    let _ = stream.write_all(out.as_bytes());
    let _ = stream.write_all(&payload);
}

/// A script a scenario runs, and what it did.
#[derive(Default)]
struct Script(Option<Output>);

/// Runs `code` with `hyper` bound to the module (the v0.3.0 spec harness puts the library on `LUA_CPATH`, so it is required by its bare
/// name here; the consumer tests require it through its alias) and `{base}` and `{closed}` replaced: the fixture's base URL, and a
/// loopback port nothing listens on.
#[when(regex = r"^I run: (.+)$")]
fn run(world: &mut Spec, code: String) {
    let code = code
        .replace("{base}", &format!("http://127.0.0.1:{}", fixture()))
        .replace("{closed}", &closed_port().to_string());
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
