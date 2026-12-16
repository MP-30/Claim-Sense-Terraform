resource "aws_iam_role_policy" "database" {
  name = "read-database-secret"
  role = aws_iam_role.execution.name
  policy = jsonencode({
    Version = "2012-10-17"
    Statement = [{
      Effect   = "Allow"
      Action   = ["secretsmanager:GetSecretValue"]
      Resource = local.db_secret
    }]
  })
}

resource "aws_iam_role" "task" {
  name                 = "${var.app_name}-task"
  assume_role_policy   = aws_iam_role.execution.assume_role_policy
  permissions_boundary = var.runtime_permissions_boundary_arn
}

resource "aws_iam_role_policy" "documents" {
  name = "claim-pdfs"
  role = aws_iam_role.task.name
  policy = jsonencode({
    Version = "2012-10-17"
    Statement = [{
      Effect   = "Allow"
      Action   = ["s3:GetObject", "s3:PutObject"]
      Resource = "${module.foundation.documents_bucket_arn}/uploads/*"
      }, {
      Effect   = "Allow"
      Action   = "s3:ListBucket"
      Resource = module.foundation.documents_bucket_arn
      Condition = {
        StringLike = { "s3:prefix" = "uploads/*" }
      }
    }]
  })
}

