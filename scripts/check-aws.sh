#!/usr/bin/env bash
set -euo pipefail

outputs=$("${TF:-terraform}" output -json)
region=$(jq -er '.aws_region.value' <<< "$outputs")
cluster=$(jq -er '.cluster_name.value' <<< "$outputs")
service=$(jq -er '.service_name.value' <<< "$outputs")
expected_task=$(jq -er '.ecs_task_definition_arn.value' <<< "$outputs")
worker=$(jq -er '.worker_name.value' <<< "$outputs")
expected_image=$(jq -er '.worker_image_uri.value' <<< "$outputs")
portal=$(jq -er '.portal_url.value' <<< "$outputs")

aws ecs wait services-stable --region "$region" --cluster "$cluster" --services "$service"
service_details=$(aws ecs describe-services --region "$region" --cluster "$cluster" --services "$service" --output json)
if ! jq -e --arg task "$expected_task" '.services[0] | .desiredCount > 0 and .runningCount == .desiredCount and any(.deployments[]; .status == "PRIMARY" and .rolloutState == "COMPLETED" and .taskDefinition == $task)' <<< "$service_details" > /dev/null; then
  echo 'ECS is not running the expected completed task revision. Check the service events for a rollback or failed deployment.' >&2
  exit 1
fi

worker_details=$(aws lambda get-function --region "$region" --function-name "$worker" --output json)
if ! jq -e --arg image "$expected_image" '.Configuration.State == "Active" and .Configuration.LastUpdateStatus == "Successful" and .Code.ResolvedImageUri == $image' <<< "$worker_details" > /dev/null; then
  echo 'Lambda is not active on the expected image digest.' >&2
  exit 1
fi

curl --fail --silent --show-error --retry 3 --max-time 10 "${portal%/}/_stcore/health" > /dev/null
printf 'ECS revision, Lambda image digest, and portal HTTPS health check passed for %s\n' "$portal"
