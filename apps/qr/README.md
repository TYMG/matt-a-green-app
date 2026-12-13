# qr.mattagreen.com: dynamic QR codes

Matt's own QR code service, replacing the-qrcode-generator.com ($63.60/year, 5 dynamic codes).

- **Public short links:** `https://qr.mattagreen.com/<slug>` sends the scan to the code's current
  destination and counts it. Printed codes never change; destinations can.
- **Private generator:** `https://qr.mattagreen.com/admin`, password + Google Authenticator, just
  Matt. Create codes, edit destinations and colors, download SVG (print) / PNG (social), see
  scan stats.

Planning lives in Notion: "QR Code Generator" (Personal Home / Pinball Projects).

## Architecture

```
                         qr.mattagreen.com  (Route 53 A/AAAA alias)
                                   |
                     CloudFront (one distribution, *.mattagreen.com cert)
                                   |
   +------------------+------------+----------------+-----------------------------+
   | /api/*           | /admin, /admin/*            | /* (default)                |
   | no cache         | cached, strict CSP          | no cache                    |
   | all viewer hdrs  | fn: admin.js (SPA rewrite)  | fn: short-links.js          |
   v                  v                             |   /            -> 302 mattagreen.com
 API Gateway       S3 admin bucket (OAC)            |   /robots.txt  -> Disallow: /
 HTTP API          admin/index.html, assets,        |   bad/reserved -> 302 mattagreen.com
 JWT authorizer    config.json                      |   /<Slug>/     -> /<slug>
 (Cognito)                                          v
   |                                         Lambda function URL (AWS_IAM, CloudFront OAC)
   v                                         redirect_handler.py  (reserved concurrency 20)
 Lambda admin_api.py  (reserved 5)                  |  GetItem codes -> 302 destination
   |  codes: Get/Put/Update/Scan (no Delete)        |  ADD scan_count, PutItem scans
   |  scans: Query                                  |  anything wrong -> 302 mattagreen.com
   |  S3 assets: codes/<slug>/<version>.svg|png     v
   v                                         DynamoDB  mattagreen-qr-codes  (pk slug)
 S3 assets bucket (private, presigned GETs)  DynamoDB  mattagreen-qr-scans  (pk slug, sk ts#id, TTL)

 Browser (admin) --SRP + TOTP--> cognito-idp.us-east-1.amazonaws.com  (user pool, Lite tier)
```

Why the redirect is a **Lambda function URL behind CloudFront OAC** rather than an API Gateway
route: it's the shortest path (no extra hop, no per-request API Gateway charge), and with auth
type `AWS_IAM` only this distribution can invoke it. CloudFront signs every origin request, the
Lambda permissions accept only this distribution's ARN, and a direct call to the function URL
gets 403. (OAC needs both `lambda:InvokeFunctionUrl` and `lambda:InvokeFunction`, see
`infra/lambda.tf`.)

## Layout

```
apps/qr/
  build.sh                 builds dist/redirect.zip, dist/api.zip and web/dist/
  api/
    admin_api.py           admin API Lambda (handler admin_api.handler)
    qrcore/                shared by both Lambdas (build.sh copies it into each zip)
      reserved_slugs.json  THE reserved-word list (also fed to the CloudFront function)
      validation.py        slug, destination, color, error-correction rules
      render.py            segno SVG/PNG rendering (API only)
    requirements.txt       segno (packaged into api.zip)
    requirements-dev.txt   pytest, moto
    tests/                 validation, render, admin API (moto), CloudFront functions (node)
  redirect/
    redirect_handler.py    redirect Lambda (handler redirect_handler.handler)
    tests/                 redirect behaviour (moto)
  web/                     Vite + React + TS admin app, base /admin/
    write-config.sh        writes dist/config.json from Terraform outputs
  infra/                   Terraform (own state: mattagreen/qr/terraform.tfstate)
    main.tf  data.tf  auth.tf  lambda.tf  api.tf  site.tf  waf.tf  functions/
```

## Data model

**`mattagreen-qr-codes`** (on-demand, PITR on, deletion protection on). One row per code, the
"recipe" every image is rebuilt from:

