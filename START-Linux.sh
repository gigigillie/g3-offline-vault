#!/bin/bash
# Offline Vault launcher for Linux.
# Start it from a terminal with:  bash START-Linux.sh   (or right-click > Run as a Program)
# Runs everything from the drive, listens only on this computer (127.0.0.1), installs nothing.

cd "$(dirname "$0")" || exit 1
ROOT="$(pwd)"

# Needs a terminal window (it waits for you to press Enter to shut down).
# If it was started some other way, reopen it in a terminal.
if [ ! -t 0 ] && [ -z "$VAULT_IN_TERMINAL" ]; then
  export VAULT_IN_TERMINAL=1
  for t in x-terminal-emulator gnome-terminal konsole xfce4-terminal mate-terminal xterm; do
    if command -v "$t" >/dev/null 2>&1; then
      case "$t" in
        gnome-terminal) exec "$t" -- bash "$ROOT/START-Linux.sh" ;;
        *)              exec "$t" -e bash "$ROOT/START-Linux.sh" ;;
      esac
    fi
  done
  echo "Please run this from a terminal: bash \"$ROOT/START-Linux.sh\""; exit 1
fi

PORT_HOME=8090
PORT_WIKI=8091
PORT_AI=8092

case "$(uname -m)" in
  aarch64|arm64) BIN_SRC="$ROOT/bin/linux-arm64" ;;
  *)             BIN_SRC="$ROOT/bin/linux-x86_64" ;;
esac
LLAMA_SRC="$ROOT/bin/llamafile.exe"   # same file works on Linux, Mac and Windows

printf '\n  OFFLINE VAULT\n  -------------\n  Running from %s\n\n' "$ROOT"

# exFAT drives are sometimes mounted so programs on them can't run. If so, run copies
# from a temporary folder in your home directory, removed again when the vault stops.
BIN="$BIN_SRC"; LLAMA="$LLAMA_SRC"; TMPBIN=""
if [ ! -x "$BIN_SRC/caddy" ]; then
  TMPBIN="$(mktemp -d "${XDG_CACHE_HOME:-$HOME/.cache}/offline-vault.XXXXXX" 2>/dev/null || mktemp -d)"
  cp "$BIN_SRC"/* "$TMPBIN"/ 2>/dev/null
  chmod +x "$TMPBIN"/* 2>/dev/null
  BIN="$TMPBIN"
  echo "  (Running programs from a temporary copy in $TMPBIN)"
fi

# Stop anything left over from a previous run.
pkill -f "$BIN_SRC/" 2>/dev/null
pkill -f "$LLAMA_SRC" 2>/dev/null
pkill -f "$ROOT/system/ai-switcher.py" 2>/dev/null

# --- Pick an assistant model based on this computer's memory ---
RAM_KB=$(awk '/^MemTotal:/ {print $2}' /proc/meminfo)
RAM_GB=$(awk "BEGIN { printf \"%.1f\", $RAM_KB / 1048576 }")
RAM_TENTHS=$(( RAM_KB * 10 / 1048576 ))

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

printf "window.VAULT_STATE = { ramGB: %s, ai: '%s', aiLabel: '%s', model: '%s', os: 'linux' };\n" \
  "$RAM_GB" "$TIER" "$LABEL" "$(basename "${MODEL:-}")" > "$ROOT/system/state.js" 2>/dev/null \
  || echo "  (Could not write state file; continuing.)"

echo "  Memory: $RAM_GB GB"
if [ -n "$MODEL" ]; then echo "  Assistant: $LABEL ($(basename "$MODEL"))"; else echo "  Assistant: off on this computer"; fi
echo

PIDS=""
cleanup() {
  echo "  Shutting down..."
  [ -n "$PIDS" ] && kill $PIDS 2>/dev/null
  pkill -f "$LLAMA_SRC" 2>/dev/null
  pkill -f "$ROOT/system/ai-switcher.py" 2>/dev/null
  [ -n "$TMPBIN" ] && rm -rf "$TMPBIN"
  echo "  Done. You can safely eject the drive."
}
trap cleanup EXIT

# --- Start the services ---
if [ ! -x "$BIN/caddy" ]; then
  echo "  ERROR: caddy is missing from $BIN_SRC. The vault can't start."
  read -r -p "  Press Enter to close. " _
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
  THREADS=$(( $(nproc) - 1 )); [ "$THREADS" -lt 1 ] && THREADS=1
  sh "$LLAMA" --server --host 127.0.0.1 --port "$PORT_AI" \
     -m "$MODEL" -c 4096 -t "$THREADS" >/dev/null 2>&1 &
  PIDS="$PIDS $!"
elif [ -n "$MODEL" ]; then
  echo "  Assistant program (llamafile.exe) not found; skipping."
fi

# Model switcher for Sally's in-page model menu (listens only on 127.0.0.1:8093).
if command -v python3 >/dev/null 2>&1 && [ -f "$ROOT/system/ai-switcher.py" ]; then
  python3 "$ROOT/system/ai-switcher.py" --root "$ROOT" --ai-port "$PORT_AI" --port 8093 \
     --os linux --ram-gb "$RAM_GB" --initial-tier "$TIER" >/dev/null 2>&1 &
  PIDS="$PIDS $!"
fi

# --- Wait for the home page, then open it ---
URL="http://127.0.0.1:$PORT_HOME/"
up() {
  if command -v curl >/dev/null 2>&1; then curl -s -o /dev/null --max-time 1 "$URL"
  else (exec 3<>/dev/tcp/127.0.0.1/$PORT_HOME) 2>/dev/null; fi
}
for _ in $(seq 1 30); do up && break; sleep 0.5; done
if up; then
  xdg-open "$URL" >/dev/null 2>&1 || echo "  Open this address in your browser: $URL"
  echo
  echo "  The vault is open in your browser: $URL"
else
  echo "  The home page did not start. Another program may be using port $PORT_HOME."
fi

echo
echo "  Keep this window open while you use the vault."
read -r -p "  Press Enter here to shut the vault down. " _

