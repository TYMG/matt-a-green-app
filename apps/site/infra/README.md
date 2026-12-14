# Site stack (`apps/site/infra`)

Private S3 bucket + CloudFront + DNS for the React site. State key
`mattagreen/site/terraform.tfstate`. Needs `infra/foundation` applied first (it makes the
certificate this stack looks up). Init and plan commands are in `infra/README.md`.

| Variable | Default | Meaning |
|---|---|---|
| `preview_hostname` | `new.mattagreen.com` | Where the new site answers before and after cutover |
| `cutover` | `false` | `true` = this distribution also serves `mattagreen.com` + `www`, and their DNS points here. Becomes the default in cutover step 2 |

Outputs: `site_bucket`, `distribution_id` (used by `scripts/deploy-web.sh`), `distribution_domain`,
`preview_url`, `site_url`.

What it makes: the bucket `mattagreen-site-<account id>` (private, encrypted, versioned, ACLs off),
an Origin Access Control, the CloudFront distribution (index.html as the root, every unknown path
served `index.html` for React Router, HTTPS only, TLS 1.2+, HTTP/2 and 3, compression, security
headers), the `www` -> `mattagreen.com` redirect function, and alias records for the preview name
(plus `mattagreen.com` and `www` after cutover).

What it never touches: the legacy bucket `www.mattagreen.com`, the legacy CloudFront distribution,
the old certificate, CodePipeline/CodeBuild. Those go only after cutover, with a yes.

---

## The site bucket: `www.mattagreen.com`

The site is hosted from the bucket `www.mattagreen.com`, managed by Terraform with
`prevent_destroy` (Terraform can never delete it). The original 2018 bucket of that name was
deleted by mistake on 2026-12-13 by an early version of `cleanup-legacy.sh` (its old Angular files
are in `inventory/20261213-105450/live-site/`); Matt recreated it the same day and this stack
adopts it with an `import` block. Never delete or replace it.

Moving in (once), so the live site never points at an empty bucket:

```bash
# 1. serve_from_www = false (default): adopts www.mattagreen.com (import) and applies its settings; the site keeps serving from the
#    temporary mattagreen-site-<account> bucket.
AWS_PROFILE=mattagreen bash scripts/deploy-step.sh plan-site      # 1 import, settings + policy, 0 destroy
AWS_PROFILE=mattagreen bash scripts/deploy-step.sh apply-site
SITE_BUCKET=www.mattagreen.com AWS_PROFILE=mattagreen bash scripts/deploy-step.sh publish-site
# 2. set serve_from_www default = true in main.tf (committed), then:
AWS_PROFILE=mattagreen bash scripts/deploy-step.sh plan-site      # distribution origin, updated in place
AWS_PROFILE=mattagreen bash scripts/deploy-step.sh apply-site
AWS_PROFILE=mattagreen bash scripts/deploy-step.sh publish-site
AWS_PROFILE=mattagreen bash scripts/cutover.sh verify
# 3. later: release the temporary bucket from Terraform (removed blocks) and delete it with
#    scripts/cleanup-legacy.sh, which only does so once site_bucket = www.mattagreen.com.
```

## Side-by-side, before cutover

1. `AWS_PROFILE=mattagreen terraform plan` here (cutover stays `false`). Expect: bucket and its
   settings, OAC, function, response headers policy, distribution, bucket policy, and two records
   (`new.mattagreen.com` A and AAAA). Nothing else. Apply with a yes.
2. Deploy the site: `./scripts/deploy-web.sh`.
3. Check it at `https://new.mattagreen.com`: home page, a deep link refreshed in the browser, the
   resume PDF, images, and the browser console (a blocked file means the CSP in `site.tf` needs a
   host added).

The live site at `mattagreen.com` is untouched by all of this.

---

## Cutover runbook

**Run it with `AWS_PROFILE=mattagreen ./scripts/cutover.sh`**: the steps below as one logged script
that asks before each change. The manual steps stay here as the reference and for the fallbacks.

Starting point (from `docs/as-is.md`): the legacy distribution `E21HA8GFH1W3WG` has the alias
**`mattagreen.com` only**, and its certificate expired in 2022, so `https://mattagreen.com` is
already broken (certificate warning). `www.mattagreen.com` is a **CNAME** to the bucket's
s3-website endpoint, which has no website configuration, so `www` is already broken too. Nothing
below can make either worse for long; the cutover fixes both.

CloudFront lets a name (alias) belong to only one distribution. While the legacy distribution has
`mattagreen.com`, applying `cutover = true` fails with `CNAMEAlreadyExists` (and changes nothing:
the DNS records wait for the distribution). So the apex name is **moved** from the legacy
distribution to this one first (step 1), then Terraform takes over the names and DNS (step 2).

CloudFront serves a request by the name the browser asks for, not by the address DNS gave, so the
moment the apex name moves, traffic for it is served by the new distribution (with the new, valid
certificate) even though DNS still points at the old one.

Every step that changes the legacy distribution or DNS outside Terraform needs Matt's yes first.