| attribute | |
|---|---|
| `slug` (pk) | lowercase, 1-40 chars |
| `destination` | https URL, max 2048 |
| `colors` | `{dark, light, finder_dark?, finder_light?, data_dark?}` hex. Corner eyes, data squares and background are set separately |
| `error_correction` | `L` / `M` (default) / `Q` / `H` |
| `uppercase` | encode `HTTPS://QR.MATTAGREEN.COM/<SLUG>` (alphanumeric mode, smaller code) |
| `label`, `notes`, `placement` | free text, max 500 |
| `created_at`, `updated_at` | ISO 8601 UTC |
| `active` | false = scans go to mattagreen.com |
| `scan_count` | atomic `ADD` on every scan (all-time, even with `SCAN_DETAIL=count`) |

**`mattagreen-qr-scans`** (on-demand). One row per scan when `SCAN_DETAIL=full`:
`slug` (pk), `sk` = `<ISO time>#<random>`, `ts`, `country`, `city` (from CloudFront's
`CloudFront-Viewer-Country/City` headers), `device` (`ios` / `android` / `desktop` / `other`, from
CloudFront's device headers or the User-Agent), `expires_at` (TTL, 2 years). **No IP address, no
User-Agent string, no query string, no cookies are stored.**

The pattern of a QR code depends only on the encoded text and the error-correction level.
Recoloring (PUT colors, then render again) never changes what a code scans to. Changing
error correction or the capitals option changes the dots for new downloads, but old prints still
work because the link is the same (slugs are case-insensitive).

Rendered files go to the private assets bucket at `codes/<slug>/<version>.svg|png`, where
`version` is a hash of the recipe: rendering an unchanged code overwrites the same files. The
admin app gets presigned download links that expire after 5 minutes. Old renders are kept and
listed under "Earlier renders".

## Scan detail: `SCAN_DETAIL`

One setting, Terraform variable `scan_detail` (Lambda env `SCAN_DETAIL`):

- `full` (default): counter + time, city/country, device class per scan.
- `count`: counter only; nothing about the visitor is written.

Matt hasn't picked the level yet. To dial down: `scan_detail = "count"` in a tfvars file, plan,
apply. Existing scan rows still expire on their own after 2 years (or delete them sooner).

## Printed codes never die silently

- There is **no hard delete**. `DELETE /api/codes/{slug}` sets `active=false`; the row, its counter
  and its history stay. The API's IAM role doesn't even have `dynamodb:DeleteItem`. Both tables and
  the user pool have deletion protection.
- A deactivated (or unknown) slug sends people to https://mattagreen.com, never to an error page.
  Reactivate any time from the code's page.
- Slugs can't be renamed. When a campaign ends, point the slug at a home page instead.
- Keep auto-renew on for mattagreen.com: every printed code depends on it.

## Security model

**Who can do what**

- Only Matt can sign in. Self sign-up is off (`allow_admin_create_user_only`); the one user is
  made with `scripts/create-admin.sh`. MFA is **required** (TOTP / Google Authenticator), the
  password policy is 14+ characters with all four character classes, temporary passwords expire in
  3 days.
- The browser uses SRP (the password never leaves the page) via `amazon-cognito-identity-js` v10
  (no AWS SDK, no Amplify). Tokens are kept in `sessionStorage` (gone when the tab closes), never
  `localStorage`. Access tokens last 60 minutes, refresh tokens 12 hours; refresh tokens are
  revoked on sign-out.
- Every API route has the Cognito JWT authorizer (signature, issuer, expiry, client checked by API
  Gateway before the Lambda runs). The Lambda then also insists on `token_use=access` and our
  `client_id`. With a single-user, admin-created pool, that's the whole allowlist; a `sub`
  allowlist would add little.
- Only the listed routes exist on API Gateway; anything else is a 404 without invoking Lambda.

**Input rules** (`api/qrcore/validation.py`, checked by the API on every write and by the redirect
again just before redirecting):

- Slug: `^[a-z0-9](?:[a-z0-9-]{0,38}[a-z0-9])?$`, no `--`, not reserved, not starting with `_` or `.`.
  Input is lowercased first.
- Destination: absolute `https://` only; max 2048 chars; no whitespace, control characters or
  backslashes; no `user:pass@`; a real DNS hostname (no IP literals in any notation, no
  `localhost` / `.local` / `.internal` / `.home.arpa`); not `qr.mattagreen.com` itself (loops).
  `javascript:`, `data:`, `file:`, `http:` and protocol-relative URLs are all rejected. The test
  suite has the attack cases.
- Colors: hex only (`#abc` / `#aabbcc`). The web preview also ignores anything that isn't hex.

**Redirect behaviour:** `302` with `Cache-Control: no-store` and `Referrer-Policy: no-referrer`;
CloudFront doesn't cache the default behavior either (`Managed-CachingDisabled`), so destination
edits apply on the next scan and every scan is counted. It **fails open to mattagreen.com**: unknown,
inactive, reserved, malformed, a stored destination that no longer passes validation, or any
exception at all. DynamoDB client timeouts are 1 second so a slow table can't hang a scan.

**Least privilege:** each Lambda has its own role: redirect = `GetItem`/`UpdateItem` on codes +
`PutItem` on scans; API = `Get/Put/Update/Scan` on codes, `Query` on scans, `Put/GetObject` on
`codes/*` and `ListBucket` limited to `codes/` in the assets bucket. Logs only to their own log
group. Log retention 30 days everywhere (including API Gateway access logs, which record route,
status and the user's `sub`, no IP).

**Browser protections** on `/admin` and `/admin/*` (CloudFront response headers policy): CSP `default-src 'self'`,
`script-src 'self'`, `connect-src 'self' https://cognito-idp.us-east-1.amazonaws.com`, `img-src`
self + data/blob + the assets bucket (presigned previews), `frame-ancestors 'none'`,
`object-src 'none'`; HSTS, nosniff, `X-Frame-Options: DENY`, `Referrer-Policy: no-referrer`,
Permissions-Policy (no camera/mic/location), COOP, `X-Robots-Tag: noindex`. The short links and the
API get HSTS, nosniff and DENY framing.

**Cost and abuse guard, without WAF:**

- The CloudFront function rejects `/`, `robots.txt`, junk and reserved paths at the edge, so a
  scanner hammering `/wp-login.php` never reaches Lambda.
- Reserved concurrency: redirect 20 (hundreds of scans per second), API 5. A flood gets throttled
  instead of billed. Both are variables (`redirect_max_concurrency`, `api_max_concurrency`).
  **Account limit:** AWS always keeps 100 concurrent executions unreserved, so reserving 25 needs
  an account limit of at least 125. New accounts often start at 10, and then the apply is refused.
  Check (read-only; `scripts/deploy-step.sh check` does it and warns below 100):
  `aws lambda get-account-settings --query AccountLimit.ConcurrentExecutions`. If it's low, ask
  for more in Service Quotas (Lambda, "Concurrent executions"), or set both variables to `-1` (no
  reservation, so no flood ceiling) until the increase comes through.
- API Gateway stage throttling: 5 req/s, burst 10.
- `robots.txt` says `Disallow: /`, so well-behaved crawlers don't inflate scan counts.
- **AWS WAF is optional** (`enable_waf`, default `false`): rate limit per IP + AWS IP reputation +
  known bad inputs. It costs about $8/month (more than the rest of the stack many times over), so
  it's off until there's a reason. If throttled, a visitor would see a CloudFront 5xx rather than
  the redirect; at 20 concurrent copies that needs hundreds of scans per second.

## Reserved words policy

`api/qrcore/reserved_slugs.json` is the single list. The admin API refuses to create these, the
redirect never serves them, and Terraform builds the CloudFront function's list from the same file.
Anything starting with `_`, `.` or `admin` is reserved too (`/admin-event` would otherwise sit
right next to the admin app's paths; CloudFront also routes only exactly `/admin` and `/admin/*` to
the admin bucket, so the two guards back each other up). It covers app paths (`admin`, `api`, `login`,
...), well-known files (`robots.txt`, `.well-known`, `security.txt`,
`apple-app-site-association`, ...), infrastructure names (`www`, `mail`, `cdn`, `status`, ...),
ambiguous one-letter shortener prefixes (`s`, `go`, `r`, `u`, `l`), and `qr` / `mattagreen`.

**Add words freely; never remove one** (a removed word could become a slug that later clashes with
a route). If a new route is ever added under `qr.mattagreen.com/`, add it here first and check no
existing code uses it.

## Cost estimate (one user, a few thousand scans a month)

| | per month |
|---|---|
| CloudFront (1 TB + 10M requests always-free), CloudFront Functions (2M free) | $0 |
| Lambda (1M requests + 400k GB-s free) | $0 |
| DynamoDB on-demand (25 GB free; ~2 writes + 1 read per scan) | < $0.01 |
| S3 (admin app + rendered images, a few MB) | < $0.01 |
| API Gateway HTTP API ($1 per million; Matt's clicks) | < $0.01 |
| Cognito Lite (10,000 MAU free) | $0 |
| CloudWatch Logs (5 GB free, 30-day retention) | $0 |
| Route 53 (zone already exists; alias queries free) | $0 |
| **Total** | **~$0, a few dollars a year at most** |
| Optional: WAF (`enable_waf = true`) | ~$8 |
| Optional: Cognito Plus threat protection (`cognito_plus_tier = true`) | ~$0.02 |

## Build, test, deploy

Prerequisites: Python 3.12+, Node 20+, Terraform >= 1.10, AWS CLI, `AWS_PROFILE=mattagreen`.
`infra/foundation` must already have issued the `mattagreen.com` / `*.mattagreen.com` certificate.
Per CLAUDE.md: plan, summarize, and wait for a yes before any apply.

```bash
# 1. Build (and test). Makes apps/qr/dist/{redirect,api}.zip and apps/qr/web/dist/.
./apps/qr/build.sh --test

# 2. Infra (Terraform reads the zips from apps/qr/dist/)
cd apps/qr/infra
terraform init -backend-config=../../../infra/backend.hcl
terraform plan -out=qr.tfplan          # review, then only with approval:
terraform apply qr.tfplan
cd ../../..

# 3. Admin web app: config from Terraform outputs, then upload under admin/
./apps/qr/web/write-config.sh           # -> apps/qr/web/dist/config.json
BUCKET="$(terraform -chdir=apps/qr/infra output -raw admin_bucket)"
DIST_ID="$(terraform -chdir=apps/qr/infra output -raw distribution_id)"
# upload first (no --delete), then config + index.html, then prune; config.example.json never goes up
SYNC=(--cache-control "public,max-age=31536000,immutable" --exclude index.html --exclude config.json --exclude config.example.json)
aws s3 sync apps/qr/web/dist "s3://$BUCKET/admin" "${SYNC[@]}"
aws s3 cp apps/qr/web/dist/config.json "s3://$BUCKET/admin/config.json" \
  --cache-control no-cache --content-type application/json
aws s3 cp apps/qr/web/dist/index.html "s3://$BUCKET/admin/index.html" --cache-control no-cache
aws s3 sync apps/qr/web/dist "s3://$BUCKET/admin" --delete "${SYNC[@]}"
aws cloudfront create-invalidation --distribution-id "$DIST_ID" \
  --paths /admin /admin/ /admin/index.html /admin/config.json

# 4. One time: Matt's login (asks before creating anything)
AWS_PROFILE=mattagreen ./scripts/create-admin.sh you@example.com
```

The repo-level `scripts/release.sh` / `deploy-web.sh` can call steps 1 and 3 as-is.

Tests only: `cd apps/qr && python -m pytest api/tests redirect/tests` (with
`pip install -r api/requirements-dev.txt`), and `cd apps/qr/web && npm test`.

Local web dev: `cp apps/qr/web/public/config.example.json apps/qr/web/public/config.json`, fill in the
pool ids (`terraform output`), `npm run dev`. API calls need the deployed `/api` (or a proxy);
Cognito sign-in works from localhost.

**Lambda packaging:** `build.sh` copies the handler + `qrcore` into `apps/qr/.build/<fn>/`,
`pip install`s segno (pure Python, so the arm64 Lambda is fine whatever machine builds it) with
`--no-deps --only-binary`, and zips with sorted entries and fixed timestamps. Identical code gives
an identical zip, so Terraform's `source_code_hash` only changes when code does. boto3 comes from
the Lambda runtime. Terraform references the zips by path (`filename` + `filebase64sha256`), so
build before `plan`.

## First sign-in

1. `create-admin.sh` makes the user; Cognito emails a temporary password (from
   `no-reply@verificationemail.com`; check spam).
2. Open https://qr.mattagreen.com/admin, sign in with the email + temporary password.
3. Choose a new password (14+ characters, upper/lower case, number, symbol).
4. Scan the QR code shown with Google Authenticator (or type the setup key), enter the 6-digit code.
5. From then on: email + password + 6-digit code. Lost phone: reset MFA for the user in Cognito
   (`aws cognito-idp admin-set-user-mfa-preference` / re-create), with approval.

## Print notes (from the Notion page)

SVG for print, PNG for social. M for plain codes, H with a logo in the middle. Dark on light. Keep
the 4-module quiet zone (the renderer always includes it). Size about scanning distance / 10, never
under 1 inch. Test every print run on iPhone + Android at real distance, especially codes encoded in
capitals.
