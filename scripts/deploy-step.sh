#!/usr/bin/env bash
# Runs one deploy step and saves everything it prints to .deploy-logs/<step>.log, so the
# result can be reviewed (or pasted to Claude) before the next step.
#
#   check              tools, AWS login, the mattagreen.com zone, Lambda concurrency. Changes nothing.
#   fmt                terraform fmt -check (shows diffs) + validate on every stack. Changes
#                      nothing: no files rewritten, nothing in AWS. Fix with terraform fmt -recursive.
#   plan-<stack>       plan a stack: bootstrap, foundation, site or qr. Changes nothing. (qr needs build-qr first.)
#   apply-<stack>      apply exactly the plan saved by plan-<stack>, nothing else.
#                      (apply-bootstrap creates the state bucket and writes infra/backend.hcl)
#   build-site         install, type-check, build and test the site.
#   build-qr           test, then build the QR service (Lambda zips + admin app).
#   publish-site       upload the built site to S3 and refresh CloudFront.
#   publish-qr         upload the built admin app + its config.json and refresh CloudFront.
#
# Every step's full output: .deploy-logs/<step>.log (latest) + .deploy-logs/history/ (all runs).
#
# State bucket: mattagreen-terraform-state, via infra/backend.hcl (apply-bootstrap writes it).
set -uo pipefail
export AWS_PROFILE="${AWS_PROFILE:-mattagreen}"
export AWS_DEFAULT_REGION="${AWS_DEFAULT_REGION:-us-east-1}"
export AWS_PAGER=""
ROOT="$(cd "$(dirname "$0")/.." && pwd)"
STEP="${1:-}"
LOGS="$ROOT/.deploy-logs"
STACKS="bootstrap foundation site qr"

stack_dir() {
  case "$1" in
    bootstrap) echo "$ROOT/infra/bootstrap" ;;
    foundation) echo "$ROOT/infra/foundation" ;;
    site) echo "$ROOT/apps/site/infra" ;;
    qr) echo "$ROOT/apps/qr/infra" ;;
    *) return 1 ;;
  esac
}

init() {
  # The bootstrap stack keeps its state in a local file (it creates the state bucket itself).
  if [ "$1" = "$ROOT/infra/bootstrap" ]; then
    terraform -chdir="$1" init -input=false -no-color > /dev/null
    return
  fi
  [ -f "$ROOT/infra/backend.hcl" ] || { echo "infra/backend.hcl is missing. Run plan-bootstrap and apply-bootstrap first (it writes the file)."; return 1; }
  terraform -chdir="$1" init -input=false -no-color -backend-config="$ROOT/infra/backend.hcl" > /dev/null
}

check() {
  local missing=0
  echo "== tools"
  for tool in aws terraform node npm python3; do
    if command -v "$tool" > /dev/null; then echo "$tool: $("$tool" --version 2>&1 | head -1)"; else echo "$tool: NOT INSTALLED"; missing=1; fi
  done
  echo "== AWS login (profile $AWS_PROFILE; account only, no keys)"
  aws sts get-caller-identity --query Account --output text || return 1
  echo "== mattagreen.com hosted zone"
  aws route53 list-hosted-zones-by-name --dns-name mattagreen.com --query "HostedZones[?Name=='mattagreen.com.'].Id" --output text || return 1
  [ -f "$ROOT/infra/backend.hcl" ] && echo "infra/backend.hcl: present" || echo "infra/backend.hcl: MISSING (copy infra/backend.hcl.example)"
  echo "== Lambda account concurrency (the qr stack reserves 20 + 5 = 25 by default)"
  local limit
  limit="$(aws lambda get-account-settings --query AccountLimit.ConcurrentExecutions --output text)" || return 1
  echo "ConcurrentExecutions: $limit"
  if [ "$limit" -lt 100 ] 2> /dev/null; then
    echo "WARNING: account limit $limit is below 100. AWS keeps 100 unreserved, so the qr stack's reserved"
    echo "         concurrency (redirect_max_concurrency + api_max_concurrency) will be refused. Ask AWS"
    echo "         (Service Quotas, Lambda 'Concurrent executions') to raise it, or see apps/qr/README.md."
  elif [ "$limit" -lt 125 ] 2> /dev/null; then
    echo "WARNING: account limit $limit leaves less than 100 unreserved after reserving 25; the apply may be refused (AWS keeps 100 unreserved)."
  fi
  [ "$missing" -eq 0 ] || { echo "Install the tools marked NOT INSTALLED, then run check again."; return 1; }
}

