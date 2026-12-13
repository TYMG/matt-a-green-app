# ---------- Admin API: API Gateway HTTP API ----------
# Every route requires a Cognito access token (JWT authorizer). API Gateway checks signature,
# issuer, expiry and client before the Lambda runs; the Lambda checks token_use and client_id
# again. Only listed routes exist: anything else is a 404 from API Gateway, no Lambda call.
#
# The browser reaches it at https://qr.mattagreen.com/api/... through CloudFront (same origin, no
# CORS). The execute-api URL also works directly, but still only with a valid token.

locals {
  api_routes = toset([
    "GET /api/codes",
    "POST /api/codes",
    "GET /api/codes/{slug}",
    "PUT /api/codes/{slug}",
    "DELETE /api/codes/{slug}", # deactivates; never deletes
    "GET /api/codes/{slug}/stats",
    "POST /api/codes/{slug}/render",
    "GET /api/codes/{slug}/renders",
  ])
}

resource "aws_apigatewayv2_api" "http" {
  name          = "${local.name}-api"
  protocol_type = "HTTP"
}

resource "aws_apigatewayv2_authorizer" "cognito" {
  api_id           = aws_apigatewayv2_api.http.id
  name             = "cognito"
  authorizer_type  = "JWT"
  identity_sources = ["$request.header.Authorization"]
  jwt_configuration {
    issuer   = "https://cognito-idp.us-east-1.amazonaws.com/${aws_cognito_user_pool.admin.id}"
    audience = [aws_cognito_user_pool_client.admin.id] # matched against client_id in access tokens
  }
}

resource "aws_apigatewayv2_integration" "api" {
  api_id                 = aws_apigatewayv2_api.http.id
  integration_type       = "AWS_PROXY"
  integration_uri        = aws_lambda_function.api.invoke_arn
  payload_format_version = "2.0"
}

resource "aws_apigatewayv2_route" "api" {
  for_each           = local.api_routes
  api_id             = aws_apigatewayv2_api.http.id
  route_key          = each.value
  target             = "integrations/${aws_apigatewayv2_integration.api.id}"
  authorization_type = "JWT"
  authorizer_id      = aws_apigatewayv2_authorizer.cognito.id
}

resource "aws_cloudwatch_log_group" "api_access" {
  name              = "/aws/apigateway/${local.name}-api"
  retention_in_days = 30
}

resource "aws_apigatewayv2_stage" "default" {
  api_id      = aws_apigatewayv2_api.http.id
  name        = "$default"
  auto_deploy = true

  # One person clicking around: low limits cap what a stolen token or a bug could cost.
  default_route_settings {
    throttling_burst_limit = 10
    throttling_rate_limit  = 5
  }

  access_log_settings {
    destination_arn = aws_cloudwatch_log_group.api_access.arn
    # No IP, no token: who (sub), what, and how it went.
    format = jsonencode({
      requestId = "$context.requestId"
      time      = "$context.requestTime"
      route     = "$context.routeKey"
      status    = "$context.status"
      sub       = "$context.authorizer.claims.sub"
      authError = "$context.authorizer.error"
      latencyMs = "$context.responseLatency"
    })
  }
}

resource "aws_lambda_permission" "apigw" {
  statement_id  = "AllowApiGateway"
  action        = "lambda:InvokeFunction"
  function_name = aws_lambda_function.api.function_name
  principal     = "apigateway.amazonaws.com"
  source_arn    = "${aws_apigatewayv2_api.http.execution_arn}/*/*"
}
