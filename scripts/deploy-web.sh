#!/usr/bin/env bash
# Content-only deploy: rebuild and publish without touching Terraform.
#
#   ./scripts/deploy-web.sh          the personal site
#   ./scripts/deploy-web.sh qr       the QR admin app
set -euo pipefail
ROOT="$(cd "$(dirname "$0")/.." && pwd)"
# shellcheck source=lib-log.sh
. "$ROOT/scripts/lib-log.sh"
start_log "deploy-web-${1:-site}"
case "${1:-site}" in
  site) bash "$ROOT/scripts/deploy-step.sh" build-site && bash "$ROOT/scripts/deploy-step.sh" publish-site ;;
  qr) bash "$ROOT/scripts/deploy-step.sh" build-qr && bash "$ROOT/scripts/deploy-step.sh" publish-qr ;;
  *) sed -n '2,5p' "$0" | sed 's/^# \{0,1\}//'; exit 64 ;;
esac
