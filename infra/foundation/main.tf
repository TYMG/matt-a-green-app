# Shared mattagreen.com stack: hosted zone lookup and the certificate every app uses.
# Set up once. The site (apps/site/infra) and the QR service (apps/qr/infra) find both by
# lookup, so this stack has no outputs they depend on (the outputs below are for people).

terraform {
  required_version = ">= 1.10"
  required_providers {
    aws = { source = "hashicorp/aws", version = "~> 6.0" }
  }
  backend "s3" {
    key          = "mattagreen/foundation/terraform.tfstate"
    region       = "us-east-1"
    use_lockfile = true
    # bucket comes from ../backend.hcl (see infra/README.md)
  }
}

provider "aws" {
  region = "us-east-1" # CloudFront certificates must live in us-east-1
  default_tags {
    # The app stacks find the certificate by these tags (data "aws_acm_certificate"), so the
    # hand-made certificate from 2020 can never be picked by mistake. Don't change them.
    tags = { Project = "mattagreen", Stack = "foundation" }
  }
}

variable "domain" {
  type    = string
  default = "mattagreen.com"
}

# The hosted zone already exists (domain registered in Route 53). Reference it; never create it.
data "aws_route53_zone" "root" {
  name         = var.domain
  private_zone = false
}

# ---------- Wildcard certificate: mattagreen.com + *.mattagreen.com ----------
# A new certificate, next to the hand-made one the legacy CloudFront distribution uses. The old
# one is left alone; it is removed (with a yes) only after cutover.

resource "aws_acm_certificate" "wildcard" {
  domain_name               = var.domain
  subject_alternative_names = ["*.${var.domain}"]
  validation_method         = "DNS"
  lifecycle {
    create_before_destroy = true
  }
}

# mattagreen.com and *.mattagreen.com get the same validation CNAME from ACM, so both entries
# here write one record (keyed by domain name, which is known at plan time; the record name isn't).
# allow_overwrite: the hand-made certificate from 2020 most likely left that very CNAME in the zone
# (ACM reuses the name and value per account and domain). Taking it over keeps it valid for both.
# Destroying this stack would delete that CNAME, so the old certificate could no longer renew.
resource "aws_route53_record" "cert_validation" {
  for_each = {
    for dvo in aws_acm_certificate.wildcard.domain_validation_options : dvo.domain_name => {
      name   = dvo.resource_record_name
      type   = dvo.resource_record_type
      record = dvo.resource_record_value
    }
  }
  zone_id         = data.aws_route53_zone.root.zone_id
  name            = each.value.name
  type            = each.value.type
  records         = [each.value.record]
  ttl             = 300
  allow_overwrite = true
}

resource "aws_acm_certificate_validation" "wildcard" {
  certificate_arn         = aws_acm_certificate.wildcard.arn
  validation_record_fqdns = [for r in aws_route53_record.cert_validation : r.fqdn]
}

output "zone_id" {
  value = data.aws_route53_zone.root.zone_id
}

output "zone_name" {
  value = data.aws_route53_zone.root.name
}

output "certificate_arn" {
  description = "The validated wildcard certificate (us-east-1)."
  value       = aws_acm_certificate_validation.wildcard.certificate_arn
}
