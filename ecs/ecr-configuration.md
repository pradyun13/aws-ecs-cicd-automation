# Amazon ECR Configuration

## Create the repository

```bash
aws ecr create-repository \
  --repository-name ecs-cicd-demo \
  --image-tag-mutability IMMUTABLE \
  --image-scanning-configuration scanOnPush=true \
  --encryption-configuration encryptionType=AES256
```

| Setting | Value | Reason |
|---|---|---|
| Tag immutability | Immutable | A tag like `a1b2c3d` can never be overwritten, so deployments are reproducible |
| Scan on push | Enabled | Basic vulnerability scanning of every image |
| Encryption | AES-256 (or KMS) | At rest |

> **Note:** with immutable tags, pushing `latest` a second time fails. Either keep the repo **mutable**, or push only the commit-SHA tag. This repo's `buildspec.yml` pushes both `:<sha>` and `:latest`, so use **Mutable** tags if you keep `latest`, or delete the `latest` lines from the buildspec when using Immutable.

## Lifecycle policy (control storage cost)

```json
{
  "rules": [
    {
      "rulePriority": 1,
      "description": "Keep the last 20 images",
      "selection": { "tagStatus": "any", "countType": "imageCountMoreThan", "countNumber": 20 },
      "action": { "type": "expire" }
    }
  ]
}
```

```bash
aws ecr put-lifecycle-policy --repository-name ecs-cicd-demo --lifecycle-policy-text file://lifecycle.json
```

## Manual push (for testing)

```bash
aws ecr get-login-password --region $AWS_REGION | docker login --username AWS --password-stdin $ACCOUNT_ID.dkr.ecr.$AWS_REGION.amazonaws.com
docker build -t ecs-cicd-demo ./application
docker tag ecs-cicd-demo:latest $ACCOUNT_ID.dkr.ecr.$AWS_REGION.amazonaws.com/ecs-cicd-demo:manual-test
docker push $ACCOUNT_ID.dkr.ecr.$AWS_REGION.amazonaws.com/ecs-cicd-demo:manual-test
```

## Verify

```bash
aws ecr describe-images --repository-name ecs-cicd-demo --query 'sort_by(imageDetails,&imagePushedAt)[-3:].[imageTags,imagePushedAt]'
aws ecr describe-image-scan-findings --repository-name ecs-cicd-demo --image-id imageTag=<sha>
```

## Image URI format

```
<account-id>.dkr.ecr.<region>.amazonaws.com/<repository>:<tag>
```
