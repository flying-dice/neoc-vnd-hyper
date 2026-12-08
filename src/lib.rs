//! `require("@hyper")`: an HTTP client as a native neoc module. It is the client half of the linked `vnd:hyper`
//! module (the `_legacy` crate), on the same transport (`neoc-net`), with the same three functions, options,
//! response and typed errors.
//!
//! | Function                              | What it does                                               |
//! |---------------------------------------|------------------------------------------------------------|
//! | `get(url, opts?)`                     | an HTTP or HTTPS GET                                       |
//! | `post(url, body?, opts?)`             | a POST; with no body it says `Content-Length: 0`           |
//! | `request(method, url, body?, opts?)`  | any method (a standard one in any case is the standard one) |
//!
//! ```lua
//! local hyper = require("@hyper")
//! local resp, err = hyper.get("http://example.com/")
//! if not resp then
//!     if err.kind == "timed_out" then ... end
//!     return
//! end
//! print(resp.status, resp.headers["content-type"], resp.body, resp.url)
//! ```
//!
//! What a request does when the options say nothing (NEOC-259, after `URLSession` and async-http-client; it is
//! `neoc-net`'s, the same as `@neoc/http`'s):
//!
//! - **It does not hang.** It gives up after 10 s of connecting (TCP and the TLS handshake) and after 60 s without
//!   data in either direction, reset whenever data moves (`connect_timeout`, `idle_timeout`). `timeout` bounds the
//!   whole request, redirects and body included, and has no default.
//! - **It follows redirects**, 16 at most (`follow_redirects`, `max_redirects`). Credentials do not follow a
//!   redirect to another origin. Nothing else is checked about where a redirect goes: it may lead from `https` to
//!   `http`, to a host on the local network or to the machine itself; an app that fetches a URL someone else chose
//!   checks `resp.url` against its own rule, or sets `follow_redirects = false` and follows `Location` itself.
//! - **It does not fill the memory.** It reads at most 64 MiB of body (`max_body`) and fails with `too_large` past
//!   that, a declared length first. It never decompresses.
//! - **It says what failed**: a typed error whose `kind` is stable across platforms.
//!
//! **What differs from the linked module.** A native module cannot yield, so a call **blocks the script until the
//! response is complete or a limit passes** (the limits above; set `timeout` to bound a request that must end by a
//! time). Other coroutines of the same script do not run meanwhile. The server half of `vnd:hyper` (`serve`) is not
//! here: it needs `std:net`'s listener and the engine's lifecycle, which a native module does not have
//! (README, "Not ported").
//!
//! A native module has the process's full power, so it is granted by its library name (`--allow hyper`, or
//! `{ "allow": ["hyper"] }` in `neoc.json`) and a script that holds the grant can reach any host the machine can:
//! the module has no host allow-list of its own. Grant it to the apps that need it, and no others.
//!
//! The API's rules:
//! - A failed request is a typed error (`err.kind`, and what the kind carries: `limit` for `timed_out`,
//!   `max_redirects`, `max_body`, `reason`), returned as `nil, err`.
//! - `post(url, body?, opts?)` and `request(method, url, body?, opts?)` take the URL, the method and the body as
//!   arguments, so all three functions take the same options.
//! - An option that is misspelt or of the wrong type is refused as a wrong argument, with its place. What a type
//!   cannot say (a timeout of 0, PEM without a certificate, a bad header name) is `invalid_input`.
//! - A body is a string or a buffer (the linked module refused a buffer), sent byte for byte; a header value is a
//!   string, and a number is refused.

// What mlua-ir's macros imply for the module below: a script's value is read before the call, so a function takes it
// owned (`needless_pass_by_value`).
#![allow(clippy::needless_pass_by_value, clippy::module_inception)]

use mlua_ir::ir::Ty;
use mlua_ir::{Registry, Shape};
use neoc_module::{mlua, mlua_ir};

mod client;

