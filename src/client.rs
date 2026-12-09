//! The client path under `hyper.get`, `hyper.post` and `hyper.request`: one HTTP/1.1 exchange made by `neoc-net`
//! (NeoC's own client, the one under `@neoc/http`), on a runtime this module owns.
//!
//! Why a runtime of its own: a native module is built without mlua's `async` and `send` (module mode refuses both),
//! so a call cannot yield the script's coroutine as the linked `vnd:hyper` did, and the module links its own tokio,
//! which has no reactor in neoc's threads. A call therefore **blocks the calling thread until the response is
//! complete or a limit passes**. Every wait is bounded: 10 s to connect, 60 s without data and, if the script sets
//! `timeout`, the whole request. The connections' driver tasks run on two worker threads of the module's runtime
//! (`neoc-hyper`), started on the first call and kept for the life of the process.

use std::sync::{Arc, OnceLock};

use mlua::{AnyUserData, Lua, UserData};
use neoc_module::mlua;
use neoc_net::{ClientOptions, HttpPool, NetError, Prepared, RequestBody, Spawner};
use tokio::runtime::{Builder, Runtime};

/// A whole response: the last one of the redirect chain, its body read in full.
pub(crate) struct Full {
    pub status: u16,
    pub headers: Vec<(String, String)>,
    pub url: String,
    pub body: Vec<u8>,
}

/// The module's runtime, built on the first request.
fn runtime() -> Result<&'static Runtime, NetError> {
    static RUNTIME: OnceLock<Result<Runtime, String>> = OnceLock::new();
    started(&RUNTIME, start)
}

/// The runtime two worker threads drive.
fn start() -> std::io::Result<Runtime> {
    Builder::new_multi_thread()
        .worker_threads(2)
        .thread_name("neoc-hyper")
        .enable_all()
        .build()
}

/// What `start` made the first time it was asked for: the runtime, or the reason it could not start (a refusal that
/// is kept: the module does not try again).
pub(crate) fn started(
    cell: &'static OnceLock<Result<Runtime, String>>,
    start: fn() -> std::io::Result<Runtime>,
) -> Result<&'static Runtime, NetError> {
    cell.get_or_init(|| start().map_err(|error| error.to_string()))
        .as_ref()
        .map_err(|reason| NetError::Other {
            reason: format!("the HTTP runtime could not start: {reason}"),
        })
}

/// Starts a connection's driver on the module's runtime; the handle is what closes it.
fn spawner(runtime: &Runtime) -> Spawner {
    let handle = runtime.handle().clone();
    Arc::new(move |future| handle.spawn(future).abort_handle())
}

/// Idle connections owned by one Lua state and used only by this client: another state never sees them, and they
/// close with the state.
struct ClientPool(HttpPool);

impl UserData for ClientPool {}

impl ClientPool {
    const REGISTRY_KEY: &str = "neoc.hyper.client_pool";

    fn of(lua: &Lua) -> mlua::Result<HttpPool> {
        if let Some(value) = lua.named_registry_value::<Option<AnyUserData>>(Self::REGISTRY_KEY)? {
            return Ok(value.borrow::<Self>()?.0.clone());
        }
        let pool = HttpPool::default();
        let value = lua.create_userdata(Self(pool.clone()))?;
        lua.set_named_registry_value(Self::REGISTRY_KEY, value)?;
        Ok(pool)
    }
}

/// Whether a request keeps to a connection of its own: one with credentials, a host identity, trust roots or
/// connection directives of its own is never put in the pool, and never taken from it.
fn isolated(opts: &ClientOptions) -> bool {
    opts.ca_pem.is_some()
        || opts.headers.keys().any(|name| {
            [
                "authorization",
                "proxy-authorization",
                "cookie",
                "host",
                "connection",
                "upgrade",
            ]
            .iter()
            .any(|header| name.eq_ignore_ascii_case(header))
        })
}

/// Send `method url` with `body` as `opts` says, and read the response, blocking until it is complete or a limit
/// passes.
pub(crate) fn send(
    lua: &Lua,
    method: &str,
    url: String,
    body: Option<Vec<u8>>,
    opts: &ClientOptions,
) -> Result<Full, NetError> {
    let body = body.map_or(RequestBody::Empty, |body| RequestBody::Full(body.into()));
    let prepared = Prepared::new(method, url, body, opts)?;
    let runtime = runtime()?;
    let spawn = spawner(runtime);
    let max_body = opts.max_body;
    let pool = if isolated(opts) {
        None
    } else {
        Some(ClientPool::of(lua).map_err(|error| NetError::Other {
            reason: error.to_string(),
        })?)
    };
    runtime.block_on(async move {
        let response = match &pool {
            Some(pool) => pool.send(prepared, &spawn).await?,
            None => neoc_net::send(prepared, &spawn).await?,
        };
        let neoc_net::Response {
            status,
            headers,
            url,
            body,
            ..
        } = response;
        let body = body.read_all(max_body).await?;
        Ok(Full {
            status,
            headers,
            url,
            body,
        })
    })
}
