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
# A plan that deletes or replaces anything is shown in full and needs you to type "replace".
# Full output of every step is saved in .deploy-logs/.
set -uo pipefail
ROOT="$(cd "$(dirname "$0")/.." && pwd)"
STEP="bash $ROOT/scripts/deploy-step.sh"
LOGS="$ROOT/.deploy-logs"
WHAT="${1:-all}"

bold() { printf '\n\033[1m%s\033[0m\n' "$*"; }
stop() { bold "Stopped: $*"; exit 1; }

step() { # step <name> <description>
  bold "$2..."
  $STEP "$1" > /dev/null || { tail -40 "$LOGS/$1.log"; stop "$2 failed (full output: .deploy-logs/$1.log)."; }
}

stack() {
  local name="$1" log="$LOGS/plan-$1.log" answer
  bold "Planning the $name stack..."
  $STEP "plan-$name" > /dev/null || { tail -40 "$log"; stop "the $name plan failed (full output: .deploy-logs/plan-$name.log)."; }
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
  $STEP "apply-$name" > /dev/null || { tail -40 "$LOGS/apply-$name.log"; stop "applying the $name stack failed (full output: .deploy-logs/apply-$name.log)."; }
  echo "Applied: $(grep -E '^Apply complete' "$LOGS/apply-$name.log")"
}

site() { step build-site "Building and testing the site"; stack site; step publish-site "Publishing the site"; }
qr() { step build-qr "Building and testing the QR service"; stack qr; step publish-qr "Publishing the QR admin app"; }

mkdir -p "$LOGS"
step check "Checking tools and AWS login"
case "$WHAT" in
  all) stack foundation; site; qr ;;
  site) site ;;
  qr) qr ;;
  infra) stack foundation; stack site; stack qr ;;
  web) step build-site "Building and testing the site"; step publish-site "Publishing the site"
       step build-qr "Building and testing the QR service"; step publish-qr "Publishing the QR admin app" ;;
  *) sed -n '2,13p' "$0" | sed 's/^# \{0,1\}//'; exit 64 ;;
esac
bold "Done."
