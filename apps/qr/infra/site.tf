# ---------- One CloudFront distribution for qr.mattagreen.com ----------
#   /api/*   -> API Gateway (no caching, all viewer headers incl. Authorization)
#   /admin, /admin/* -> admin bucket (SPA rewrite in functions/admin.js, strict CSP). Exact
#               patterns, not /admin*, so a path like /admin-event never lands in the bucket.
#   /*       -> redirect Lambda function URL (no caching; edge function handles /, robots.txt and
#               junk slugs before the Lambda is ever called)
# No distribution-wide custom error responses: errors stay errors.

resource "aws_cloudfront_origin_access_control" "s3" {
  name                              = "${local.name}-s3"
  origin_access_control_origin_type = "s3"
  signing_behavior                  = "always"
  signing_protocol                  = "sigv4"
}

resource "aws_cloudfront_origin_access_control" "lambda" {
  name                              = "${local.name}-lambda"
  origin_access_control_origin_type = "lambda"
  signing_behavior                  = "always"
  signing_protocol                  = "sigv4"
}

resource "aws_cloudfront_function" "short_links" {
  name    = "${local.name}-short-links"
  runtime = "cloudfront-js-2.0"
  publish = true
  comment = "/ and bad or reserved slugs -> home; robots.txt"
  code = templatefile("${path.module}/functions/short-links.js.tftpl", {
    home_url = var.home_url
    reserved = jsonencode({ for s in local.reserved : lower(s) => true })
  })
}

resource "aws_cloudfront_function" "admin" {
  name    = "${local.name}-admin-spa"
  runtime = "cloudfront-js-2.0"
  publish = true
  comment = "/admin routes -> /admin/index.html"
  code    = file("${path.module}/functions/admin.js")
}

# What the redirect Lambda gets from the visitor: device and rough location from CloudFront's own
# headers, and the User-Agent to classify the device. Nothing else (no cookies, no query string,
# and no Host: OAC signs for the function URL's own host).
resource "aws_cloudfront_origin_request_policy" "redirect" {
  name    = "${local.name}-redirect"
  comment = "Device + geo headers for scan stats"
  cookies_config {
    cookie_behavior = "none"
  }
  headers_config {
    header_behavior = "whitelist"
    headers {
      items = [
        "User-Agent",
        "CloudFront-Viewer-Country",
        "CloudFront-Viewer-City",
        "CloudFront-Is-IOS-Viewer",
        "CloudFront-Is-Android-Viewer",
        "CloudFront-Is-Desktop-Viewer",
      ]
    }
  }
  query_strings_config {
    query_string_behavior = "none"
  }
}

