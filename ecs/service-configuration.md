# ECS Service Configuration

## Task definition explained (`task-definition.json`)

| Field | Value | Why |
|---|---|---|
| `family` | `ecs-cicd-demo` | Each registration creates a new revision (`ecs-cicd-demo:N`) |
| `requiresCompatibilities` | `FARGATE` | Serverless containers, no EC2 to manage |
| `networkMode` | `awsvpc` | Required for Fargate; each task gets its own ENI and security group |
| `cpu` / `memory` | `256` (0.25 vCPU) / `512` MiB | Smallest valid Fargate combination, enough for the demo. Memory must be a valid pair for the CPU value |
| `image` | `<IMAGE_URI>` | Placeholder replaced by the pipeline with `ACCOUNT.dkr.ecr.REGION.amazonaws.com/ecs-cicd-demo:<sha>` |
| `portMappings` | `5000/tcp` | Must match the app port, the target group port and the security group rule |
| `environment` | `APP_ENV`, `PORT` | Non-secret config. Use `secrets` (Secrets Manager / SSM) for sensitive values |
| `executionRoleArn` | `ecsTaskExecutionRole` | Used **by ECS itself** to pull from ECR and write logs |
| `taskRoleArn` | `ecsTaskRole` | Used **by your application code** for AWS API calls (least privilege) |
| `logConfiguration` | `awslogs` -> `/ecs/ecs-cicd-demo` | Container stdout/stderr to CloudWatch Logs |
| `healthCheck` | `curl /health` | ECS marks the task unhealthy and replaces it if it fails |

Create the log group first (the `awslogs` driver does not create it unless `awslogs-create-group=true`):

```bash
aws logs create-log-group --log-group-name /ecs/ecs-cicd-demo
aws logs put-retention-policy --log-group-name /ecs/ecs-cicd-demo --retention-in-days 14
```

## Cluster and service

| Setting | Value |
|---|---|
| Cluster | `ecs-cicd-cluster` (Fargate) |
| Service name | `ecs-cicd-service` |
| Launch type | Fargate |
| Desired count | 2 |
| Deployment controller | ECS (rolling update) |
| Min healthy / max percent | 100 / 200 |
| Deployment circuit breaker | Enabled with rollback |
| Subnets | Private subnets (with NAT or VPC endpoints) or public with `assignPublicIp=ENABLED` |
| Security group | `ecs-tasks-sg`: inbound TCP 5000 **from `alb-sg` only** |
| Load balancer | ALB, target group `ecs-tg` (target type **ip**), container `app:5000` |
| Health check grace period | 60 s |

```bash
aws ecs register-task-definition --cli-input-json file://ecs/task-definition.json   # after replacing placeholders

aws ecs create-service \
  --cluster ecs-cicd-cluster --service-name ecs-cicd-service \
  --task-definition ecs-cicd-demo --desired-count 2 --launch-type FARGATE \
  --network-configuration "awsvpcConfiguration={subnets=[subnet-aaa,subnet-bbb],securityGroups=[sg-xxx],assignPublicIp=DISABLED}" \
  --load-balancers "targetGroupArn=<TG_ARN>,containerName=app,containerPort=5000" \
  --deployment-configuration "deploymentCircuitBreaker={enable=true,rollback=true},minimumHealthyPercent=100,maximumPercent=200" \
  --health-check-grace-period-seconds 60
```

## How a deployment happens

1. CodePipeline's ECS deploy action reads `imagedefinitions.json`.
2. It registers a **new task definition revision** with the new image URI.
3. ECS starts new tasks, waits for ALB health checks to pass, then drains and stops the old tasks.
4. If new tasks keep failing, the circuit breaker rolls back to the last good revision.

## Useful commands

```bash
aws ecs describe-services --cluster ecs-cicd-cluster --services ecs-cicd-service --query 'services[0].events[:5]'
aws ecs list-tasks --cluster ecs-cicd-cluster --service-name ecs-cicd-service --desired-status STOPPED
aws ecs describe-tasks --cluster ecs-cicd-cluster --tasks <task-id> --query 'tasks[0].{reason:stoppedReason,containers:containers[].reason}'
aws logs tail /ecs/ecs-cicd-demo --follow
```
