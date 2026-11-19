//! Blocking HTTP for `game:HttpGet` / `HttpService:GetAsync`.
//!
//! The host is a test harness, so requests are synchronous and bounded:
//! connect timeout 15s, read timeout 120s, response capped at 64 MiB.
//!
//! Proxy resolution order:
//! 1. `INHALER_HTTP_PROXY`
//! 2. `HTTPS_PROXY` / `HTTP_PROXY` / `ALL_PROXY` (any case)
//! 3. `http://127.0.0.1:7890` when that port accepts a connection
//! 4. direct
//!
//! When the proxy is only the auto-detected local one and the request fails,
//! the request is retried without a proxy. Explicitly configured proxies are
//! never bypassed.

use std::io::Read;
use std::time::Duration;

/// Upper bound for a single response body (Luraph bundles are ~3 MiB).
const MAX_BODY: usize = 64 * 1024 * 1024;
const LOCAL_PROXY: &str = "http://127.0.0.1:7890";

/// Performs a GET and returns the raw body bytes (Luau strings are byte strings).
pub fn http_get(url: &str) -> Result<Vec<u8>, String> {
    if !(url.starts_with("http://") || url.starts_with("https://")) {
        return Err(format!(
            "unsupported URL '{url}' (expected http:// or https://)"
        ));
    }

    let configured = proxy_from_env();
    let proxy = configured.clone().or_else(|| {
        if local_proxy_available() {
            Some(LOCAL_PROXY.to_string())
        } else {
            None
        }
    });

    match fetch(url, proxy.as_deref()) {
        Ok(body) => Ok(body),
        Err(error) if proxy.is_some() && configured.is_none() => {
            log::warn!("{error}; retrying without the local proxy");
            fetch(url, None)
        }
        Err(error) => Err(error),
    }
}

fn fetch(url: &str, proxy: Option<&str>) -> Result<Vec<u8>, String> {
    let mut builder = ureq::AgentBuilder::new()
        .timeout_connect(Duration::from_secs(15))
        .timeout_read(Duration::from_secs(120));

    if let Some(proxy) = proxy {
        let parsed =
            ureq::Proxy::new(proxy).map_err(|error| format!("invalid proxy '{proxy}': {error}"))?;
        builder = builder.proxy(parsed);
    }

    let agent = builder.build();
    let response = agent
        .get(url)
        .call()
        .map_err(|error| format!("GET {url} failed: {error}"))?;

    let mut body = Vec::new();
    let mut reader = response.into_reader().take(MAX_BODY as u64);

    reader
        .read_to_end(&mut body)
        .map_err(|error| format!("GET {url}: reading body failed: {error}"))?;

    Ok(body)
}

fn proxy_from_env() -> Option<String> {
    const KEYS: [&str; 7] = [
        "INHALER_HTTP_PROXY",
        "HTTPS_PROXY",
        "https_proxy",
        "HTTP_PROXY",
        "http_proxy",
        "ALL_PROXY",
        "all_proxy",
    ];

    for key in KEYS {
        if let Ok(value) = std::env::var(key) {
            let value = value.trim();

            if !value.is_empty() {
                return Some(value.to_string());
            }
        }
    }

    None
}

fn local_proxy_available() -> bool {
    use std::net::{SocketAddr, TcpStream};

    let Ok(address) = "127.0.0.1:7890".parse::<SocketAddr>() else {
        return false;
    };

    TcpStream::connect_timeout(&address, Duration::from_millis(300)).is_ok()
}