**Steps 1 and 2 are one sitting.** After step 1 this distribution has `mattagreen.com` but
Terraform's config (cutover `false`) doesn't. **Don't run `scripts/release.sh` (or any
plan/apply of this stack) between step 1 and step 2**: a plan with `cutover = false` would take
`mattagreen.com` back off this distribution, leaving it on no distribution at all.

### Step 0. Snapshot and checks (read-only)

```bash
AWS_PROFILE=mattagreen ./scripts/inventory.sh
```

Keep the folder it writes (`inventory/<time>/`). It is the rollback copy (including `live-site/`,
the old site's files). From it note:

- **Legacy distribution id** and its aliases: `cloudfront-<id>-config.json`
  (`DistributionConfig.Aliases.Items`). Call it `LEGACY_ID` (expected: `E21HA8GFH1W3WG`, aliases
  `mattagreen.com` only).
  - If it has a wildcard alias (`*.mattagreen.com`), stop: that would also have blocked
    `new.mattagreen.com`, so the side-by-side step would already have failed. Talk it through.
  - If it unexpectedly has `www.mattagreen.com` too, move that in step 1 as well.
- **Current DNS** for `mattagreen.com` and `www.mattagreen.com`: `dns-records.json`.
  - `www.mattagreen.com` is a **CNAME** (expected), and Route 53 won't let an A record sit next to
    it (`allow_overwrite` doesn't cover a change of type). Copy the exact record (name, TTL, value)
    into `delete-www-cname.json` now; it is deleted in step 2, right before the apply.
  - Any other records on these names (MX, TXT for mail or verification) are not touched by
    Terraform; only A and AAAA are.
- The new site is deployed and checked at `https://new.mattagreen.com`.
- Terraform plan for this stack shows no changes.

### Step 1. Move `mattagreen.com` to the new distribution (yes needed)

Needs AWS CLI v2 recent enough to have `cloudfront update-domain-association` (2025+). For a move
within one AWS account it needs no DNS TXT record and works for the apex name.

```bash
export AWS_PROFILE=mattagreen
NEW_ID=$(terraform output -raw distribution_id)

ETAG=$(aws cloudfront get-distribution --id "$NEW_ID" --query ETag --output text)
aws cloudfront update-domain-association \
  --domain mattagreen.com \
  --target-resource DistributionId="$NEW_ID" \
  --if-match "$ETAG"
aws cloudfront wait distribution-deployed --id "$NEW_ID"
```

Check: `curl -sI https://mattagreen.com` answers without a certificate error and shows the new
site's headers (for example `content-security-policy`). `www` is not checked yet: it is still the
broken CNAME until step 2.

**If `update-domain-association` isn't available or refuses**, the fallback is to take the name
off the legacy distribution by hand (`aws cloudfront get-distribution-config --id LEGACY_ID`,
remove it from `Aliases`, `aws cloudfront update-distribution --id LEGACY_ID --if-match <ETag>
--distribution-config file://...`), wait for it to deploy, then go straight to step 2. The apex is
then on no distribution until the step 2 apply finishes (a few minutes); it was already showing a
certificate error, so this costs little.

(`aws cloudfront associate-alias` also works but needs a TXT record `_.mattagreen.com` pointing at
`distribution_domain`.)

### Step 2. Hand the names and DNS to Terraform (yes needed; immediately after step 1)

**Don't run `release.sh` in between.** In one change:

1. In `main.tf`, change `default = false` to `default = true` for `cutover`. This is what makes
   it stick: every later plain `terraform plan` (and `scripts/release.sh`) keeps the names.
   Commit it together with this step.
2. Delete the `www` CNAME (yes needed), right before the plan/apply:
   ```bash
   aws route53 change-resource-record-sets --hosted-zone-id <ZONE_ID> --change-batch file://delete-www-cname.json
   ```
   `www` doesn't resolve from here until the apply below has finished and resolvers drop their
   cached "no such name" answer: **minutes** (the apply waits for the distribution to deploy, and
   negative answers can be cached for up to about 15 minutes). Harmless: `www` is already broken.
3. Plan and apply:
   ```bash
   AWS_PROFILE=mattagreen terraform plan -out cutover.tfplan     # cutover is now true by default
   AWS_PROFILE=mattagreen terraform apply cutover.tfplan
   ```
   Expect: the distribution updated in place (aliases: `mattagreen.com` is already there after
   step 1, `www.mattagreen.com` is added) and four records created: `mattagreen.com` A/AAAA (they
   replace the legacy alias records via `allow_overwrite`) and `www.mattagreen.com` A/AAAA.
   **Nothing destroyed or replaced.**

### Step 3. Verify

```bash
for u in https://mattagreen.com/ https://www.mattagreen.com/ https://mattagreen.com/some/deep/link https://new.mattagreen.com/; do
  curl -s -o /dev/null -w "%{http_code} %{redirect_url}  $u\n" "$u"
done
curl -sI 'https://www.mattagreen.com/some/path?x=1' | grep -i -E '^HTTP|^location'   # 301 -> https://mattagreen.com/some/path?x=1
dig +short mattagreen.com; dig +short www.mattagreen.com   # same answers as the new distribution
```

Expected: 200, 301 to `https://mattagreen.com/`, 200, 200, and the `www` path/query kept in the
301. If `www` doesn't resolve yet, wait a few minutes (cached negative answer) and try again. Look
at the site in a browser on a phone too.

### Step 4. Clean up later (separate yes, after a week or so of no problems)

Disable, then delete, the legacy distribution; empty and delete the `www.mattagreen.com` bucket
(keep a copy: inventory already downloaded it to `live-site/`); delete the old certificate once
nothing uses it; remove CodePipeline/CodeBuild; remove `legacy/`. None of that is Terraform's
job: those resources were never in it.

---

## Rollback

### Primary: content rollback (names and DNS stay on the new distribution)

The names, DNS, and the valid certificate stay where they are; only the files change. This keeps
HTTPS working, which the legacy setup can't offer.

- **A bad deploy of the new site:** the site bucket is versioned (old versions kept 30 days).
  Either republish a known-good commit (`git checkout <good> && ./scripts/deploy-web.sh`), or
  restore the previous versions of the changed objects
  (`aws s3api list-object-versions --bucket <site_bucket> --prefix <key>`, then
  `aws s3api copy-object --bucket <site_bucket> --key <key> --copy-source "<site_bucket>/<key>?versionId=<id>"`),
  then `aws cloudfront create-invalidation --distribution-id <distribution_id> --paths "/*"`.
- **Back to the old (Angular) site's content:** copy the snapshot from step 0 into the new
  bucket (yes needed):
  ```bash
  export AWS_PROFILE=mattagreen
  BUCKET=$(terraform output -raw site_bucket); DIST=$(terraform output -raw distribution_id)
  aws s3 sync "inventory/<time>/live-site/" "s3://$BUCKET/" --delete --cache-control "no-cache"
  aws cloudfront create-invalidation --distribution-id "$DIST" --paths "/*"
  ```
  Check the browser console afterwards: the new distribution's CSP (`site.tf`) may block
  something the old site loads; add the host there if so. Going forward again is just
  `./scripts/deploy-web.sh`.

### Last resort: infra rollback

Only if the new distribution itself is the problem. Expect it to be refused or pointless: moving
`mattagreen.com` back to `LEGACY_ID` will most likely be **refused because the legacy certificate
expired in 2022** (CloudFront wants a valid certificate covering the name), and even if it went
through it would restore the **broken HTTPS** (certificate warning) of the old setup.

1. Move the apex name back (yes needed):
   ```bash
   ETAG=$(aws cloudfront get-distribution --id LEGACY_ID --query ETag --output text)
   aws cloudfront update-domain-association --domain mattagreen.com \
     --target-resource DistributionId=LEGACY_ID --if-match "$ETAG"
   aws cloudfront wait distribution-deployed --id LEGACY_ID
   ```
2. Put the old DNS records back, exactly as `inventory/<time>/dns-records.json` had them, with an
   `UPSERT` change batch (`aws route53 change-resource-record-sets`). For `www`, delete the
   A/AAAA records Terraform made in the same batch and recreate the (broken) CNAME.
3. Make Terraform forget the apex and www records (so the next apply doesn't delete them):
   ```bash
   terraform state rm 'aws_route53_record.site["mattagreen.com A"]' 'aws_route53_record.site["mattagreen.com AAAA"]' \
                      'aws_route53_record.site["www.mattagreen.com A"]' 'aws_route53_record.site["www.mattagreen.com AAAA"]'
   ```
4. Set `cutover` back to `default = false` in `main.tf`, `terraform plan`: it should show only
   the distribution's aliases going back to `new.mattagreen.com` and nothing destroyed. Apply with
   a yes.

Don't roll back by just applying `cutover = false`: Terraform would delete the apex and www
records it owns, and `mattagreen.com` would stop resolving until they're put back by hand.

---

## Notes

- **Caching:** the managed CachingOptimized policy keeps files up to a day unless the file says
  otherwise. `publish-site` (`scripts/deploy-step.sh`) uploads `dist/static/` (Vite's hashed
  bundles; `assetsDir: "static"`) with a one-year immutable max-age, everything else, including
  `dist/assets/` (from `web/public/assets/`: resume PDF, photos, icons, unhashed names), with
  `max-age=3600`, and `index.html` with `no-cache`. New files go up first, `index.html` next, and
  only then is anything old deleted, so a visitor mid-deploy never gets a 404 for a bundle. Then it
  invalidates `/index.html`, `/`, `/assets/*` and `/favicon.ico`.
- **SPA fallback** serves `index.html` (200) for any missing path, including a missing image; the
  React app should show its own "not found" page for unknown routes.
- **CSP:** `script-src 'self'` with no inline scripts; inline styles and Google Fonts (Roboto) allowed. If something from another site is added
  (analytics, video, another font host), add its host in `site.tf`.
- **HSTS** is one year on `mattagreen.com` only (not subdomains, not preload).