resource "aws_cloudfront_distribution" "qr" {
  enabled         = true
  is_ipv6_enabled = true
  http_version    = "http2and3"
  aliases         = [local.host]
  price_class     = "PriceClass_100"
  comment         = local.host
  web_acl_id      = var.enable_waf ? aws_wafv2_web_acl.qr[0].arn : null

  origin {
    origin_id                = "admin"
    domain_name              = aws_s3_bucket.admin.bucket_regional_domain_name
    origin_access_control_id = aws_cloudfront_origin_access_control.s3.id
  }

  origin {
    origin_id   = "api"
    domain_name = replace(aws_apigatewayv2_api.http.api_endpoint, "https://", "")
    custom_origin_config {
      http_port              = 80
      https_port             = 443
      origin_protocol_policy = "https-only"
      origin_ssl_protocols   = ["TLSv1.2"]
    }
  }

  origin {
    origin_id                = "redirect"
    domain_name              = trimsuffix(replace(aws_lambda_function_url.redirect.function_url, "https://", ""), "/")
    origin_access_control_id = aws_cloudfront_origin_access_control.lambda.id
    custom_origin_config {
      http_port              = 80
      https_port             = 443
      origin_protocol_policy = "https-only"
      origin_ssl_protocols   = ["TLSv1.2"]
      origin_read_timeout    = 10
    }
  }

  # Short links: never cached, so a destination edit applies on the next scan and every scan is
  # counted.
  default_cache_behavior {
    target_origin_id           = "redirect"
    viewer_protocol_policy     = "redirect-to-https"
    allowed_methods            = ["GET", "HEAD"]
    cached_methods             = ["GET", "HEAD"]
    cache_policy_id            = data.aws_cloudfront_cache_policy.disabled.id
    origin_request_policy_id   = aws_cloudfront_origin_request_policy.redirect.id
    response_headers_policy_id = aws_cloudfront_response_headers_policy.basic.id
    function_association {
      event_type   = "viewer-request"
      function_arn = aws_cloudfront_function.short_links.arn
    }
  }

  ordered_cache_behavior {
    path_pattern               = "/api/*"
    target_origin_id           = "api"
    viewer_protocol_policy     = "https-only"
    allowed_methods            = ["GET", "HEAD", "OPTIONS", "PUT", "POST", "PATCH", "DELETE"]
    cached_methods             = ["GET", "HEAD"]
    cache_policy_id            = data.aws_cloudfront_cache_policy.disabled.id
    origin_request_policy_id   = data.aws_cloudfront_origin_request_policy.all_viewer_except_host.id
    response_headers_policy_id = aws_cloudfront_response_headers_policy.basic.id
  }

  dynamic "ordered_cache_behavior" {
    for_each = ["/admin", "/admin/*"]
    content {
      path_pattern               = ordered_cache_behavior.value
      target_origin_id           = "admin"
      viewer_protocol_policy     = "redirect-to-https"
      allowed_methods            = ["GET", "HEAD"]
      cached_methods             = ["GET", "HEAD"]
      cache_policy_id            = data.aws_cloudfront_cache_policy.optimized.id
      compress                   = true
      response_headers_policy_id = aws_cloudfront_response_headers_policy.admin.id
      function_association {
        event_type   = "viewer-request"
        function_arn = aws_cloudfront_function.admin.arn
      }
    }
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

resource "aws_route53_record" "qr" {
  for_each = toset(["A", "AAAA"])
  zone_id  = data.aws_route53_zone.root.zone_id
  name     = local.host
  type     = each.value
  alias {
    name                   = aws_cloudfront_distribution.qr.domain_name
    zone_id                = aws_cloudfront_distribution.qr.hosted_zone_id
    evaluate_target_health = false
  }
}

# ---------- Security headers ----------

# Short links and API: HTTPS only, no sniffing, no framing, no referrer leaks.
resource "aws_cloudfront_response_headers_policy" "basic" {
  name = "${local.name}-basic"

  security_headers_config {
    strict_transport_security {
      access_control_max_age_sec = 31536000
      include_subdomains         = false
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
      referrer_policy = "no-referrer"
      override        = false # the redirect sets its own
    }
  }
}

# Admin app. The browser may only:
#   - run the app's own scripts (no inline scripts, nothing from other sites);
#   - talk to this site (/api) and Cognito (sign-in);
#   - show images from this site, data:/blob: (QR previews) and the assets bucket (presigned
#     render previews);
#   - never be framed by another site.
# 'unsafe-inline' for styles only (color swatches use style attributes); it can't run code.
resource "aws_cloudfront_response_headers_policy" "admin" {
  name = "${local.name}-admin"

  security_headers_config {
    content_security_policy {
      content_security_policy = join("; ", [
        "default-src 'self'",
        "script-src 'self'",
        "style-src 'self' 'unsafe-inline'",
        "img-src 'self' data: blob: https://${aws_s3_bucket.assets.bucket}.s3.us-east-1.amazonaws.com",
        "font-src 'self'",
        "connect-src 'self' https://cognito-idp.us-east-1.amazonaws.com",
        "object-src 'none'",
        "base-uri 'self'",
        "form-action 'self'",
        "frame-ancestors 'none'",
        "upgrade-insecure-requests",
      ])
      override = true
    }
    strict_transport_security {
      access_control_max_age_sec = 31536000
      include_subdomains         = false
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
      referrer_policy = "no-referrer"
      override        = true
    }
  }

  custom_headers_config {
    items {
      header   = "Permissions-Policy"
      value    = "camera=(), microphone=(), geolocation=(), payment=(), usb=()"
      override = true
    }
    items {
      header   = "Cross-Origin-Opener-Policy"
      value    = "same-origin"
      override = true
    }
    items {
      header   = "X-Robots-Tag"
      value    = "noindex, nofollow"
      override = true
    }
  }
}
