// witness/src/main.rs
//
// Aether Witness — System-Wide UI Witness
//
// Pipeline:
//
//   ┌──────────┐   ┌──────────┐   ┌──────────┐   ┌──────────┐   ┌──────────┐
//   │ Witness  │──▶│ Filter   │──▶│  Delta   │──▶│ Redactor │──▶│   Bus    │
//   │(AX→tree) │   │(app deny)│   │(hash+cd) │   │ (regex)  │   │ (ws://)  │
//   └──────────┘   └──────────┘   └──────────┘   └──────────┘   └──────────┘
//
// The witness runs via spawn_blocking (AX API is synchronous C FFI).
// The filter drops noisy background apps before any Markdown is rendered.
// The delta gate combines XXH3 hash dedup + 200ms cooldown + 5s heartbeat.
// The redactor strips PII (credit cards, emails, phone numbers).
// The bus broadcasts a versioned JSON envelope to WebSocket clients.
//
// Guardrails:
//   - Global per-frame budget (600 nodes, 64 KB) prevents pathological trees.
//   - Circuit breaker: >150ms ticks get logged; consecutive overruns for
//     the same app trigger a cooldown backoff.
//   - --doctor flag: single diagnostic command for support.

mod bus;
mod delta;
mod error;
mod filters;
mod redactor;
mod witness;

use crate::delta::DeltaDetector;
use crate::filters::Verdict;
use serde::Serialize;
use std::collections::HashMap;
use std::sync::atomic::{AtomicU64, Ordering};
use std::sync::Arc;
use std::time::{Duration, Instant, SystemTime, UNIX_EPOCH};
use tokio::sync::broadcast;
use tracing::{debug, error, info, trace, warn};

/// How often to poll the Accessibility Tree (milliseconds).
const POLL_INTERVAL_MS: u64 = 100;

/// Broadcast channel capacity (number of Markdown frames).
const BUS_CAPACITY: usize = 64;

/// Circuit breaker: if a witness tick takes longer than this, log + count.
const TICK_OVERRUN_MS: u64 = 150;

/// Circuit breaker: after this many consecutive overruns for the same app,
/// back off (skip polling for that app for a cooldown period).
const MAX_CONSECUTIVE_OVERRUNS: u32 = 3;

/// Backoff duration after hitting the circuit breaker (seconds).
const CIRCUIT_BREAKER_COOLDOWN_SECS: u64 = 10;

// ── Versioned API Envelope ──────────────────────────────────────────────

/// Schema version for the WebSocket protocol.
/// Bump this when the envelope structure changes.
const SCHEMA_VERSION: u32 = 2;

/// Monotonically increasing frame ID.
static FRAME_COUNTER: AtomicU64 = AtomicU64::new(0);

/// The JSON envelope sent over the WebSocket bus.
#[derive(Serialize)]
struct Frame {
    /// Schema version (bump when envelope structure changes).
    schema_version: u32,
    /// Monotonically increasing frame ID.
    frame_id: u64,
    /// Unix timestamp (milliseconds).
    timestamp_ms: u128,
    /// Application name (AXTitle).
    app_name: String,
    /// The Markdown-rendered accessibility tree.
    markdown: String,
    /// Frame statistics.
    stats: FrameStatsJson,
    /// Lightweight quality assessment.
    quality: QualityScoreJson,
}

#[derive(Serialize)]
struct FrameStatsJson {
    node_count: usize,
    byte_count: usize,
    truncated: bool,
    witness_ms: f64,
}

#[derive(Serialize)]
struct QualityScoreJson {
    /// Whether the focused element was resolved (vs. app-root fallback).
    focus_resolved: bool,
    /// Fraction of nodes with a title (0.0 – 1.0).
    title_coverage: f64,
    /// Fraction of nodes with a value or description (0.0 – 1.0).
    label_coverage: f64,
    /// Composite quality signal 0 – 100.
    score: u8,
}

// ── Metrics ──────────────────────────────────────────────────────────────

