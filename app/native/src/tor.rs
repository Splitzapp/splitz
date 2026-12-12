//! HTTPS over Tor for the app's own traffic.
//!
//! One embedded Arti client per process. `tor_start` bootstraps it under
//! [`BOOTSTRAP_TIMEOUT`]; `tor_http` sends one request through it. There is
//! no direct path here: every call that cannot go over Tor fails with a
//! [`TorError`].
//!
//! Requests are https only, methods GET, POST, PUT and DELETE. Each
//! destination host, and within it each named circuit, gets its own
//! isolation token, so streams to different hosts or circuits never share a
//! circuit. The request body and the response body are
//! each capped at [`MAX_BODY`] bytes.

use std::{
    collections::HashMap,
    path::PathBuf,
    sync::{
        Arc, Mutex, OnceLock,
        atomic::{AtomicU8, Ordering},
    },
    time::Duration,
};

use arti_client::{TorClient, TorClientConfig, config::TorClientConfigBuilder};
use http_body_util::{BodyExt, Full, Limited};
use hyper::{Request, Uri, body::Bytes};
use hyper_util::rt::TokioIo;
use tokio::sync::Notify;
use tokio_rustls::{
    TlsConnector,
    rustls::{ClientConfig, RootCertStore, pki_types::ServerName},
};

type Client = TorClient<tor_rtcompat::PreferredRuntime>;

/// Bound on one bootstrap. Arti retries a bootstrap with growing backoff and
/// does not give up on a network that blocks Tor.
pub const BOOTSTRAP_TIMEOUT: Duration = Duration::from_secs(180);
/// Bound on one request: stream open, TLS, request and full response body.
pub const REQUEST_TIMEOUT: Duration = Duration::from_secs(60);
/// Largest request or response body, in bytes (16 MiB).
pub const MAX_BODY: usize = 16 * 1024 * 1024;

const OFF: u8 = 0;
const BOOTSTRAPPING: u8 = 1;
const READY: u8 = 2;
const FAILED: u8 = 3;

#[derive(Debug, Clone, Copy, PartialEq, Eq, uniffi::Enum)]
pub enum TorStatus {
    Off,
    Bootstrapping,
    Ready,
    Failed,
}

/// Why a Tor request was not answered.
///
/// `NotStarted`, `Bootstrap` and `Connect`: no byte of the request left the
/// device. `Refused`: the request is malformed and is never sent. `Http`,
/// `Timeout` and `TooLarge` may follow a request that reached the server.
#[derive(Debug, Clone, PartialEq, Eq, uniffi::Error)]
pub enum TorError {
    NotStarted,
    Bootstrap { detail: String },
    Refused { detail: String },
    Connect { detail: String },
    Http { detail: String },
    Timeout,
    TooLarge,
}

impl std::fmt::Display for TorError {
    fn fmt(&self, f: &mut std::fmt::Formatter<'_>) -> std::fmt::Result {
        write!(f, "{self:?}")
    }
}

impl std::error::Error for TorError {}

#[derive(Debug, Clone, PartialEq, Eq, uniffi::Record)]
pub struct TorHeader {
    pub name: String,
    pub value: String,
}

#[derive(Debug, Clone, PartialEq, Eq, uniffi::Record)]
pub struct TorResponse {
    pub status: u16,
    pub headers: Vec<TorHeader>,
    pub body: Vec<u8>,
}

static STATUS: AtomicU8 = AtomicU8::new(OFF);
static CHANGED: OnceLock<Notify> = OnceLock::new();
static CLIENT: OnceLock<Arc<Client>> = OnceLock::new();
static PER_HOST: OnceLock<Mutex<HashMap<String, Arc<Client>>>> = OnceLock::new();
static START: OnceLock<tokio::sync::Mutex<()>> = OnceLock::new();

/// The runtime every Tor task runs on. Exported functions spawn onto it and
/// await the handle, so the foreign executor that polls them needs no tokio.
fn rt() -> &'static tokio::runtime::Runtime {
    static RT: OnceLock<tokio::runtime::Runtime> = OnceLock::new();
    RT.get_or_init(|| {
        tokio::runtime::Builder::new_multi_thread()
            .worker_threads(2)
            .thread_name("splitz-tor")
            .enable_all()
            .build()
            .expect("tokio runtime")
    })
}

fn changed() -> &'static Notify {
    CHANGED.get_or_init(Notify::new)
}

fn set_status(s: u8) {
    STATUS.store(s, Ordering::SeqCst);
    changed().notify_waiters();
}

