#!/data/data/com.termux/files/usr/bin/bash
# G^3 Offline Vault launcher for LineageOS / Android, running inside Termux.
#
# Android mounts shared storage, microSD cards and USB drives "noexec", so the
# desktop programs in bin/ can't run there and this script can't be executed by
# tapping it. Instead, Termux's own Android builds of the same programs are used,
# and the script is always started with "bash".
#
# ONE-TIME SETUP (needs internet):
#   1. Install Termux from F-Droid (https://f-droid.org/packages/com.termux/).
#      The Google Play version is outdated and no longer updated.
#   2. In Termux, allow access to your storage:
#        termux-setup-storage
#   3. Install the programs the vault needs (caddy, kiwix-tools, llama-cpp, python):
#        bash ~/storage/shared/PrepperJump/vault/START-Termux.sh --setup
#      (adjust the path to wherever the vault folder is; on a microSD card it is
#      usually under ~/storage/  e.g. ~/storage/XXXX-XXXX/...)
#
# EVERY TIME AFTER THAT (works fully offline):
#        bash ~/storage/shared/PrepperJump/vault/START-Termux.sh
#   Then open http://127.0.0.1:8090 in your browser. Press Ctrl+C in Termux to stop.
#
# Optional: choose the assistant model yourself instead of letting memory decide:
#        VAULT_MODEL=tiny bash .../START-Termux.sh      (tiny, small or large)
#
# Ports (same as START-Linux.sh): 8090 home page/maps/guides, 8091 encyclopedia
# (kiwix-serve), 8092 assistant (llama-server), 8093 model switcher (ai-switcher.py).

VAULT_ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)" || exit 1
export VAULT_ROOT

PORT_HOME=8090
PORT_WIKI=8091
PORT_AI=8092
PORT_SWITCH=8093

SETUP_PACKAGES="caddy kiwix-tools llama-cpp python"

say() { printf '%s\n' "$*"; }

# ---------------------------------------------------------------- --setup ---
if [ "${1:-}" = "--setup" ]; then
  if [ -z "${PREFIX:-}" ] || [ ! -d "${PREFIX:-/nonexistent}" ]; then
    say "  --setup must be run inside Termux on the phone or tablet."
    exit 1
  fi
  say ""
  say "  OFFLINE VAULT - Termux setup"
  say "  Installing: $SETUP_PACKAGES"
  say ""
  # shellcheck disable=SC2086
  if pkg update -y && pkg install -y $SETUP_PACKAGES; then
    say ""
    say "  Setup finished. Start the vault (offline is fine) with:"
    say "    bash \"$VAULT_ROOT/START-Termux.sh\""
    exit 0
  fi
  say ""
  say "  Setup did not finish. Check the internet connection and run --setup again."
  exit 1
elif [ -n "${1:-}" ]; then
  say "  Unknown option: $1"
  say "  Usage: bash START-Termux.sh [--setup]"
  exit 1
fi

printf '\n  OFFLINE VAULT (Termux)\n  ----------------------\n  Running from %s\n\n' "$VAULT_ROOT"

if [ ! -f "$VAULT_ROOT/system/Caddyfile" ] || [ ! -f "$VAULT_ROOT/index.html" ]; then
  say "  ERROR: $VAULT_ROOT does not look like the vault folder (system/Caddyfile or index.html missing)."
  exit 1
fi

# Is something already listening on a local port?
port_busy() {
  if command -v curl >/dev/null 2>&1; then
    curl -s -o /dev/null --max-time 1 "http://127.0.0.1:$1/" && return 0
    # curl exit 7 = connection refused (free). Anything else that connected counts as busy.
    [ $? -eq 7 ] && return 1
  fi
  (exec 3<>"/dev/tcp/127.0.0.1/$1") 2>/dev/null
}

if port_busy "$PORT_HOME"; then
  say "  The vault already seems to be running: something is using port $PORT_HOME."
  say "  Open http://127.0.0.1:$PORT_HOME in your browser, or stop the other copy first (Ctrl+C in its Termux session)."
  exit 1
fi

