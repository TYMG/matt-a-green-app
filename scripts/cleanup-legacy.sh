#!/usr/bin/env bash
# Deletes the hand-built 2018-2021 resources the old mattagreen.com used, now that the site runs on
# Terraform (apps/site/infra). Nothing here is in Terraform, and nothing Terraform manages is touched.
#
#   AWS_PROFILE=mattagreen ./scripts/cleanup-legacy.sh
#
# Every deletion is PERMANENT. Each item is shown first, then you type "delete" to remove it (anything
# else skips it). Items already gone are skipped. Safe to run again. Order matters, so it runs:
#   1. CodePipeline MattAGreen-Pipeline (+ its IAM role)    stops the old auto-deploy from GitHub master
#   2. CodeBuild MattAGreen-CB (+ its IAM role, log group)
#   3. CloudFront E21HA8GFH1W3WG: disable, wait (~5-15 min), delete; then its origin access identity
#   4. The expired 2020 certificate (after 3, since that distribution used it)
#   5. S3 mattagreen.com (empty redirect bucket)
#   6. S3 mattagreen-lambda (2 files from a 2019 experiment)
#   7. S3 mattagreen-site-<account> (only after the site has moved into www.mattagreen.com)
# KEPT: S3 www.mattagreen.com (Matt is reusing it).
# Not touched: codepipeline-us-east-1-992938688978 (shared with other old pipelines), anything knckr,
# washingtonmarklar, or other projects.
#
# Full output: .deploy-logs/cleanup-legacy.log
set -uo pipefail
export AWS_PROFILE="${AWS_PROFILE:-mattagreen}"
export AWS_DEFAULT_REGION="${AWS_DEFAULT_REGION:-us-east-1}"
export AWS_PAGER=""
ROOT="$(cd "$(dirname "$0")/.." && pwd)"
# shellcheck source=lib-log.sh
. "$ROOT/scripts/lib-log.sh"
start_log cleanup-legacy

PIPELINE="MattAGreen-Pipeline"
CODEBUILD="MattAGreen-CB"
LEGACY_DIST="E21HA8GFH1W3WG"
OLD_CERT_ID="cec9a2af-56ea-4991-afd2-b69c42da118c"
# www.mattagreen.com is KEPT: it hosts the site (decision 2026-12-13). Never delete it here.
# mattagreen-site-<account>: the Terraform-made bucket the site used for a few hours on 2026-12-13,
# released from Terraform when the site moved into www.mattagreen.com. Deleted only if the site
# stack no longer points at it (checked below).

bold() { printf '\n\033[1m%s\033[0m\n' "$*"; }
confirm() { # confirm <what>
  local a
  read -r -p "Type delete to permanently remove $1 (anything else skips): " a
  [ "$a" = delete ]
}
ACCOUNT="$(aws sts get-caller-identity --query Account --output text)" || { echo "AWS login failed."; exit 1; }
BUCKETS=("mattagreen.com" "mattagreen-lambda" "mattagreen-site-$ACCOUNT")
echo "Account $ACCOUNT, profile $AWS_PROFILE"

# Safety: make sure the live site no longer depends on any of this.
bold "Safety checks (read-only)"
legacy_aliases="$(aws cloudfront get-distribution-config --id "$LEGACY_DIST" --query 'DistributionConfig.Aliases.Quantity' --output text 2> /dev/null || echo gone)"
case "$legacy_aliases" in
  0 | gone) echo "ok  legacy distribution serves no names ($legacy_aliases)" ;;
  *) echo "STOP: legacy distribution $LEGACY_DIST still has $legacy_aliases name(s). Run the cutover first."; exit 1 ;;
esac
code="$(curl -s -o /dev/null -m 20 -w '%{http_code}' https://mattagreen.com/)"
[ "$code" = 200 ] && echo "ok  https://mattagreen.com answers 200" || { echo "STOP: https://mattagreen.com answers $code."; exit 1; }

