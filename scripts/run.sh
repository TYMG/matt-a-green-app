#!/usr/bin/env bash
# Runs any one-off command and saves its full output to .deploy-logs/, so Claude can read it.
#
#   ./scripts/run.sh <name> <command> [args...]
#
# Examples:
#   AWS_PROFILE=mattagreen ./scripts/run.sh aws-whoami aws sts get-caller-identity
#   ./scripts/run.sh site-dev npm --prefix apps/site/web run build
#
# Output: .deploy-logs/<name>.log (latest) and .deploy-logs/history/<timestamp>-<name>.log.
# The command's exit code is passed through.
set -uo pipefail
[ $# -ge 2 ] || { sed -n '2,11p' "$0" | sed 's/^# \{0,1\}//'; exit 64; }
NAME="$1"; shift
case "$NAME" in *[!A-Za-z0-9._-]*) echo "Name may only use letters, digits, . _ -"; exit 64 ;; esac
# shellcheck source=lib-log.sh
. "$(dirname "$0")/lib-log.sh"
start_log "$NAME"
echo "\$ $*"
"$@"
