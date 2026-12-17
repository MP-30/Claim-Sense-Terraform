data "aws_ecr_image" "app" {
  repository_name = module.foundation.repository_name
  image_tag       = var.image_tag
}

data "aws_ecr_image" "worker" {
  repository_name = module.foundation.repository_name
  image_tag       = var.worker_image_tag
}

locals {
  db_secret = aws_db_instance.app.master_user_secret[0].secret_arn
  database_environment = {
    PGSSLMODE     = "require"
    POSTGRES_HOST = aws_db_instance.app.address
    POSTGRES_PORT = tostring(aws_db_instance.app.port)
    POSTGRES_USER = aws_db_instance.app.username
    POSTGRES_DB   = aws_db_instance.app.db_name
  }
  portal_environment = {
    CLAIMS_AUTH_REQUIRED    = "true"
    COGNITO_CLIENT_ID       = aws_cognito_user_pool_client.portal.id
    COGNITO_ISSUER          = "https://${aws_cognito_user_pool.portal.endpoint}"
    CLAIMS_DOCUMENTS_BUCKET = module.foundation.documents_bucket
    AWS_DEFAULT_REGION      = var.aws_region
  }
}

resource "aws_security_group" "worker" {
  name_prefix = "${var.app_name}-worker-"
  vpc_id      = local.vpc_id
  egress {
    protocol    = "-1"
    from_port   = 0
    to_port     = 0
    cidr_blocks = ["0.0.0.0/0"]
  }
}

resource "aws_security_group" "database" {
  name_prefix = "${var.app_name}-db-"
  vpc_id      = local.vpc_id
  ingress {
    protocol        = "tcp"
    from_port       = 5432
    to_port         = 5432
    security_groups = [aws_security_group.app.id, aws_security_group.worker.id]
  }
}

resource "aws_db_subnet_group" "app" {
  name       = var.app_name
  subnet_ids = local.private_subnet_ids
}

resource "aws_db_instance" "app" {
  identifier                  = var.app_name
  engine                      = "postgres"
  engine_version              = "18"
  instance_class              = "db.t4g.micro"
  allocated_storage           = 20
  storage_encrypted           = true
  db_name                     = "claimsense"
  username                    = "claimsense"
  manage_master_user_password = true
  db_subnet_group_name        = aws_db_subnet_group.app.name
  vpc_security_group_ids      = [aws_security_group.database.id]
  publicly_accessible         = false
  backup_retention_period     = 7
  final_snapshot_identifier   = "${var.app_name}-final"
}
