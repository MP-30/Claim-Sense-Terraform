resource "aws_cognito_user_pool" "portal" {
  name = var.app_name

  admin_create_user_config {
    allow_admin_create_user_only = true
  }

  password_policy {
    minimum_length    = 12
    require_uppercase = true
    require_lowercase = true
    require_numbers   = true
    require_symbols   = true
  }
}

resource "aws_cognito_user_pool_client" "portal" {
  name                          = "${var.app_name}-portal"
  user_pool_id                  = aws_cognito_user_pool.portal.id
  generate_secret               = false
  explicit_auth_flows           = ["ALLOW_USER_PASSWORD_AUTH"]
  prevent_user_existence_errors = "ENABLED"
  access_token_validity         = 30

  token_validity_units {
    access_token = "minutes"
  }
}

output "cognito_user_pool_id" {
  value = aws_cognito_user_pool.portal.id
}

output "cognito_client_id" {
  value = aws_cognito_user_pool_client.portal.id
}