delete_role() { # delete_role <role name>: detach managed policies, delete inline ones, delete role
  local role="$1" arn p
  aws iam get-role --role-name "$role" > /dev/null 2>&1 || { echo "  role $role: already gone"; return 0; }
  for arn in $(aws iam list-attached-role-policies --role-name "$role" --query 'AttachedPolicies[].PolicyArn' --output text); do
    aws iam detach-role-policy --role-name "$role" --policy-arn "$arn" && echo "  detached $arn"
    # Customer-managed policy made just for this role (e.g. CodeBuildBasePolicy-MattAGreen-CB-...):
    # delete it if nothing else uses it.
    case "$arn" in
      "arn:aws:iam::$ACCOUNT:policy/"*)
        if [ "$(aws iam get-policy --policy-arn "$arn" --query 'Policy.AttachmentCount' --output text)" = 0 ]; then
          for v in $(aws iam list-policy-versions --policy-arn "$arn" --query 'Versions[?!IsDefaultVersion].VersionId' --output text); do
            aws iam delete-policy-version --policy-arn "$arn" --version-id "$v"
          done
          aws iam delete-policy --policy-arn "$arn" && echo "  deleted policy $arn"
        fi ;;
    esac
  done
  for p in $(aws iam list-role-policies --role-name "$role" --query 'PolicyNames[]' --output text); do
    aws iam delete-role-policy --role-name "$role" --policy-name "$p" && echo "  deleted inline policy $p"
  done
  aws iam delete-role --role-name "$role" && echo "  deleted role $role"
}

# ---------------------------------------------------------------- 1. CodePipeline
bold "1. CodePipeline $PIPELINE (watches TYMG/matt-a-green-app master; would redeploy the old site)"
if role_arn="$(aws codepipeline get-pipeline --name "$PIPELINE" --query 'pipeline.roleArn' --output text 2> /dev/null)"; then
  echo "  role: $role_arn"
  if confirm "pipeline $PIPELINE and its role"; then
    aws codepipeline delete-pipeline --name "$PIPELINE" && echo "  deleted pipeline $PIPELINE"
    delete_role "${role_arn##*/}"
  else echo "  skipped"; fi
else echo "  already gone"; fi

# ---------------------------------------------------------------- 2. CodeBuild
bold "2. CodeBuild $CODEBUILD"
if cb_role="$(aws codebuild batch-get-projects --names "$CODEBUILD" --query 'projects[0].serviceRole' --output text 2> /dev/null)" && [ "$cb_role" != None ]; then
  echo "  role: $cb_role; logs: /aws/codebuild/$CODEBUILD"
  if confirm "build project $CODEBUILD, its role and its logs"; then
    aws codebuild delete-project --name "$CODEBUILD" && echo "  deleted project $CODEBUILD"
    delete_role "${cb_role##*/}"
    aws logs delete-log-group --log-group-name "/aws/codebuild/$CODEBUILD" 2> /dev/null && echo "  deleted log group" || echo "  no log group"
  else echo "  skipped"; fi
else echo "  already gone"; fi

# ---------------------------------------------------------------- 3. CloudFront
bold "3. CloudFront $LEGACY_DIST (the old distribution; serves no names since the cutover)"
if aws cloudfront get-distribution --id "$LEGACY_DIST" > /dev/null 2>&1; then
  oai="$(aws cloudfront get-distribution-config --id "$LEGACY_DIST" --query 'DistributionConfig.Origins.Items[0].S3OriginConfig.OriginAccessIdentity' --output text | sed 's#.*/##')"
  echo "  origin access identity: ${oai:-none}"
  if confirm "distribution $LEGACY_DIST (and its origin access identity)"; then
    tmp="$(mktemp)"
    etag="$(aws cloudfront get-distribution-config --id "$LEGACY_DIST" --query ETag --output text)"
    enabled="$(aws cloudfront get-distribution-config --id "$LEGACY_DIST" --query 'DistributionConfig.Enabled' --output text)"
    if [ "$enabled" = True ]; then
      aws cloudfront get-distribution-config --id "$LEGACY_DIST" --query DistributionConfig --output json \
        | python3 -c 'import json,sys; c=json.load(sys.stdin); c["Enabled"]=False; print(json.dumps(c))' > "$tmp"
      aws cloudfront update-distribution --id "$LEGACY_DIST" --if-match "$etag" --distribution-config "file://$tmp" > /dev/null \
        && echo "  disabled; waiting for it to finish deploying (often 5-15 minutes)..."
    fi
    rm -f "$tmp"
    aws cloudfront wait distribution-deployed --id "$LEGACY_DIST" || echo "  (wait timed out; trying anyway)"
    etag="$(aws cloudfront get-distribution --id "$LEGACY_DIST" --query ETag --output text)"
    if aws cloudfront delete-distribution --id "$LEGACY_DIST" --if-match "$etag"; then
      echo "  deleted distribution $LEGACY_DIST"
      if [ -n "$oai" ] && [ "$oai" != None ]; then
        oetag="$(aws cloudfront get-cloud-front-origin-access-identity --id "$oai" --query ETag --output text 2> /dev/null)" \
          && aws cloudfront delete-cloud-front-origin-access-identity --id "$oai" --if-match "$oetag" && echo "  deleted origin access identity $oai"
      fi
    else
      echo "  delete refused (still deploying?). Run this script again in a few minutes; it picks up where it left off."
    fi
  else echo "  skipped"; fi