async fn on_rt<T: Send + 'static>(
    f: impl std::future::Future<Output = Result<T, TorError>> + Send + 'static,
) -> Result<T, TorError> {
    rt().spawn(f).await.map_err(|e| TorError::Http { detail: format!("task: {e}") })?
}

#[uniffi::export]
pub fn tor_status() -> TorStatus {
    match STATUS.load(Ordering::SeqCst) {
        BOOTSTRAPPING => TorStatus::Bootstrapping,
        READY => TorStatus::Ready,
        FAILED => TorStatus::Failed,
        _ => TorStatus::Off,
    }
}

/// Bootstraps the process's Tor client, its state and cache kept under
/// `data_dir`. Returns once the client can open streams, or fails after
/// [`BOOTSTRAP_TIMEOUT`]. A call after a failure bootstraps again; a call
/// while one is in flight waits for it; a call once ready returns at once.
#[uniffi::export]
pub async fn tor_start(data_dir: String) -> Result<TorStatus, TorError> {
    on_rt(async move {
        let _g = START.get_or_init(|| tokio::sync::Mutex::new(())).lock().await;
        if CLIENT.get().is_some() {
            return Ok(TorStatus::Ready);
        }
        let _ = rustls::crypto::ring::default_provider().install_default();
        set_status(BOOTSTRAPPING);
        let dir = PathBuf::from(data_dir);
        let config: TorClientConfig =
            TorClientConfigBuilder::from_directories(dir.join("state"), dir.join("cache"))
                .build()
                .map_err(|e| {
                    set_status(FAILED);
                    TorError::Bootstrap { detail: e.to_string() }
                })?;
        match tokio::time::timeout(BOOTSTRAP_TIMEOUT, TorClient::create_bootstrapped(config)).await {
            Ok(Ok(client)) => {
                let _ = CLIENT.set(client);
                set_status(READY);
                Ok(TorStatus::Ready)
            }
            Ok(Err(e)) => {
                set_status(FAILED);
                Err(TorError::Bootstrap { detail: e.to_string() })
            }
            Err(_) => {
                set_status(FAILED);
                Err(TorError::Bootstrap { detail: "timed out".into() })
            }
        }
    })
    .await
}

/// Waits out a bootstrap in flight, under its own deadline.
async fn ready_client() -> Result<Arc<Client>, TorError> {
    let deadline = tokio::time::Instant::now() + BOOTSTRAP_TIMEOUT;
    loop {
        let wake = changed().notified();
        tokio::pin!(wake);
        wake.as_mut().enable();
        match STATUS.load(Ordering::SeqCst) {
            READY => return CLIENT.get().cloned().ok_or(TorError::NotStarted),
            BOOTSTRAPPING => {}
            FAILED => return Err(TorError::Bootstrap { detail: "bootstrap failed".into() }),
            _ => return Err(TorError::NotStarted),
        }
        if tokio::time::timeout_at(deadline, wake).await.is_err() {
            return Err(TorError::Timeout);
        }
    }
}

/// The isolation key of a request: its host, and the circuit name when one
/// is given. A host name holds no newline, so no two pairs share a key.
fn circuit_key(host: &str, circuit: &str) -> String {
    if circuit.is_empty() { host.to_owned() } else { format!("{host}\n{circuit}") }
}

/// One client per isolation key ([`circuit_key`]), each with its own
/// isolation token.
fn isolated_for(client: &Arc<Client>, key: &str) -> Arc<Client> {
    let map = PER_HOST.get_or_init(|| Mutex::new(HashMap::new()));
    let mut map = map.lock().unwrap_or_else(|p| p.into_inner());
    map.entry(key.to_owned()).or_insert_with(|| client.isolated_client()).clone()
}

fn tls() -> TlsConnector {
    static CFG: OnceLock<Arc<ClientConfig>> = OnceLock::new();
    TlsConnector::from(
        CFG.get_or_init(|| {
            let roots = RootCertStore { roots: webpki_roots::TLS_SERVER_ROOTS.to_vec() };
            let provider = Arc::new(rustls::crypto::ring::default_provider());
            let mut cfg = ClientConfig::builder_with_provider(provider)
                .with_safe_default_protocol_versions()
                .expect("rustls protocol versions")
                .with_root_certificates(roots)
                .with_no_client_auth();
            cfg.alpn_protocols = vec![b"http/1.1".to_vec()];
            Arc::new(cfg)
        })
        .clone(),
    )
}

/// A request that passed [`check_request`].
#[derive(Debug, PartialEq, Eq)]
pub struct Checked {
    pub method: &'static str,
    pub host: String,
    pub port: u16,
    /// Path and query, `/` when the URL has neither.
    pub target: String,
}

