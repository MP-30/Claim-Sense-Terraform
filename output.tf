output "ecr_repository_url" {
  value = module.foundation.ecr_repository_url
}

output "cluster_name" {
  value = module.foundation.cluster_name
}

output "service_name" {
  value = aws_ecs_service.app.name
}

output "ecs_task_definition_arn" {
  value = aws_ecs_task_definition.app.arn
}

output "worker_image_uri" {
  value = aws_lambda_function.worker.image_uri
}

output "aws_region" {
  value = var.aws_region
}

output "staging_network" {
  value = var.create_staging_network ? module.staging_network[0] : null
}

output "log_group" {
  value = module.foundation.log_group
}

output "documents_bucket" {
  value = module.foundation.documents_bucket
}
