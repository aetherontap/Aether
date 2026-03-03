#!/usr/bin/env python3
"""
claude_pipe.py — Pipe Aether's Semantic Bus into Claude 4.6 as a live system prompt.

This connects to ws://localhost:9999/stream, accumulates the latest
Markdown frame from Aether, and injects it as dynamic context in every
Claude API call.

Usage:
    pip install websockets anthropic
    export ANTHROPIC_API_KEY="sk-ant-..."
    python claude_pipe.py

    # Then type natural-language commands:
    #   > Click the Submit button
    #   > What's in the search bar?
    #   > Summarize what's on screen

Architecture:
    ┌────────────┐  WebSocket   ┌──────────────┐   API    ┌───────────┐
    │   Aether   │─────────────▶│ claude_pipe  │────────▶│  Claude   │
    │ (Rust bus) │  Markdown    │  (Python)    │  system  │   4.6     │
    └────────────┘              └──────────────┘  prompt  └───────────┘
                                      ▲
                                      │ user input (stdin)
"""

import asyncio
import os
import sys
import threading

try:
    import websockets
except ImportError:
    print("Install websockets: pip install websockets")
    sys.exit(1)

try:
    import anthropic
except ImportError:
    print("Install the Anthropic SDK: pip install anthropic")
    sys.exit(1)


# ── Configuration ───────────────────────────────────────────────────────

AETHER_WS_URL = os.environ.get("AETHER_WS_URL", "ws://localhost:9999/stream")
CLAUDE_MODEL = os.environ.get("CLAUDE_MODEL", "claude-sonnet-4-6-20260327")
MAX_TOKENS = int(os.environ.get("CLAUDE_MAX_TOKENS", "1024"))

SYSTEM_TEMPLATE = """\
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
"""


# ── Shared state ────────────────────────────────────────────────────────

latest_frame: str = "(No screen data yet — is Aether running?)"
frame_lock = threading.Lock()


# ── WebSocket listener (runs in background thread) ──────────────────────

async def _ws_listener():
    """Connect to Aether and keep `latest_frame` up to date."""
    global latest_frame
    while True:
        try:
            async with websockets.connect(AETHER_WS_URL) as ws:
                print(f"[aether] Connected to {AETHER_WS_URL}")
                async for message in ws:
                    with frame_lock:
                        latest_frame = message
        except (ConnectionRefusedError, OSError) as e:
            print(f"[aether] Connection failed ({e}), retrying in 2s…")
            await asyncio.sleep(2)
        except websockets.exceptions.ConnectionClosed:
            print("[aether] Disconnected, reconnecting…")
            await asyncio.sleep(1)


def start_ws_listener():
    """Run the WebSocket listener in a background thread."""
    loop = asyncio.new_event_loop()
    thread = threading.Thread(target=loop.run_until_complete, args=(_ws_listener(),), daemon=True)
    thread.start()


# ── Claude interaction ──────────────────────────────────────────────────

def ask_claude(user_message: str) -> str:
    """Send a message to Claude with the latest screen context as system prompt."""
    with frame_lock:
        screen = latest_frame

    system_prompt = SYSTEM_TEMPLATE.format(screen_markdown=screen)

    client = anthropic.Anthropic()  # uses ANTHROPIC_API_KEY env var

    response = client.messages.create(
        model=CLAUDE_MODEL,
        max_tokens=MAX_TOKENS,
        system=system_prompt,
        messages=[{"role": "user", "content": user_message}],
    )

    # Extract text from the response
    return "".join(block.text for block in response.content if hasattr(block, "text"))


# ── Main REPL ───────────────────────────────────────────────────────────

def main():
    if not os.environ.get("ANTHROPIC_API_KEY"):
        print("Set ANTHROPIC_API_KEY before running.")
        print("  export ANTHROPIC_API_KEY='sk-ant-...'")
        sys.exit(1)

    start_ws_listener()

    print()
    print("Aether → Claude 4.6 pipe ready.")
    print("Type a question about your screen, or 'quit' to exit.")
    print()

    while True:
        try:
            user_input = input("> ").strip()
        except (EOFError, KeyboardInterrupt):
            print("\nBye.")
            break

        if not user_input:
            continue
        if user_input.lower() in ("quit", "exit", "q"):
            print("Bye.")
            break

        try:
            reply = ask_claude(user_input)
            print(f"\n{reply}\n")
        except anthropic.APIError as e:
            print(f"[error] Claude API: {e}\n")
        except Exception as e:
            print(f"[error] {e}\n")


if __name__ == "__main__":
    main()
