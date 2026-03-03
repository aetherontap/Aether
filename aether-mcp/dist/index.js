#!/usr/bin/env node
// ──────────────────────────────────────────────────────────────
// aether-mcp — MCP server for the Aether UI Witness
//
// Tools:
//   get_ui_state()              → latest UI frame from the WS bus
//   wait_for_ui_change(timeout) → blocks until the UI changes or times out
//   aether_doctor()             → runs `aether --doctor` for diagnostics
//
// Config (env vars):
//   AETHER_TOKEN  — bearer token (must match the running daemon)
//   AETHER_PORT   — WebSocket port (default 9999)
//
// Transport: stdio (for Claude Code / Cursor / any MCP host)
// ──────────────────────────────────────────────────────────────
import { McpServer } from "@modelcontextprotocol/sdk/server/mcp.js";
import { StdioServerTransport } from "@modelcontextprotocol/sdk/server/stdio.js";
import { z } from "zod";
import WebSocket from "ws";
import { execFile } from "node:child_process";
import { readFile } from "node:fs/promises";
import { join } from "node:path";
import { homedir } from "node:os";
// ── Config ─────────────────────────────────────────────────────
const AETHER_PORT = parseInt(process.env.AETHER_PORT ?? "9999", 10);
const AETHER_TOKEN = process.env.AETHER_TOKEN ?? "";
const WS_URL = `ws://127.0.0.1:${AETHER_PORT}/stream`;
const HEALTH_URL = `http://127.0.0.1:${AETHER_PORT}/health`;
const CONNECT_TIMEOUT_MS = 5_000;
const AETHER_BIN = process.env.AETHER_BIN ?? join(homedir(), ".local", "bin", "witness");
// ── Helpers ────────────────────────────────────────────────────
/**
 * Try to auto-discover the token from ~/.config/aether/token
 * if AETHER_TOKEN env var is not set.
 */
async function resolveToken() {
    if (AETHER_TOKEN)
        return AETHER_TOKEN;
    try {
        const tokenPath = join(homedir(), ".config", "aether", "token");
        const token = (await readFile(tokenPath, "utf-8")).trim();
        if (token)
            return token;
    }
    catch {
        // No token file — fall through to open access.
    }
    return "";
}
/** Resolved token (populated on startup). */
let resolvedToken = AETHER_TOKEN;
/** Build WS URL with auth (query-param for simplicity). */
function resolvedWsUrl() {
    return resolvedToken ? `${WS_URL}?token=${resolvedToken}` : WS_URL;
}
/** Build HTTP headers for health check. */
function resolvedAuthHeaders() {
    return resolvedToken
        ? { Authorization: `Bearer ${resolvedToken}` }
        : {};
}
/**
 * Connect to the Aether WS bus, receive the next message, and disconnect.
 * Returns the parsed JSON frame or throws on timeout / connection failure.
 */
function fetchOneFrame(timeoutMs) {
    return new Promise((resolve, reject) => {
        const timer = setTimeout(() => {
            ws.close();
            reject(new Error(`Timed out waiting for frame (${timeoutMs}ms)`));
        }, timeoutMs);
        const ws = new WebSocket(resolvedWsUrl());
        ws.on("open", () => {
            // Connection succeeded — now wait for a message.
        });
        ws.on("message", (data) => {
            clearTimeout(timer);
            ws.close();
            try {
                const frame = JSON.parse(data.toString());
                resolve(frame);
            }
            catch {
                resolve({ raw: data.toString() });
            }
        });
        ws.on("error", (err) => {
            clearTimeout(timer);
            reject(new Error(`Cannot connect to Aether at ${WS_URL}: ${err.message}. ` +
                `Is the daemon running? Try: aether --doctor`));
        });
    });
}
/**
 * Connect to the Aether WS bus and wait for a *data frame* whose
 * frame_id differs from the baseline (i.e., the UI changed).
 * If sinceFrameId is provided, that is used as the baseline instead
 * of waiting for the first data frame.
 * Ignores non-data frames (type: "warning", "status").
 */