/// The bytes of a body as a field of a record: a Lua string, whatever its bytes (a `String` field would refuse what
/// is not UTF-8). Declared `string`.
#[derive(Debug, Clone, Default, PartialEq, Eq)]
pub struct Body(pub Vec<u8>);

impl Shape for Body {
    fn shape(_: &mut Registry) -> Ty {
        Ty::String
    }
}

impl serde::Serialize for Body {
    fn serialize<S: serde::Serializer>(&self, serializer: S) -> Result<S::Ok, S::Error> {
        serializer.serialize_bytes(&self.0)
    }
}

/// An HTTP client for neoc, over `neoc-net`.
#[mlua_ir::module("hyper")]
mod api {
    use std::collections::BTreeMap;

    use super::{Body, client, mlua, mlua_ir};
    use mlua::Lua;
    use mlua_ir::{Bytes, LuaError, Options, Shape};
    use neoc_net::{ClientOptions, NetError};
    use serde::{Deserialize, Serialize};

    /// What a client function hands a script: the last response of the redirect chain, its body read in full. A
    /// 4xx or 5xx status is a response, not an error.
    #[derive(Debug, Clone, PartialEq, Eq, Serialize, Shape)]
    pub struct Response {
        /// The status code.
        pub status: u16,
        /// One value under each lower-case name. A header sent more than once is joined with `", "`, `set-cookie`
        /// with `"\n"` so each cookie can be split back out, and bytes that are not UTF-8 become U+FFFD.
        pub headers: BTreeMap<String, String>,
        /// The body, as the bytes that came: never decompressed.
        pub body: Body,
        /// The URL the response came from: the last one of the redirect chain.
        pub url: String,
    }

    impl From<client::Full> for Response {
        fn from(full: client::Full) -> Self {
            Self {
                status: full.status,
                headers: full.headers.into_iter().collect(),
                body: Body(full.body),
                url: full.url,
            }
        }
    }

    /// Which time limit a `timed_out` request passed: the option that sets it, or the operating system's own.
    #[derive(Clone, Copy, Debug, PartialEq, Eq, Serialize, Deserialize, Shape)]
    #[serde(rename_all = "snake_case")]
    pub enum TimeLimit {
        /// Connecting (the name lookup, the TCP connect and the TLS handshake) took longer than `connect_timeout`.
        ConnectTimeout,
        /// No data moved in either direction for `idle_timeout`.
        IdleTimeout,
        /// The whole request, redirects and body included, took longer than `timeout`.
        Timeout,
        /// The operating system gave up on the connection by a limit of its own.
        System,
    }

    impl From<neoc_net::TimeLimit> for TimeLimit {
        fn from(limit: neoc_net::TimeLimit) -> Self {
            match limit {
                neoc_net::TimeLimit::ConnectTimeout => Self::ConnectTimeout,
                neoc_net::TimeLimit::IdleTimeout => Self::IdleTimeout,
                neoc_net::TimeLimit::Timeout => Self::Timeout,
                neoc_net::TimeLimit::System => Self::System,
            }
        }
    }

