# Application Load Balancer Configuration

## Security groups

| Group | Inbound | Outbound |
|---|---|---|
| `alb-sg` | TCP 80 (and 443 if HTTPS) from `0.0.0.0/0` | TCP 5000 to `ecs-tasks-sg` |
| `ecs-tasks-sg` | TCP 5000 **from `alb-sg` only** | All (ECR, CloudWatch via NAT / VPC endpoints) |

## Load balancer

| Setting | Value |
|---|---|
| Name | `ecs-cicd-alb` |
| Scheme | Internet-facing |
| Subnets | Two public subnets in different AZs |
| Security group | `alb-sg` |
| Listener | HTTP :80 -> forward to `ecs-tg` (add HTTPS :443 with an ACM certificate for production) |

## Target group

| Setting | Value | Note |
|---|---|---|
| Name | `ecs-tg` | |
| Target type | **IP** | Required for Fargate / `awsvpc` mode |
| Protocol : Port | HTTP : 5000 | Must match the container port |
| Health check path | `/health` | |
| Success codes | `200` | |
| Interval / timeout | 15 s / 5 s | |
| Healthy / unhealthy threshold | 2 / 3 | |
| Deregistration delay | 30 s | Faster rolling deployments |

```bash
aws elbv2 create-target-group --name ecs-tg --protocol HTTP --port 5000 \
  --vpc-id $VPC_ID --target-type ip \
  --health-check-path /health --health-check-interval-seconds 15 \
  --healthy-threshold-count 2 --unhealthy-threshold-count 3
```

## Verify

```bash
aws elbv2 describe-target-health --target-group-arn <TG_ARN>
curl -i http://<ALB_DNS_NAME>/health
curl -s http://<ALB_DNS_NAME>/ | jq .     # "container" changes between requests when 2+ tasks run
```

## Notes

- ECS registers and deregisters task IPs in the target group automatically, so do not register targets manually.
- Set the service's *health check grace period* (60 s) so slow-starting tasks are not killed.
- Enable ALB access logs to S3 for 5xx investigations.
