# ---------- The site bucket: www.mattagreen.com ----------
# Matt's site lives in the bucket named www.mattagreen.com (var.site_bucket_name). The 2018 bucket
# of that name was deleted by mistake on 2026-12-13; this recreates it under Terraform, with
# prevent_destroy so Terraform can never delete it. Nobody reads it directly: only this stack's
# CloudFront distribution, through Origin Access Control.
#
# Moving in, without the live site ever pointing at an empty bucket:
#   1. serve_from_www = false (default): this creates the bucket; the site keeps serving from the
#      temporary bucket below. Fill it: SITE_BUCKET=www.mattagreen.com deploy-step.sh publish-site
#   2. serve_from_www = true: the distribution's origin moves here (in place).
#   3. Later: the temporary bucket is released from Terraform and deleted by cleanup-legacy.sh.

# Matt recreated the bucket by hand on 2026-12-13 (22:46); Terraform adopts it rather than
# creating it. Its settings below are applied on top of whatever the console set.
import {
  to = aws_s3_bucket.www
  id = var.site_bucket_name
}

resource "aws_s3_bucket" "www" {
  bucket = var.site_bucket_name

  lifecycle {
    prevent_destroy = true
  }
}

resource "aws_s3_bucket_ownership_controls" "www" {
  bucket = aws_s3_bucket.www.id
  rule {
    object_ownership = "BucketOwnerEnforced"
  }
}

resource "aws_s3_bucket_public_access_block" "www" {
  bucket                  = aws_s3_bucket.www.id
  block_public_acls       = true
  block_public_policy     = true
  ignore_public_acls      = true
  restrict_public_buckets = true
}

resource "aws_s3_bucket_server_side_encryption_configuration" "www" {
  bucket = aws_s3_bucket.www.id
  rule {
    apply_server_side_encryption_by_default {
      sse_algorithm = "AES256"
    }
  }
}

resource "aws_s3_bucket_versioning" "www" {
  bucket = aws_s3_bucket.www.id
  versioning_configuration {
    status = "Enabled"
  }
}

resource "aws_s3_bucket_lifecycle_configuration" "www" {
  bucket = aws_s3_bucket.www.id

  rule {
    id     = "expire-old-versions"
    status = "Enabled"
    filter {}
    noncurrent_version_expiration {
      noncurrent_days = 30
    }
    abort_incomplete_multipart_upload {
      days_after_initiation = 7
    }
  }

  depends_on = [aws_s3_bucket_versioning.www]
}

data "aws_iam_policy_document" "www" {
  statement {
    sid       = "CloudFrontReadsSite"
    actions   = ["s3:GetObject"]
    resources = ["${aws_s3_bucket.www.arn}/*"]
    principals {
      type        = "Service"
      identifiers = ["cloudfront.amazonaws.com"]
    }
    condition {
      test     = "StringEquals"
      variable = "AWS:SourceArn"
      values   = [aws_cloudfront_distribution.site.arn]
    }
  }
}

resource "aws_s3_bucket_policy" "www" {
  bucket = aws_s3_bucket.www.id
  policy = data.aws_iam_policy_document.www.json

  depends_on = [aws_s3_bucket_public_access_block.www]
}

# The bucket CloudFront serves from (see the move-in steps above).
locals {
  served_bucket = var.serve_from_www ? aws_s3_bucket.www : aws_s3_bucket.site
}

# ---------- Temporary bucket (2026-12-13), to be retired after step 2 ----------

resource "aws_s3_bucket" "site" {
  bucket = "${local.name}-${data.aws_caller_identity.current.account_id}"
}

resource "aws_s3_bucket_ownership_controls" "site" {
  bucket = aws_s3_bucket.site.id
  rule {
    object_ownership = "BucketOwnerEnforced" # ACLs off
  }
}

resource "aws_s3_bucket_public_access_block" "site" {
  bucket                  = aws_s3_bucket.site.id
  block_public_acls       = true
  block_public_policy     = true
  ignore_public_acls      = true
  restrict_public_buckets = true
}

