# QR code service at qr.mattagreen.com: public short links (/<slug>) and Matt's private generator
# (/admin), behind one CloudFront distribution.
#
#   /admin, /admin/* -> private S3 bucket, admin React app (site.tf)
#   /api/*   -> API Gateway HTTP API, Cognito JWT on every route (api.tf)
#   /        -> 302 https://mattagreen.com (edge function, site.tf)
#   /*       -> redirect Lambda through its function URL, no caching (lambda.tf)
#
# Build first (apps/qr/build.sh): Terraform reads the Lambda zips from apps/qr/dist/.

terraform {
  required_version = ">= 1.10"
  required_providers {
    aws = { source = "hashicorp/aws", version = "~> 6.0" }
  }
  backend "s3" {
    key          = "mattagreen/qr/terraform.tfstate"
    region       = "us-east-1"
    use_lockfile = true
    # bucket comes from ../../../infra/backend.hcl:
    #   terraform init -backend-config=../../../infra/backend.hcl
  }
}

provider "aws" {
  region = "us-east-1" # CloudFront certificates and CloudFront WAFs live in us-east-1
  default_tags {
    tags = { Project = "mattagreen", Stack = "qr" }
  }
}

variable "domain" {
  type    = string
  default = "mattagreen.com"
}

variable "subdomain" {
  type    = string
  default = "qr"
}

variable "home_url" {
  description = "Where /, unknown, reserved and deactivated slugs (and any error) send people."
  type        = string
  default     = "https://mattagreen.com"
}

variable "scan_detail" {
  description = "\"full\": count + time, city/country, device class per scan. \"count\": the counter only, nothing about the visitor."
  type        = string
  # Matt hasn't picked the level yet (Dec 13). "full" stores no IP or user agent either way.
  default = "full"
  validation {
    condition     = contains(["full", "count"], var.scan_detail)
    error_message = "scan_detail must be \"full\" or \"count\"."
  }
}

variable "scan_retention_days" {
  description = "Scan rows delete themselves after this many days (DynamoDB TTL)."
  type        = number
  default     = 730 # 2 years
}

variable "redirect_max_concurrency" {
  description = "Most copies of the redirect running at once: a ceiling on what a flood of scans can cost. -1 = no reservation (needs account limit >= 100 + reserved; see README)."
  type        = number
  # Each scan takes ~20-50 ms, so 20 copies handle several hundred scans a second.
  default = 20
}

variable "api_max_concurrency" {
  description = "Most copies of the admin API running at once. One user; small is plenty. -1 = no reservation."
  type        = number
  default     = 5
}

variable "enable_waf" {
  description = "Put AWS WAF (rate limit + AWS managed rules) in front of qr.mattagreen.com. About $8/month while on."
  type        = bool
  default     = false
}

variable "waf_rate_limit" {
  description = "Most requests one address may send in 5 minutes before WAF blocks it (only when enable_waf)."
  type        = number
  default     = 500
}

variable "cognito_plus_tier" {
  description = "Cognito Plus tier with threat protection (compromised-password checks, risky sign-in blocking). No free tier: about $0.02 per active user per month."
  type        = bool
  default     = false
}

locals {
  name     = "mattagreen-qr"
  host     = "${var.subdomain}.${var.domain}"
  qr_url   = "https://${local.host}"
  reserved = jsondecode(file("${path.module}/../api/qrcore/reserved_slugs.json")).reserved
  dist     = "${path.module}/../dist"
}

# The hosted zone exists (domain registered in Route 53). Reference it; never create it.
data "aws_route53_zone" "root" {
  name         = var.domain
  private_zone = false
}

# mattagreen.com + *.mattagreen.com, created and validated by infra/foundation.
# The wildcard certificate made by infra/foundation. Filtered by type and tags as well as domain,
# the same way apps/site/infra does, so the expired hand-made 2020 certificate is never picked.
data "aws_acm_certificate" "wildcard" {
  domain      = var.domain
  statuses    = ["ISSUED"]
  types       = ["AMAZON_ISSUED"]
  most_recent = true
  tags        = { Project = "mattagreen", Stack = "foundation" }
}

data "aws_cloudfront_cache_policy" "optimized" {
  name = "Managed-CachingOptimized"
}

data "aws_cloudfront_cache_policy" "disabled" {
  name = "Managed-CachingDisabled"
}

data "aws_cloudfront_origin_request_policy" "all_viewer_except_host" {
  name = "Managed-AllViewerExceptHostHeader"
}

# ---------- Outputs (exactly these; scripts read them) ----------

output "admin_bucket" {
  value = aws_s3_bucket.admin.bucket
}

output "distribution_id" {
  value = aws_cloudfront_distribution.qr.id
}

output "qr_url" {
  value = local.qr_url
}

output "api_url" {
  description = "Same origin as the admin app, through CloudFront."
  value       = "${local.qr_url}/api"
}

output "user_pool_id" {
  value = aws_cognito_user_pool.admin.id
}

output "user_pool_client_id" {
  value = aws_cognito_user_pool_client.admin.id
}

output "assets_bucket" {
  value = aws_s3_bucket.assets.bucket
}

output "codes_table" {
  value = aws_dynamodb_table.codes.name
}
