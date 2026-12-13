# mattagreen.com: how it works today (as of 2026-12-13)

Collected read-only by `scripts/inventory.sh` (account 170172180887, profile `mattagreen`).
Nothing below was created by Terraform; it was all set up by hand in 2018–2021.

## Request path

| Address | DNS record | Goes to | Status |
|---|---|---|---|
| `https://mattagreen.com` | A alias → `d1rcrceny8xud.cloudfront.net` | CloudFront `E21HA8GFH1W3WG` → S3 `www.mattagreen.com` (Origin Access Identity `EAYUT8KKVI4P1`) | **Broken for visitors:** the distribution's ACM cert (`cec9a2af-…`, mattagreen.com + *.mattagreen.com) **expired 2022-03-15** and can't auto-renew (its DNS validation records are gone). Browsers show a certificate warning. |
| `http://www.mattagreen.com` | CNAME → `www.mattagreen.com.s3-website-us-east-1.amazonaws.com` | S3 website endpoint | **Broken:** the `www.mattagreen.com` bucket has no static-website configuration (and https on www was never set up). |

## CloudFront `E21HA8GFH1W3WG`
- Alias: `mattagreen.com` only. Default root object `index.html`.
- 403/404 → `/index.html` with 200 (SPA fallback), error caching 300s.
- Viewer protocol policy `allow-all` (no http→https redirect). PriceClass_All.

## S3
- `www.mattagreen.com`: the live site (39 files, last deployed **2021-02-08**). Public access block not set;
  bucket policy allows the CloudFront OAI to read and the CodeBuild role to write/delete.
  The files are an Angular 11 build of `master` @ `eeff038` (unhashed names + source maps). Content
  matches `legacy/` (including the placeholder `mailto:someone@yoursite.com` and the 2020 resume PDF,
  byte-identical).
- `mattagreen.com`: empty; static-website "redirect all requests to https://www.mattagreen.com". Not
  used by DNS (the apex points at CloudFront).
- `mattagreen-lambda`: 2 objects from a 2019 serverless-express experiment. Unused.
- `codepipeline-us-east-1-992938688978`: CodePipeline artifact bucket (shared with other old pipelines).

## Deploy pipeline (old)
- CodePipeline `MattAGreen-Pipeline`: Source = GitHub (v1, OAuth) `TYMG/matt-a-green-app` branch
  `master`, PollForSourceChanges false (webhook) → Build = CodeBuild `MattAGreen-CB`
  (`aws/codebuild/standard:2.0`) running `buildspec.yaml`: empties the bucket and copies the build in.
- Last execution succeeded (Feb 2021).
- **Before merging `react-rewrite` into `master`, disable or delete this pipeline.** On the new branch
  `buildspec.yaml` lives in `legacy/`, so a triggered build would fail rather than deploy, but there's
  no reason to leave it wired up.

## Terraform state
- `knckr-terraform-state-170172180887` exists in this account (from Knocker). mattagreen gets its own state bucket
  instead, `mattagreen-terraform-state` (infra/bootstrap; see infra/README.md).

## Other things in the account (not part of this project, left alone)
washingtonmarklar.com (CloudFront + valid cert), knckr.com / split-flip-island.knckr.com (Knocker
Terraform), an old notes-app distribution, Elastic Beanstalk buckets from 2018, several old
CodePipelines/CodeBuild projects (Knocker-Dev-CP, s3-ng-app, MyApp, Serverless-CodeBuild), an expired
2021 `*.knckr.com` cert and an expired 2023 washingtonmarklar.com cert. Candidates for a separate
cleanup later.

## What this means for the cutover
- No downtime risk to speak of: https on the apex has been failing since March 2022 and www has been
  broken. The new stack fixes both.
- `www` is a **CNAME** today, so it must be deleted before Terraform can create the A/AAAA alias (cutover
  step 2 of `apps/site/infra/README.md`).
- The apex alias moves off `E21HA8GFH1W3WG` with `aws cloudfront update-domain-association`.
- After a quiet period: delete `E21HA8GFH1W3WG`, the OAI, the expired cert, `MattAGreen-Pipeline`,
  `MattAGreen-CB` and its role, and empty/delete the `www.mattagreen.com`, `mattagreen.com` and
  `mattagreen-lambda` buckets. Each with a yes.