function waitForChange(timeoutMs, sinceFrameId = null) {
    return new Promise((resolve) => {
        const t0 = Date.now();
        let baselineFrameId = sinceFrameId;
        const timer = setTimeout(() => {
            ws.close();
            resolve({
                changed: false,
                frame: null,
                elapsed_ms: Date.now() - t0,
            });
        }, timeoutMs);
        const ws = new WebSocket(resolvedWsUrl());
        ws.on("message", (data) => {
            try {
                const msg = JSON.parse(data.toString());
                // Skip non-data frames (warnings, status).
                if (msg.type)
                    return;
                const fid = msg.frame_id;
                if (baselineFrameId === null) {
                    // No since_frame_id provided — use first data frame as baseline.
                    baselineFrameId = fid;
                    return;
                }
                if (fid !== baselineFrameId) {
                    clearTimeout(timer);
                    ws.close();
                    resolve({
                        changed: true,
                        frame: msg,
                        elapsed_ms: Date.now() - t0,
                    });
                }
            }
            catch {
                // Ignore parse errors on non-JSON messages.
            }
        });
        ws.on("error", (err) => {
            clearTimeout(timer);
            resolve({
                changed: false,
                frame: null,
                elapsed_ms: Date.now() - t0,
            });
        });
    });
}
/**
 * Run `aether --doctor` and return stdout.
 */
function runDoctor() {
    return new Promise((resolve, reject) => {
        const env = { ...process.env };
        if (resolvedToken)
            env.AETHER_TOKEN = resolvedToken;
        execFile(AETHER_BIN, ["--doctor"], { timeout: 10_000, env }, (err, stdout, stderr) => {
            if (err) {
                reject(new Error(`aether --doctor failed: ${err.message}\n${stderr}`.trim()));
                return;
            }
            resolve(stdout || stderr);
        });
    });
}
/**
 * Quick health check: hit GET /health to see if the daemon is reachable.
 */
