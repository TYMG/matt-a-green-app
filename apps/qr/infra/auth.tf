# ---------- Cognito: the generator's login (just Matt) ----------
# Password + Google Authenticator (TOTP), MFA required for everyone. No self sign-up: the only
# account is made once with scripts/create-admin.sh. First sign-in at /admin forces a new
# password and then the authenticator setup.
#
# Tier: Lite (10,000 monthly active users free; TOTP MFA included). Set cognito_plus_tier = true
# for threat protection (blocks sign-ins with leaked passwords or risky patterns); Plus has no free
# tier, roughly $0.02 per active user per month, so about $0.24 a year for one user.

resource "aws_cognito_user_pool" "admin" {
  name                = "${local.name}-admin"
  user_pool_tier      = var.cognito_plus_tier ? "PLUS" : "LITE"
  deletion_protection = "ACTIVE"

  username_attributes      = ["email"]
  auto_verified_attributes = ["email"]
  username_configuration {
    case_sensitive = false
  }

  mfa_configuration = "ON"
  software_token_mfa_configuration {
    enabled = true
  }

  password_policy {
    minimum_length                   = 14
    require_lowercase                = true
    require_uppercase                = true
    require_numbers                  = true
    require_symbols                  = true
    temporary_password_validity_days = 3
  }

  admin_create_user_config {
    allow_admin_create_user_only = true # self sign-up off
    invite_message_template {
      email_subject = "Your qr.mattagreen.com admin account"
      email_message = "Sign in at ${local.qr_url}/admin with {username} and this temporary password: {####} . You'll choose a new password and set up Google Authenticator. The temporary password expires in 3 days."
      sms_message   = "qr.mattagreen.com admin: {username} / {####}"
    }
  }

  account_recovery_setting {
    recovery_mechanism {
      name     = "verified_email"
      priority = 1
    }
  }

  email_configuration {
    email_sending_account = "COGNITO_DEFAULT" # free; ~50 emails/day is plenty for one admin
  }

  dynamic "user_pool_add_ons" {
    for_each = var.cognito_plus_tier ? [1] : []
    content {
      advanced_security_mode = "ENFORCED"
    }
  }
}

# Public client for the browser app (no client secret: a browser can't keep one).
resource "aws_cognito_user_pool_client" "admin" {
  name         = "${local.name}-admin-web"
  user_pool_id = aws_cognito_user_pool.admin.id

  generate_secret = false
  # SRP: the password itself never leaves the browser. Refresh keeps a session going.
  explicit_auth_flows           = ["ALLOW_USER_SRP_AUTH", "ALLOW_REFRESH_TOKEN_AUTH"]
  prevent_user_existence_errors = "ENABLED"
  enable_token_revocation       = true

  # Time allowed between sign-in steps (new password, authenticator setup): 15 minutes, the max.
  auth_session_validity = 15

  access_token_validity  = 60
  id_token_validity      = 60
  refresh_token_validity = 12
  token_validity_units {
    access_token  = "minutes"
    id_token      = "minutes"
    refresh_token = "hours"
  }

  # The browser can read the email but change nothing: no attribute writes from the app (an
  # email change would also be a way to move the account's recovery address). After the apply,
  # check (read-only) that Cognito stored it as empty and didn't fall back to "all standard
  # attributes": aws cognito-idp describe-user-pool-client ... --query UserPoolClient.WriteAttributes
  read_attributes  = ["email", "email_verified"]
  write_attributes = []
}
