mock_provider "aws" {
  mock_data "aws_iam_policy_document" {
    defaults = { json = "{\"Version\":\"2012-10-17\",\"Statement\":[]}" }
  }
  mock_data "aws_ecr_image" {
    defaults = { image_digest = "sha256:aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa" }
  }
}

variables {
  create_staging_network = false
  public_portal          = false
  vpc_id                 = "vpc-0123456789abcdef0"
  public_subnet_ids      = ["subnet-00000000000000001", "subnet-00000000000000002"]
  private_subnet_ids     = ["subnet-00000000000000003", "subnet-00000000000000004"]
  allowed_cidr           = "192.0.2.10/32"
  certificate_arn        = "arn:aws:acm:ap-south-1:123456789012:certificate/aaaaaaaa-bbbb-cccc-dddd-eeeeeeeeeeee"
  hosted_zone_id         = "Z123456789"
  portal_hostname        = "claims.example.org"
  image_tag              = "app-test"
  worker_image_tag       = "worker-test"
}

run "private_runtime" {
  command = plan

  assert {
    condition     = !aws_ecs_service.app.network_configuration[0].assign_public_ip && !aws_db_instance.app.publicly_accessible && aws_db_instance.app.storage_encrypted
    error_message = "The API and database must stay private and the database must be encrypted."
  }
  assert {
    condition     = aws_lb_listener.portal.protocol == "HTTPS" && aws_lb_target_group.portal.port == 8501 && local.portal_environment.CLAIMS_AUTH_REQUIRED == "true" && local.portal_cidr == var.allowed_cidr
    error_message = "Expose only the portal through HTTPS and require authentication."
  }
  assert {
    condition     = aws_lambda_event_source_mapping.processing.batch_size == 1 && aws_lambda_function.worker.vpc_config[0].subnet_ids == var.private_subnet_ids
    error_message = "The worker must process one claim at a time in the private subnets."
  }
  assert {
    condition     = aws_ecs_service.app.deployment_circuit_breaker[0].enable && aws_ecs_service.app.deployment_circuit_breaker[0].rollback
    error_message = "ECS must roll back failed rolling deployments when a completed revision exists."
  }
}

run "public_portal_requires_sign_in" {
  command = plan

  variables {
    public_portal  = true
    allowed_cidr   = null
    hosted_zone_id = null
  }

  assert {
    condition = length(aws_security_group.portal.ingress) == 1 && alltrue([
      for rule in aws_security_group.portal.ingress :
      toset(rule.cidr_blocks) == toset(["0.0.0.0/0"]) && rule.from_port == 443 && rule.to_port == 443
    ])
    error_message = "Public ingress must be limited to HTTPS on the load balancer."
  }

  assert {
    condition     = local.portal_environment.CLAIMS_AUTH_REQUIRED == "true" && aws_cognito_user_pool.portal.admin_create_user_config[0].allow_admin_create_user_only && !aws_ecs_service.app.network_configuration[0].assign_public_ip
    error_message = "The public portal must require administrator-provisioned Cognito accounts and keep ECS tasks private."
  }
}

run "external_dns" {
  command = plan

  variables {
    hosted_zone_id                   = null
    portal_hostname                  = "claims.example.org"
    runtime_permissions_boundary_arn = "arn:aws:iam::405101250590:policy/ClaimSenseRuntimeBoundary"
  }

  assert {
    condition     = length(aws_route53_record.portal) == 0 && output.portal_url == "https://claims.example.org"
    error_message = "Externally managed DNS must skip Route 53 and use the configured portal hostname."
  }
  assert {
    condition = alltrue([
      for role in [aws_iam_role.execution, aws_iam_role.task, aws_iam_role.worker] :
      role.permissions_boundary == var.runtime_permissions_boundary_arn
    ])
    error_message = "Each runtime role must use the configured permissions boundary."
  }
}