    /// Why a request failed. The kind means the same on every platform; `reason` is this module's or the
    /// transport's wording, for a person.
    #[derive(Debug, Clone, PartialEq, Eq, Serialize, thiserror::Error, LuaError)]
    #[serde(tag = "kind", rename_all = "snake_case")]
    pub enum HyperError {
        /// An option, a header, the method or the body was refused before anything was sent.
        #[error("{reason}")]
        InvalidInput {
            /// What was refused, and why.
            reason: String,
        },
        /// The URL (or a redirect's `Location`) is not an `http` or `https` URL with a host.
        #[error("{reason}")]
        InvalidUrl {
            /// What is wrong with it.
            reason: String,
        },
        /// No connection could be made: the name did not resolve, or the host refused or could not be reached.
        #[error("{reason}")]
        Connect {
            /// What the transport said.
            reason: String,
        },
        /// The TLS handshake failed, usually over the certificate.
        #[error("{reason}")]
        Tls {
            /// What the handshake said.
            reason: String,
        },
        /// A time limit passed: connecting, no data arriving, or the whole request.
        #[error("{reason}")]
        TimedOut {
            /// Which limit.
            limit: TimeLimit,
            /// The limit and how long it was.
            reason: String,
        },
        /// More redirects than `max_redirects` allows.
        #[error("more than {max_redirects} redirects")]
        TooManyRedirects {
            /// The limit that was passed.
            max_redirects: u32,
        },
        /// The response body is longer than `max_body`.
        #[error("the response body is longer than max_body ({max_body} bytes)")]
        TooLarge {
            /// The limit that was passed, in bytes.
            max_body: u64,
        },
        /// The connection ended or failed after it was made, before the response was complete.
        #[error("{reason}")]
        ConnectionLost {
            /// What the transport said.
            reason: String,
        },
        /// The server answered with something that is not valid HTTP.
        #[error("{reason}")]
        BadResponse {
            /// What the parser said.
            reason: String,
        },
        /// Anything else, reported and never hidden.
        #[error("{reason}")]
        Other {
            /// What went wrong.
            reason: String,
        },
    }

    impl From<NetError> for HyperError {
        fn from(error: NetError) -> Self {
            match error {
                NetError::InvalidInput { reason } => Self::InvalidInput { reason },
                NetError::InvalidUrl { reason } => Self::InvalidUrl { reason },
                NetError::Connect { reason } => Self::Connect { reason },
                NetError::Tls { reason } => Self::Tls { reason },
                NetError::TimedOut { limit, reason } => Self::TimedOut {
                    limit: limit.into(),
                    reason,
                },
                NetError::TooManyRedirects { max_redirects } => {
                    Self::TooManyRedirects { max_redirects }
                }
                NetError::TooLarge { max_body } => Self::TooLarge { max_body },
                NetError::ConnectionLost { reason } => Self::ConnectionLost { reason },
                NetError::BadResponse { reason } => Self::BadResponse { reason },
                // a WebSocket's kinds: never what an HTTP request fails with
                other @ (NetError::Status { .. }
                | NetError::Protocol { .. }
                | NetError::Other { .. }) => Self::Other {
                    reason: other.to_string(),
                },
            }
        }
    }

    /// What a request sends besides its method, URL and body, and the limits it keeps to.
    #[derive(Debug, Clone, Serialize, Deserialize, Options)]
    #[serde(default, deny_unknown_fields)]
    pub struct RequestOptions {
        /// Headers to send, by name. A `Content-Length` that is not the body's length is refused, a `Host`
        /// replaces the built-in one, and a name given twice in any case or a `Transfer-Encoding` is refused: the
        /// module frames the body.
        pub headers: BTreeMap<String, String>,
        /// PEM certificates to trust instead of the platform's, on every hop.
        pub ca_pem: Option<String>,
        /// Seconds the TCP connect and the TLS handshake may take.
        pub connect_timeout: f64,
        /// Seconds without data moving in either direction; reset whenever any does, so a server that trickles
        /// never trips it.
        pub idle_timeout: f64,
        /// Seconds the whole request may take, redirects and body included, which is what bounds a trickle. No
        /// limit when not given.
        pub timeout: Option<f64>,
        /// Follow 301, 302, 303, 307 and 308; `false` returns the 3xx. A 303 becomes a GET, a POST becomes a GET on
        /// 301 and 302, 307 and 308 keep method and body. A hop to another origin drops `Authorization`, `Cookie`,
        /// `Proxy-Authorization`, `Origin` and a caller-set `Host`, and only those: a credential in a header of
        /// your own (`X-Api-Key`) goes to every hop. Nothing refuses a redirect to a host on the local network or
        /// from `https` to `http`: check the response's `url`, or follow redirects yourself.
        pub follow_redirects: bool,
        /// The most redirects to follow; one more is a `too_many_redirects` error.
        pub max_redirects: u32,
        /// The most bytes of response body to read; a longer one fails with `too_large`. The module never
        /// decompresses, so this bounds the bytes on the wire.
        pub max_body: u64,
    }

