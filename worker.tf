locals {
  worker_name    = "${var.app_name}-worker"
  worker_timeout = 600
}

resource "aws_sqs_queue" "processing_dead_letter" {
  name                       = "${var.app_name}-processing-dlq"
  visibility_timeout_seconds = local.worker_timeout * 6
  message_retention_seconds  = 1209600
  sqs_managed_sse_enabled    = true
}

resource "aws_sqs_queue" "processing" {
  name                       = "${var.app_name}-processing"
  visibility_timeout_seconds = local.worker_timeout * 6
  sqs_managed_sse_enabled    = true
  redrive_policy = jsonencode({
    deadLetterTargetArn = aws_sqs_queue.processing_dead_letter.arn
    maxReceiveCount     = 3
  })
}

resource "aws_iam_role_policy" "enqueue" {
  name = "enqueue-claim-processing"
  role = aws_iam_role.task.name
  policy = jsonencode({
    Version = "2012-10-17"
    Statement = [{
      Effect   = "Allow"
      Action   = "sqs:SendMessage"
      Resource = aws_sqs_queue.processing.arn
    }]
  })
}

resource "aws_iam_role" "worker" {
  name                 = local.worker_name
  permissions_boundary = var.runtime_permissions_boundary_arn
  assume_role_policy = jsonencode({
    Version = "2012-10-17"
    Statement = [{
      Effect    = "Allow"
      Action    = "sts:AssumeRole"
      Principal = { Service = "lambda.amazonaws.com" }
    }]
  })
}

resource "aws_cloudwatch_log_group" "worker" {
  name              = "/aws/lambda/${local.worker_name}"
  retention_in_days = 7
}

resource "aws_iam_role_policy" "worker" {
  name = "claim-processing"
  role = aws_iam_role.worker.name
  policy = jsonencode({
    Version = "2012-10-17"
    Statement = [
      {
        Effect   = "Allow"
        Action   = ["sqs:ReceiveMessage", "sqs:DeleteMessage", "sqs:GetQueueAttributes"]
        Resource = [aws_sqs_queue.processing.arn, aws_sqs_queue.processing_dead_letter.arn]
      },
      {
        Effect   = "Allow"
        Action   = "s3:GetObject"
        Resource = "${module.foundation.documents_bucket_arn}/uploads/*"
      },
      {
        Effect   = "Allow"
        Action   = "s3:ListBucket"
        Resource = module.foundation.documents_bucket_arn
        Condition = {
          StringLike = { "s3:prefix" = "uploads/*" }
        }
      },
      {
        Effect   = "Allow"
        Action   = "secretsmanager:GetSecretValue"
        Resource = aws_db_instance.app.master_user_secret[0].secret_arn
      },
      {
        Effect   = "Allow"
        Action   = ["logs:CreateLogStream", "logs:PutLogEvents"]
        Resource = "${aws_cloudwatch_log_group.worker.arn}:*"
      },
      {
        Effect   = "Allow"
        Action   = "ssm:GetParameter"
        Resource = local.openai_param_arn
      }
    ]
  })
}

resource "aws_lambda_function" "worker" {
  function_name = local.worker_name
  role          = aws_iam_role.worker.arn
  package_type  = "Image"
  image_uri     = "${module.foundation.ecr_repository_url}@${data.aws_ecr_image.worker.image_digest}"
  timeout       = local.worker_timeout
  memory_size   = 1536

  vpc_config {
    subnet_ids         = local.private_subnet_ids
    security_group_ids = [aws_security_group.worker.id]
  }

  environment {
    variables = merge(local.database_environment, {
      CLAIMS_DOCUMENTS_BUCKET    = module.foundation.documents_bucket
      CLAIMS_DATABASE_SECRET_ARN = local.db_secret
      CLAIMS_PROCESSING_DLQ_ARN  = aws_sqs_queue.processing_dead_letter.arn
      CLAIMS_OPENAI_PARAMETER    = var.openai_param_name
    })
  }

  depends_on = [aws_iam_role_policy.worker, aws_iam_role_policy_attachment.worker_vpc]
}

resource "aws_iam_role_policy_attachment" "worker_vpc" {
  role       = aws_iam_role.worker.name
  policy_arn = "arn:aws:iam::aws:policy/service-role/AWSLambdaVPCAccessExecutionRole"
}

resource "aws_lambda_event_source_mapping" "processing" {
  event_source_arn = aws_sqs_queue.processing.arn
  function_name    = aws_lambda_function.worker.arn
  batch_size       = 1

  scaling_config {
    maximum_concurrency = 2
  }
}

resource "aws_lambda_event_source_mapping" "processing_dead_letter" {
  event_source_arn = aws_sqs_queue.processing_dead_letter.arn
  function_name    = aws_lambda_function.worker.arn
  batch_size       = 1
}

output "worker_name" {
  value = aws_lambda_function.worker.function_name
}

output "processing_queue_url" {
  value = aws_sqs_queue.processing.url
}