/// Lightweight in-process metrics. Logged periodically via tracing.
struct Metrics {
    ticks_total: u64,
    emits_total: u64,
    suppressed_total: u64,
    overruns_total: u64,
    ax_errors: HashMap<String, u64>,
    /// Tick durations in ms for the current reporting window.
    tick_durations_ms: Vec<f64>,
}

impl Metrics {
    fn new() -> Self {
        Self {
            ticks_total: 0,
            emits_total: 0,
            suppressed_total: 0,
            overruns_total: 0,
            ax_errors: HashMap::new(),
            tick_durations_ms: Vec::with_capacity(256),
        }
    }

    fn record_tick(&mut self, duration_ms: f64) {
        self.ticks_total += 1;
        self.tick_durations_ms.push(duration_ms);
    }

    fn record_emit(&mut self) {
        self.emits_total += 1;
    }

    fn record_suppress(&mut self) {
        self.suppressed_total += 1;
    }

    fn record_overrun(&mut self) {
        self.overruns_total += 1;
    }

    fn record_ax_error(&mut self, err_str: &str) {
        *self.ax_errors.entry(err_str.to_string()).or_insert(0) += 1;
    }

    /// Log a summary and reset the tick durations window.
    fn log_summary(&mut self) {
        if self.tick_durations_ms.is_empty() {
            return;
        }

        let mut sorted = self.tick_durations_ms.clone();
        sorted.sort_by(|a, b| a.partial_cmp(b).unwrap_or(std::cmp::Ordering::Equal));

        let median = sorted[sorted.len() / 2];
        let p95_idx = (((sorted.len() - 1) as f64) * 0.95) as usize;
        let p95 = sorted[p95_idx];
        let max = sorted.last().copied().unwrap_or(0.0);

        info!(
            ticks = self.ticks_total,
            emits = self.emits_total,
            suppressed = self.suppressed_total,
            overruns = self.overruns_total,
            "Metrics: tick median={median:.1}ms p95={p95:.1}ms max={max:.1}ms"
        );

        if !self.ax_errors.is_empty() {
            for (err, count) in &self.ax_errors {
                debug!(error = err, count = count, "AX error count");
            }
        }

        self.tick_durations_ms.clear();
    }
}

// ── Circuit Breaker ──────────────────────────────────────────────────────

struct CircuitBreaker {
    /// Consecutive overruns per app name.
    overrun_counts: HashMap<String, u32>,
    /// Apps currently in cooldown: (app_name → cooldown_until).
    cooldowns: HashMap<String, Instant>,
}

impl CircuitBreaker {
    fn new() -> Self {
        Self {
            overrun_counts: HashMap::new(),
            cooldowns: HashMap::new(),
        }
    }

    /// Check if an app is currently in cooldown.
    fn is_backed_off(&mut self, app_name: &str) -> bool {
        if let Some(&until) = self.cooldowns.get(app_name) {
            if Instant::now() < until {
                return true;
            }
            // Cooldown expired — remove it.
            self.cooldowns.remove(app_name);
            self.overrun_counts.remove(app_name);
        }
        false
    }

    /// Record a tick result. Returns true if the circuit was tripped.
    fn record_tick(&mut self, app_name: &str, duration: Duration) -> bool {
        if duration.as_millis() as u64 > TICK_OVERRUN_MS {
            let count = self.overrun_counts.entry(app_name.to_string()).or_insert(0);
            *count += 1;

            warn!(
                app = app_name,
                ms = duration.as_millis() as u64,
                consecutive = *count,
                "Tick overrun"
            );

            if *count >= MAX_CONSECUTIVE_OVERRUNS {
                let until = Instant::now() + Duration::from_secs(CIRCUIT_BREAKER_COOLDOWN_SECS);
                self.cooldowns.insert(app_name.to_string(), until);
                warn!(
                    app = app_name,
                    backoff_secs = CIRCUIT_BREAKER_COOLDOWN_SECS,
                    "Circuit breaker tripped — backing off app"
                );
                return true;
            }
        } else {
            // Good tick — reset overrun counter for this app.
            self.overrun_counts.remove(app_name);
        }
        false
    }
}

// ── Doctor ───────────────────────────────────────────────────────────────