/// Headers the library sets itself and refuses from the caller.
const OWN_HEADERS: [&str; 4] = ["host", "content-length", "transfer-encoding", "connection"];

/// The rules a request must meet before anything is sent: method GET, POST,
/// PUT or DELETE (exact case); an absolute `https://` URL with a non-empty
/// host and no user info; none of [`OWN_HEADERS`]; a body of at most
/// [`MAX_BODY`] bytes.
pub fn check_request(
    method: &str,
    url: &str,
    headers: &[TorHeader],
    body_len: usize,
) -> Result<Checked, TorError> {
    let refused = |d: &str| TorError::Refused { detail: d.to_owned() };
    let method = match method {
        "GET" => "GET",
        "POST" => "POST",
        "PUT" => "PUT",
        "DELETE" => "DELETE",
        _ => return Err(refused("method")),
    };
    let uri: Uri = url.parse().map_err(|_| refused("url"))?;
    if uri.scheme_str() != Some("https") {
        return Err(refused("https only"));
    }
    let authority = uri.authority().ok_or_else(|| refused("url host"))?;
    if authority.as_str().contains('@') {
        return Err(refused("url user info"));
    }
    let host = authority.host();
    if host.is_empty() {
        return Err(refused("url host"));
    }
    let port = uri.port_u16().unwrap_or(443);
    for h in headers {
        let n = h.name.to_ascii_lowercase();
        if OWN_HEADERS.contains(&n.as_str()) {
            return Err(refused("header"));
        }
    }
    if body_len > MAX_BODY {
        return Err(TorError::TooLarge);
    }
    let target = uri.path_and_query().map(|p| p.as_str()).unwrap_or("/");
    let target = if target.is_empty() { "/" } else { target }.to_owned();
    Ok(Checked { method, host: host.to_owned(), port, target })
}

/// One https request for [`tor_http`]. The body travels inside a record:
/// uniffi-bindgen-dart 0.1.3 does not lower a bare `Vec<u8>` argument the
/// way uniffi lifts it (the bytes arrive without their length prefix).
#[derive(Debug, Clone, PartialEq, Eq, uniffi::Record)]
pub struct TorRequest {
    pub method: String,
    pub url: String,
    pub headers: Vec<TorHeader>,
    pub body: Vec<u8>,
    /// Requests to one host that name the same circuit share one; empty
    /// names the host's default circuit.
    pub circuit: String,
}

/// Sends one https request over Tor and returns the server's answer, any
/// status included. The rules of [`check_request`] apply; `Host` and
/// `Content-Length` are set here.
#[uniffi::export]
pub async fn tor_http(request: TorRequest) -> Result<TorResponse, TorError> {
    let TorRequest { method, url, headers, body, circuit } = request;
    let req = check_request(&method, &url, &headers, body.len())?;
    on_rt(async move {
        let client = ready_client().await?;
        let client = isolated_for(&client, &circuit_key(&req.host, &circuit));
        tokio::time::timeout(REQUEST_TIMEOUT, send(client, req, headers, body))
            .await
            .map_err(|_| TorError::Timeout)?
    })
    .await
}

