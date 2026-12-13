#!/usr/bin/env bash
# Runs one deploy step and saves everything it prints to .deploy-logs/<step>.log, so the
# result can be reviewed (or pasted to Claude) before the next step.
#
#   check              tools, AWS login and the mattagreen.com zone. Changes nothing.
#   fmt                terraform fmt + validate on every stack. Changes nothing in AWS.
#   plan-<stack>       plan a stack: foundation, site or qr. Changes nothing.
#   apply-<stack>      apply exactly the plan saved by plan-<stack>, nothing else.
#   build-site         install, type-check, build and test the site.
#   build-qr           install, test and build the QR service (Lambda zips + admin app).
#   publish-site       upload the built site to S3 and refresh CloudFront.
#   publish-qr         upload the built admin app + its config.json and refresh CloudFront.
#
# State bucket: infra/backend.hcl (copy infra/backend.hcl.example). See infra/README.md.
set -uo pipefail
export AWS_PROFILE="${AWS_PROFILE:-mattagreen}"
export AWS_DEFAULT_REGION="${AWS_DEFAULT_REGION:-us-east-1}"
export AWS_PAGER=""
ROOT="$(cd "$(dirname "$0")/.." && pwd)"
STEP="${1:-}"
LOGS="$ROOT/.deploy-logs"
STACKS="foundation site qr"

stack_dir() {
  case "$1" in
    foundation) echo "$ROOT/infra/foundation" ;;
    site) echo "$ROOT/apps/site/infra" ;;
    qr) echo "$ROOT/apps/qr/infra" ;;
    *) return 1 ;;
  esac
}

init() {
  [ -f "$ROOT/infra/backend.hcl" ] || { echo "infra/backend.hcl is missing. Copy infra/backend.hcl.example and set the state bucket."; return 1; }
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
  [ "$missing" -eq 0 ] || { echo "Install the tools marked NOT INSTALLED, then run check again."; return 1; }
}

fmt() {
  local fails=0 s dir
  terraform fmt -recursive "$ROOT/infra" "$ROOT/apps" || fails=1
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
  terraform -chdir="$dir" output -no-color
}

build_site() {
  cd "$ROOT/apps/site/web" || return 1
  npm ci --no-audit --no-fund && npm test
}

build_qr() {
  bash "$ROOT/apps/qr/build.sh"
}

publish_site() {
  local infra="$ROOT/apps/site/infra" bucket dist_id dist="$ROOT/apps/site/web/dist"
  [ -f "$dist/index.html" ] || { echo "No build found. Run build-site first."; return 1; }
  init "$infra" || return 1
  bucket="$(terraform -chdir="$infra" output -raw site_bucket)" || return 1
  dist_id="$(terraform -chdir="$infra" output -raw distribution_id)" || return 1
  # static/ holds Vite's hashed bundles: safe to cache forever.
  aws s3 sync "$dist/static" "s3://$bucket/static" --delete --cache-control "public,max-age=31536000,immutable" || return 1
  # Everything else (index.html, favicon, /assets/* with unhashed names like the resume PDF and
  # photos) keeps its old URL, so it must stay fresh: one hour for assets, always-check for the page.
  aws s3 sync "$dist" "s3://$bucket" --delete --exclude "static/*" --exclude "index.html" --cache-control "public,max-age=3600" || return 1
  aws s3 cp "$dist/index.html" "s3://$bucket/index.html" --cache-control "no-cache" || return 1
  aws cloudfront create-invalidation --distribution-id "$dist_id" --paths "/index.html" "/" "/assets/*" "/favicon.ico" > /dev/null || return 1
  echo "Published: $(terraform -chdir="$infra" output -raw site_url)"
}

publish_qr() {
  local infra="$ROOT/apps/qr/infra" bucket dist_id dist="$ROOT/apps/qr/web/dist" cfg
  [ -f "$dist/index.html" ] || { echo "No admin build found. Run build-qr first."; return 1; }
  init "$infra" || return 1
  bucket="$(terraform -chdir="$infra" output -raw admin_bucket)" || return 1
  dist_id="$(terraform -chdir="$infra" output -raw distribution_id)" || return 1
  # Runtime config for the admin app, from Terraform outputs (ids, not secrets).
  cfg="$(mktemp)"
  printf '{"region":"%s","userPoolId":"%s","userPoolClientId":"%s","apiBase":"/api"}\n' \
    "$AWS_DEFAULT_REGION" \
    "$(terraform -chdir="$infra" output -raw user_pool_id)" \
    "$(terraform -chdir="$infra" output -raw user_pool_client_id)" > "$cfg" || return 1
  aws s3 sync "$dist" "s3://$bucket/admin" --delete --exclude "index.html" --exclude "config.json" --cache-control "public,max-age=31536000,immutable" || return 1
  aws s3 cp "$dist/index.html" "s3://$bucket/admin/index.html" --cache-control "no-cache" || return 1
  aws s3 cp "$cfg" "s3://$bucket/admin/config.json" --content-type application/json --cache-control "no-cache" || return 1
  rm -f "$cfg"
  aws cloudfront create-invalidation --distribution-id "$dist_id" --paths "/admin" "/admin/" "/admin/index.html" "/admin/config.json" > /dev/null || return 1
  echo "Published: $(terraform -chdir="$infra" output -raw qr_url)/admin"
}

run() {
  case "$STEP" in
    check) check ;;
    fmt) fmt ;;
    plan-foundation | plan-site | plan-qr) plan "${STEP#plan-}" ;;
    apply-foundation | apply-site | apply-qr) apply "${STEP#apply-}" ;;
    build-site) build_site ;;
    build-qr) build_qr ;;
    publish-site) publish_site ;;
    publish-qr) publish_qr ;;
    *) return 64 ;;
  esac
}

case "$STEP" in
  check | fmt | plan-foundation | plan-site | plan-qr | apply-foundation | apply-site | apply-qr | build-site | build-qr | publish-site | publish-qr) ;;
  *) sed -n '2,15p' "$0" | sed 's/^# \{0,1\}//'; exit 64 ;;
esac

mkdir -p "$LOGS"
{
  echo "STEP $STEP started $(date '+%Y-%m-%d %H:%M:%S')"
  run
  code=$?
  if [ "$code" -eq 0 ]; then echo "STEP $STEP: OK"; else echo "STEP $STEP: FAILED (exit $code)"; fi
  exit "$code"
} 2>&1 | tee "$LOGS/$STEP.log"
exit "${PIPESTATUS[0]}"