    impl Default for RequestOptions {
        fn default() -> Self {
            let net = ClientOptions::default();
            Self {
                headers: net.headers,
                ca_pem: net.ca_pem,
                connect_timeout: net.connect_timeout,
                idle_timeout: net.idle_timeout,
                timeout: net.timeout,
                follow_redirects: net.follow_redirects,
                max_redirects: net.max_redirects,
                max_body: net.max_body,
            }
        }
    }

    impl From<RequestOptions> for ClientOptions {
        fn from(opts: RequestOptions) -> Self {
            Self {
                headers: opts.headers,
                ca_pem: opts.ca_pem,
                connect_timeout: opts.connect_timeout,
                idle_timeout: opts.idle_timeout,
                timeout: opts.timeout,
                follow_redirects: opts.follow_redirects,
                max_redirects: opts.max_redirects,
                max_body: opts.max_body,
            }
        }
    }

    fn exchange(
        lua: &Lua,
        method: &str,
        url: String,
        body: Option<Bytes>,
        opts: RequestOptions,
    ) -> Result<Response, HyperError> {
        let opts = ClientOptions::from(opts);
        Ok(client::send(lua, method, url, body.map(|body| body.0), &opts).map(Response::from)?)
    }

    /// Perform an HTTP or HTTPS GET request, and wait for the whole response.
    ///
    /// ```luau
    /// local resp, err = hyper.get("http://127.0.0.1:1/", { connect_timeout = 2, headers = { accept = "text/plain" } })
    /// if resp == nil then
    ///     assert(err ~= nil and (err.kind == "connect" or err.kind == "timed_out"))
    /// end
    /// ```
    pub fn get(lua: &Lua, url: String, opts: RequestOptions) -> Result<Response, HyperError> {
        exchange(lua, "GET", url, None, opts)
    }

    /// Perform an HTTP or HTTPS POST request with `body`. With no body it says `Content-Length: 0`.
    ///
    /// ```luau
    /// local resp, err = hyper.post("http://127.0.0.1:1/items", '{"name":"ada"}', {
    ///     connect_timeout = 2,
    ///     headers = { ["content-type"] = "application/json" },
    /// })
    /// assert(resp == nil and err ~= nil)
    /// ```
    pub fn post(
        lua: &Lua,
        url: String,
        body: Option<Bytes>,
        opts: RequestOptions,
    ) -> Result<Response, HyperError> {
        exchange(lua, "POST", url, body, opts)
    }

    /// Perform an HTTP or HTTPS request with `method`. A standard method in any case is the standard method (`put`
    /// is `PUT`); any other is sent as written. A method that is not a valid method name is `invalid_input`.
    ///
    /// ```luau
    /// local resp, err = hyper.request("DELETE", "http://127.0.0.1:1/items/1", nil, { timeout = 5, connect_timeout = 2 })
    /// assert(resp == nil and err ~= nil)
    /// local _, bad = hyper.request("not a method", "http://127.0.0.1:1/")
    /// assert(bad ~= nil and bad.kind == "invalid_input")
    /// ```
    pub fn request(
        lua: &Lua,
        method: String,
        url: String,
        body: Option<Bytes>,
        opts: RequestOptions,
    ) -> Result<Response, HyperError> {
        exchange(lua, &method, url, body, opts)
    }
}

neoc_module::module!(hyper, api);

#[cfg(all(test, not(feature = "module")))]
#[path = "lib_tests.rs"]
mod tests;

#[cfg(all(test, not(feature = "module")))]
#[path = "client_tests.rs"]
mod client_tests;