/// Run the `--doctor` diagnostic and exit.
fn run_doctor() {
    println!("╔══════════════════════════════════════════════════╗");
    println!("║        Aether Witness — Diagnostic Report          ║");
    println!("╚══════════════════════════════════════════════════╝");
    println!();

    // 1. Accessibility trust check.
    print!("  Accessibility trusted: ");
    match witness::check_trusted() {
        Ok(()) => println!("YES ✓"),
        Err(e) => {
            println!("NO ✗");
            println!("    → {e}");
            println!("    → Fix: System Settings > Privacy & Security > Accessibility");
            println!("           Add the witness binary, toggle ON, restart.");
        }
    }
    println!();

    // 2. Active filter lists.
    let (allow, deny) = filters::active_lists();
    println!("  Allow list: {} entries", allow.len());
    if allow.len() <= 10 {
        for a in allow {
            println!("    + {a}");
        }
    } else {
        for a in &allow[..5] {
            println!("    + {a}");
        }
        println!("    … and {} more", allow.len() - 5);
    }
    println!("  Deny list:  {} entries", deny.len());
    println!();

    // 3. Sensitive mode.
    let sensitive = filters::is_sensitive_from_env();
    if sensitive {
        witness::set_sensitive_mode(true);
    }
    println!("  Sensitive mode: {}", if sensitive { "ON (value/description attrs omitted)" } else { "off" });
    println!();

    // 4. Witness sample.
    print!("  Sample witness: ");
    let start = Instant::now();
    match witness::witness() {
        Ok((app_name, tree, focus_resolved)) => {
            let elapsed = start.elapsed();
            let (md, stats) = witness::render_markdown(&app_name, &tree, focus_resolved);
            println!("OK ({:.1}ms)", elapsed.as_secs_f64() * 1000.0);
            println!("    App:      {app_name}");
            println!("    Nodes:    {}", stats.node_count);
            println!("    Bytes:    {}", stats.byte_count);
            println!("    Truncated: {}", stats.truncated);
            println!("    Quality:  score={} focus={} title_cov={:.0}% label_cov={:.0}%",
                stats.quality.score,
                stats.quality.focus_resolved,
                stats.quality.title_coverage * 100.0,
                stats.quality.label_coverage * 100.0,
            );
            println!();
            println!("  ─── Sample output (first 500 chars) ───");
            let preview: String = md.chars().take(500).collect();
            for line in preview.lines() {
                println!("  {line}");
            }
            if md.len() > 500 {
                println!("  … ({} more bytes)", md.len() - 500);
            }
        }
        Err(e) => {
            let elapsed = start.elapsed();
            println!("FAILED ({:.1}ms)", elapsed.as_secs_f64() * 1000.0);
            println!("    Error: {e}");
        }
    }
    println!();

    // 5. Bus config.
    let port = bus::resolve_port();
    let has_token = bus::resolve_token().is_some();
    println!("  Bus:    ws://127.0.0.1:{port}/stream");
    println!("  Health: http://127.0.0.1:{port}/health");
    println!("  Auth:   {}", if has_token { "AETHER_TOKEN is set" } else { "OPEN (no token — set AETHER_TOKEN for auth)" });
    println!("  Schema: v{SCHEMA_VERSION}");
    println!();
    println!("  Done. If everything shows ✓ above, run `witness` to start.");
}

// ── Main ─────────────────────────────────────────────────────────────────

