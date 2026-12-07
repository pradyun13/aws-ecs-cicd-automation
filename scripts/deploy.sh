#!/usr/bin/env bash
# deploy.sh - Manual deployment of an image to ECS (what the pipeline's deploy stage does).
# Usage: ./scripts/deploy.sh [image-uri]     (defaults to the value saved by build.sh)
set -euo pipefail

AWS_REGION="${AWS_REGION:-us-east-1}"
CLUSTER="${CLUSTER:-ecs-cicd-cluster}"
SERVICE="${SERVICE:-ecs-cicd-service}"
FAMILY="${FAMILY:-ecs-cicd-demo}"
IMAGE_URI="${1:-$(cat .last-image-uri)}"

command -v jq >/dev/null || { echo "jq is required" >&2; exit 1; }

echo "==> Fetching current task definition for family ${FAMILY}"
aws ecs describe-task-definition --task-definition "$FAMILY" --region "$AWS_REGION" \
  --query taskDefinition > /tmp/current-taskdef.json

echo "==> Registering new revision with image ${IMAGE_URI}"
jq --arg IMG "$IMAGE_URI" '
  .containerDefinitions[0].image = $IMG
  | del(.taskDefinitionArn, .revision, .status, .requiresAttributes, .compatibilities, .registeredAt, .registeredBy)
' /tmp/current-taskdef.json > /tmp/new-taskdef.json

NEW_ARN="$(aws ecs register-task-definition --region "$AWS_REGION" \
  --cli-input-json file:///tmp/new-taskdef.json \
  --query taskDefinition.taskDefinitionArn --output text)"
echo "    Registered ${NEW_ARN}"

echo "==> Updating service ${SERVICE}"
aws ecs update-service --region "$AWS_REGION" --cluster "$CLUSTER" --service "$SERVICE" \
  --task-definition "$NEW_ARN" >/dev/null

echo "==> Waiting for the service to become stable"
aws ecs wait services-stable --region "$AWS_REGION" --cluster "$CLUSTER" --services "$SERVICE"
echo "==> Deployment complete: ${IMAGE_URI}"
