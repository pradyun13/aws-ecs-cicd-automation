#!/usr/bin/env bash
# build.sh - Build and push the image manually (mirrors what cicd/buildspec.yml does).
# Usage: AWS_REGION=us-east-1 ./scripts/build.sh [tag]
set -euo pipefail

AWS_REGION="${AWS_REGION:-us-east-1}"
ECR_REPO_NAME="${ECR_REPO_NAME:-ecs-cicd-demo}"
ACCOUNT_ID="$(aws sts get-caller-identity --query Account --output text)"
REGISTRY="${ACCOUNT_ID}.dkr.ecr.${AWS_REGION}.amazonaws.com"
TAG="${1:-$(git rev-parse --short=7 HEAD 2>/dev/null || date +%Y%m%d%H%M%S)}"
IMAGE_URI="${REGISTRY}/${ECR_REPO_NAME}:${TAG}"

echo "==> Logging in to ECR (${REGISTRY})"
aws ecr get-login-password --region "$AWS_REGION" | docker login --username AWS --password-stdin "$REGISTRY"

echo "==> Building ${IMAGE_URI}"
docker build -t "$IMAGE_URI" ./application

echo "==> Pushing ${IMAGE_URI}"
docker push "$IMAGE_URI"

echo "$IMAGE_URI" > .last-image-uri
echo "==> Done. Image URI saved to .last-image-uri"
