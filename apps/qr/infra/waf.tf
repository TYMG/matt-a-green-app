# Optional firewall (AWS WAF) in front of qr.mattagreen.com. OFF by default (enable_waf = false).
#
# Why off: WAF costs about $5/month for the web ACL + $1/month per rule (3 here) + $0.60 per
# million requests, roughly $8/month. That's more than everything else in this stack put together,
# and the service is replacing a $63.60/year subscription. Without it, cost is capped by:
#   - the edge function, which answers /, robots.txt and junk/reserved slugs without a Lambda call;
#   - reserved concurrency on the redirect (redirect_max_concurrency, 20) and API (5) Lambdas;
#   - API Gateway stage throttling (5 req/s, burst 10) and Cognito auth on every API route.
# Turn it on (enable_waf = true) if scans are ever abused or a bill looks odd.

resource "aws_wafv2_web_acl" "qr" {
  count       = var.enable_waf ? 1 : 0
  name        = local.name
  description = "Firewall in front of ${local.host}"
  scope       = "CLOUDFRONT"

  default_action {
    allow {}
  }

  # 1. Any one address over waf_rate_limit requests in 5 minutes is blocked for a while.
  rule {
    name     = "too-many-requests"
    priority = 1
    action {
      block {}
    }
    statement {
      rate_based_statement {
        limit              = var.waf_rate_limit
        aggregate_key_type = "IP"
      }
    }
    visibility_config {
      cloudwatch_metrics_enabled = true
      metric_name                = "${local.name}-too-many-requests"
      sampled_requests_enabled   = true
    }
  }

  # 2. Addresses AWS knows for bots and attacks.
  rule {
    name     = "bad-addresses"
    priority = 2
    override_action {
      none {}
    }
    statement {
      managed_rule_group_statement {
        vendor_name = "AWS"
        name        = "AWSManagedRulesAmazonIpReputationList"
      }
    }
    visibility_config {
      cloudwatch_metrics_enabled = true
      metric_name                = "${local.name}-bad-addresses"
      sampled_requests_enabled   = true
    }
  }

  # 3. Known bad inputs (exploit payloads in paths and headers).
  rule {
    name     = "known-bad-inputs"
    priority = 3
    override_action {
      none {}
    }
    statement {
      managed_rule_group_statement {
        vendor_name = "AWS"
        name        = "AWSManagedRulesKnownBadInputsRuleSet"
      }
    }
    visibility_config {
      cloudwatch_metrics_enabled = true
      metric_name                = "${local.name}-known-bad-inputs"
      sampled_requests_enabled   = true
    }
  }

  visibility_config {
    cloudwatch_metrics_enabled = true
    metric_name                = local.name
    sampled_requests_enabled   = true
  }
}
