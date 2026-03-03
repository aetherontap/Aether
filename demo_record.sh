#!/usr/bin/env bash
# ──────────────────────────────────────────────────────────────
# demo_record.sh — Record a terminal demo of Aether Witness for X / GitHub
#
# Prerequisites:
#   brew install asciinema     # terminal recorder
#   pip install websockets     # for the Python client
#
# This script:
#   1. Runs `witness --doctor` to show diagnostics
#   2. Starts the daemon
#   3. Connects a client and prints a few frames
#   4. Pipes a frame into a mock Claude prompt
#
# Usage:
#   chmod +x demo_record.sh
#   # Option A: record with asciinema (recommended for GIF/video)
#   asciinema rec demo.cast -c "./demo_record.sh run"
#   # Then convert: agg demo.cast demo.gif   (install: cargo install agg)
#
#   # Option B: just run it live while screen-recording with Cmd+Shift+5
#   ./demo_record.sh run
# ──────────────────────────────────────────────────────────────

set -euo pipefail

# Configurable delay between steps (seconds) — slow enough for viewers
PAUSE=2

type_slow() {
    # Simulate typing for demo effect
    local text="$1"
    printf "\n\033[1;32m❯\033[0m "
    for ((i=0; i<${#text}; i++)); do
        printf "%s" "${text:$i:1}"
        sleep 0.04
    done
    printf "\n"
}

divider() {
    printf "\n\033[1;34m%s\033[0m\n" "──────────────────────────────────────────────"
}

run_demo() {
    clear

    printf "\033[1;37m"
    cat << 'BANNER'

     █████╗ ███████╗████████╗██╗  ██╗███████╗██████╗
    ██╔══██╗██╔════╝╚══██╔══╝██║  ██║██╔════╝██╔══██╗
    ███████║█████╗     ██║   ███████║█████╗  ██████╔╝
    ██╔══██║██╔══╝     ██║   ██╔══██║██╔══╝  ██╔══██╗
    ██║  ██║███████╗   ██║   ██║  ██║███████╗██║  ██║
    ╚═╝  ╚═╝╚══════╝   ╚═╝   ╚═╝  ╚═╝╚══════╝╚═╝  ╚═╝

    Aether Witness — v0.4.0

BANNER
    printf "\033[0m"

    sleep "$PAUSE"

    # ── Step 1: Doctor ──
    divider
    printf "\033[1;33m Step 1: Run diagnostics\033[0m\n"
    type_slow "witness --doctor"
    sleep 0.5
    # Actually run doctor
    ./target/release/witness --doctor 2>&1 || true
    sleep "$PAUSE"

    # ── Step 2: Start daemon in background ──
    divider
    printf "\033[1;33m Step 2: Start the daemon\033[0m\n"
    type_slow "witness &"
    sleep 0.5
    ./target/release/witness &
    WITNESS_PID=$!
    sleep 2  # let it bind the port

    # ── Step 3: Connect a client ──
    divider
    printf "\033[1;33m Step 3: Connect and watch live frames\033[0m\n"
    type_slow "python3 -c 'import asyncio, json, websockets; ...'"
    sleep 0.5

    # Capture 3 frames then exit
    python3 << 'PYCLIENT' || true
import asyncio, json, websockets

async def main():
    async with websockets.connect("ws://localhost:9999/stream") as ws:
        for i in range(3):
            raw = await asyncio.wait_for(ws.recv(), timeout=10)
            frame = json.loads(raw)
            app = frame.get("app_name", "?")
            nodes = frame["stats"]["node_count"]
            ms = frame["stats"]["witness_ms"]
            score = frame.get("quality", {}).get("score", "?")
            print(f"\n  Frame {frame['frame_id']}  |  {app}  |  {nodes} nodes  |  {ms:.1f}ms  |  quality: {score}")
            # Print first 6 lines of markdown
            lines = frame["markdown"].split("\n")[:6]
            for line in lines:
                print(f"    {line}")
            if i < 2:
                await asyncio.sleep(1)

asyncio.run(main())
PYCLIENT
    sleep "$PAUSE"

    # ── Step 4: Show Claude integration ──
    divider
    printf "\033[1;33m Step 4: Pipe into Claude (concept)\033[0m\n"
    type_slow "python3 examples/claude_pipe.py"
    sleep 0.5
    printf "\n  \033[0;36m# Connects to ws://localhost:9999/stream\033[0m\n"
    printf "  \033[0;36m# Wraps each frame in <screen_context> tags\033[0m\n"
    printf "  \033[0;36m# Injects into Claude's system prompt\033[0m\n"
    printf "  \033[0;36m# Claude can now reference every UI element by name\033[0m\n"
    sleep "$PAUSE"

    # ── Cleanup ──
    divider
    printf "\033[1;32m Done. Your LLM can now see your screen.\033[0m\n\n"
    printf "  \033[0;37mInstall:  brew tap aetherontap/tap && brew install aether-witness\033[0m\n"
    printf "  \033[0;37mDocs:     github.com/aetherontap/Aether\033[0m\n"
    printf "  \033[0;37mLicense:  MIT\033[0m\n\n"

    kill "$WITNESS_PID" 2>/dev/null || true
}

# Entry point — pass "run" to execute
case "${1:-}" in
    run) run_demo ;;
    *)
        echo "Usage:"
        echo "  # Record with asciinema:"
        echo "  asciinema rec demo.cast -c './demo_record.sh run'"
        echo ""
        echo "  # Or run live while screen-recording (Cmd+Shift+5):"
        echo "  ./demo_record.sh run"
        echo ""
        echo "  # Convert recording to GIF:"
        echo "  cargo install agg"
        echo "  agg demo.cast demo.gif"
        ;;
esac
