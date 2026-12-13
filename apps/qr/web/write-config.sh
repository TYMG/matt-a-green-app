#!/usr/bin/env bash
# Writes the admin app's runtime settings (config.json) from Terraform outputs. Nothing secret:
# the user pool id and app client id are public by design (the browser needs them to sign in).
#   ./apps/qr/web/write-config.sh [out-file]     default: apps/qr/web/dist/config.json
# Then upload with the rest of dist/ to s3://<admin_bucket>/admin/ (see apps/qr/README.md).
set -euo pipefail
WEB="$(cd "$(dirname "$0")" && pwd)"
INFRA="$WEB/../infra"
OUT="${1:-$WEB/dist/config.json}"
POOL="$(terraform -chdir="$INFRA" output -raw user_pool_id)"
CLIENT="$(terraform -chdir="$INFRA" output -raw user_pool_client_id)"
REGION="${POOL%%_*}"
mkdir -p "$(dirname "$OUT")"
printf '{\n  "region": "%s",\n  "userPoolId": "%s",\n  "userPoolClientId": "%s",\n  "apiBase": "/api"\n}\n' \
  "$REGION" "$POOL" "$CLIENT" > "$OUT"
echo "Wrote $OUT"
