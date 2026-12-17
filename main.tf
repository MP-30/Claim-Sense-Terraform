terraform {
  required_version = ">= 1.10"
  required_providers {
    aws = {
      source  = "hashicorp/aws"
      version = "~> 5.0"
    }
  }
}

provider "aws" {
  region = var.aws_region
}

data "aws_caller_identity" "me" {}

locals {
  vpc_id             = var.create_staging_network ? module.staging_network[0].vpc_id : var.vpc_id
  private_subnet_ids = var.create_staging_network ? toset(module.staging_network[0].private_subnet_ids) : var.private_subnet_ids
  public_subnet_ids  = var.create_staging_network ? toset(module.staging_network[0].public_subnet_ids) : var.public_subnet_ids

  openai_param_arn = "arn:aws:ssm:${var.aws_region}:${data.aws_caller_identity.me.account_id}:parameter${var.openai_param_name}"
  image            = "${module.foundation.ecr_repository_url}@${data.aws_ecr_image.app.image_digest}"
  log_options = {
    "awslogs-group"  = module.foundation.log_group
    "awslogs-region" = var.aws_region
  }
}

module "staging_network" {
  count  = var.create_staging_network ? 1 : 0
  source = "./modules/staging-network"
}

module "foundation" {
  source                   = "./modules/foundation"
  app_name                 = var.app_name
  ecr_force_delete         = false
  ecr_image_tag_mutability = "IMMUTABLE"
}

# ---------------------------------------------------------------- IAM
data "aws_iam_policy_document" "ecs_tasks_assume" {
  statement {
    actions = ["sts:AssumeRole"]
    principals {
      type        = "Service"
      identifiers = ["ecs-tasks.amazonaws.com"]
    }
  }
}

resource "aws_iam_role" "execution" {
  name                 = "${var.app_name}-execution-role"
  assume_role_policy   = data.aws_iam_policy_document.ecs_tasks_assume.json
  permissions_boundary = var.runtime_permissions_boundary_arn
}

resource "aws_iam_role_policy_attachment" "execution" {
  role       = aws_iam_role.execution.name
  policy_arn = "arn:aws:iam::aws:policy/service-role/AmazonECSTaskExecutionRolePolicy"
}

# The key never appears in Terraform state or in the task definition: ECS injects it at start-up.
resource "aws_iam_role_policy" "read_openai_key" {
  name = "${var.app_name}-read-openai-key"
  role = aws_iam_role.execution.id
  policy = jsonencode({
    Version = "2012-10-17"
    Statement = [{
      Effect   = "Allow"
      Action   = ["ssm:GetParameters"]
      Resource = local.openai_param_arn
    }]
  })
}

# ---------------------------------------------------------------- network access
resource "aws_security_group" "app" {
  name        = "${var.app_name}-sg"
  description = "ClaimSense portal and API"
  vpc_id      = local.vpc_id

  ingress {
    description     = "Portal from the HTTPS load balancer"
    from_port       = 8501
    to_port         = 8501
    protocol        = "tcp"
    security_groups = [aws_security_group.portal.id]
  }

  egress {
    description = "Outbound to OpenAI, ECR, CloudWatch"
    from_port   = 0
    to_port     = 0
    protocol    = "-1"
    cidr_blocks = ["0.0.0.0/0"]
  }
}

# ---------------------------------------------------------------- ECS
resource "aws_ecs_task_definition" "app" {
  family                   = var.app_name
  requires_compatibilities = ["FARGATE"]
  network_mode             = "awsvpc" # both containers share localhost inside the task
  cpu                      = 1024     # 1 vCPU
  memory                   = 2048     # 2 GB
  execution_role_arn       = aws_iam_role.execution.arn

  task_role_arn = aws_iam_role.task.arn

  runtime_platform {
    operating_system_family = "LINUX"
    cpu_architecture        = "X86_64"
  }

  container_definitions = jsonencode([
    {
      name         = "api"
      image        = local.image
      essential    = true
      portMappings = [{ containerPort = 8000, protocol = "tcp" }]
      environment = [for name, value in merge(local.portal_environment, local.database_environment, {
        CLAIMS_PROCESSING_QUEUE_URL = aws_sqs_queue.processing.url
      }) : { name = name, value = value }]
      secrets = [
        { name = "OPENAI_API_KEY", valueFrom = local.openai_param_arn },
        { name = "POSTGRES_PASSWORD", valueFrom = "${local.db_secret}:password::" }
      ]
      healthCheck = {
        command  = ["CMD", "python", "-c", "from urllib.request import urlopen; urlopen('http://127.0.0.1:8000/health', timeout=3).close()"]
        interval = 15, timeout = 5, retries = 3, startPeriod = 30
      }
      logConfiguration = {
        logDriver = "awslogs"
        options   = merge(local.log_options, { "awslogs-stream-prefix" = "api" })
      }
    },
    {
      name         = "ui"
      image        = local.image
      essential    = true
      command      = ["streamlit", "run", "ui/portal.py", "--server.port", "8501", "--server.address", "0.0.0.0", "--server.headless", "true"]
      environment  = [for name, value in merge(local.portal_environment, { API_URL = "http://localhost:8000" }) : { name = name, value = value }]
      portMappings = [{ containerPort = 8501, protocol = "tcp" }]
      dependsOn    = [{ containerName = "api", condition = "HEALTHY" }]
      logConfiguration = {
        logDriver = "awslogs"
        options   = merge(local.log_options, { "awslogs-stream-prefix" = "ui" })
      }
    }
  ])
}

resource "aws_ecs_service" "app" {
  name                              = var.app_name
  cluster                           = module.foundation.cluster_arn
  task_definition                   = aws_ecs_task_definition.app.arn
  desired_count                     = 1
  launch_type                       = "FARGATE"
  health_check_grace_period_seconds = 90

  deployment_circuit_breaker {
    enable   = true
    rollback = true
  }

  load_balancer {
    target_group_arn = aws_lb_target_group.portal.arn
    container_name   = "ui"
    container_port   = 8501
  }

  depends_on = [
    aws_lb_listener.portal, aws_iam_role_policy_attachment.execution,
    aws_iam_role_policy.database, aws_iam_role_policy.read_openai_key,
    aws_iam_role_policy.documents, aws_iam_role_policy.enqueue,
    aws_lambda_event_source_mapping.processing, aws_lambda_event_source_mapping.processing_dead_letter
  ]

  network_configuration {
    subnets          = local.private_subnet_ids
    security_groups  = [aws_security_group.app.id]
    assign_public_ip = false
  }
}
