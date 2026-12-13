#!/usr/bin/env bash
# Moves mattagreen.com and www.mattagreen.com onto the new React site (apps/site/infra).
# This is apps/site/infra/README.md "Cutover runbook" as one logged script. It asks before every
# step that changes anything, and stops at the first problem.
#
#   AWS_PROFILE=mattagreen ./scripts/cutover.sh
#   ./scripts/cutover.sh verify     only step 3 (read-only checks of the live addresses)
#
#   0. Checks (read-only): tools, the new site is up, legacy distribution has only mattagreen.com,
#      www is the expected CNAME, the site stack has no pending changes. Saves the www record.
#   1. Moves the name mattagreen.com from the legacy CloudFront distribution to the new one
#      (update-domain-association: no gap). [yes]
#   2. Right away: sets cutover = true in apps/site/infra/main.tf, deletes the www CNAME, plans and
#      applies the site stack (adds www to the distribution, A/AAAA records for both names). [yes x2]
#   3. Verifies https://mattagreen.com, https://www.mattagreen.com (301 to the apex), a deep link.
#   4. Offers to commit the main.tf change (it must be committed, so later plans keep the names).
#
# Full output: .deploy-logs/cutover.log. The www record and change batches: .deploy-logs/cutover/.
# Clean-up of the old resources is NOT done here (separate, later, each with a yes).
set -uo pipefail
export AWS_PROFILE="${AWS_PROFILE:-mattagreen}"
export AWS_DEFAULT_REGION="${AWS_DEFAULT_REGION:-us-east-1}"
export AWS_PAGER=""
ROOT="$(cd "$(dirname "$0")/.." && pwd)"
# shellcheck source=lib-log.sh
. "$ROOT/scripts/lib-log.sh"
start_log cutover

DOMAIN="mattagreen.com"
WWW="www.$DOMAIN"
LEGACY_ID="${LEGACY_ID:-E21HA8GFH1W3WG}"
INFRA="$ROOT/apps/site/infra"
MAIN_TF="$INFRA/main.tf"
WORK="$ROOT/.deploy-logs/cutover"
mkdir -p "$WORK"

bold() { printf '\n\033[1m%s\033[0m\n' "$*"; }
stop() { bold "Stopped: $*"; exit 1; }
ask() { local a; read -r -p "$1 [y/N] " a; case "$a" in y | Y | yes | YES) return 0 ;; *) return 1 ;; esac; }

tf() { terraform -chdir="$INFRA" "$@"; }

# Step 3 as a function, so "cutover.sh verify" can run it on its own.
check() { # url, expected code, expected redirect prefix (optional)
  local out
  out="$(curl -s -o /dev/null -m 20 -w '%{http_code} %{redirect_url}' "$1")"
  case "$out" in
    "$2 ${3:-}"*) echo "ok     $1 -> $out" ;;
    *) echo "LATER? $1 -> '$out' (wanted $2 ${3:-})"; return 1 ;;
  esac
}
verify() {
  local i fails=1
  for i in 1 2 3 4 5 6 7 8 9 10 11 12; do
    fails=0
    check "https://$DOMAIN/" 200 || fails=1
    check "https://$DOMAIN/how-it-works" 200 || fails=1
    check "http://$DOMAIN/" 301 "https://$DOMAIN/" || fails=1
    check "https://$WWW/some/path?x=1" 301 "https://$DOMAIN/some/path?x=1" || fails=1
    [ "$fails" = 0 ] && break
    echo "(trying again in 30 seconds; $i/12)"
    sleep 30
  done
  if [ "$fails" = 0 ]; then echo "All checks pass."; else echo "Some checks still fail after 6 minutes; often just DNS caching. Tell Claude 'read'."; return 1; fi
}

if [ "${1:-}" = verify ]; then
  bold "Verify only (read-only)"
  verify
  exit $?
fi

# ---------------------------------------------------------------- 0. checks (read-only)
bold "Step 0: checks (read-only)"
aws cloudfront update-domain-association help > /dev/null 2>&1 \
  || stop "this AWS CLI has no 'cloudfront update-domain-association'. Update the AWS CLI (brew upgrade awscli) and run again."
[ -f "$ROOT/infra/backend.hcl" ] || stop "infra/backend.hcl is missing."
tf init -input=false -no-color -backend-config="$ROOT/infra/backend.hcl" > /dev/null || stop "terraform init failed."

