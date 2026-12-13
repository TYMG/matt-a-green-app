# Site stack (`apps/site/infra`)

Private S3 bucket + CloudFront + DNS for the React site. State key
`mattagreen/site/terraform.tfstate`. Needs `infra/foundation` applied first (it makes the
certificate this stack looks up). Init and plan commands are in `infra/README.md`.

| Variable | Default | Meaning |
|---|---|---|
| `preview_hostname` | `new.mattagreen.com` | Where the new site answers before and after cutover |
| `cutover` | `false` | `true` = this distribution also serves `mattagreen.com` + `www`, and their DNS points here |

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

CloudFront lets a name (alias) belong to only one distribution. While the legacy distribution has
`mattagreen.com` / `www.mattagreen.com`, applying `cutover = true` fails with
`CNAMEAlreadyExists` (and changes nothing: the DNS records wait for the distribution). So the
names are **moved** from the legacy distribution to this one first, then Terraform takes over DNS.

CloudFront serves a request by the name the browser asks for, not by the address DNS gave, so the
moment a name moves, traffic for it is served by the new distribution even though DNS still points
at the old one. Done in this order there is no downtime.

Every step that changes the legacy distribution or DNS outside Terraform needs Matt's yes first.

### Step 0. Snapshot and checks (read-only)

```bash
AWS_PROFILE=mattagreen ./scripts/inventory.sh
```

Keep the folder it writes (`inventory/<time>/`). It is the rollback copy. From it note:

- **Legacy distribution id** and its aliases: `cloudfront-<id>-config.json`
  (`DistributionConfig.Aliases.Items`). Call it `LEGACY_ID`.
  - If it has a wildcard alias (`*.mattagreen.com`), stop: that would also have blocked
    `new.mattagreen.com`, so the side-by-side step would already have failed. Talk it through.
  - Note which of `mattagreen.com` and `www.mattagreen.com` it has. Only those need moving.
- **Current DNS** for `mattagreen.com` and `www.mattagreen.com`: `dns-records.json`.
  - If `www.mattagreen.com` is a **CNAME** (not an A alias), Route 53 won't let an A record sit
    next to it, and `allow_overwrite` doesn't cover a change of type. In step 2 the CNAME is
    deleted first (with a yes), right before the apply:
    ```bash
    # Fill in the exact record from dns-records.json (name, TTL, value must match).
    aws route53 change-resource-record-sets --hosted-zone-id <ZONE_ID> --change-batch file://delete-www-cname.json
    ```
    `www` doesn't resolve for the few seconds between the delete and the apply.
  - Any other records on these names (MX, TXT for mail or verification) are not touched by
    Terraform; only A and AAAA are.
- The new site is deployed and checked at `https://new.mattagreen.com`.
- Terraform plan for this stack shows no changes.

### Step 1. Move the names to the new distribution (yes needed)

Needs AWS CLI v2 recent enough to have `cloudfront update-domain-association` (2025+). For a move
within one AWS account it needs no DNS TXT record and works for the apex name too.

```bash
export AWS_PROFILE=mattagreen
NEW_ID=$(terraform output -raw distribution_id)

for name in mattagreen.com www.mattagreen.com; do        # only the names LEGACY_ID has
  ETAG=$(aws cloudfront get-distribution --id "$NEW_ID" --query ETag --output text)
  aws cloudfront update-domain-association \
    --domain "$name" \
    --target-resource DistributionId="$NEW_ID" \
    --if-match "$ETAG"
done
aws cloudfront wait distribution-deployed --id "$NEW_ID"
```

Check: `curl -sI https://mattagreen.com` shows the new site's headers (for example
`content-security-policy`), and `curl -sI https://www.mattagreen.com/some/path?x=1` answers
`301` with `location: https://mattagreen.com/some/path?x=1`.

**If `update-domain-association` isn't available or refuses**, the fallback is to take the names
off the legacy distribution by hand (`aws cloudfront get-distribution-config --id LEGACY_ID`,
remove them from `Aliases`, `aws cloudfront update-distribution --id LEGACY_ID --if-match <ETag>
--distribution-config file://...`), wait for it to deploy, then go straight to step 2. This one
has a few minutes of downtime: from the moment the names leave the old distribution until the
apply in step 2 finishes. Do it at a quiet hour.