if ! command -v caddy >/dev/null 2>&1; then
  say "  ERROR: caddy is not installed in Termux, so the vault can't start."
  say "  Connect to the internet once and run:  bash \"$VAULT_ROOT/START-Termux.sh\" --setup"
  exit 1
fi

LOGDIR="${TMPDIR:-/tmp}/offline-vault-logs"
mkdir -p "$LOGDIR" 2>/dev/null || LOGDIR="/dev/null"

# ---------------------------------------------- Pick an assistant model ---
RAM_KB=$(awk '/^MemTotal:/ {print $2}' /proc/meminfo 2>/dev/null)
case "$RAM_KB" in ''|*[!0-9]*) RAM_KB=0 ;; esac
RAM_GB=$(awk "BEGIN { printf \"%.1f\", $RAM_KB / 1048576 }")
RAM_TENTHS=$(( RAM_KB * 10 / 1048576 ))

first_gguf() {
  local f
  for f in "$VAULT_ROOT/models/$1"/*.gguf; do
    if [ -f "$f" ]; then printf '%s' "$f"; return 0; fi
  done
  return 1
}

MODEL=""; TIER="off"
if [ -n "${VAULT_MODEL:-}" ]; then
  case "$VAULT_MODEL" in
    tiny|small|large)
      if MODEL="$(first_gguf "$VAULT_MODEL")"; then TIER="$VAULT_MODEL"
      else say "  VAULT_MODEL=$VAULT_MODEL was requested, but models/$VAULT_MODEL has no .gguf file. Choosing automatically."; MODEL=""; fi ;;
    *)
      say "  Ignoring VAULT_MODEL=$VAULT_MODEL (use tiny, small or large). Choosing automatically." ;;
  esac
fi
if [ -z "$MODEL" ]; then
  # Phones: tiny under 6 GB of RAM, small at 6 GB or more. Large is only used if asked for.
  if [ "$RAM_TENTHS" -ge 60 ]; then ORDER="small tiny"; else ORDER="tiny small"; fi
  for t in $ORDER; do
    if MODEL="$(first_gguf "$t")"; then TIER="$t"; break; fi
    MODEL=""
  done
fi
case "$TIER" in
  large) LABEL="larger" ;; small) LABEL="standard" ;; tiny) LABEL="lightweight" ;; *) LABEL="none" ;;
esac

# Same state file START-Linux.sh writes, so the pages show this device's memory and model.
# If the storage is read-only, carry on without it.
printf "window.VAULT_STATE = { ramGB: %s, ai: '%s', aiLabel: '%s', model: '%s', os: 'linux' };\n" \
  "$RAM_GB" "$TIER" "$LABEL" "$(basename "${MODEL:-}")" > "$VAULT_ROOT/system/state.js" 2>/dev/null \
  || say "  (Could not write system/state.js; continuing.)"

say "  Memory: $RAM_GB GB"
if [ -n "$MODEL" ]; then say "  Assistant: $LABEL ($(basename "$MODEL"))"; else say "  Assistant: off (no model found)"; fi
say ""

# ------------------------------------------------------------- Services ---
CHILD_PIDS=""
CLEANED=""
cleanup() {
  [ -n "$CLEANED" ] && return 0
  CLEANED=1
  say ""
  say "  Shutting down..."
  local pid
  for pid in $CHILD_PIDS; do kill "$pid" 2>/dev/null; done
  sleep 1
  for pid in $CHILD_PIDS; do kill -9 "$pid" 2>/dev/null; done
  wait 2>/dev/null
  say "  Done. You can close Termux."
}
trap cleanup EXIT
trap 'exit 130' INT
trap 'exit 143' TERM

say "  Starting home page and maps..."
export VAULT_PORT="$PORT_HOME"
export VAULT_BROWSE_TEMPLATE="$VAULT_ROOT/system/browse.html"
caddy run --config "$VAULT_ROOT/system/Caddyfile" --adapter caddyfile >"$LOGDIR/caddy.log" 2>&1 &
CHILD_PIDS="$CHILD_PIDS $!"

ZIMS=()
for z in "$VAULT_ROOT"/wiki/*.zim; do [ -f "$z" ] && ZIMS+=("$z"); done
if [ ${#ZIMS[@]} -eq 0 ]; then
  say "  Encyclopedia not found on this drive; skipping."
elif ! command -v kiwix-serve >/dev/null 2>&1; then
  say "  Encyclopedia skipped: kiwix-serve is not installed in Termux (package kiwix-tools)."
  say "  Maps, address search, Guides and Quick Cards still work. To add it later, run --setup online."
elif port_busy "$PORT_WIKI"; then
  say "  Encyclopedia skipped: port $PORT_WIKI is already in use."
else
  say "  Starting encyclopedia (${#ZIMS[@]} libraries)..."
  kiwix-serve --address 127.0.0.1 --port "$PORT_WIKI" "${ZIMS[@]}" >"$LOGDIR/kiwix.log" 2>&1 &
  CHILD_PIDS="$CHILD_PIDS $!"
fi

AI_STARTED=""
if [ -z "$MODEL" ]; then
  :
elif ! command -v llama-server >/dev/null 2>&1; then
  say "  Assistant skipped: llama-server is not installed in Termux (package llama-cpp)."
  say "  To add it later, run --setup online."
elif port_busy "$PORT_AI"; then
  say "  Assistant skipped: port $PORT_AI is already in use."
else
  say "  Starting assistant (it can take a minute to wake up)..."
  THREADS=$(( $(nproc 2>/dev/null || echo 2) - 1 )); [ "$THREADS" -lt 1 ] && THREADS=1
  llama-server --host 127.0.0.1 --port "$PORT_AI" \
    -m "$MODEL" -c 2048 -t "$THREADS" >"$LOGDIR/llama.log" 2>&1 &
  CHILD_PIDS="$CHILD_PIDS $!"
  AI_STARTED=1
fi

# Model switcher for Sally's in-page model menu (127.0.0.1:8093).
if command -v python3 >/dev/null 2>&1 && [ -f "$VAULT_ROOT/system/ai-switcher.py" ]; then
  if port_busy "$PORT_SWITCH"; then
    say "  Model switcher skipped: port $PORT_SWITCH is already in use."
  else
    python3 "$VAULT_ROOT/system/ai-switcher.py" --root "$VAULT_ROOT" --ai-port "$PORT_AI" --port "$PORT_SWITCH" \
      --os linux --ram-gb "$RAM_GB" --initial-tier "$TIER" >"$LOGDIR/ai-switcher.log" 2>&1 &
    CHILD_PIDS="$CHILD_PIDS $!"
  fi
elif [ -f "$VAULT_ROOT/system/ai-switcher.py" ]; then
  say "  Model switcher skipped: python3 is not installed in Termux (package python)."
fi

# ------------------------------------- Wait for the home page, then open ---
URL="http://127.0.0.1:$PORT_HOME/"
up() { port_busy "$PORT_HOME"; }
for _ in $(seq 1 30); do up && break; sleep 0.5; done

say ""
if up; then
  say "  The vault is ready. Open this address in your browser:"
  say ""
  say "      $URL"
  say ""
  if command -v termux-open-url >/dev/null 2>&1; then
    termux-open-url "$URL" >/dev/null 2>&1 || true
  fi
else
  say "  The home page did not start. Another program may be using port $PORT_HOME."
  [ "$LOGDIR" != "/dev/null" ] && say "  Details: $LOGDIR/caddy.log"
fi

if [ -n "$AI_STARTED" ]; then
  say "  Note: on Android, Sally's in-page model menu can't switch models, because"
  say "  system/ai-switcher.py starts bin/llamafile.exe, which Android can't run."
  say "  To use a different model, stop the vault and restart it with e.g."
  say "    VAULT_MODEL=small bash \"$VAULT_ROOT/START-Termux.sh\""
  say ""
fi

say "  Keep Termux open while you use the vault. Press Ctrl+C here to stop it."
say ""

# Wait until a service we started exits or the user presses Ctrl+C.
while :; do
  ALIVE=""
  for pid in $CHILD_PIDS; do kill -0 "$pid" 2>/dev/null && ALIVE=1; done
  [ -z "$ALIVE" ] && break
  sleep 2 &
  wait $!
done