else echo "  already gone"; fi

# ---------------------------------------------------------------- 4. old certificate
bold "4. Expired 2020 certificate $OLD_CERT_ID"
cert_arn="arn:aws:acm:us-east-1:$ACCOUNT:certificate/$OLD_CERT_ID"
if in_use="$(aws acm describe-certificate --certificate-arn "$cert_arn" --query 'Certificate.InUseBy' --output text 2> /dev/null)"; then
  if [ -n "$in_use" ] && [ "$in_use" != None ]; then
    echo "  still in use by: $in_use (delete the distribution first). Skipped."
  elif confirm "the expired certificate"; then
    aws acm delete-certificate --certificate-arn "$cert_arn" && echo "  deleted"
  else echo "  skipped"; fi
else echo "  already gone"; fi

# ---------------------------------------------------------------- 5-7. buckets
empty_bucket() { # delete every object version and delete marker
  local b="$1" batch
  while :; do
    batch="$(aws s3api list-object-versions --bucket "$b" --max-items 500 --output json \
      | python3 -c 'import json,sys
d=json.load(sys.stdin); objs=[{"Key":o["Key"],"VersionId":o["VersionId"]} for o in d.get("Versions",[])+d.get("DeleteMarkers",[])]
print(json.dumps({"Objects":objs,"Quiet":True}) if objs else "")')"
    [ -z "$batch" ] && break
    aws s3api delete-objects --bucket "$b" --delete "$batch" > /dev/null || return 1
  done
}
n=5
for b in "${BUCKETS[@]}"; do
  bold "$n. S3 bucket $b"
  n=$((n + 1))
  if ! aws s3api head-bucket --bucket "$b" 2> /dev/null; then echo "  already gone"; continue; fi
  if [ "$b" = "mattagreen-site-$ACCOUNT" ]; then
    current="$(terraform -chdir="$ROOT/apps/site/infra" output -raw site_bucket 2> /dev/null)"
    if [ "$current" != "www.mattagreen.com" ]; then echo "  the site stack still serves from '${current:-unknown}'. Move the site to www.mattagreen.com first. Skipped."; continue; fi
  fi
  count="$(aws s3api list-object-versions --bucket "$b" --query 'length(Versions || `[]`)' --output text 2> /dev/null)"
  echo "  object versions: ${count:-0}"
  if confirm "bucket $b and everything in it"; then
    empty_bucket "$b" && aws s3api delete-bucket --bucket "$b" && echo "  deleted bucket $b" || echo "  couldn't delete $b"
  else echo "  skipped"; fi
done

bold "Cleanup finished. Live site check:"
curl -s -o /dev/null -m 20 -w '  https://mattagreen.com -> %{http_code}\n' https://mattagreen.com/
curl -s -o /dev/null -m 20 -w '  https://www.mattagreen.com -> %{http_code} %{redirect_url}\n' https://www.mattagreen.com/