# SSE-S3 (not KMS): CloudFront's OAC reads it with no key policy to look after.
resource "aws_s3_bucket_server_side_encryption_configuration" "site" {
  bucket = aws_s3_bucket.site.id
  rule {
    apply_server_side_encryption_by_default {
      sse_algorithm = "AES256"
    }
  }
}

# Versioning lets a bad deploy be undone file by file. Old copies go after 30 days.
resource "aws_s3_bucket_versioning" "site" {
  bucket = aws_s3_bucket.site.id
  versioning_configuration {
    status = "Enabled"
  }
}

resource "aws_s3_bucket_lifecycle_configuration" "site" {
  bucket = aws_s3_bucket.site.id

  rule {
    id     = "expire-old-versions"
    status = "Enabled"
    filter {}
    noncurrent_version_expiration {
      noncurrent_days = 30
    }
    abort_incomplete_multipart_upload {
      days_after_initiation = 7
    }
  }

  depends_on = [aws_s3_bucket_versioning.site]
}

# ---------- CloudFront ----------

resource "aws_cloudfront_origin_access_control" "site" {
  name                              = local.name
  description                       = "mattagreen.com site bucket"
  origin_access_control_origin_type = "s3"
  signing_behavior                  = "always"
  signing_protocol                  = "sigv4"
}

# www.mattagreen.com -> https://mattagreen.com, same path and query, 301. Only matters once
# www is an alias of this distribution (cutover); before that no www request reaches it.
resource "aws_cloudfront_function" "www_redirect" {
  name    = "${local.name}-www-redirect"
  runtime = "cloudfront-js-2.0"
  comment = "301 www.${var.domain} to ${var.domain}"
  publish = true
  code    = templatefile("${path.module}/www-redirect.js.tftpl", { www = local.www, apex = local.apex })
}

resource "aws_cloudfront_distribution" "site" {
  enabled             = true
  is_ipv6_enabled     = true
  http_version        = "http2and3"
  aliases             = local.aliases
  default_root_object = "index.html"
  price_class         = "PriceClass_100"
  comment             = "mattagreen.com site (Terraform)"

  origin {
    origin_id                = "site"
    domain_name              = local.served_bucket.bucket_regional_domain_name
    origin_access_control_id = aws_cloudfront_origin_access_control.site.id
  }

  default_cache_behavior {
    target_origin_id           = "site"
    viewer_protocol_policy     = "redirect-to-https"
    allowed_methods            = ["GET", "HEAD"]
    cached_methods             = ["GET", "HEAD"]
    compress                   = true
    cache_policy_id            = data.aws_cloudfront_cache_policy.optimized.id
    response_headers_policy_id = aws_cloudfront_response_headers_policy.security.id
    function_association {
      event_type   = "viewer-request"
      function_arn = aws_cloudfront_function.www_redirect.arn
    }
  }

  # SPA fallback: React Router paths (/pinball, /resume, ...) aren't files. S3 answers 403 for a
  # missing key (OAC has no ListBucket), 404 just in case; both serve index.html with 200.
  # A short error cache so a newly deployed page shows up quickly.
  custom_error_response {
    error_code            = 403
    response_code         = 200
    response_page_path    = "/index.html"
    error_caching_min_ttl = 10
  }

  custom_error_response {
    error_code            = 404
    response_code         = 200
    response_page_path    = "/index.html"
    error_caching_min_ttl = 10
  }

  restrictions {
    geo_restriction {
      restriction_type = "none"
    }
  }

  viewer_certificate {
    acm_certificate_arn      = data.aws_acm_certificate.wildcard.arn
    ssl_support_method       = "sni-only"
    minimum_protocol_version = "TLSv1.2_2021"
  }
}

data "aws_iam_policy_document" "site" {
  statement {
    sid       = "CloudFrontOnly"
    actions   = ["s3:GetObject"]
    resources = ["${aws_s3_bucket.site.arn}/*"]
    principals {
      type        = "Service"
      identifiers = ["cloudfront.amazonaws.com"]
    }
    condition {
      test     = "StringEquals"
      variable = "AWS:SourceArn"
      values   = [aws_cloudfront_distribution.site.arn]
    }
  }
}