fmt() {
  local fails=0 s dir
  echo "== terraform fmt -check (diffs only; nothing is rewritten)"
  local d
  for d in "$ROOT/infra" "$ROOT/apps"; do
    terraform fmt -check -diff -recursive -no-color "$d" || { fails=1; echo "Not formatted (above). Fix with: terraform fmt -recursive \"$d\""; }
  done
  for s in $STACKS; do
    dir="$(stack_dir "$s")"
    echo "== validate $s"
    terraform -chdir="$dir" init -input=false -no-color -backend=false > /dev/null && terraform -chdir="$dir" validate -no-color || fails=1
  done
  return "$fails"
}

plan() {
  local dir
  dir="$(stack_dir "$1")" || return 2
  if [ "$1" = qr ]; then
    local z
    for z in redirect.zip api.zip; do
      [ -f "$ROOT/apps/qr/dist/$z" ] || { echo "apps/qr/dist/$z is missing: run build-qr first (scripts/deploy-step.sh build-qr)."; return 1; }
    done
  fi
  init "$dir" || return 1
  terraform -chdir="$dir" plan -input=false -no-color -out=tfplan
}

apply() {
  local dir
  dir="$(stack_dir "$1")" || return 2
  [ -f "$dir/tfplan" ] || { echo "No saved plan. Run plan-$1 first."; return 1; }
  init "$dir" || return 1
  terraform -chdir="$dir" apply -input=false -no-color tfplan || return 1
  rm -f "$dir/tfplan"
  if [ "$1" = bootstrap ]; then
    printf 'bucket = "%s"\n' "$(terraform -chdir="$dir" output -raw state_bucket)" > "$ROOT/infra/backend.hcl" || return 1
    echo "Wrote infra/backend.hcl"
  fi
  terraform -chdir="$dir" output -no-color
}

build_site() {
  cd "$ROOT/apps/site/web" || return 1
  # The browser the tests drive. Downloads once (~100 MB), then it's a quick no-op.
  npm ci --no-audit --no-fund && npx playwright install chromium && npm test
}

build_qr() {
  bash "$ROOT/apps/qr/build.sh" --test
}

publish_site() {
  local infra="$ROOT/apps/site/infra" bucket dist_id dist="$ROOT/apps/site/web/dist"
  [ -f "$dist/index.html" ] || { echo "No build found. Run build-site first."; return 1; }
  init "$infra" || return 1
  # SITE_BUCKET overrides the target (used once, to fill www.mattagreen.com before the stack switches to it).
  bucket="${SITE_BUCKET:-$(terraform -chdir="$infra" output -raw site_bucket)}" || return 1
  echo "Publishing to s3://$bucket"
  dist_id="$(terraform -chdir="$infra" output -raw distribution_id)" || return 1
  # Upload first, delete last, so a visitor mid-deploy never asks for a bundle that's gone:
  # 1. new hashed bundles (static/: Vite's hashed names, safe to cache forever), nothing deleted;
  # 2. everything else except index.html (favicon, /assets/* with unhashed names like the resume
  #    PDF and photos keep their URL, so one hour), nothing deleted;
  # 3. index.html (always re-checked), which switches visitors to the new bundles;
  # 4. the same two syncs with --delete to prune what the new build no longer has.
  local static_args=(--cache-control "public,max-age=31536000,immutable")
  local rest_args=(--exclude "static/*" --exclude "index.html" --cache-control "public,max-age=3600")
  aws s3 sync "$dist/static" "s3://$bucket/static" "${static_args[@]}" || return 1
  aws s3 sync "$dist" "s3://$bucket" "${rest_args[@]}" || return 1
  aws s3 cp "$dist/index.html" "s3://$bucket/index.html" --cache-control "no-cache" || return 1
  aws s3 sync "$dist/static" "s3://$bucket/static" --delete "${static_args[@]}" || return 1
  aws s3 sync "$dist" "s3://$bucket" --delete "${rest_args[@]}" || return 1
  aws cloudfront create-invalidation --distribution-id "$dist_id" --paths "/index.html" "/" "/assets/*" "/favicon.ico" > /dev/null || return 1
  echo "Published: $(terraform -chdir="$infra" output -raw site_url)"
}

