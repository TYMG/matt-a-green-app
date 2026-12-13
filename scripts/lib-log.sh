# Shared logging for every script in scripts/. Source it, then call start_log <name>.
# Everything the script prints (stdout and stderr, including prompts) still shows in the terminal
# and is also saved to:
#   .deploy-logs/<name>.log                      the latest run (easy to find)
#   .deploy-logs/history/<timestamp>-<name>.log  every run, kept
# Claude reads these from the repo folder, so you never have to copy and paste output.
# Never print secrets in a script that uses this: anything printed ends up in the log.
#
# Status: .deploy-logs/status.json always says what ran last, whether it's still running, and how it
# ended. Claude watches that file (and the log) while you run something. On a Mac, a notification
# also pops up when a script finishes (set NOTIFY=0 to turn it off).

# write_status <name> <state> [exit code] [log path]
write_status() {
  local dir
  dir="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)/.deploy-logs"
  mkdir -p "$dir"
  printf '{"name":"%s","state":"%s","exit":%s,"log":"%s","time":"%s"}\n' \
    "$1" "$2" "${3:-null}" "${4:-}" "$(date '+%Y-%m-%dT%H:%M:%S%z')" > "$dir/status.json.tmp" &&
    mv -f "$dir/status.json.tmp" "$dir/status.json"
}

# notify_done <name> <exit code>: a macOS notification (no-op elsewhere or with NOTIFY=0)
notify_done() {
  [ "${NOTIFY:-1}" = 1 ] && command -v osascript > /dev/null || return 0
  local msg="finished OK"
  [ "$2" = 0 ] || msg="FAILED (exit $2)"
  osascript -e "display notification \"$1 $msg\" with title \"mattagreen.com\" sound name \"$([ "$2" = 0 ] && echo Glass || echo Basso)\"" > /dev/null 2>&1 || true
}

start_log() {
  local name="$1" root
  root="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
  LOG_DIR="$root/.deploy-logs"
  mkdir -p "$LOG_DIR/history"
  LOG_FILE="$LOG_DIR/history/$(date +%Y%m%d-%H%M%S)-$name.log"
  LOG_LATEST="$LOG_DIR/$name.log"
  : > "$LOG_LATEST"
  exec > >(tee -a "$LOG_FILE" "$LOG_LATEST") 2>&1
  LOG_NAME="$name"
  write_status "$name" running null ".deploy-logs/$name.log"
  echo "== $name started $(date '+%Y-%m-%d %H:%M:%S') (log: .deploy-logs/$name.log)"
  trap '_finish_log' EXIT
}

_finish_log() {
  local code=$?
  echo "== finished $(date '+%Y-%m-%d %H:%M:%S'), exit $code"
  sleep 0.2 # let tee flush before the shell exits
  write_status "$LOG_NAME" "$([ "$code" = 0 ] && echo ok || echo failed)" "$code" ".deploy-logs/$LOG_NAME.log"
  notify_done "$LOG_NAME" "$code"
  return "$code"
}
