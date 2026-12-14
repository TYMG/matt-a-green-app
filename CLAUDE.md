# CLAUDE.md — mattagreen.com

Context and rules for Claude working in this repo. Read this first every session.

## What this repo is

Code and infrastructure for **mattagreen.com**, Matt Green's personal site (software engineering
and pinball, for networking), plus sub-projects that each live on their own subdomain.

| App | Directory | Address |
|---|---|---|
| Personal site (React lift-and-shift of the 2018–2021 Angular site) | `apps/site/` | `mattagreen.com`, `www.mattagreen.com` |
| QR code service (short links + private generator) | `apps/qr/` | `qr.mattagreen.com` |

A new sub-project goes in `apps/<name>/` with its own `web/`, `infra/` (own Terraform state) and
lives on `<name>.mattagreen.com`.

The original Angular app (2018–2021) was removed from `legacy/` after the cutover on 2026-12-13;
it is in git history (`git show master:src/...` or any commit before the removal) and the live
files it served are in `inventory/*/live-site/` on Matt's Mac.

Planning: Notion page "QR Code Generator" (Personal Home / Pinball Projects).

## Hard rules

1. **Terraform only** for infrastructure. No CDK, CloudFormation, SAM, Amplify, or console click-ops.
2. **Never run `terraform apply` or `terraform destroy` without explicit approval.** Run
   `terraform plan`, summarize what will change, and wait for a yes.
3. **AWS profile:** `mattagreen` (`AWS_PROFILE=mattagreen`). Region `us-east-1`. Same AWS account
   as knckr, but its own profile and its own state keys.
4. **Read-only by default:** without an explicit yes, only get/list/describe calls against AWS.
5. **No secrets in the repo.** Never write AWS keys, passwords, MFA secrets or tokens into code,
   `.env` files, commits, or logs.
6. **Ask before** creating, deleting, or changing anything outside the resources defined here. The
   hand-built legacy resources are removed by `scripts/cleanup-legacy.sh`, one typed "delete" each.
7. Deploys run from the terminal with the scripts in `scripts/`. No GitHub Actions for now.
8. Small, reviewable changes; clear commit messages; no push to `master` without approval.
9. **Everything Matt runs is logged to `.deploy-logs/`** (git-ignored) so Claude can read the result
   from the repo folder instead of Matt pasting it. Every script in `scripts/` logs itself (latest run
   in `.deploy-logs/<name>.log`, every run in `.deploy-logs/history/`); `scripts/lib-log.sh` does it
   for new scripts. Any one-off command Claude gives Matt goes through
   `./scripts/run.sh <name> <command...>`. Scripts never print secrets, since output is logged.
   `.deploy-logs/status.json` says what ran last and whether it is running, ok or failed, and a
   macOS notification pops up when a script finishes. Claude does NOT watch runs (it costs Matt
   context and tokens): give Matt the commands, then read the logs only when he says "read".

## Repo layout

```
infra/foundation/      # shared: hosted zone lookup, ACM cert for mattagreen.com + *.mattagreen.com
apps/site/web/         # React (Vite + TypeScript) personal site
apps/site/infra/       # CloudFront + DNS for the site. Main bucket: www.mattagreen.com (prevent_destroy;
                       # never delete or replace it, never list it in a cleanup). See its README.
                       # The mattagreen.com bucket is also kept: never delete it.
apps/qr/redirect/      # public slug -> destination redirect (Lambda)
apps/qr/api/           # admin API + QR generator (Python, segno)
apps/qr/web/           # admin app served at qr.mattagreen.com/admin
apps/qr/infra/         # CloudFront, Lambda, API Gateway, DynamoDB, S3, Cognito
scripts/               # run.sh (log any command), inventory.sh, release.sh, deploy-step.sh, deploy-web.sh,
                       # create-admin.sh, cutover.sh, cleanup-legacy.sh, lib-log.sh (shared logging)
```

## Terraform state

S3 backend with S3-native locking (`use_lockfile = true`) in the dedicated bucket
`mattagreen-terraform-state` (made once by `infra/bootstrap/`; never the public site bucket).
Bucket name comes from `infra/backend.hcl` (copy `infra/backend.hcl.example`). Keys are prefixed `mattagreen/`.