QR_CFG=""
publish_qr() {
  local infra="$ROOT/apps/qr/infra" bucket dist_id pool_id client_id dist="$ROOT/apps/qr/web/dist"
  [ -f "$dist/index.html" ] || { echo "No admin build found. Run build-qr first."; return 1; }
  init "$infra" || return 1
  bucket="$(terraform -chdir="$infra" output -raw admin_bucket)" || return 1
  dist_id="$(terraform -chdir="$infra" output -raw distribution_id)" || return 1
  pool_id="$(terraform -chdir="$infra" output -raw user_pool_id)" || return 1
  client_id="$(terraform -chdir="$infra" output -raw user_pool_client_id)" || return 1
  # Runtime config for the admin app, from Terraform outputs (ids, not secrets). The temp file is
  # removed however this step ends.
  QR_CFG="$(mktemp)" || return 1
  trap 'rm -f "$QR_CFG"' EXIT
  printf '{"region":"%s","userPoolId":"%s","userPoolClientId":"%s","apiBase":"/api"}\n' \
    "$AWS_DEFAULT_REGION" "$pool_id" "$client_id" > "$QR_CFG" || return 1
  # Upload first, delete last (see publish_site): hashed files, then index.html + config.json,
  # then a pruning sync. config.json and index.html are excluded from the syncs (uploaded on their
  # own), and config.example.json (local dev template) is never uploaded.
  local sync_args=(--exclude "index.html" --exclude "config.json" --exclude "config.example.json"
    --cache-control "public,max-age=31536000,immutable")
  aws s3 sync "$dist" "s3://$bucket/admin" "${sync_args[@]}" || return 1
  aws s3 cp "$QR_CFG" "s3://$bucket/admin/config.json" --content-type application/json --cache-control "no-cache" || return 1
  aws s3 cp "$dist/index.html" "s3://$bucket/admin/index.html" --cache-control "no-cache" || return 1
  aws s3 sync "$dist" "s3://$bucket/admin" --delete "${sync_args[@]}" || return 1
  aws s3 rm "s3://$bucket/admin/config.example.json" --only-show-errors || return 1  # in case an older publish uploaded it
  rm -f "$QR_CFG"
  aws cloudfront create-invalidation --distribution-id "$dist_id" --paths "/admin" "/admin/" "/admin/index.html" "/admin/config.json" > /dev/null || return 1
  echo "Published: $(terraform -chdir="$infra" output -raw qr_url)/admin"
}

run() {
  case "$STEP" in
    check) check ;;
    fmt) fmt ;;
    plan-bootstrap | plan-foundation | plan-site | plan-qr) plan "${STEP#plan-}" ;;
    apply-bootstrap | apply-foundation | apply-site | apply-qr) apply "${STEP#apply-}" ;;
    build-site) build_site ;;
    build-qr) build_qr ;;
    publish-site) publish_site ;;
    publish-qr) publish_qr ;;
    *) return 64 ;;
  esac
}

case "$STEP" in
  check | fmt | plan-bootstrap | apply-bootstrap | plan-foundation | plan-site | plan-qr | apply-foundation | apply-site | apply-qr | build-site | build-qr | publish-site | publish-qr) ;;
  *) sed -n '2,18p' "$0" | sed 's/^# \{0,1\}//'; exit 64 ;;
esac

# shellcheck source=lib-log.sh
. "$ROOT/scripts/lib-log.sh"
mkdir -p "$LOGS"
[ -n "${IN_RELEASE:-}" ] || write_status "$STEP" running null ".deploy-logs/$STEP.log"
{
  echo "STEP $STEP started $(date '+%Y-%m-%d %H:%M:%S')"
  run
  code=$?
  if [ "$code" -eq 0 ]; then echo "STEP $STEP: OK"; else echo "STEP $STEP: FAILED (exit $code)"; fi
  exit "$code"
} 2>&1 | tee "$LOGS/$STEP.log"
code="${PIPESTATUS[0]}"
# Keep every run, not just the latest.
mkdir -p "$LOGS/history" && cp "$LOGS/$STEP.log" "$LOGS/history/$(date +%Y%m%d-%H%M%S)-$STEP.log"
# When release.sh runs the steps, it reports status and notifies once, for the whole release.
if [ -z "${IN_RELEASE:-}" ]; then
  write_status "$STEP" "$([ "$code" = 0 ] && echo ok || echo failed)" "$code" ".deploy-logs/$STEP.log"
  notify_done "$STEP" "$code"
fi
exit "$code"