if grep -qE '^\s*default\s*=\s*true' <(sed -n '/variable "cutover"/,/^}/p' "$MAIN_TF"); then
  stop "cutover is already true in apps/site/infra/main.tf. Has the cutover already been done? Check with Claude."
fi

NEW_ID="$(tf output -raw distribution_id)" || stop "couldn't read the site stack's distribution_id."
NEW_DOMAIN="$(tf output -raw distribution_domain)" || stop "couldn't read distribution_domain."
echo "New distribution:    $NEW_ID ($NEW_DOMAIN)"
echo "Legacy distribution: $LEGACY_ID"

code="$(curl -s -o /dev/null -w '%{http_code}' -m 20 "https://new.$DOMAIN/")"
[ "$code" = 200 ] || stop "https://new.$DOMAIN/ answered $code, not 200. Publish the site first (deploy-step.sh publish-site)."
echo "ok  https://new.$DOMAIN/ answers 200"

aliases="$(aws cloudfront get-distribution-config --id "$LEGACY_ID" --query 'DistributionConfig.Aliases.Items' --output text)" \
  || stop "couldn't read the legacy distribution $LEGACY_ID."
case "$aliases" in
  "$DOMAIN") echo "ok  legacy distribution has only $DOMAIN" ;;
  *) stop "legacy distribution aliases are '$aliases', expected only '$DOMAIN'. Talk it through with Claude before going on." ;;
esac

ZONE_ID="$(aws route53 list-hosted-zones-by-name --dns-name "$DOMAIN" --query "HostedZones[?Name=='$DOMAIN.'].Id | [0]" --output text | sed 's#/hostedzone/##')"
[ -n "$ZONE_ID" ] && [ "$ZONE_ID" != None ] || stop "couldn't find the $DOMAIN hosted zone."
echo "ok  hosted zone $ZONE_ID"

aws route53 list-resource-record-sets --hosted-zone-id "$ZONE_ID" \
  --query "ResourceRecordSets[?Name=='$WWW.']" --output json > "$WORK/www-records.json" || stop "couldn't read the www records."
www_types="$(python3 -c 'import json,sys; print(" ".join(sorted(r["Type"] for r in json.load(open(sys.argv[1])))))' "$WORK/www-records.json")"
case "$www_types" in
  CNAME)
    python3 - "$WORK/www-records.json" "$WORK" << 'EOF'
import json, sys
rec = [r for r in json.load(open(sys.argv[1])) if r["Type"] == "CNAME"][0]
for action, name in (("DELETE", "delete-www-cname.json"), ("UPSERT", "restore-www-cname.json")):
    json.dump({"Comment": f"{action} www CNAME (cutover)", "Changes": [{"Action": action, "ResourceRecordSet": rec}]},
              open(f"{sys.argv[2]}/{name}", "w"), indent=2)
print("ok  www is a CNAME to", rec["ResourceRecords"][0]["Value"], "(saved; restore file: .deploy-logs/cutover/restore-www-cname.json)")
EOF
    ;;
  "") echo "ok  www has no record yet (nothing to delete)" ;;
  *) stop "www has records of type '$www_types', expected a single CNAME. Talk it through with Claude." ;;
esac

bold "Checking the site stack has no pending changes..."
tf plan -input=false -no-color -detailed-exitcode > "$WORK/plan-before.txt" 2>&1
case $? in
  0) echo "ok  no pending changes" ;;
  2) grep -E '^  # |^Plan:' "$WORK/plan-before.txt"; stop "the site stack has pending changes (above). Sort those out first." ;;
  *) tail -20 "$WORK/plan-before.txt"; stop "terraform plan failed." ;;
esac

# ---------------------------------------------------------------- 1. move the apex name
bold "Step 1: move $DOMAIN from $LEGACY_ID to $NEW_ID"
echo "https://$DOMAIN is showing an expired-certificate error today; after this it serves the new site"
echo "with the new certificate. Steps 1 and 2 run back to back; don't run release.sh in between."
ask "Move $DOMAIN to the new distribution now?" || stop "nothing changed."
ETAG="$(aws cloudfront get-distribution --id "$NEW_ID" --query ETag --output text)" || stop "couldn't read the new distribution's ETag. Nothing changed."
aws cloudfront update-domain-association --domain "$DOMAIN" \
  --target-resource "DistributionId=$NEW_ID" --if-match "$ETAG" \
  || stop "update-domain-association refused. Nothing changed. Fallback: apps/site/infra/README.md step 1."
