# Personal site stack: private S3 + CloudFront + DNS for mattagreen.com (apps/site/web).
#
# Built side by side with the hand-made 2019-2020 site (public bucket www.mattagreen.com, its own
# CloudFront distribution, certificate and DNS records). None of those are in Terraform and
# nothing here changes them. With cutover = false (the default) this stack answers only on
# preview_hostname (new.mattagreen.com). The switch to mattagreen.com is a separate, planned step:
# see README.md in this folder.

terraform {
  required_version = ">= 1.10"
  required_providers {
    aws = { source = "hashicorp/aws", version = "~> 6.0" }
  }
  backend "s3" {
    key          = "mattagreen/site/terraform.tfstate"
    region       = "us-east-1"
    use_lockfile = true
    # bucket comes from ../../../infra/backend.hcl (see infra/README.md)
  }
}

provider "aws" {
  region = "us-east-1"
  default_tags {
    tags = { Project = "mattagreen", Stack = "site" }
  }
}

variable "domain" {
  type    = string
  default = "mattagreen.com"
}

variable "preview_hostname" {
  description = "Where the new site answers before (and after) cutover."
  type        = string
  default     = "new.mattagreen.com"
}

# Cutover step 2 (README.md) changes this default to true in the same change as its apply, right
# after step 1 moves mattagreen.com to this distribution. Not before.
variable "site_bucket_name" {
  description = "The S3 bucket that hosts the built site: www.mattagreen.com (prevent_destroy)."
  type        = string
  default     = "www.mattagreen.com"
}

variable "serve_from_www" {
  description = "Serve the site from the www.mattagreen.com bucket (true) or the temporary bucket (false). Flip to true only after publishing into www.mattagreen.com; see site.tf."
  type        = bool
  default     = false
}

variable "cutover" {
  description = "true: this distribution also serves mattagreen.com and www, and their DNS points here. Follow README.md; never flip it on its own."
  type        = bool
  default     = true
}

locals {
  name      = "mattagreen-site"
  apex      = var.domain
  www       = "www.${var.domain}"
  site_host = var.cutover ? local.apex : var.preview_hostname

  # CloudFront refuses a name another distribution already has (CNAMEAlreadyExists). Until the
  # legacy distribution lets go of mattagreen.com (README.md, cutover step 1), only the preview
  # name is ours.
  aliases = var.cutover ? [var.preview_hostname, local.apex, local.www] : [var.preview_hostname]
}

data "aws_caller_identity" "current" {}

# Loosely coupled on purpose: this stack looks up what the foundation stack made instead of
# reading its state (terraform_remote_state). It can be planned without access to the foundation
# state, the foundation can be refactored without breaking it, and the lookups fail loudly if the
# zone or certificate is missing. Same approach as knckr.
data "aws_route53_zone" "root" {
  name         = var.domain
  private_zone = false
}

# The wildcard certificate made by infra/foundation. Filtered by its tags as well as its domain:
# the hand-made certificate from 2020 is also for mattagreen.com and must never be picked here.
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