(`aws cloudfront associate-alias` also works but needs a TXT record per name pointing at
`distribution_domain`: `_www.mattagreen.com` and `_.mattagreen.com`.)

### Step 2. Hand DNS and the names to Terraform (yes needed)

```bash
AWS_PROFILE=mattagreen terraform plan -var cutover=true -out cutover.tfplan
```

Expect: the distribution updated in place (aliases; already in effect after step 1, so it's just
Terraform catching up) and four records created: `mattagreen.com` A/AAAA and
`www.mattagreen.com` A/AAAA. **Nothing destroyed or replaced.** Apply it:

```bash
AWS_PROFILE=mattagreen terraform apply cutover.tfplan
```

Then make it stick: change `default = false` to `default = true` for `cutover` in `main.tf` and
commit, so a later plain `terraform plan` (or `scripts/release.sh`) doesn't try to switch back.

### Step 3. Verify

```bash
for u in https://mattagreen.com/ https://www.mattagreen.com/ https://mattagreen.com/some/deep/link https://new.mattagreen.com/; do
  curl -s -o /dev/null -w "%{http_code} %{redirect_url}  $u\n" "$u"
done
dig +short mattagreen.com; dig +short www.mattagreen.com   # same answers as the new distribution
```

Expected: 200, 301 to `https://mattagreen.com/`, 200, 200. Look at the site in a browser on a
phone too (DNS caches can take a minute).

### Step 4. Clean up later (separate yes, after a week or so of no problems)

Disable, then delete, the legacy distribution; empty and delete the `www.mattagreen.com` bucket
(keep a copy: inventory already downloaded it to `live-site/`); delete the old certificate once
nothing uses it; remove CodePipeline/CodeBuild; remove `legacy/`. None of that is Terraform's
job: those resources were never in it.

---

## Rollback

Fast path, no DNS gap: send the names back to the legacy distribution, point DNS back, then tell
Terraform to forget the records instead of deleting them.

1. Move the names back (yes needed; the legacy distribution still has its own certificate for them):
   ```bash
   for name in mattagreen.com www.mattagreen.com; do
     ETAG=$(aws cloudfront get-distribution --id LEGACY_ID --query ETag --output text)
     aws cloudfront update-domain-association --domain "$name" \
       --target-resource DistributionId=LEGACY_ID --if-match "$ETAG"
   done
   aws cloudfront wait distribution-deployed --id LEGACY_ID
   ```
   The old site is live again from here on, whatever DNS says.
2. Put the old DNS records back, exactly as `inventory/<time>/dns-records.json` had them, with an
   `UPSERT` change batch (`aws route53 change-resource-record-sets`). If `www` was a CNAME, delete
   the A/AAAA `www` records Terraform made in the same batch and create the CNAME.
3. Make Terraform forget the apex and www records (so the next apply doesn't delete them):
   ```bash
   terraform state rm 'aws_route53_record.site["mattagreen.com A"]' 'aws_route53_record.site["mattagreen.com AAAA"]' \
                      'aws_route53_record.site["www.mattagreen.com A"]' 'aws_route53_record.site["www.mattagreen.com AAAA"]'
   ```
4. Set `cutover` back to `false` (the default in `main.tf`), `terraform plan`: it should show only
   the distribution's aliases going back to `new.mattagreen.com` (already the case in AWS) and
   nothing destroyed. Apply with a yes.

Don't roll back by just applying `cutover = false`: Terraform would delete the apex and www
records it owns, and `mattagreen.com` would stop resolving until they're put back by hand.

---

## Notes

- **Caching:** the managed CachingOptimized policy keeps files up to a day unless the file says
  otherwise. `deploy-web.sh` should upload `index.html` with `Cache-Control: no-cache`, Vite's
  hashed bundles with a long max-age, then invalidate `/*`. Careful: `web/public/assets/` (resume
  PDF, photos, icons, unhashed names) lands in the same `/assets/` folder as Vite's bundles, so
  "everything under /assets/ is immutable" would be wrong; match hashed names only.
- **SPA fallback** serves `index.html` (200) for any missing path, including a missing image; the
  React app should show its own "not found" page for unknown routes.
- **CSP:** `script-src 'self'` with no inline scripts; inline styles and Google Fonts (Roboto) allowed. If something from another site is added
  (analytics, video, another font host), add its host in `site.tf`.
- **HSTS** is one year on `mattagreen.com` only (not subdomains, not preload).