#[tokio::main]
async fn main() {
    // ── CLI: --doctor ──────────────────────────────────────────────────
    let args: Vec<String> = std::env::args().collect();
    if args.iter().any(|a| a == "--doctor" || a == "-d") {
        // Doctor doesn't need async runtime or logging framework.
        run_doctor();
        return;
    }

    // ── Logging ────────────────────────────────────────────────────────
    tracing_subscriber::fmt()
        .with_env_filter(
            tracing_subscriber::EnvFilter::try_from_default_env()
                .unwrap_or_else(|_| tracing_subscriber::EnvFilter::new("info")),
        )
        .compact()
        .init();

    info!("Aether Witness v{}", env!("CARGO_PKG_VERSION"));
    info!(
        "Poll: {POLL_INTERVAL_MS}ms | Cooldown: 200ms | Heartbeat: 5s | \
         Budget: 600 nodes / 64KB | Bus: {BUS_CAPACITY} frames | Schema: v{SCHEMA_VERSION}"
    );

    // ── Sensitive mode ────────────────────────────────────────────────
    if filters::is_sensitive_from_env() {
        witness::set_sensitive_mode(true);
        info!("Sensitive mode ON: value/description attributes omitted");
    }

    // ── Resolve port ────────────────────────────────────────────────
    let port = bus::resolve_port();

    // ── Broadcast channel ──────────────────────────────────────────────
    let (tx, _rx) = broadcast::channel::<String>(BUS_CAPACITY);
    let tx = Arc::new(tx);

    // ── Start the WebSocket server (background) ────────────────────────
    let server_tx = tx.clone();
    tokio::spawn(async move {
        bus::serve(port, server_tx).await;
    });

    tokio::time::sleep(tokio::time::Duration::from_millis(50)).await;

    // ── Witness loop ───────────────────────────────────────────────────
    let detector = DeltaDetector::new();
    let mut interval =
        tokio::time::interval(tokio::time::Duration::from_millis(POLL_INTERVAL_MS));
    let mut consecutive_errors: u32 = 0;
    let mut breaker = CircuitBreaker::new();
    let mut metrics = Metrics::new();
    let mut metrics_last_log = Instant::now();

    // ── Track last known focused app for pre-witness backoff check ────
    let mut last_focused_app: Option<String> = None;

    info!("Witness loop running. Connect a client:");
    info!("  websocat ws://127.0.0.1:{port}/stream");
    info!("  Diagnostics: witness --doctor");
    info!("Press Ctrl+C to stop.\n");

    loop {
        interval.tick().await;

        // ── Pre-witness backoff check ────────────────────────────
        // If the last focused app is in circuit-breaker cooldown,
        // skip the expensive witness() call entirely. We do a cheap
        // focused-app-name-only probe to update last_focused_app
        // (witness::focused_app_name() is a single AX IPC call, ~1ms).
        if let Some(ref app) = last_focused_app {
            if breaker.is_backed_off(app) {
                trace!("Skipping witness tick — {} is backed off", app);
                // Check if the user has switched away from the backed-off app.
                let probe = tokio::task::spawn_blocking(|| witness::focused_app_name()).await;
                if let Ok(Ok(new_app)) = probe {
                    if new_app != *app {
                        // User switched apps — allow the new app through.
                        last_focused_app = Some(new_app);
                    } else {
                        continue;
                    }
                } else {
                    continue;
                }
            }
        }

        // Run the synchronous AX walk on a blocking thread.
        // Wrap in a 500ms timeout to prevent a hung AX call (frozen app,
        // kernel bug) from stalling the witness loop indefinitely.
        let result = tokio::time::timeout(
            Duration::from_millis(500),
            tokio::task::spawn_blocking(|| {
                let start = Instant::now();
                let res = witness::witness();
                let elapsed = start.elapsed();
                (res, elapsed)
            }),
        )
        .await;

        let (witness_result, elapsed) = match result {
            Ok(Ok(pair)) => pair,
            Ok(Err(e)) => {
                error!("Witness task panicked: {e}");
                continue;
            }
            Err(_) => {
                warn!("Witness tick timed out (>500ms) — AX call may be hung");
                metrics.record_overrun();
                continue;
            }
        };

        let elapsed_ms = elapsed.as_secs_f64() * 1000.0;
        metrics.record_tick(elapsed_ms);

        match witness_result {
            Ok((app_name, tree, focus_resolved)) => {
                consecutive_errors = 0;
                last_focused_app = Some(app_name.clone());

                // ── Circuit breaker: check backoff FIRST, then record ───
                // Checking is_backed_off before record_tick prevents the
                // overrun counter from being silently cleared on cooldown
                // expiry (Issue #5).
                if breaker.is_backed_off(&app_name) {
                    trace!("Skipping backed-off app: {app_name}");
                    continue;
                }
                if elapsed.as_millis() as u64 > TICK_OVERRUN_MS {
                    metrics.record_overrun();
                }
                let tripped = breaker.record_tick(&app_name, elapsed);
                if tripped {
                    continue;
                }

                // ── Filter: drop noisy background apps ─────────────
                if filters::filter_app(&app_name) == Verdict::Deny {
                    debug!(
                        app = &app_name,
                        "Filtered out (not in allow list — set AETHER_ALLOW=* or AETHER_ALLOW_EXTRA={} to include)",
                        &app_name
                    );
                    // Emit a JSON status frame so clients know an app was filtered
                    // (not just silent). This reduces "is it broken?" confusion.
                    let status = format!(
                        r#"{{"type":"status","state":"filtered","app":"{}","hint":"set AETHER_ALLOW_EXTRA={} to include this app"}}"#,
                        app_name.replace('"', "\\\""),
                        app_name.replace('"', "\\\""),
                    );
                    let _ = tx.send(status);
                    continue;
                }

                let (markdown, frame_stats) = witness::render_markdown(&app_name, &tree, focus_resolved);
                let redacted = redactor::redact(&markdown);

                // ── Delta: hash dedup + cooldown + heartbeat ────────
                if detector.should_emit(&redacted) {
                    metrics.record_emit();

                    let frame_id = FRAME_COUNTER.fetch_add(1, Ordering::Relaxed);
                    let timestamp_ms = SystemTime::now()
                        .duration_since(UNIX_EPOCH)
                        .unwrap_or_default()
                        .as_millis();

                    let envelope = Frame {
                        schema_version: SCHEMA_VERSION,
                        frame_id,
                        timestamp_ms,
                        app_name: app_name.clone(),
                        markdown: redacted,
                        stats: FrameStatsJson {
                            node_count: frame_stats.node_count,
                            byte_count: frame_stats.byte_count,
                            truncated: frame_stats.truncated,
                            witness_ms: elapsed_ms,
                        },
                        quality: QualityScoreJson {
                            focus_resolved: frame_stats.quality.focus_resolved,
                            title_coverage: frame_stats.quality.title_coverage,
                            label_coverage: frame_stats.quality.label_coverage,
                            score: frame_stats.quality.score,
                        },
                    };

                    // Serialize to JSON. If serialization fails (shouldn't),
                    // fall back to raw Markdown.
                    let payload = serde_json::to_string(&envelope)
                        .unwrap_or_else(|_| envelope.markdown.clone());

                    debug!(
                        frame_id = frame_id,
                        witness_ms = format!("{elapsed_ms:.1}"),
                        nodes = frame_stats.node_count,
                        bytes = frame_stats.byte_count,
                        truncated = frame_stats.truncated,
                        app = &app_name,
                        "Frame emitted"
                    );

                    // Broadcast to WebSocket clients.
                    let _ = tx.send(payload);
                } else {
                    metrics.record_suppress();
                }
            }
            Err(error::AetherError::NotTrusted) => {
                if consecutive_errors == 0 {
                    error!("{}", error::AetherError::NotTrusted);
                    error!("Retrying every 5 seconds…");
                }
                consecutive_errors += 1;
                metrics.record_ax_error("NotTrusted");
                tokio::time::sleep(tokio::time::Duration::from_secs(5)).await;
            }
            Err(error::AetherError::NoFocusedApp)
            | Err(error::AetherError::NoFocusedElement) => {
                debug!("No focus: screen locked or app switching");
            }
            Err(ref e) => {
                consecutive_errors += 1;
                metrics.record_ax_error(&e.to_string());
                if consecutive_errors <= 3 {
                    warn!("Witness error: {e}");
                } else if consecutive_errors == 4 {
                    warn!("Suppressing repeated errors (still running)…");
                }
            }
        }

        // ── Periodic metrics log (every 30 seconds) ─────────────────
        if metrics_last_log.elapsed() >= Duration::from_secs(30) {
            metrics.log_summary();
            metrics_last_log = Instant::now();
        }
    }
}
