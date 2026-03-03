// witness/src/bus.rs
//
// Context Bus — Warp WebSocket server that broadcasts the Markdown stream.
//
// Architecture:
//   - tokio::sync::broadcast channel for fan-out.
//   - Warp WebSocket endpoint at ws://localhost:{port}/stream.
//   - Health check at http://localhost:{port}/health.
//   - Each connected client gets a broadcast::Receiver and receives
//     every Markdown frame that passes through the delta gate.
//   - Optional bearer-token auth via AETHER_TOKEN env var.
//
// The server is spawned as a background tokio task and runs until
// the process exits.

use futures_util::{SinkExt, StreamExt};
use std::sync::Arc;
use tokio::sync::broadcast;
use tracing::{info, warn};
use warp::ws::Message;
use warp::Filter;

/// Default port for the Semantic Bus.
pub const DEFAULT_PORT: u16 = 9999;

/// Read the port from AETHER_PORT env var, falling back to DEFAULT_PORT.
pub fn resolve_port() -> u16 {
    std::env::var("AETHER_PORT")
        .ok()
        .and_then(|v| v.trim().parse::<u16>().ok())
        .unwrap_or(DEFAULT_PORT)
}

/// Read the optional bearer token from AETHER_TOKEN env var.
/// Returns None if unset or empty (open-access mode).
pub fn resolve_token() -> Option<String> {
    std::env::var("AETHER_TOKEN")
        .ok()
        .map(|v| v.trim().to_string())
        .filter(|v| !v.is_empty())
}

/// Warp filter that validates the bearer token.
///
/// Accepts the token via:
///   1. `Authorization: Bearer <token>` header (standard, preferred)
///   2. `?token=<token>` query parameter (convenience for websocat / browser)
///
/// If no AETHER_TOKEN is configured, all requests pass through.
fn with_auth(
    expected: Option<String>,
) -> impl Filter<Extract = (), Error = warp::Rejection> + Clone {
    let expected = Arc::new(expected);
    warp::any()
        .and(warp::header::optional::<String>("authorization"))
        .and(warp::query::raw().or(warp::any().map(String::new)).unify())
        .and_then(move |auth_header: Option<String>, query: String| {
            let expected = expected.clone();
            async move {
                let Some(ref token) = *expected else {
                    // No token configured — open access.
                    return Ok::<(), warp::Rejection>(());
                };

                // 1. Check Authorization: Bearer <token>
                if let Some(ref header) = auth_header {
                    if let Some(bearer) = header.strip_prefix("Bearer ") {
                        if bearer.trim() == token {
                            return Ok(());
                        }
                    }
                }

                // 2. Check ?token=<token> query param
                for pair in query.split('&') {
                    if let Some(val) = pair.strip_prefix("token=") {
                        if val == token {
                            return Ok(());
                        }
                    }
                }

                Err(warp::reject::custom(Unauthorized))
            }
        })
        .untuple_one()
}

/// Custom rejection for auth failures.
#[derive(Debug)]
struct Unauthorized;
impl warp::reject::Reject for Unauthorized {}

/// Start the WebSocket broadcast server.
///
/// `tx` is the sending half of a `broadcast` channel. The witness loop
/// writes Markdown frames into it; this server forwards them to all
/// connected WebSocket clients.
pub async fn serve(port: u16, tx: Arc<broadcast::Sender<String>>) {
    let token = resolve_token();

    if token.is_some() {
        info!("Auth: AETHER_TOKEN is set — clients must provide a bearer token");
    } else {
        warn!("Auth: AETHER_TOKEN is NOT set — any local process can connect");
        warn!("  → Set AETHER_TOKEN=<secret> for localhost auth");
    }

    let auth = with_auth(token);
    let tx_filter = warp::any().map(move || tx.clone());

    // WebSocket route: ws://localhost:{port}/stream
    let ws_route = warp::path("stream")
        .and(auth.clone())
        .and(warp::ws())
        .and(tx_filter)
        .map(|ws: warp::ws::Ws, tx: Arc<broadcast::Sender<String>>| {
            ws.on_upgrade(move |socket| handle_client(socket, tx))
        });

    // Health check: GET /health (auth-gated too when token is set)
    let health = warp::path("health")
        .and(auth)
        .and(warp::get())
        .map(|| warp::reply::with_status("witness: ok", warp::http::StatusCode::OK));

    // Handle auth rejections with a clean 401.
    let routes = ws_route.or(health).recover(handle_rejection);

    info!("Context Bus listening:");
    info!("  WebSocket → ws://127.0.0.1:{port}/stream");
    info!("  Health    → http://127.0.0.1:{port}/health");

    warp::serve(routes).run(([127, 0, 0, 1], port)).await;
}

/// Map auth rejections to 401 Unauthorized.
async fn handle_rejection(
    err: warp::Rejection,
) -> Result<impl warp::Reply, std::convert::Infallible> {
    if err.find::<Unauthorized>().is_some() {
        Ok(warp::reply::with_status(
            "401 Unauthorized — set Authorization: Bearer <AETHER_TOKEN>",
            warp::http::StatusCode::UNAUTHORIZED,
        ))
    } else {
        // Fall through for other rejections (404, method not allowed, etc.)
        Ok(warp::reply::with_status(
            "404 Not Found",
            warp::http::StatusCode::NOT_FOUND,
        ))
    }
}

/// Handle a single WebSocket client connection.
///
/// Subscribes to the broadcast channel and forwards every message
/// to the client. Incoming messages from the client are drained
/// (we don't expect any, but draining keeps the connection alive).
async fn handle_client(ws: warp::ws::WebSocket, tx: Arc<broadcast::Sender<String>>) {
    let mut rx = tx.subscribe();
    let (mut ws_tx, mut ws_rx) = ws.split();

    info!("Client connected");

    // Forward broadcast → client
    let send_task = tokio::spawn(async move {
        loop {
            match rx.recv().await {
                Ok(msg) => {
                    if ws_tx.send(Message::text(msg)).await.is_err() {
                        break; // client disconnected
                    }
                }
                Err(broadcast::error::RecvError::Lagged(n)) => {
                    // Emit a valid JSON envelope so clients doing JSON.parse()
                    // don't crash. Type "warning" distinguishes it from
                    // regular "frame" envelopes.
                    let warning = format!(
                        r#"{{"type":"warning","message":"skipped {} frames — client too slow","skipped":{}}}"#,
                        n, n);
                    if ws_tx.send(Message::text(warning)).await.is_err() {
                        break;
                    }
                }
                Err(broadcast::error::RecvError::Closed) => break,
            }
        }
    });

    // Drain client → server messages
    while ws_rx.next().await.is_some() {}

    warn!("Client disconnected");
    send_task.abort();
}