async function healthCheck() {
    try {
        const res = await fetch(HEALTH_URL, { headers: resolvedAuthHeaders() });
        if (res.ok) {
            return { ok: true, detail: await res.text() };
        }
        return { ok: false, detail: `HTTP ${res.status}: ${await res.text()}` };
    }
    catch (e) {
        const msg = e instanceof Error ? e.message : String(e);
        return { ok: false, detail: `Cannot reach ${HEALTH_URL}: ${msg}` };
    }
}
// ── MCP Server ─────────────────────────────────────────────────
const server = new McpServer({
    name: "aether-witness",
    version: "0.4.0",
});
// ── Tool: get_ui_state ──────────────────────────────────────────
server.tool("get_ui_state", "Get the current UI state from Aether. Returns the latest accessibility " +
    "tree frame as flattened Markdown with metadata (app name, node count, " +
    "quality score). This is a snapshot of whatever the user is looking at " +
    "right now.", {}, async () => {
    try {
        const frame = await fetchOneFrame(CONNECT_TIMEOUT_MS);
        // If it's a non-data frame (filtered app, warning), return it as-is.
        if (frame.type) {
            return {
                content: [
                    {
                        type: "text",
                        text: JSON.stringify(frame, null, 2),
                    },
                ],
            };
        }
        // Data frame — extract the good stuff.
        const summary = [
            `# UI State — ${frame.app_name ?? "unknown"}`,
            "",
            `**Frame ID:** ${frame.frame_id}`,
            `**Schema:** v${frame.schema_version}`,
            `**Nodes:** ${frame.stats?.node_count ?? "?"}`,
            `**Witness time:** ${frame.stats?.witness_ms ?? "?"}ms`,
            `**Quality:** ${frame.quality?.score ?? "?"}/100`,
            `**Truncated:** ${frame.stats?.truncated ?? false}`,
            "",
            "## Accessibility Tree",
            "",
            String(frame.markdown ?? ""),
        ].join("\n");
        return {
            content: [{ type: "text", text: summary }],
        };
    }
    catch (e) {
        const msg = e instanceof Error ? e.message : String(e);
        return {
            content: [
                {
                    type: "text",
                    text: `Error: ${msg}`,
                },
            ],
            isError: true,
        };
    }
});
// ── Tool: wait_for_ui_change ────────────────────────────────────
server.tool("wait_for_ui_change", "Subscribe to Aether and block until the UI changes or the timeout " +
    "expires. Useful for waiting for a button click, page navigation, or " +
    "modal to appear. Returns the new frame when a change is detected, or " +
    "a timeout notice. Pass since_frame_id (from a previous get_ui_state) " +
    "to detect changes relative to a known state.", {
    timeout_ms: z
        .number()
        .int()
        .min(500)
        .max(60_000)
        .default(10_000)
        .describe("Max time to wait for a UI change (ms). Default 10000, max 60000."),
    since_frame_id: z
        .number()
        .int()
        .optional()
        .describe("Baseline frame_id to compare against. If omitted, the first " +
        "received data frame is used as the baseline. Pass the frame_id " +
        "from a previous get_ui_state call to detect changes since that " +
        "exact snapshot."),
}, async ({ timeout_ms, since_frame_id }) => {
    try {
        const result = await waitForChange(timeout_ms, since_frame_id ?? null);
        if (!result.changed) {
            return {
                content: [
                    {
                        type: "text",
                        text: `No UI change detected within ${timeout_ms}ms (waited ${result.elapsed_ms}ms).`,
                    },
                ],
            };
        }
        const frame = result.frame;
        const summary = [
            `# UI Changed — ${frame.app_name ?? "unknown"}`,
            "",
            `**Detected after:** ${result.elapsed_ms}ms`,
            `**Frame ID:** ${frame.frame_id}`,
            `**Nodes:** ${frame.stats?.node_count ?? "?"}`,
            `**Quality:** ${frame.quality?.score ?? "?"}/100`,
            "",
            "## New Accessibility Tree",
            "",
            String(frame.markdown ?? ""),
        ].join("\n");
        return {
            content: [{ type: "text", text: summary }],
        };
    }
    catch (e) {
        const msg = e instanceof Error ? e.message : String(e);
        return {
            content: [
                {
                    type: "text",
                    text: `Error: ${msg}`,
                },
            ],
            isError: true,
        };
    }
});
// ── Tool: aether_doctor ─────────────────────────────────────────
server.tool("aether_doctor", "Run Aether's built-in diagnostic (`aether --doctor`). Checks: " +
    "accessibility trust, filter lists, sensitive mode, sample witness, " +
    "bus config, and auth status. Use this to debug connection or " +
    "permission issues.", {}, async () => {
    // First, try a quick health check. If the daemon is unreachable,
    // the doctor output is especially useful.
    const health = await healthCheck();
    try {
        const doctorOutput = await runDoctor();
        const text = [
            "# Aether Doctor",
            "",
            `**Daemon reachable:** ${health.ok ? "YES" : "NO"} (${health.detail})`,
            "",
            "## Diagnostic Output",
            "",
            "```",
            doctorOutput.trim(),
            "```",
        ].join("\n");
        return {
            content: [{ type: "text", text }],
        };
    }
    catch (e) {
        const msg = e instanceof Error ? e.message : String(e);
        const text = [
            "# Aether Doctor",
            "",
            `**Daemon reachable:** ${health.ok ? "YES" : "NO"} (${health.detail})`,
            "",
            `**Doctor failed:** ${msg}`,
            "",
            "Possible fixes:",
            "- Is `aether` installed? Run: `./install.sh`",
            `- Binary expected at: ${AETHER_BIN}`,
            "- Override with: AETHER_BIN=/path/to/aether",
        ].join("\n");
        return {
            content: [{ type: "text", text }],
            isError: true,
        };
    }
});
// ── Start ──────────────────────────────────────────────────────
async function main() {
    // Auto-discover token if not provided via env.
    resolvedToken = await resolveToken();
    if (resolvedToken) {
        process.stderr.write(`aether-mcp: using token (${resolvedToken.slice(0, 4)}…)\n`);
    }
    else {
        process.stderr.write("aether-mcp: no token — connecting without auth\n");
    }
    process.stderr.write(`aether-mcp: bus=${WS_URL} port=${AETHER_PORT}\n`);
    const transport = new StdioServerTransport();
    await server.connect(transport);
    process.stderr.write("aether-mcp: MCP server running on stdio\n");
}
main().catch((err) => {
    process.stderr.write(`aether-mcp: fatal: ${err}\n`);
    process.exit(1);
});
//# sourceMappingURL=index.js.map