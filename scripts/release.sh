#!/usr/bin/env bash
# One command for the usual release. Nothing in AWS changes without your yes, and nothing is
# published if a build or test fails.
#
#   ./scripts/release.sh            everything: foundation, site, qr (infra + code)
#   ./scripts/release.sh site       site: build + test, site stack, publish
#   ./scripts/release.sh qr         QR service: build + test, qr stack, publish admin app
#   ./scripts/release.sh infra      just the Terraform stacks (foundation, site, qr)
#   ./scripts/release.sh web        just rebuild and publish the site and admin app (no Terraform)
#
# For each stack: plan, short summary, your yes, apply. A stack with nothing to change is skipped.
# Each publish (site files, admin app) asks for its own yes too.
# A plan that deletes or replaces anything is shown in full and needs you to type "replace".
# Full output of every step is saved in .deploy-logs/.
set -uo pipefail
ROOT="$(cd "$(dirname "$0")/.." && pwd)"
LOGS="$ROOT/.deploy-logs"
# shellcheck source=lib-log.sh
. "$ROOT/scripts/lib-log.sh"
WHAT="${1:-all}"
start_log "release-$WHAT"
export IN_RELEASE=1

run_step() { bash "$ROOT/scripts/deploy-step.sh" "$@"; }
bold() { printf '\n\033[1m%s\033[0m\n' "$*"; }
stop() { bold "Stopped: $*"; exit 1; }

step() { # step <name> <description>
  bold "$2..."
  run_step "$1" > /dev/null || { tail -40 "$LOGS/$1.log"; stop "$2 failed (full output: .deploy-logs/$1.log)."; }
}

stack() {
  local name="$1" log="$LOGS/plan-$1.log" answer
  bold "Planning the $name stack..."
  run_step "plan-$name" > /dev/null || { tail -40 "$log"; stop "the $name plan failed (full output: .deploy-logs/plan-$name.log)."; }
  if grep -q 'No changes\.' "$log"; then echo "Nothing to change in the $name stack."; return 0; fi
  echo "What would change:"
  grep -E '^  # .* (will be|must be)|^Plan:' "$log" | sed 's/^  # /  - /'
  if grep -qE 'must be replaced|will be destroyed|[1-9][0-9]* to destroy' "$log"; then
    bold "WARNING: this plan deletes or replaces something. Full plan: .deploy-logs/plan-$name.log"
    read -r -p "Type replace to apply it anyway, anything else to stop: " answer
    [ "$answer" = "replace" ] || stop "nothing applied. Paste .deploy-logs/plan-$name.log to Claude."
  else
    read -r -p "Apply this to the $name stack? [y/N] " answer
    case "$answer" in y | Y | yes | YES) ;; *) stop "nothing applied to the $name stack." ;; esac
  fi
  run_step "apply-$name" > /dev/null || { tail -40 "$LOGS/apply-$name.log"; stop "applying the $name stack failed (full output: .deploy-logs/apply-$name.log)."; }
  echo "Applied: $(grep -E '^Apply complete' "$LOGS/apply-$name.log")"
}

publish() { # publish <step> <description>: uploads to S3 and refreshes CloudFront, after a yes
  local answer
  read -r -p "$2 now (uploads to S3, refreshes CloudFront)? [y/N] " answer
  case "$answer" in
    y | Y | yes | YES) step "$1" "$2" ;;
    *) echo "Skipped: nothing published for $1." ;;
  esac
}

site() { step build-site "Building and testing the site"; stack site; publish publish-site "Publishing the site"; }
# Build first: the qr stack deploys the Lambda zips the build makes.
qr() { step build-qr "Building and testing the QR service"; stack qr; publish publish-qr "Publishing the QR admin app"; }

mkdir -p "$LOGS"
step check "Checking tools and AWS login"
case "$WHAT" in
  all) stack foundation; site; qr ;;
  site) site ;;
  qr) qr ;;
  infra) stack foundation; stack site
         step build-qr "Building and testing the QR service (Lambda zips for the qr stack)"; stack qr ;;
  web) step build-site "Building and testing the site"; publish publish-site "Publishing the site"
       step build-qr "Building and testing the QR service"; publish publish-qr "Publishing the QR admin app" ;;
  *) sed -n '2,14p' "$0" | sed 's/^# \{0,1\}//'; exit 64 ;;
esac
bold "Done."
