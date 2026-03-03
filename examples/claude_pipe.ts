/**
 * claude_pipe.ts — Pipe Aether's Semantic Bus into Claude 4.6 as a live system prompt.
 *
 * Connects to ws://localhost:9999/stream, keeps the latest Markdown frame,
 * and injects it as dynamic context in every Claude API call.
 *
 * Usage:
 *   npm install ws @anthropic-ai/sdk readline
 *   export ANTHROPIC_API_KEY="sk-ant-..."
 *   npx tsx claude_pipe.ts
 *
 * Architecture:
 *   Aether (Rust) → WebSocket → this script → Claude 4.6 API
 *                                    ↑
 *                              user input (stdin)
 */

import Anthropic from "@anthropic-ai/sdk";
import WebSocket from "ws";
import * as readline from "readline";

// ── Configuration ──────────────────────────────────────────────────────

const AETHER_WS_URL = process.env.AETHER_WS_URL ?? "ws://localhost:9999/stream";
const CLAUDE_MODEL = process.env.CLAUDE_MODEL ?? "claude-sonnet-4-6-20260327";
const MAX_TOKENS = parseInt(process.env.CLAUDE_MAX_TOKENS ?? "1024", 10);

const SYSTEM_TEMPLATE = `\
You are an AI assistant with real-time visibility into the user's macOS screen.
Below is a live Markdown snapshot of the focused application's UI tree,
streamed from the Aether Semantic OS Driver. Use it to understand what the
user sees and to answer questions about on-screen content.

Nodes marked with * are on the focus path (the user's current attention).

<screen_context>
{screen_markdown}
</screen_context>

Guidelines:
- Reference specific UI elements by their role, title, or value.
- If asked to perform an action (e.g., "click Submit"), describe the element
  and its location in the tree — you cannot execute actions directly.
- If the screen context is empty or stale, say so honestly.
- Never hallucinate UI elements that aren't in the context.
`;

// ── Shared state ───────────────────────────────────────────────────────

let latestFrame = "(No screen data yet — is Aether running?)";

// ── WebSocket listener ─────────────────────────────────────────────────

function connectAether(): void {
  const ws = new WebSocket(AETHER_WS_URL);

  ws.on("open", () => {
    console.log(`[aether] Connected to ${AETHER_WS_URL}`);
  });

  ws.on("message", (data: WebSocket.RawData) => {
    latestFrame = data.toString();
  });

  ws.on("close", () => {
    console.log("[aether] Disconnected, reconnecting in 2s…");
    setTimeout(connectAether, 2000);
  });

  ws.on("error", (err: Error) => {
    console.log(`[aether] Error: ${err.message}`);
    ws.close();
  });
}

// ── Claude interaction ─────────────────────────────────────────────────

const client = new Anthropic(); // uses ANTHROPIC_API_KEY env var

async function askClaude(userMessage: string): Promise<string> {
  const systemPrompt = SYSTEM_TEMPLATE.replace("{screen_markdown}", latestFrame);

  const response = await client.messages.create({
    model: CLAUDE_MODEL,
    max_tokens: MAX_TOKENS,
    system: systemPrompt,
    messages: [{ role: "user", content: userMessage }],
  });

  return response.content
    .filter((block): block is Anthropic.TextBlock => block.type === "text")
    .map((block) => block.text)
    .join("");
}

// ── Main REPL ──────────────────────────────────────────────────────────

async function main(): Promise<void> {
  if (!process.env.ANTHROPIC_API_KEY) {
    console.error("Set ANTHROPIC_API_KEY before running.");
    console.error('  export ANTHROPIC_API_KEY="sk-ant-..."');
    process.exit(1);
  }

  connectAether();

  const rl = readline.createInterface({
    input: process.stdin,
    output: process.stdout,
  });

  console.log();
  console.log("Aether → Claude 4.6 pipe ready.");
  console.log("Type a question about your screen, or 'quit' to exit.");
  console.log();

  const prompt = (): void => {
    rl.question("> ", async (input: string) => {
      const trimmed = input.trim();

      if (!trimmed) {
        prompt();
        return;
      }
      if (["quit", "exit", "q"].includes(trimmed.toLowerCase())) {
        console.log("Bye.");
        rl.close();
        process.exit(0);
      }

      try {
        const reply = await askClaude(trimmed);
        console.log(`\n${reply}\n`);
      } catch (err) {
        console.error(`[error] ${err}\n`);
      }

      prompt();
    });
  };

  prompt();
}

main();
