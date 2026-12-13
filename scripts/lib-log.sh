# Shared logging for every script in scripts/. Source it, then call start_log <name>.
# Everything the script prints (stdout and stderr, including prompts) still shows in the terminal
# and is also saved to:
#   .deploy-logs/<name>.log                      the latest run (easy to find)
#   .deploy-logs/history/<timestamp>-<name>.log  every run, kept
# Claude reads these from the repo folder, so you never have to copy and paste output.
# Never print secrets in a script that uses this: anything printed ends up in the log.

start_log() {
  local name="$1" root
  root="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
  LOG_DIR="$root/.deploy-logs"
  mkdir -p "$LOG_DIR/history"
  LOG_FILE="$LOG_DIR/history/$(date +%Y%m%d-%H%M%S)-$name.log"
  LOG_LATEST="$LOG_DIR/$name.log"
  : > "$LOG_LATEST"
  exec > >(tee -a "$LOG_FILE" "$LOG_LATEST") 2>&1
  echo "== $name started $(date '+%Y-%m-%d %H:%M:%S') (log: .deploy-logs/$name.log)"
  trap '_finish_log' EXIT
}

_finish_log() {
  local code=$?
  echo "== finished $(date '+%Y-%m-%d %H:%M:%S'), exit $code"
  sleep 0.2 # let tee flush before the shell exits
  return "$code"
}
