#!/usr/bin/env bash
# READ-ONLY inventory of everything AWS has for mattagreen.com.
# Every call here is a get/list/describe. Nothing is created, changed or deleted.
#
#   AWS_PROFILE=mattagreen ./scripts/inventory.sh
#
# Writes inventory/<timestamp>/ with one file per question, plus a copy of the live site files
# (downloaded from the bucket, read-only) so they can be compared with the code in legacy/.
# No credentials are printed. Paste or attach the folder (or the summary.txt) back to Claude.
set -uo pipefail
export AWS_PROFILE="${AWS_PROFILE:-mattagreen}"
export AWS_DEFAULT_REGION="${AWS_DEFAULT_REGION:-us-east-1}"
export AWS_PAGER=""
DOMAIN="mattagreen.com"
ROOT="$(cd "$(dirname "$0")/.." && pwd)"
# shellcheck source=lib-log.sh
. "$ROOT/scripts/lib-log.sh"
start_log inventory
OUT="$ROOT/inventory/$(date +%Y%m%d-%H%M%S)"
mkdir -p "$OUT"
cd "$OUT"

run() { # run <file> <aws args...>   (saves output; keeps going on errors)
  local f="$1"; shift
  echo "-> $f"
  if ! aws "$@" --output json > "$f.json" 2> "$f.err"; then
    echo "   (failed: $(head -c 200 "$f.err"))"
  else
    rm -f "$f.err"
  fi
}

# Like run, but drops every key named OAuthToken (any case, at any depth) before anything is
# written to disk. Needs python3; if it's missing the file is not written at all.
SCRUB='import json,sys
def s(o):
    if isinstance(o, dict): return {k: s(v) for k, v in o.items() if k.lower() != "oauthtoken"}
    if isinstance(o, list): return [s(v) for v in o]
    return o
json.dump(s(json.load(sys.stdin)), sys.stdout, indent=2)'
run_scrubbed() { # run_scrubbed <file> <aws args...>
  local f="$1"; shift
  echo "-> $f (OAuthToken fields dropped)"
  if ! aws "$@" --output json 2> "$f.err" | python3 -I -c "$SCRUB" > "$f.json" 2>> "$f.err"; then
    rm -f "$f.json"
    echo "   (failed: $(head -c 200 "$f.err"))"
  else
    rm -f "$f.err"
  fi
}

echo "== Who am I (account id only; no keys are printed)"
aws sts get-caller-identity --query '{Account:Account,Arn:Arn}' --output json | tee identity.json

echo "== Route 53"
run domains-registered route53domains list-domains
run domain-detail route53domains get-domain-detail --domain-name "$DOMAIN"
ZONE_ID="$(aws route53 list-hosted-zones-by-name --dns-name "$DOMAIN" \
  --query "HostedZones[?Name=='${DOMAIN}.'].Id | [0]" --output text 2>/dev/null | sed 's#/hostedzone/##')"
echo "   hosted zone: ${ZONE_ID:-not found}"
run hosted-zones route53 list-hosted-zones
[ -n "$ZONE_ID" ] && [ "$ZONE_ID" != "None" ] && \
  run dns-records route53 list-resource-record-sets --hosted-zone-id "$ZONE_ID"

echo "== S3 buckets"
run buckets s3api list-buckets
for b in "$DOMAIN" "www.$DOMAIN" $(aws s3api list-buckets --query 'Buckets[].Name' --output text 2>/dev/null | tr '\t' '\n' | grep -i "mattagreen\|codepipeline\|matt-a-green" ); do
  safe="bucket-${b//[^a-zA-Z0-9.-]/_}"
  run "$safe-location" s3api get-bucket-location --bucket "$b"
  run "$safe-website" s3api get-bucket-website --bucket "$b"
  run "$safe-policy" s3api get-bucket-policy --bucket "$b"
  run "$safe-public-access" s3api get-public-access-block --bucket "$b"
  run "$safe-versioning" s3api get-bucket-versioning --bucket "$b"
  run "$safe-encryption" s3api get-bucket-encryption --bucket "$b"
  run "$safe-objects" s3api list-objects-v2 --bucket "$b" --max-items 1000
done

echo "== CloudFront"
run cloudfront-distributions cloudfront list-distributions
for id in $(aws cloudfront list-distributions --query "DistributionList.Items[?contains(join(',', Aliases.Items || \`[]\`), '$DOMAIN')].Id" --output text 2>/dev/null); do
  run "cloudfront-$id-config" cloudfront get-distribution-config --id "$id"
done
run cloudfront-functions cloudfront list-functions
run cloudfront-oac cloudfront list-origin-access-controls

echo "== ACM certificates (us-east-1, used by CloudFront)"
run acm-certs acm list-certificates --region us-east-1 --includes keyTypes=RSA_2048,EC_prime256v1
for arn in $(aws acm list-certificates --region us-east-1 --query "CertificateSummaryList[?contains(DomainName, '$DOMAIN')].CertificateArn" --output text 2>/dev/null); do
  run "acm-$(basename "$arn")" acm describe-certificate --region us-east-1 --certificate-arn "$arn"
done

echo "== CodePipeline / CodeBuild (the old deploy setup)"
run codepipelines codepipeline list-pipelines
for p in $(aws codepipeline list-pipelines --query 'pipelines[].name' --output text 2>/dev/null); do
  run_scrubbed "codepipeline-$p" codepipeline get-pipeline --name "$p"
  run "codepipeline-$p-state" codepipeline get-pipeline-state --name "$p"
done
run codebuild-projects codebuild list-projects
for p in $(aws codebuild list-projects --query 'projects[]' --output text 2>/dev/null); do
  # Only what's needed to understand the old build; never environment variables (they can hold secrets).
  run "codebuild-$p" codebuild batch-get-projects --names "$p" \
    --query 'projects[].{name:name,sourceType:source.type,sourceLocation:source.location,serviceRole:serviceRole,image:environment.image}'
done
run codestar-connections codestar-connections list-connections

echo "== IAM roles that look related (names and trust only)"
run iam-roles iam list-roles --query "Roles[?contains(RoleName,'odePipeline') || contains(RoleName,'odeBuild') || contains(RoleName,'mattagreen') || contains(RoleName,'matt-a-green')]"

echo "== Terraform state bucket from knckr (to decide whether to reuse it)"
run state-buckets s3api list-buckets --query "Buckets[?contains(Name,'terraform-state')].Name"

echo "== Download the live site files (read-only copy) for comparison with legacy/"
SITE_BUCKET=""
for b in "www.$DOMAIN" "$DOMAIN"; do
  if aws s3api head-bucket --bucket "$b" 2>/dev/null; then SITE_BUCKET="$b"; break; fi
done
if [ -n "$SITE_BUCKET" ]; then
  aws s3 sync "s3://$SITE_BUCKET" "live-site/" --only-show-errors && echo "   copied s3://$SITE_BUCKET -> live-site/"
fi

{
  echo "Inventory for $DOMAIN, $(date)"
  echo "Account: $(grep -o '"Account": *"[0-9]*"' identity.json | grep -o '[0-9]*')"
  echo "Hosted zone: ${ZONE_ID:-not found}"
  echo "Site bucket: ${SITE_BUCKET:-not found}"
  echo "Files collected:"; ls -1
  echo "Failed calls:"; ls -1 *.err 2>/dev/null || echo "  none"
} > summary.txt
echo
echo "Done. Output: $OUT"
cat summary.txt
