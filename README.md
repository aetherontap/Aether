# Aether Witness — System-Wide UI Witness

A high-speed Rust daemon that **observes** (never controls) the macOS Accessibility Tree and streams it as a versioned JSON envelope over WebSocket. Aether Witness is a read-only observer — it cannot click, type, or mutate any UI element. Part of the [Aetherontap](https://github.com/aetherontap) ecosystem.

```
┌──────────┐   ┌──────────┐   ┌──────────┐   ┌──────────┐   ┌──────────┐
│ Witness  │──▶│ Filter   │──▶│  Delta   │──▶│ Redactor │──▶│   Bus    │
│(AX→tree) │   │(app deny)│   │(hash+cd) │   │ (regex)  │   │ (ws://)  │
└──────────┘   └──────────┘   └──────────┘   └──────────┘   └──────────┘
```

**Witness** polls `AXUIElementCreateSystemWide()` → focused app → focused element, walks up to 6 levels with global frame budgets (600 nodes, 64 KB) and IPC call budgets. **Filter** drops noisy background apps via config-driven allow/deny lists and emits JSON status frames so clients know when an app is filtered. **Delta** hashes each Markdown snapshot with XXH3, enforces a 200ms cooldown, and force-emits a heartbeat every 5s. **Redactor** strips credit cards, emails, and phone numbers. **Bus** broadcasts a versioned JSON envelope to all authenticated WebSocket clients on `localhost:{AETHER_PORT}`.

Install: `brew tap aetherontap/tap && brew install aether-witness`

---

## Quick Start

### One-command install (recommended)

```bash
cd aether
./install.sh
```

This will:
1. Build the release binary
2. Install to `~/.local/bin/witness`
3. Generate an auth token in `~/.config/aether/token`
4. Register a LaunchAgent (auto-starts on login)
5. Run `witness --doctor` to verify the setup

### Manual install

```bash
cd aether
cargo build --release
./target/release/witness --doctor   # check everything is healthy
./target/release/witness            # start the daemon
```

### Uninstall

```bash
./install.sh --uninstall
```

---

## Doctor Command

Run `witness --doctor` (or `-d`) for a single-command diagnostic:

```
╔══════════════════════════════════════════════════╗
║        Aether Witness — Diagnostic Report          ║
╚══════════════════════════════════════════════════╝

  Accessibility trusted: YES ✓

  Allow list: 32 entries
  Deny list:  23 entries

  Sensitive mode: off

  Sample witness: OK (12.3ms)
    App:      Google Chrome
    Nodes:    47
    Bytes:    2341
    Truncated: false

  Bus:    ws://127.0.0.1:{port}/stream
  Health: http://127.0.0.1:{port}/health
  Auth:   AETHER_TOKEN is set
  Schema: v2
```

This prints: trust status, active filter lists, sensitive mode, a sample witness (latency + node count + byte count + quality score), and bus config. Reduces support burden to "run `witness --doctor` and send the output."

---

## Accessibility Permission

On first run, Aether Witness triggers the macOS permission dialog automatically via `AXIsProcessTrustedWithOptions`. If you dismiss or deny it:

```
ERROR Not trusted: grant Accessibility access in System Settings > Privacy & Security > Accessibility, then restart Aether Witness
```

### Step by step

1. Open **System Settings** (Apple menu → System Settings).
2. Navigate to **Privacy & Security** → **Accessibility**.
3. Click **+** (authenticate with Touch ID / password if prompted).
4. Navigate to the Aether Witness binary (e.g. `target/release/witness`).
5. Toggle **ON**.
6. **Restart Aether Witness.** Permission changes require a process restart.

### Terminal emulator note

If running from a terminal app (Terminal.app, iTerm2, Alacritty, Kitty, Warp…), you may also need to grant that terminal Accessibility access.

---

## Connect a Client

```bash
# Install websocat (one-time):
cargo install websocat

# Connect with token auth (recommended — reads from the token file):
websocat -H "Authorization: Bearer $(cat ~/.config/aether/token)" ws://127.0.0.1:9999/stream

# Or via query param:
websocat "ws://127.0.0.1:9999/stream?token=$(cat ~/.config/aether/token)"

# Health check (also auth'd when token is set):
curl -H "Authorization: Bearer $(cat ~/.config/aether/token)" http://127.0.0.1:9999/health

# Without auth (only works if AETHER_TOKEN is not set):
websocat ws://127.0.0.1:9999/stream
```

You'll receive JSON envelopes whenever the UI state changes:

```json
{
  "schema_version": 2,
  "frame_id": 42,
  "timestamp_ms": 1709312345678,
  "app_name": "Google Chrome",
  "markdown": "# [App: Chrome]\n\n- *[AXApplication: \"Google Chrome\"]\n  ...",
  "stats": {
    "node_count": 47,
    "byte_count": 2341,
    "truncated": false,
    "witness_ms": 12.3
  },
  "quality": {
    "focus_resolved": true,
    "title_coverage": 0.64,
    "label_coverage": 0.32,
    "score": 89
  }
}
```

### Envelope fields

| Field | Type | Description |
|---|---|---|
| `schema_version` | `u32` | Protocol version. Currently `2`. |
| `frame_id` | `u64` | Monotonically increasing frame counter. |
| `timestamp_ms` | `u128` | Unix timestamp in milliseconds. |
| `app_name` | `string` | Focused application's AXTitle. |
| `markdown` | `string` | The Markdown-rendered accessibility tree. |
| `stats.node_count` | `usize` | Number of nodes in this frame. |
| `stats.byte_count` | `usize` | Byte size of the Markdown. |
| `stats.truncated` | `bool` | True if frame budget was exceeded. |
| `stats.witness_ms` | `f64` | Witness tick latency in milliseconds. |
| `quality.focus_resolved` | `bool` | True if the focused element was found (false = shallow app-root fallback). |
| `quality.title_coverage` | `f64` | Fraction of nodes with a non-empty title (0.0 – 1.0). |
| `quality.label_coverage` | `f64` | Fraction of nodes with a value or description (0.0 – 1.0). |
| `quality.score` | `u8` | Composite quality signal 0 – 100. |

### Markdown format

Inside `markdown`, nodes on the **focus path** are marked with `*`:

```markdown
# [App: Chrome]

- *[AXApplication: "Google Chrome"]
  - [AXMenuBar]
  - *[AXWindow: "GitHub - AccessKit/accesskit"]
    - [AXToolbar]
    - *[AXGroup]
      - *[AXTextField: val="https://github.com/AccessKit/accesskit"]
      - [AXButton: "Reload"]
      - [AXButton: desc="Extensions"]
```

During periods of UI stability, you'll receive a heartbeat re-emission every 5 seconds.

---

## MCP Integration (Claude Code / Cursor)

Aether Witness ships with a first-party MCP server (`aether-mcp/`) that gives any MCP-compatible AI host direct access to the live UI state. Three tools:

| Tool | Description |
|---|---|
| `get_ui_state()` | Snapshot of whatever the user is looking at right now. |
| `wait_for_ui_change(timeout_ms, since_frame_id?)` | Block until the UI changes (button click, navigation, modal). |
| `aether_doctor()` | Run `witness --doctor` diagnostics. |

### Setup

```bash
cd aether/aether-mcp
npm install
npm run build
```

### Claude Code

```bash
claude mcp add \
  --transport stdio \
  --env AETHER_TOKEN="$(cat ~/.config/aether/token)" \
  aether-witness -- node /path/to/aether/aether-mcp/dist/index.js
```

### Cursor

Add to your `mcp.json` (project or global):

```json
{
  "mcpServers": {
    "aether-witness": {
      "type": "stdio",
      "command": "node",
      "args": ["/path/to/aether/aether-mcp/dist/index.js"],
      "env": {
        "AETHER_TOKEN": "YOUR_TOKEN_HERE"
      }
    }
  }
}
```

### Token auto-discovery

If `AETHER_TOKEN` is not set in the environment, the MCP server automatically reads `~/.config/aether/token` (generated by `install.sh`). This means you can skip the `--env` flag if you ran the installer.

### Optional env vars

| Variable | Default | Description |
|---|---|---|
| `AETHER_TOKEN` | auto-discover | Bearer token for auth. |
| `AETHER_PORT` | `9999` | WebSocket port (must match daemon). |
| `AETHER_BIN` | `~/.local/bin/witness` | Path to the `witness` binary (for `aether_doctor`). |

---

## Pipe into Claude 4.6

The `examples/` folder contains ready-to-run scripts that connect Aether Witness's WebSocket to Claude's API as a live system prompt:

### Python

```bash
pip install websockets anthropic
export ANTHROPIC_API_KEY="sk-ant-..."
python examples/claude_pipe.py
```

### TypeScript

```bash
npm install ws @anthropic-ai/sdk readline
export ANTHROPIC_API_KEY="sk-ant-..."
npx tsx examples/claude_pipe.ts
```

Both scripts:
1. Connect to `ws://localhost:9999/stream`.
2. Parse the JSON envelope, extract `markdown`.
3. Inject the Markdown into a `<screen_context>` block in Claude's system prompt.
4. Claude can reference specific UI elements by role, title, and value.

---

## Configuration

### Environment Variables

| Variable | Default | Description |
|---|---|---|
| `RUST_LOG` | `info` | Log level: `trace`, `debug`, `info`, `warn`, `error` |
| `AETHER_TOKEN` | — | Bearer token for WebSocket/health auth. If unset, access is open (with a startup warning). `install.sh` generates one automatically. |
| `AETHER_ALLOW` | built-in list | Comma-separated allow list. `*` or empty = allow all. Overrides built-in. |
| `AETHER_DENY` | built-in list | Comma-separated deny list. Appended to built-in deny list. |
| `AETHER_PORT` | `9999` | TCP port for the WebSocket bus and health endpoint. |
| `AETHER_ALLOW_EXTRA` | — | Comma-separated app names appended to the built-in allow list (does not replace it, unlike `AETHER_ALLOW`). |
| `AETHER_SENSITIVE` | `0` | Set to `1`, `true`, or `yes` to omit `kAXValueAttribute` and `kAXDescriptionAttribute` from all snapshots. Use when password fields or secrets may be present. |
| `ANTHROPIC_API_KEY` | — | Required for `examples/claude_pipe.*` |
| `AETHER_WS_URL` | `ws://localhost:9999/stream` | Override bus URL in examples |
| `CLAUDE_MODEL` | `claude-sonnet-4-6-20260327` | Override Claude model in examples |

### Examples

```bash
# Allow all apps (pass-through mode):
AETHER_ALLOW="*" witness

# Only watch browsers:
AETHER_ALLOW="Chrome,Firefox,Safari,Arc" witness

# Add a custom noisy app to the deny list:
AETHER_DENY="MyNoisyDaemon" witness

# Add extra apps without replacing the built-in allow list:
AETHER_ALLOW_EXTRA="MyInternalTool,Figma" witness

# Run on a custom port:
AETHER_PORT=8080 witness

# Sensitive mode — never read text values:
AETHER_SENSITIVE=1 witness
```

### Source Constants

| Location | Constant | Value | Description |
|---|---|---|---|
| `main.rs` | `POLL_INTERVAL_MS` | `100` | AX tree poll interval (ms) |
| `main.rs` | `BUS_CAPACITY` | `64` | Broadcast channel buffer |
| `main.rs` | `TICK_OVERRUN_MS` | `150` | Circuit breaker threshold (ms) |
| `main.rs` | `MAX_CONSECUTIVE_OVERRUNS` | `3` | Overruns before app backoff |
| `main.rs` | `CIRCUIT_BREAKER_COOLDOWN_SECS` | `10` | Backoff duration (s) |
| `main.rs` | `SCHEMA_VERSION` | `2` | JSON envelope version |
| `delta.rs` | `DEFAULT_COOLDOWN` | `200ms` | Min interval between emissions |
| `delta.rs` | `DEFAULT_MAX_SILENCE` | `5s` | Heartbeat interval |
| `witness.rs` | `MAX_DEPTH` | `6` | Hard cap on tree depth |
| `witness.rs` | `MAX_SIBLINGS_PER_LEVEL` | `50` | Max siblings per ancestor |
| `witness.rs` | `SIBLING_WINDOW_K` | `15` | Window radius around focus child |
| `witness.rs` | `MAX_NODES_PER_FRAME` | `600` | Global node budget |
| `witness.rs` | `MAX_BYTES_PER_FRAME` | `64KB` | Global byte budget |
| `witness.rs` | `MAX_UNKNOWN_TYPE_LEN` | `256` | Cap on unknown-type fallback strings |

---

## Architecture

### Witness (src/witness.rs)

Focused-element-first strategy for <50ms latency:

1. `kAXFocusedApplicationAttribute` → frontmost app.
2. `kAXFocusedUIElementAttribute` → exact focused element.
3. Walk **UP** via `kAXParentAttribute` (max 6 levels).
4. At each ancestor, bounded sibling window (±15, capped at 50) using `CFEqual` identity.
5. Walk **DOWN** from focus with remaining depth budget and IPC call budget.
6. Batched attribute reads via `AXUIElementCopyMultipleAttributeValues`.
7. `spawn_blocking` wrapper with 500ms timeout prevents a hung AX call from blocking the async runtime.

#### Guardrails

- **Frame budget**: rendering stops after 600 nodes or 64 KB and appends `… (truncated)`.
- **IPC budget**: `walk_down` decrements a per-tick IPC call counter; subtrees are pruned when the budget is exhausted.
- **Fallback children cap**: `walk_down` caps children at 50 even outside the focus-path sibling window.
- **Unknown-type fallback**: unknown CF types get `CFCopyDescription`, capped at 256 chars.
- **Sensitive mode**: `AETHER_SENSITIVE=1` omits `kAXValueAttribute` and `kAXDescriptionAttribute`.
- **spawn_blocking timeout**: 500ms hard cap on the blocking AX tree walk.

#### RAII and safety

- **`AxRef`**: null-safe (`Option<Self>`), `!Send + !Sync` via `PhantomData<*mut ()>`, `CFRetain`/`CFRelease` lifecycle, `CFEqual` identity.
- **Permission**: `AXIsProcessTrustedWithOptions` with one-time prompt via `HAS_PROMPTED` `AtomicBool`.

### Filter (src/filters.rs)

Config-driven two-tier filtering:

- **Deny list**: built-in macOS system processes + `AETHER_DENY` env additions.
- **Allow list**: built-in high-value apps, overridable by `AETHER_ALLOW`. Set to `*` for pass-through.
- Case-insensitive substring matching.
- When a focused app is dropped by the filter, a `debug!`-level log is emitted: `"Focused app '{name}' not in allow list — check AETHER_ALLOW / AETHER_ALLOW_EXTRA"`. Set `RUST_LOG=aether=debug` to see it.
- A JSON status frame is also emitted on the bus: `{"type":"status","state":"filtered","app":"...","hint":"set AETHER_ALLOW_EXTRA=... to include this app"}`. This lets clients distinguish "filtered" from "broken".

### Delta + Smart Throttling (src/delta.rs)

Three-layer gate:

1. **XXH3 hash dedup** — identical frames dropped. ~0.3 cycles/byte.
2. **200ms cooldown** — caps bus at 5 fps.
3. **5s heartbeat** — force-emit during silence for liveness.

### Redactor (src/redactor.rs)

Three compiled regex patterns strip PII:
- Credit cards (Visa/MC/Discover 16-digit, Amex 15-digit, spaced/dashed)
- Email addresses (simplified RFC 5322)
- US phone numbers (10-digit, +1 prefix, parenthesized/dashed/dotted)

28 unit tests cover edge cases, multiple PII per frame, preservation of non-PII, and truncation safety.

### Circuit Breaker (src/main.rs)

- Backoff status is checked BEFORE the witness call to skip the expensive AX tree walk entirely.
- If the backed-off app is still focused, the tick is a cheap no-op (~1ms name probe).
- If the user switches to a different app, the new app is allowed through immediately.
- If a witness tick exceeds 150ms, logged as overrun.
- After 3 consecutive overruns for the same app, that app is backed off for 10 seconds.
- Good ticks reset the counter. Backoff expires automatically.
- Prevents one pathological app from degrading the entire bus.

### Metrics (src/main.rs)

Logged every 30 seconds via tracing:
- Tick count, emit count, suppress count, overrun count
- Tick duration: median, p95, max
- AX error counts by type
- Per-app attribution via structured log fields

### Bus (src/bus.rs)

Warp WebSocket server on `localhost:{AETHER_PORT}/stream` (default 9999). Broadcasts versioned JSON envelopes via `tokio::sync::broadcast`. `/health` endpoint. Lagged clients receive a JSON warning frame: `{"type":"warning","message":"skipped N frames — client too slow","skipped":N}`.

**Auth**: when `AETHER_TOKEN` is set, all endpoints require a bearer token via `Authorization: Bearer <token>` header or `?token=<token>` query param. Unauthenticated requests get `401 Unauthorized`. When unset, access is open (with a startup warning).

---

## Cursor Rules

| File | Purpose |
|---|---|
| `.cursor/rules/rust.mdc` | Enforces idiomatic Rust: no `.unwrap()`, `thiserror`, `// SAFETY:` on every `unsafe`, etc. |
| `.cursor/rules/aether.mdc` | Documents the WebSocket protocol and Markdown schema for Cursor-aware integrations. |

---

## Project Structure

```
aether/
├── .cursor/rules/
│   ├── rust.mdc              ← Cursor rules for idiomatic Rust
│   └── aether.mdc            ← Cursor rules for the WebSocket schema
├── Cargo.toml
├── README.md
├── install.sh              ← One-command install + LaunchAgent + token gen
├── demo_record.sh          ← Terminal demo recorder for launch video
├── aether-mcp/             ← MCP server for Claude Code / Cursor
│   ├── package.json
│   ├── tsconfig.json
│   └── src/
│       └── index.ts          ← 3 tools: get_ui_state, wait_for_ui_change, aether_doctor
├── examples/
│   ├── claude_pipe.py        ← Python: Aether Witness → Claude 4.6 system prompt
│   └── claude_pipe.ts        ← TypeScript: Aether Witness → Claude 4.6 system prompt
└── src/
    ├── main.rs               ← Orchestrator + circuit breaker + metrics + doctor
    ├── witness.rs            ← AXUIElement FFI + frame budgets + sensitive mode
    ├── filters.rs            ← Config-driven deny/allow lists
    ├── delta.rs              ← XXH3 hash dedup + cooldown + heartbeat
    ├── redactor.rs           ← PII regex (CC, email, phone) + 28 tests
    ├── bus.rs                ← Warp WebSocket server + bearer-token auth
    └── error.rs              ← thiserror types with AXError code mapping
```

---

## Changelog

### v0.3.2 — MCP Server

1. **First-party MCP server** — `aether-mcp/` ships a TypeScript MCP server (stdio transport) with three tools: `get_ui_state()`, `wait_for_ui_change(timeout_ms)`, `aether_doctor()`. Works with Claude Code (`claude mcp add`) and Cursor (`mcp.json`).
2. **Token auto-discovery** — MCP server reads `~/.config/aether/token` automatically when `AETHER_TOKEN` is not set.
3. **install.sh MCP setup** — `install.sh` now optionally builds the MCP server and prints Claude Code / Cursor registration commands.

### v0.3.1 — Launch-Grade Polish

**Security**
1. **Bearer-token auth** — `AETHER_TOKEN` env var gates all WebSocket and health endpoints. Clients must pass `Authorization: Bearer <token>` header or `?token=<token>` query param. If unset, access is open but a startup warning is logged. Unauthenticated requests return `401 Unauthorized`.

**Performance**
2. **Pre-witness backoff skip** — circuit breaker now skips the expensive `witness()` call entirely when the focused app is backed off. A cheap `focused_app_name()` probe (~1ms, 2 IPC calls) checks if the user has switched apps. Previous behavior: full tree walk ran even for backed-off apps, wasting CPU and AX IPC.

**UX**
3. **Filtered-app status frames** — when a focused app is dropped by the filter, a JSON status frame `{"type":"status","state":"filtered","app":"...","hint":"..."}` is emitted on the bus. Clients can distinguish "filtered" from "broken" without reading server logs.
4. **One-command installer** — `install.sh` builds the binary, installs to `~/.local/bin/witness`, generates an auth token in `~/.config/aether/token`, registers a LaunchAgent (auto-starts on login, restarts on crash), and runs `witness --doctor`. Supports `--no-agent` (skip LaunchAgent) and `--uninstall`.

### v0.3.0 — Stress-Test Hardening

**Critical fixes**
1. **walk_down IPC budget** — `walk_down` now accepts an `ipc_budget: &mut usize` parameter. Every `ax_multi_attr` call decrements it; when budget hits zero the subtree is pruned early. Prevents unbounded IPC calls in deep/wide trees.
2. **CFAttributedString use-after-free** — the inner `CFStringRef` extracted from `CFAttributedStringGetString` is now `CFRetain`-ed before its parent is released. Previously, releasing the parent `CFTypeRef` could invalidate the inner pointer. The retained string uses `wrap_under_create_rule` for correct lifecycle.
3. **Doctor sensitive-mode leak** — `--doctor` now respects `AETHER_SENSITIVE=1`. In sensitive mode, the sample witness omits values/descriptions. Previously doctor bypassed the flag and could print secrets during diagnostics.
4. **Lagged-client JSON warning** — slow clients now receive valid JSON `{"type":"warning","message":"skipped N frames — client too slow","skipped":N}` instead of a bare text string. Clients doing `JSON.parse()` no longer crash on lag frames.

**Significant fixes**
5. **Circuit breaker ordering** — `is_backed_off()` is now checked BEFORE `record_tick()`, not after. Previously, even backed-off apps had their tick recorded, which could extend the backoff window incorrectly.
6. **spawn_blocking timeout** — the `spawn_blocking` witness call is now wrapped in `tokio::time::timeout(Duration::from_millis(500), ...)`. A hung AX call can no longer block the async runtime indefinitely.
7. **p95 index fix** — percentile calculation corrected from `sorted.len() * 95 / 100` to `((sorted.len() - 1) as f64 * 0.95) as usize`. Eliminates potential off-by-one / out-of-bounds on small sample sets.
8. **AETHER_PORT env var** — new `bus::resolve_port()` reads `AETHER_PORT`, falling back to the default 9999. Doctor, bus, and log output all use the resolved port.
9. **AETHER_ALLOW_EXTRA env var** — supplements the built-in allow list without replacing it. `AETHER_ALLOW` still overrides entirely; `AETHER_ALLOW_EXTRA` appends.
10. **Fallback children cap** — `walk_down` caps children at `MAX_SIBLINGS_PER_LEVEL` (50) even outside the focus-path sibling-window logic, preventing runaway iteration on flat lists.
11. **Elision markers excluded from quality score** — lines matching `… (N children elided)` and `… (truncated)` are no longer counted as nodes in the title/label coverage calculation.
12. **Filtered-app debug log** — when a focused app is dropped by the filter, a `debug!` log is emitted with the app name and guidance to check `AETHER_ALLOW` / `AETHER_ALLOW_EXTRA`.

### v0.2.1 — Round 4: Sentinel Suppression + Quality Score

1. **AXValue error sentinel suppression** — `ax_multi_attr()` now detects AXValue objects with type `kAXValueTypeAXError` (returned inline by `AXUIElementCopyMultipleAttributeValues`) via `AXValueGetType`/`AXValueGetTypeID` and suppresses them as `None`. Previously, these fell through to `CFCopyDescription`, producing noisy `"AXErrorNoValue"` strings that polluted Markdown and caused XXH3 hash churn.
2. **Quality score** — every frame now includes a `quality` object in the JSON envelope: `focus_resolved` (bool), `title_coverage` (fraction of nodes with titles), `label_coverage` (fraction with value/description), and a composite `score` (0–100). Gives LLMs and dashboards a quick signal about snapshot trustworthiness without parsing Markdown.
3. **Schema v2** — envelope now includes the `quality` field. Bumped `SCHEMA_VERSION` to 2.
4. **Doctor upgrade** — `witness --doctor` now prints quality score alongside the sample witness.

### v0.2.0 — Round 3: Production Guardrails

**Guardrails**
1. **Global frame budget** — `MAX_NODES_PER_FRAME` (600) and `MAX_BYTES_PER_FRAME` (64 KB). When exceeded, rendering stops deterministically and appends `… (truncated)`. Prevents pathological trees from blowing latency or token size.
2. **Unknown-type fallback** — unknown CF types get `CFCopyDescription`, capped at 256 chars. Boosts compatibility with apps that return AXValue, NSURL, or other unusual types.
3. **Circuit breaker** — ticks exceeding 150ms are logged; 3 consecutive overruns for the same app trigger a 10-second backoff. No thread killing — graceful degradation.

**Observability**
4. **Doctor command** — `witness --doctor` prints: trust status, active filter lists, sensitive mode, sample witness (latency + node count + byte count), bus config. Single command for support/debugging.
5. **Structured metrics** — logged every 30s via tracing: tick median/p95/max, emit/suppress/overrun counts, AX error counts by type.

**Versioned API**
6. **JSON envelope** — every WebSocket frame is now a JSON object with `schema_version`, `frame_id`, `timestamp_ms`, `app_name`, `markdown`, and `stats`. Schema version 1.

**Safety & Privacy**
7. **Config-driven filters** — `AETHER_ALLOW` overrides the allow list, `AETHER_DENY` appends to the deny list. `AETHER_SENSITIVE=1` omits `kAXValueAttribute` and `kAXDescriptionAttribute` globally to prevent password/secret leakage.
8. **Phone number redaction** — added US phone number patterns to the redactor.
9. **Redaction test suite** — 28 tests covering credit cards, emails, phones, password fields, multiple PII per frame, non-PII preservation, and truncation-before-redaction safety.

### v0.1.0 — Rounds 1 & 2

- Core AX tree walking with focused-element-first strategy
- `AxRef` RAII with null-safe construction, `!Send/!Sync`, `CFEqual` identity
- Batch attribute reads via `AXUIElementCopyMultipleAttributeValues`
- Move-based ancestor assembly (`inner_opt.take()` pattern)
- `AXIsProcessTrustedWithOptions` with one-time prompt
- XXH3 hash dedup + 200ms cooldown + 5s heartbeat
- PII redaction (credit cards, emails)
- Warp WebSocket bus with health endpoint
- App-specific deny/allow filter lists
- Cursor `.mdc` rules and Claude pipe examples

---

## Security Posture

**Aether Witness is observe-only.** It reads the Accessibility Tree via `AXUIElementCopy*` APIs. It has no ability to perform actions (`AXUIElementPerformAction`), set values (`AXUIElementSetAttributeValue`), or synthesize input events. There is no action API, no RPC endpoint, and no command channel.

| Property | Status | Notes |
|---|---|---|
| Network binding | `127.0.0.1` only | Not exposed to LAN or internet. |
| Authentication | Bearer token (opt-in) | Set `AETHER_TOKEN` env var. Clients must pass `Authorization: Bearer <token>` header or `?token=<token>` query param. If unset, access is open with a startup warning. `install.sh` generates a token automatically. |
| TLS | None | Plaintext WebSocket. Use a reverse proxy (e.g. `caddy`, `nginx`) if you need `wss://`. |
| PII handling | Regex redaction | Credit cards, emails, US phones stripped before bus. `AETHER_SENSITIVE=1` omits all values/descriptions. |
| Schema negotiation | Version field only | No client handshake. Clients must check `schema_version` in each envelope and handle unknown versions gracefully. Future work: optional `hello` frame with version negotiation. |
| macOS permission | Accessibility | Requires explicit user grant in System Settings. `AXIsProcessTrustedWithOptions` prompts once. |

For production deployments beyond a single developer machine, always set `AETHER_TOKEN` and bind behind a TLS-terminating proxy.

---

## Known Limitations

1. **macOS only.** The `AXUIElement*` API is an Apple framework.
2. **Permission wall.** OS-level security boundary; no workaround.
3. **Some apps hide their tree.** Electron apps generally expose rich trees. Games/custom-rendered UIs may be minimal.
4. **Single-app focus.** Only the frontmost application is witnessed. Multi-app observation is architectural future work.
5. **Read-only.** Aether Witness cannot click, type, or perform actions. It is an observer, not an operator. Pair it with a separate action layer if you need computer-use control.
6. **Single-tier cooldown.** All event types share 200ms. Two-tier (scroll vs text entry) is future work.
7. **Fixed sibling caps.** Adaptive caps based on subtree size are future work.
8. **No signing/notarization.** Requires your Apple Developer identity.