resource "aws_s3_bucket_policy" "site" {
  bucket = aws_s3_bucket.site.id
  policy = data.aws_iam_policy_document.site.json

  depends_on = [aws_s3_bucket_public_access_block.site]
}

# ---------- Browser protections (security headers) ----------
# Sent with every file. They tell the browser to:
#   - only run the site's own scripts (no inline scripts, nothing from other sites). A Vite build
#     loads its JavaScript from /static/ (hashed names), so 'self' is enough;
#   - allow inline styles ('unsafe-inline' in style-src): Bootstrap and React set style=""
#     attributes; styles can't run code;
#   - allow Google Fonts (Roboto): index.html and the Bootswatch theme load its stylesheet from
#     fonts.googleapis.com, which pulls the font files from fonts.gstatic.com;
#   - never show the site inside another site's frame; always use HTTPS; not guess file types.
# If the site later loads something else from another site (a CDN copy of Bootstrap,
# analytics, an embedded video), add that host to the matching line below, or the browser will
# block it (the console says which line).
resource "aws_cloudfront_response_headers_policy" "security" {
  name    = "${local.name}-security"
  comment = "Security headers for mattagreen.com"

  security_headers_config {
    content_security_policy {
      content_security_policy = join("; ", [
        "default-src 'self'",
        "script-src 'self'",
        "style-src 'self' 'unsafe-inline' https://fonts.googleapis.com",
        "img-src 'self' data:",
        "font-src 'self' data: https://fonts.gstatic.com",
        "connect-src 'self'",
        "manifest-src 'self'",
        "object-src 'none'",
        "base-uri 'self'",
        "form-action 'self'",
        "frame-ancestors 'none'",
        "upgrade-insecure-requests"
      ])
      override = true
    }
    strict_transport_security {
      access_control_max_age_sec = 31536000
      include_subdomains         = false
      preload                    = false
      override                   = true
    }
    content_type_options {
      override = true
    }
    frame_options {
      frame_option = "DENY"
      override     = true
    }
    referrer_policy {
      referrer_policy = "strict-origin-when-cross-origin"
      override        = true
    }
  }

  custom_headers_config {
    items {
      header   = "Permissions-Policy"
      value    = "camera=(), microphone=(), geolocation=(), payment=(), usb=()"
      override = true
    }
  }
}

# ---------- DNS ----------
# Alias records (A + AAAA) for the preview name always, and for mattagreen.com and www once
# cutover = true. allow_overwrite: at cutover these take over the hand-made records that point at
# the legacy distribution. Those old records are saved by scripts/inventory.sh
# (inventory/<time>/dns-records.json); README.md says how to put them back (rollback).
# Route 53 can't overwrite a record of another type: if www is a CNAME today, see README.md step 0.

locals {
  dns_hosts = var.cutover ? [var.preview_hostname, local.apex, local.www] : [var.preview_hostname]
  dns_records = {
    for pair in setproduct(local.dns_hosts, ["A", "AAAA"]) : "${pair[0]} ${pair[1]}" => {
      name = pair[0]
      type = pair[1]
    }
  }
}

resource "aws_route53_record" "site" {
  for_each        = local.dns_records
  zone_id         = data.aws_route53_zone.root.zone_id
  name            = each.value.name
  type            = each.value.type
  allow_overwrite = true
  alias {
    name                   = aws_cloudfront_distribution.site.domain_name
    zone_id                = aws_cloudfront_distribution.site.hosted_zone_id
    evaluate_target_health = false
  }
}

# ---------- Outputs (scripts/deploy-web.sh reads site_bucket and distribution_id) ----------

output "site_bucket" {
  value = local.served_bucket.bucket
}

output "distribution_id" {
  value = aws_cloudfront_distribution.site.id
}

output "distribution_domain" {
  description = "The distribution's own *.cloudfront.net name (used by the alias move in README.md)."
  value       = aws_cloudfront_distribution.site.domain_name
}

output "preview_url" {
  value = "https://${var.preview_hostname}"
}

output "site_url" {
  description = "Where the site lives now: the preview name before cutover, mattagreen.com after."
  value       = "https://${local.site_host}"
}
