#!/bin/bash
# Offline Vault launcher for macOS. Double-click me.
# Runs everything from the drive, listens only on this computer (127.0.0.1), installs nothing.

cd "$(dirname "$0")" || exit 1
ROOT="$(pwd)"
PORT_HOME=8090
PORT_WIKI=8091
PORT_AI=8092

case "$(uname -m)" in
  arm64) BIN="$ROOT/bin/mac-arm64" ;;
  *)     BIN="$ROOT/bin/mac-x86_64" ;;
esac
LLAMA="$ROOT/bin/llamafile.exe"   # same file works on Mac and Windows

printf '\n  OFFLINE VAULT\n  -------------\n  Running from %s\n\n' "$ROOT"

# Files copied from the internet carry a quarantine flag that makes macOS block them.
xattr -dr com.apple.quarantine "$BIN" "$LLAMA" 2>/dev/null
chmod +x "$BIN"/* "$LLAMA" 2>/dev/null

# Stop anything left over from a previous run (e.g. the Terminal window was closed).
pkill -f "$BIN/" 2>/dev/null
pkill -f "$LLAMA" 2>/dev/null
pkill -f "$ROOT/system/ai-switcher.py" 2>/dev/null

# --- Pick an assistant model based on this computer's memory ---
RAM_BYTES=$(sysctl -n hw.memsize)
RAM_GB=$(awk "BEGIN { printf \"%.1f\", $RAM_BYTES / 1073741824 }")
RAM_TENTHS=$(( RAM_BYTES * 10 / 1073741824 ))

if   [ "$RAM_TENTHS" -ge 155 ]; then WANTED="large small tiny"
elif [ "$RAM_TENTHS" -ge 75 ];  then WANTED="small tiny"
elif [ "$RAM_TENTHS" -ge 35 ];  then WANTED="tiny"
else WANTED=""; fi

MODEL=""; TIER="off"
for t in $WANTED; do
  for f in "$ROOT/models/$t"/*.gguf; do
    if [ -f "$f" ]; then MODEL="$f"; TIER="$t"; break 2; fi
  done
done
case "$TIER" in
  large) LABEL="larger" ;; small) LABEL="standard" ;; tiny) LABEL="lightweight" ;; *) LABEL="none" ;;
esac

printf "window.VAULT_STATE = { ramGB: %s, ai: '%s', aiLabel: '%s', model: '%s', os: 'mac' };\n" \
  "$RAM_GB" "$TIER" "$LABEL" "$(basename "${MODEL:-}")" > "$ROOT/system/state.js" 2>/dev/null \
  || echo "  (Could not write state file; continuing.)"

echo "  Memory: $RAM_GB GB"
if [ -n "$MODEL" ]; then echo "  Assistant: $LABEL ($(basename "$MODEL"))"; else echo "  Assistant: off on this computer"; fi
echo

PIDS=""
cleanup() {
  echo "  Shutting down..."
  [ -n "$PIDS" ] && kill $PIDS 2>/dev/null
  pkill -f "$LLAMA" 2>/dev/null
  pkill -f "$ROOT/system/ai-switcher.py" 2>/dev/null
  echo "  Done. You can safely eject the drive."
}
trap cleanup EXIT

# --- Start the services ---
if [ ! -x "$BIN/caddy" ]; then
  echo "  ERROR: $BIN/caddy is missing. The vault can't start."
  read -r -p "  Press Return to close. " _
  exit 1
fi
echo "  Starting home page and maps..."
VAULT_PORT="$PORT_HOME" VAULT_ROOT="$ROOT" VAULT_BROWSE_TEMPLATE="$ROOT/system/browse.html" "$BIN/caddy" run --config "$ROOT/system/Caddyfile" --adapter caddyfile >/dev/null 2>&1 &
PIDS="$PIDS $!"

ZIMS=()
for z in "$ROOT"/wiki/*.zim; do [ -f "$z" ] && ZIMS+=("$z"); done
if [ -x "$BIN/kiwix-serve" ] && [ ${#ZIMS[@]} -gt 0 ]; then
  echo "  Starting encyclopedia (${#ZIMS[@]} libraries)..."
  "$BIN/kiwix-serve" --address 127.0.0.1 --port "$PORT_WIKI" "${ZIMS[@]}" >/dev/null 2>&1 &
  PIDS="$PIDS $!"
else
  echo "  Encyclopedia not found on this drive; skipping."
fi

if [ -n "$MODEL" ] && [ -f "$LLAMA" ]; then
  echo "  Starting assistant (it can take a minute to wake up)..."
  THREADS=$(( $(sysctl -n hw.ncpu) - 1 )); [ "$THREADS" -lt 1 ] && THREADS=1
  sh "$LLAMA" --server --host 127.0.0.1 --port "$PORT_AI" \
     -m "$MODEL" -c 4096 -t "$THREADS" >/dev/null 2>&1 &
  PIDS="$PIDS $!"
elif [ -n "$MODEL" ]; then
  echo "  Assistant program (llamafile.exe) not found; skipping."
fi

# Model switcher for Sally's in-page model menu (listens only on 127.0.0.1:8093).
if command -v python3 >/dev/null 2>&1 && [ -f "$ROOT/system/ai-switcher.py" ]; then
  python3 "$ROOT/system/ai-switcher.py" --root "$ROOT" --ai-port "$PORT_AI" --port 8093 \
     --os mac --ram-gb "$RAM_GB" --initial-tier "$TIER" >/dev/null 2>&1 &
  PIDS="$PIDS $!"
fi

# --- Wait for the home page, then open it ---
URL="http://127.0.0.1:$PORT_HOME/"
for _ in $(seq 1 30); do
  curl -s -o /dev/null --max-time 1 "$URL" && break
  sleep 0.5
done
if curl -s -o /dev/null --max-time 1 "$URL"; then
  open "$URL"
  echo
  echo "  The vault is open in your browser: $URL"
else
  echo "  The home page did not start. Another program may be using port $PORT_HOME."
fi

echo
echo "  Keep this window open while you use the vault."
read -r -p "  Press Return here to shut the vault down. " _