echo "Moved. Waiting for the new distribution to finish deploying (a few minutes)..."
aws cloudfront wait distribution-deployed --id "$NEW_ID" || echo "(wait timed out; continuing to check)"
for i in 1 2 3 4 5 6 7 8 9 10; do
  code="$(curl -s -o /dev/null -w '%{http_code}' -m 20 "https://$DOMAIN/")" && [ "$code" = 200 ] && break
  sleep 15
done
[ "${code:-}" = 200 ] && echo "ok  https://$DOMAIN/ answers 200 with a valid certificate" \
  || echo "WARNING: https://$DOMAIN/ isn't answering 200 yet (got '${code:-error}'). Going on: step 2 is what makes DNS point here."

# ---------------------------------------------------------------- 2. names + DNS to Terraform
bold "Step 2: hand $DOMAIN and $WWW to Terraform"
python3 - "$MAIN_TF" << 'EOF' || stop "couldn't set cutover = true in main.tf."
import re, sys
p = sys.argv[1]; s = open(p).read()
block = re.search(r'variable "cutover" \{.*?\n\}', s, re.S)
new = re.sub(r'(default\s*=\s*)false', r'\1true', block.group(0), count=1)
open(p, "w").write(s[:block.start()] + new + s[block.end():])
EOF
echo "ok  apps/site/infra/main.tf: cutover default is now true (committed at the end)"

if [ -f "$WORK/delete-www-cname.json" ]; then
  echo "Next: delete the www CNAME (it's broken today), then Terraform creates www's new records."
  ask "Delete the www CNAME now?" || { git -C "$ROOT" checkout -- "$MAIN_TF"; stop "CNAME kept, main.tf put back. $DOMAIN is already on the new distribution; run this script again to finish step 2."; }
  aws route53 change-resource-record-sets --hosted-zone-id "$ZONE_ID" --change-batch "file://$WORK/delete-www-cname.json" > /dev/null \
    || stop "couldn't delete the www CNAME. main.tf has cutover = true but nothing else changed in step 2."
  echo "ok  www CNAME deleted (to put it back: aws route53 change-resource-record-sets --hosted-zone-id $ZONE_ID --change-batch file://.deploy-logs/cutover/restore-www-cname.json)"
fi

tf plan -input=false -no-color -out=cutover.tfplan > "$WORK/plan-cutover.txt" 2>&1 || { tail -30 "$WORK/plan-cutover.txt"; stop "plan failed. See .deploy-logs/cutover/plan-cutover.txt and tell Claude 'read'."; }
echo "What will change:"
grep -E '^  # .* (will be|must be)|^Plan:' "$WORK/plan-cutover.txt" | sed 's/^  # /  - /'
if grep -qE 'must be replaced|will be destroyed|[1-9][0-9]* to destroy' "$WORK/plan-cutover.txt"; then
  stop "the plan deletes or replaces something, which isn't expected. Tell Claude 'read'."
fi
ask "Apply this?" || stop "not applied. www has no record right now: finish by running this script again, or restore the CNAME (command above)."
tf apply -input=false -no-color cutover.tfplan || stop "apply failed. Tell Claude 'read'."
rm -f "$INFRA/cutover.tfplan"

# ---------------------------------------------------------------- 3. verify
bold "Step 3: verify (DNS caches can take a few minutes, especially for www)"
verify

# ---------------------------------------------------------------- 4. commit main.tf
bold "Step 4: commit the cutover setting"
git -C "$ROOT" --no-pager diff -- "$MAIN_TF"
if ask "Commit this change to apps/site/infra/main.tf (local commit; push it yourself)?"; then
  git -C "$ROOT" add "$MAIN_TF" && git -C "$ROOT" commit -m "Cutover: mattagreen.com and www now on the React site (cutover = true)" \
    && echo "Committed. Push with: git push"
else
  echo "Not committed. It must be committed and pushed: otherwise a later plan from a fresh checkout would take the names off."
fi
bold "Cutover done. Old resources are untouched; clean-up comes later, each with a yes."
