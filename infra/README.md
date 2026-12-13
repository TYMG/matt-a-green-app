# Infrastructure (Terraform)

Everything in AWS for mattagreen.com is Terraform, one stack per folder, each with its own state.
AWS profile `mattagreen`, region us-east-1 (same AWS account as knckr). Terraform 1.10+,
AWS provider 6.x. Nothing is applied without a plan and a yes (see `CLAUDE.md`).

| Stack | Folder | State key | Makes |
|---|---|---|---|
| bootstrap (optional) | `infra/bootstrap/` | local file | A state bucket of its own (only if not reusing knckr's) |
| foundation | `infra/foundation/` | `mattagreen/foundation/terraform.tfstate` | Hosted zone lookup, ACM certificate for `mattagreen.com` + `*.mattagreen.com` |
| site | `apps/site/infra/` | `mattagreen/site/terraform.tfstate` | Private S3 + CloudFront + DNS for the site; cutover runbook in its README |
| qr | `apps/qr/infra/` | `mattagreen/qr/terraform.tfstate` | QR service at `qr.mattagreen.com` |

The hosted zone for `mattagreen.com` already exists (domain registered in Route 53). Every stack
looks it up; none creates it. The app stacks also find the certificate by lookup (domain + the
foundation's tags) rather than reading the foundation's state, so stacks stay loosely coupled.

## State bucket

**Default: reuse knckr's state bucket.** Same account, already versioned, encrypted and private,
with S3-native locking. mattagreen's keys all start with `mattagreen/`, so they never collide with
knckr's (`foundation/...`, `apps/...`).

```bash
cp infra/backend.hcl.example infra/backend.hcl
# set bucket = "knckr-terraform-state-<account id>"
#   (scripts/inventory.sh lists it in state-buckets.json, or:
#    AWS_PROFILE=mattagreen aws s3api list-buckets --query "Buckets[?contains(Name,'terraform-state')].Name")
```

`infra/backend.hcl` is git-ignored. It holds only the bucket name; key, region and
`use_lockfile = true` are in each stack's `backend "s3"` block.

**Optional: a bucket of its own.** If Matt would rather keep mattagreen's state apart from knckr's,
run the bootstrap stack once (it keeps its own tiny state in a local file, which is git-ignored;
the bucket has `prevent_destroy`, so losing that file is harmless):

```bash
AWS_PROFILE=mattagreen terraform -chdir=infra/bootstrap init
AWS_PROFILE=mattagreen terraform -chdir=infra/bootstrap plan      # one bucket + settings; yes, then:
AWS_PROFILE=mattagreen terraform -chdir=infra/bootstrap apply
printf 'bucket = "%s"\n' "$(AWS_PROFILE=mattagreen terraform -chdir=infra/bootstrap output -raw state_bucket)" > infra/backend.hcl
```

That makes `mattagreen-terraform-state-<account id>`. Keys stay the same (`mattagreen/...`).

## Order

1. **foundation**: the certificate must be issued before any CloudFront distribution can use it
   (validation usually takes a few minutes; the apply waits for it).
2. **site**: side by side on `new.mattagreen.com`, then the cutover in
   `apps/site/infra/README.md`.
3. **qr**: `qr.mattagreen.com`, independent of the site's cutover.

## Init, plan, apply

Run from the repo root. `-chdir` makes the stack folder the working directory, so the backend file
is passed as an absolute path.

```bash
export AWS_PROFILE=mattagreen
aws sso login        # or however the mattagreen profile signs in

# foundation
terraform -chdir=infra/foundation init -backend-config="$PWD/infra/backend.hcl"
terraform -chdir=infra/foundation plan -out foundation.tfplan
terraform -chdir=infra/foundation apply foundation.tfplan          # after a yes

# site
terraform -chdir=apps/site/infra init -backend-config="$PWD/infra/backend.hcl"
terraform -chdir=apps/site/infra plan -out site.tfplan
terraform -chdir=apps/site/infra apply site.tfplan                 # after a yes

# qr
terraform -chdir=apps/qr/infra init -backend-config="$PWD/infra/backend.hcl"
terraform -chdir=apps/qr/infra plan -out qr.tfplan
terraform -chdir=apps/qr/infra apply qr.tfplan                     # after a yes
```

Or from inside a stack folder: `terraform init -backend-config=../backend.hcl` (foundation) or
`terraform init -backend-config=../../../infra/backend.hcl` (site, qr).

Switching state buckets later: change `infra/backend.hcl`, then `terraform init -migrate-state
-backend-config=...` in each stack.

## Notes

- The foundation's validation record uses `allow_overwrite`: the hand-made certificate from 2020
  probably left the identical CNAME, which both certificates then share. Don't destroy the
  foundation stack while the old certificate is still in use, or it loses that record.
- The site and qr stacks depend on the certificate's tags (`Project = mattagreen`,
  `Stack = foundation`); don't change the foundation's `default_tags`.