async fn send(
    client: Arc<Client>,
    req: Checked,
    headers: Vec<TorHeader>,
    body: Vec<u8>,
) -> Result<TorResponse, TorError> {
    let name = ServerName::try_from(req.host.clone())
        .map_err(|_| TorError::Refused { detail: "server name".into() })?;
    let stream = client
        .connect((req.host.as_str(), req.port))
        .await
        .map_err(|e| TorError::Connect { detail: e.to_string() })?;
    // A TLS failure ends the connection before any request byte is written.
    let tls = tls()
        .connect(name, stream)
        .await
        .map_err(|e| TorError::Connect { detail: format!("tls: {e}") })?;
    let http = |e: hyper::Error| TorError::Http { detail: e.to_string() };
    let (mut sender, conn) =
        hyper::client::conn::http1::handshake(TokioIo::new(tls)).await.map_err(http)?;
    tokio::spawn(async move {
        let _ = conn.await;
    });
    let authority = if req.port == 443 { req.host.clone() } else { format!("{}:{}", req.host, req.port) };
    let mut builder =
        Request::builder().method(req.method).uri(req.target.as_str()).header("host", authority);
    for h in &headers {
        builder = builder.header(h.name.as_str(), h.value.as_str());
    }
    let request = builder
        .body(Full::new(Bytes::from(body)))
        .map_err(|e| TorError::Refused { detail: e.to_string() })?;
    let res = sender.send_request(request).await.map_err(http)?;
    let status = res.status().as_u16();
    let headers = res
        .headers()
        .iter()
        .filter_map(|(k, v)| {
            Some(TorHeader { name: k.as_str().to_owned(), value: v.to_str().ok()?.to_owned() })
        })
        .collect();
    let body = Limited::new(res.into_body(), MAX_BODY)
        .collect()
        .await
        .map_err(|e| {
            if e.downcast_ref::<http_body_util::LengthLimitError>().is_some() {
                TorError::TooLarge
            } else {
                TorError::Http { detail: e.to_string() }
            }
        })?
        .to_bytes()
        .to_vec();
    Ok(TorResponse { status, headers, body })
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn circuit_keys_differ_by_host_and_by_circuit() {
        assert_eq!(circuit_key("a.example", ""), "a.example");
        let keys = [
            circuit_key("a.example", ""),
            circuit_key("a.example", "/c/1"),
            circuit_key("a.example", "/c/2"),
            circuit_key("b.example", "/c/1"),
            circuit_key("b.example", ""),
        ];
        let distinct: std::collections::HashSet<_> = keys.iter().collect();
        assert_eq!(distinct.len(), keys.len());
        assert_eq!(circuit_key("a.example", "/c/1"), circuit_key("a.example", "/c/1"));
    }

    fn h(name: &str) -> TorHeader {
        TorHeader { name: name.into(), value: "x".into() }
    }

    fn refused(r: Result<Checked, TorError>) -> String {
        match r {
            Err(TorError::Refused { detail }) => detail,
            other => panic!("expected a refusal, got {other:?}"),
        }
    }

    #[test]
    fn https_request_accepted() {
        let c = check_request("POST", "https://example.org/p?x=1", &[h("Content-Type")], 12)
            .unwrap();
        assert_eq!(
            c,
            Checked { method: "POST", host: "example.org".into(), port: 443, target: "/p?x=1".into() }
        );
        let c = check_request("GET", "https://example.org:8443", &[], 0).unwrap();
        assert_eq!((c.port, c.target.as_str()), (8443, "/"));
        for m in ["GET", "PUT", "DELETE"] {
            assert_eq!(check_request(m, "https://example.org/", &[], 0).unwrap().method, m);
        }
    }

    #[test]
    fn http_and_other_schemes_refused() {
        for u in ["http://example.org/", "HTTP://example.org/", "ws://example.org/", "/relative"] {
            assert_eq!(refused(check_request("GET", u, &[], 0)), "https only", "{u}");
        }
    }

    #[test]
    fn other_methods_refused() {
        for m in ["HEAD", "PATCH", "OPTIONS", "CONNECT", "TRACE", "get", "Post", ""] {
            assert_eq!(refused(check_request(m, "https://example.org/", &[], 0)), "method", "{m}");
        }
    }

    #[test]
    fn empty_host_refused() {
        for u in ["https:///path", "https://:443/", "https://"] {
            let d = refused(check_request("GET", u, &[], 0));
            assert!(d == "url" || d == "url host", "{u}: {d}");
        }
    }

    #[test]
    fn user_info_refused() {
        assert_eq!(
            refused(check_request("GET", "https://u:p@example.org/", &[], 0)),
            "url user info"
        );
    }

    #[test]
    fn own_headers_refused() {
        for n in ["Host", "content-length", "Transfer-Encoding", "CONNECTION"] {
            assert_eq!(
                refused(check_request("GET", "https://example.org/", &[h(n)], 0)),
                "header",
                "{n}"
            );
        }
    }

    #[test]
    fn body_cap() {
        assert!(check_request("POST", "https://example.org/", &[], MAX_BODY).is_ok());
        assert_eq!(
            check_request("POST", "https://example.org/", &[], MAX_BODY + 1),
            Err(TorError::TooLarge)
        );
    }

    #[test]
    fn request_before_start_is_not_sent() {
        // No test in this binary calls tor_start, so the client stays off.
        let mut cx = std::task::Context::from_waker(std::task::Waker::noop());
        let mut fut =
            std::pin::pin!(tor_http(TorRequest { method: "GET".into(), url: "https://example.org/".into(), headers: vec![], body: vec![], circuit: String::new() }));
        let r = loop {
            if let std::task::Poll::Ready(r) = fut.as_mut().poll(&mut cx) {
                break r;
            }
            std::thread::sleep(Duration::from_millis(5));
        };
        assert_eq!(r, Err(TorError::NotStarted));
        assert_eq!(tor_status(), TorStatus::Off);
    }
}
