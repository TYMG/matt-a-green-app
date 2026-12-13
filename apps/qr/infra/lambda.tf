# ---------- Lambdas (Python 3.12, arm64) ----------
# Zips are built by apps/qr/build.sh into apps/qr/dist/ (byte-for-byte repeatable, so an unchanged
# build doesn't redeploy):
#   redirect.zip = redirect/redirect_handler.py + api/qrcore (rules only, no segno)
#   api.zip      = api/admin_api.py + api/qrcore + segno (pure Python, pip-installed by build.sh)

data "aws_iam_policy_document" "lambda_assume" {
  statement {
    actions = ["sts:AssumeRole"]
    principals {
      type        = "Service"
      identifiers = ["lambda.amazonaws.com"]
    }
  }
}

# ---------- Redirect: qr.mattagreen.com/<slug> ----------
#
# Why a function URL with CloudFront OAC (and not an API Gateway route): it's the shortest path
# (CloudFront -> Lambda, no extra hop or per-request API Gateway charge), and with auth type
# AWS_IAM only this distribution can call it: CloudFront signs every request, and the Lambda
# permissions below accept only that distribution's signature. Hitting the function URL directly
# gets 403. Cost is capped by reserved concurrency (redirect_max_concurrency).

resource "aws_iam_role" "redirect" {
  name               = "${local.name}-redirect"
  assume_role_policy = data.aws_iam_policy_document.lambda_assume.json
}

data "aws_iam_policy_document" "redirect" {
  statement {
    sid       = "ReadCodeAndCountScan"
    actions   = ["dynamodb:GetItem", "dynamodb:UpdateItem"]
    resources = [aws_dynamodb_table.codes.arn]
  }
  statement {
    sid       = "WriteScanRow"
    actions   = ["dynamodb:PutItem"]
    resources = [aws_dynamodb_table.scans.arn]
  }
  statement {
    actions   = ["logs:CreateLogStream", "logs:PutLogEvents"]
    resources = ["${aws_cloudwatch_log_group.redirect.arn}:*"]
  }
}

resource "aws_iam_role_policy" "redirect" {
  role   = aws_iam_role.redirect.id
  policy = data.aws_iam_policy_document.redirect.json
}

resource "aws_cloudwatch_log_group" "redirect" {
  name              = "/aws/lambda/${local.name}-redirect"
  retention_in_days = 30
}

resource "aws_lambda_function" "redirect" {
  function_name    = "${local.name}-redirect"
  role             = aws_iam_role.redirect.arn
  runtime          = "python3.12"
  architectures    = ["arm64"]
  handler          = "redirect_handler.handler"
  filename         = "${local.dist}/redirect.zip"
  source_code_hash = filebase64sha256("${local.dist}/redirect.zip")
  memory_size      = 256 # more memory = more CPU = faster cold starts; still pennies
  timeout          = 5

  reserved_concurrent_executions = var.redirect_max_concurrency

  environment {
    variables = {
      CODES_TABLE   = aws_dynamodb_table.codes.name
      SCANS_TABLE   = aws_dynamodb_table.scans.name
      HOME_URL      = var.home_url
      SHORT_HOST    = local.host
      SCAN_DETAIL   = var.scan_detail
      SCAN_TTL_DAYS = tostring(var.scan_retention_days)
    }
  }

  depends_on = [aws_cloudwatch_log_group.redirect, aws_iam_role_policy.redirect]
}

resource "aws_lambda_function_url" "redirect" {
  function_name      = aws_lambda_function.redirect.function_name
  authorization_type = "AWS_IAM" # only CloudFront (OAC-signed) can call it
}

# CloudFront needs both permissions to call a function URL through OAC.
resource "aws_lambda_permission" "redirect_url" {
  statement_id           = "AllowCloudFrontInvokeFunctionUrl"
  action                 = "lambda:InvokeFunctionUrl"
  function_name          = aws_lambda_function.redirect.function_name
  principal              = "cloudfront.amazonaws.com"
  source_arn             = aws_cloudfront_distribution.qr.arn
  function_url_auth_type = "AWS_IAM"
}

resource "aws_lambda_permission" "redirect_invoke" {
  statement_id  = "AllowCloudFrontInvokeFunction"
  action        = "lambda:InvokeFunction"
  function_name = aws_lambda_function.redirect.function_name
  principal     = "cloudfront.amazonaws.com"
  source_arn    = aws_cloudfront_distribution.qr.arn
}

# ---------- Admin API ----------

resource "aws_iam_role" "api" {
  name               = "${local.name}-api"
  assume_role_policy = data.aws_iam_policy_document.lambda_assume.json
}

data "aws_iam_policy_document" "api" {
  statement {
    sid = "Codes"
    # No DeleteItem: the API can't hard-delete a code even if asked to.
    actions   = ["dynamodb:GetItem", "dynamodb:PutItem", "dynamodb:UpdateItem", "dynamodb:Scan"]
    resources = [aws_dynamodb_table.codes.arn]
  }
  statement {
    sid       = "ReadScans"
    actions   = ["dynamodb:Query"]
    resources = [aws_dynamodb_table.scans.arn]
  }
  statement {
    sid       = "RenderedImages"
    actions   = ["s3:PutObject", "s3:GetObject"]
    resources = ["${aws_s3_bucket.assets.arn}/codes/*"]
  }
  statement {
    sid       = "ListRenderedImages"
    actions   = ["s3:ListBucket"]
    resources = [aws_s3_bucket.assets.arn]
    condition {
      test     = "StringLike"
      variable = "s3:prefix"
      values   = ["codes/*"]
    }
  }
  statement {
    actions   = ["logs:CreateLogStream", "logs:PutLogEvents"]
    resources = ["${aws_cloudwatch_log_group.api.arn}:*"]
  }
}

resource "aws_iam_role_policy" "api" {
  role   = aws_iam_role.api.id
  policy = data.aws_iam_policy_document.api.json
}

resource "aws_cloudwatch_log_group" "api" {
  name              = "/aws/lambda/${local.name}-api"
  retention_in_days = 30
}

resource "aws_lambda_function" "api" {
  function_name    = "${local.name}-api"
  role             = aws_iam_role.api.arn
  runtime          = "python3.12"
  architectures    = ["arm64"]
  handler          = "admin_api.handler"
  filename         = "${local.dist}/api.zip"
  source_code_hash = filebase64sha256("${local.dist}/api.zip")
  memory_size      = 512 # rendering a PNG is the heaviest thing it does
  timeout          = 15

  reserved_concurrent_executions = var.api_max_concurrency

  environment {
    variables = {
      CODES_TABLE         = aws_dynamodb_table.codes.name
      SCANS_TABLE         = aws_dynamodb_table.scans.name
      ASSETS_BUCKET       = aws_s3_bucket.assets.bucket
      USER_POOL_CLIENT_ID = aws_cognito_user_pool_client.admin.id
      SHORT_HOST          = local.host
      URL_EXPIRY_SECONDS  = "300"
    }
  }

  depends_on = [aws_cloudwatch_log_group.api, aws_iam_role_policy.api]
}
