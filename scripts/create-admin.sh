#!/usr/bin/env bash
# One time: creates Matt's login for the QR generator at https://qr.mattagreen.com/admin.
#
#   AWS_PROFILE=mattagreen ./scripts/create-admin.sh you@example.com
#   AWS_PROFILE=mattagreen ./scripts/create-admin.sh you@example.com --resend   # lost the email
#
# Cognito emails a temporary password to that address (from no-reply@verificationemail.com).
# Nothing secret is printed, stored, or passed on the command line by this script.
# First sign-in at /admin then asks for:
#   1. a new password (14+ characters, upper + lower case, a number and a symbol), and
#   2. Google Authenticator: scan the QR code it shows, type the 6-digit code.
# Every sign-in after that: email + password + the 6-digit code.
#
# Self sign-up is off in the user pool, so this script (or the AWS console) is the only way in.
# This CREATES a user: it asks before doing anything.
set -euo pipefail
export AWS_PROFILE="${AWS_PROFILE:-mattagreen}"
export AWS_DEFAULT_REGION="${AWS_DEFAULT_REGION:-us-east-1}"
export AWS_PAGER=""
ROOT="$(cd "$(dirname "$0")/.." && pwd)"
# shellcheck source=lib-log.sh
. "$ROOT/scripts/lib-log.sh"
start_log create-admin
INFRA="$ROOT/apps/qr/infra"

EMAIL="${1:-}"
MODE="${2:-}"
if [ -z "$EMAIL" ] || [[ "$EMAIL" != *@*.* ]]; then
  echo "Usage: AWS_PROFILE=mattagreen $0 you@example.com [--resend]" >&2
  exit 2
fi
if [ -n "$MODE" ] && [ "$MODE" != "--resend" ]; then
  echo "Unknown option: $MODE" >&2
  exit 2
fi

POOL_ID="$(terraform -chdir="$INFRA" output -raw user_pool_id)"
ACCOUNT="$(aws sts get-caller-identity --query Account --output text)"

echo "AWS profile:  $AWS_PROFILE (account $ACCOUNT)"
echo "User pool:    $POOL_ID"
echo "Admin email:  $EMAIL"
if [ "$MODE" = "--resend" ]; then
  echo "Action:       RESEND the invitation (new temporary password by email)"
else
  echo "Action:       CREATE this user; Cognito emails a temporary password"
fi
read -r -p "Go ahead? Type 'yes': " ANSWER
if [ "$ANSWER" != "yes" ]; then
  echo "Nothing done."
  exit 1
fi

ARGS=(
  cognito-idp admin-create-user
  --user-pool-id "$POOL_ID"
  --username "$EMAIL"
  --user-attributes "Name=email,Value=$EMAIL" "Name=email_verified,Value=true"
  --desired-delivery-mediums EMAIL
)
[ "$MODE" = "--resend" ] && ARGS+=(--message-action RESEND)

# The response holds no password; print only the user's status.
aws "${ARGS[@]}" --query 'User.UserStatus' --output text

echo
echo "Done. Check $EMAIL for the temporary password (it expires in 3 days), then open"
echo "  $(terraform -chdir="$INFRA" output -raw qr_url)/admin"
echo "and sign in: you'll set a new password and add the account to Google Authenticator."
