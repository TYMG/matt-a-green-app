# ---------- DynamoDB ----------
# On-demand: pay per request, nothing when idle.

# One row per code: the recipe the images are rebuilt from, plus the scan counter.
#   slug (pk), destination, colors {dark, light, finder_dark?, finder_light?, data_dark?},
#   error_correction (L/M/Q/H), uppercase, label, notes, placement, created_at, updated_at,
#   active, scan_count (atomic ADD on every scan)
resource "aws_dynamodb_table" "codes" {
  name                        = "${local.name}-codes"
  billing_mode                = "PAY_PER_REQUEST"
  hash_key                    = "slug"
  deletion_protection_enabled = true # printed codes depend on these rows

  attribute {
    name = "slug"
    type = "S"
  }

  point_in_time_recovery {
    enabled = true # a few cents a month at this size
  }

  server_side_encryption {
    enabled = true
  }
}

# One row per scan (only when scan_detail = "full"):
#   slug (pk), sk = <ISO time>#<random> (sk), ts, country, city, device, expires_at (TTL)
# No IP address, user agent or query string is stored.
resource "aws_dynamodb_table" "scans" {
  name                        = "${local.name}-scans"
  billing_mode                = "PAY_PER_REQUEST"
  hash_key                    = "slug"
  range_key                   = "sk"
  deletion_protection_enabled = true

  attribute {
    name = "slug"
    type = "S"
  }
  attribute {
    name = "sk"
    type = "S"
  }

  ttl {
    attribute_name = "expires_at"
    enabled        = true
  }

  server_side_encryption {
    enabled = true
  }
}

# ---------- S3: admin app ----------

resource "aws_s3_bucket" "admin" {
  bucket_prefix = "${local.name}-admin-"
}

# Versioned, so a bad publish can be undone by restoring the previous objects. Old versions go
# after 30 days.
resource "aws_s3_bucket_versioning" "admin" {
  bucket = aws_s3_bucket.admin.id
  versioning_configuration {
    status = "Enabled"
  }
}

resource "aws_s3_bucket_lifecycle_configuration" "admin" {
  bucket = aws_s3_bucket.admin.id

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

  depends_on = [aws_s3_bucket_versioning.admin]
}

resource "aws_s3_bucket_public_access_block" "admin" {
  bucket                  = aws_s3_bucket.admin.id
  block_public_acls       = true
  block_public_policy     = true
  ignore_public_acls      = true
  restrict_public_buckets = true
}

data "aws_iam_policy_document" "admin_bucket" {
  statement {
    sid       = "CloudFrontReadsAdminApp"
    actions   = ["s3:GetObject"]
    resources = ["${aws_s3_bucket.admin.arn}/admin/*"]
    principals {
      type        = "Service"
      identifiers = ["cloudfront.amazonaws.com"]
    }
    condition {
      test     = "StringEquals"
      variable = "AWS:SourceArn"
      values   = [aws_cloudfront_distribution.qr.arn]
    }
  }
  statement {
    sid       = "DenyInsecureTransport"
    effect    = "Deny"
    actions   = ["s3:*"]
    resources = [aws_s3_bucket.admin.arn, "${aws_s3_bucket.admin.arn}/*"]
    principals {
      type        = "*"
      identifiers = ["*"]
    }
    condition {
      test     = "Bool"
      variable = "aws:SecureTransport"
      values   = ["false"]
    }
  }
}

resource "aws_s3_bucket_policy" "admin" {
  bucket     = aws_s3_bucket.admin.id
  policy     = data.aws_iam_policy_document.admin_bucket.json
  depends_on = [aws_s3_bucket_public_access_block.admin]
}

# ---------- S3: rendered QR images ----------
# codes/<slug>/<version>.svg|png. Private; the admin app gets short-lived presigned links.

resource "aws_s3_bucket" "assets" {
  bucket_prefix = "${local.name}-assets-"
}

resource "aws_s3_bucket_public_access_block" "assets" {
  bucket                  = aws_s3_bucket.assets.id
  block_public_acls       = true
  block_public_policy     = true
  ignore_public_acls      = true
  restrict_public_buckets = true
}

data "aws_iam_policy_document" "assets_bucket" {
  statement {
    sid       = "DenyInsecureTransport"
    effect    = "Deny"
    actions   = ["s3:*"]
    resources = [aws_s3_bucket.assets.arn, "${aws_s3_bucket.assets.arn}/*"]
    principals {
      type        = "*"
      identifiers = ["*"]
    }
    condition {
      test     = "Bool"
      variable = "aws:SecureTransport"
      values   = ["false"]
    }
  }
}

resource "aws_s3_bucket_policy" "assets" {
  bucket     = aws_s3_bucket.assets.id
  policy     = data.aws_iam_policy_document.assets_bucket.json
  depends_on = [aws_s3_bucket_public_access_block.assets]
}
