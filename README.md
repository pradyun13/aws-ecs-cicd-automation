# Automated CI/CD Pipeline for Containerized Applications

Automated container deployment pipeline using **GitHub, AWS CodePipeline, CodeBuild, Docker, Amazon ECR and ECS**.

Every `git push` to `main` builds a Docker image, pushes it to Amazon ECR tagged with the commit SHA, and rolls it out to an ECS Fargate service behind an Application Load Balancer, with no manual steps.

> **Note:** Replace placeholders (`<ACCOUNT_ID>`, `<REGION>`, ARNs) with your own values. Where a section says what was implemented, make sure it matches your build.

![Architecture](architecture/architecture-diagram.png)

---

## Table of Contents

1. [Pipeline Workflow](#1-pipeline-workflow)
2. [AWS Services](#2-aws-services)
3. [Repository Structure](#3-repository-structure)
4. [The Application and Dockerfile](#4-the-application-and-dockerfile)
5. [CodeBuild: buildspec.yml](#5-codebuild-buildspecyml)
6. [ECS Task Definition](#6-ecs-task-definition)
7. [Setup Guide](#7-setup-guide)
8. [Deployment Strategies](#8-deployment-strategies)
9. [Security](#9-security)
10. [Troubleshooting](#10-troubleshooting)
11. [Cost Considerations](#11-cost-considerations)
12. [Cleanup](#12-cleanup)

---

## 1. Pipeline Workflow

```
Developer
    |  git push
    v
GitHub Repository
    |  (CodeStar connection triggers pipeline)
    v
AWS CodePipeline
    |  Source artifact
    v
AWS CodeBuild
    |  docker build + test
    v
Docker Image Build
    |  docker push :<commit-sha>
    v
Amazon ECR
    |  imagedefinitions.json
    v
Amazon ECS (Fargate)       <- new task definition revision, rolling update
    |  tasks register in target group
    v
Application Load Balancer
    |
    v
Live Application
```

| Stage | What happens |
|---|---|
| **Source** | CodePipeline pulls the latest commit from GitHub through an AWS CodeStar connection |
| **Build** | CodeBuild logs in to ECR, builds the image, tags it with the 7-character commit SHA, pushes it, and writes `imagedefinitions.json` |
| **Deploy** | The ECS deploy action registers a new task definition revision with the new image and updates the service |
| **Runtime** | ECS starts new tasks, the ALB health-checks them, then old tasks are drained. If new tasks keep failing, the circuit breaker rolls back |

---

## 2. AWS Services

| Service | Role |
|---|---|
| **GitHub** | Source control, pipeline trigger |
| **CodePipeline** | Orchestrates Source → Build → Deploy |
| **CodeBuild** | Builds and pushes the Docker image |
| **Amazon ECR** | Private image registry (commit-SHA tags, scan on push, lifecycle policy) |
| **Amazon ECS on Fargate** | Runs containers without managing servers |
| **Application Load Balancer** | Public entry point, health checks, distributes traffic across tasks |
| **IAM** | Separate roles for pipeline, build, task execution and application |
| **CloudWatch Logs** | Build logs and container logs |
| **S3** | CodePipeline artifact store |

---

## 3. Repository Structure

```
aws-ecs-cicd-automation/
├── README.md
├── application/          # Flask app, requirements, Dockerfile
├── docker/               # docker-compose for local testing
├── cicd/                 # buildspec.yml, appspec.yml (blue/green variant)
├── ecs/                  # task definition, service + ECR configuration
├── infrastructure/       # IAM roles, ALB configuration
├── scripts/              # build.sh, deploy.sh (manual equivalents of the pipeline)
├── architecture/         # architecture diagram
├── screenshots/          # evidence of a successful run
└── troubleshooting/      # deployment failure runbook
```

---

## 4. The Application and Dockerfile

`application/app.py` is a small Flask API with two endpoints:

| Endpoint | Purpose |
|---|---|
| `/` | Returns version (commit SHA), environment and container hostname, so you can see each deployment and load balancing |
| `/health` | Used by the ALB target group and container health check |

`application/Dockerfile` demonstrates production practices:

- **Multi-stage build**: dependencies are installed in a builder stage; the final image stays small
- **Slim base image** (`python:3.12-slim`)
- **Non-root user** (`appuser`, UID 1000)
- **gunicorn** instead of the Flask dev server
- **`HEALTHCHECK`** instruction
- **Build argument** `APP_VERSION` set to the commit SHA by CodeBuild
- Logs to stdout/stderr, which the `awslogs` driver sends to CloudWatch

Run locally:

```bash
docker compose -f docker/docker-compose.yml up --build
curl http://localhost:8080/health
```

---

## 5. CodeBuild: `buildspec.yml`

See [`cicd/buildspec.yml`](cicd/buildspec.yml). It covers:

| Requirement | Implementation |
|---|---|
| **Authenticates with ECR** | `aws ecr get-login-password \| docker login --password-stdin` in `pre_build` |
| **Builds the Docker image** | `docker build ./application` in `build` |
| **Tags the image** | Commit SHA (`CODEBUILD_RESOLVED_SOURCE_VERSION`, first 7 chars) plus `latest` |
| **Pushes to ECR** | `docker push` in `post_build` |
| **Generates deployment artifacts** | `imagedefinitions.json` (`[{"name":"app","imageUri":"..."}]`) |

CodeBuild project settings that matter: **Privileged mode ON** (needed for Docker), environment variables `AWS_ACCOUNT_ID`, `AWS_DEFAULT_REGION`, `ECR_REPO_NAME`, `CONTAINER_NAME`, and **Buildspec name** `cicd/buildspec.yml`.

---

## 6. ECS Task Definition

See [`ecs/task-definition.json`](ecs/task-definition.json) and [`ecs/service-configuration.md`](ecs/service-configuration.md).

| Item | Value |
|---|---|
| Container image | `<ACCOUNT_ID>.dkr.ecr.<REGION>.amazonaws.com/ecs-cicd-demo:<commit-sha>` |
| CPU / memory | 256 (0.25 vCPU) / 512 MiB on Fargate |
| Port mapping | Container port `5000/tcp` |
| Environment variables | `APP_ENV=production`, `PORT=5000` (use `secrets` for sensitive values) |
| Task execution role | `ecsTaskExecutionRole`: lets ECS pull from ECR and write logs |
| Task role | `ecsTaskRole`: the app's own AWS permissions (least privilege) |
| Logging | `awslogs` driver → `/ecs/ecs-cicd-demo` in CloudWatch |
| Health check | `curl -fs http://localhost:5000/health` |
| Network mode | `awsvpc` (each task gets its own ENI and security group) |

---

## 7. Setup Guide

1. **Network:** VPC with two public subnets (ALB) and two private subnets (tasks) with NAT or VPC endpoints. See the networking notes in [`infrastructure/alb-configuration.md`](infrastructure/alb-configuration.md).
2. **ECR:** create the repository ([`ecs/ecr-configuration.md`](ecs/ecr-configuration.md)).
3. **IAM:** create the roles ([`infrastructure/iam-roles.md`](infrastructure/iam-roles.md)).
4. **CloudWatch:** `aws logs create-log-group --log-group-name /ecs/ecs-cicd-demo`.
5. **ALB:** security groups, target group (type **ip**, port 5000, `/health`), listener ([`infrastructure/alb-configuration.md`](infrastructure/alb-configuration.md)).
6. **ECS:** cluster, first task definition revision, service with ALB and circuit breaker ([`ecs/service-configuration.md`](ecs/service-configuration.md)). The service needs an initial image in ECR, so run `scripts/build.sh` once.
7. **CodeBuild:** project with privileged mode, env vars and buildspec path.
8. **GitHub connection:** Developer Tools → Connections → GitHub, complete the handshake.
9. **CodePipeline:** Source (GitHub, `main`) → Build (CodeBuild) → Deploy (Amazon ECS, input artifact `BuildArtifact`, `imagedefinitions.json`).
10. **Test:** push a change to `app.py`, watch the pipeline, then `curl http://<ALB_DNS>/` and check that `version` equals the new commit SHA.

Manual equivalents (useful for debugging): `scripts/build.sh` and `scripts/deploy.sh`.

---

## 8. Deployment Strategies

| Strategy | Used here | How |
|---|---|---|
| **ECS rolling update** | **Yes (default)** | CodePipeline "Amazon ECS" deploy action + `imagedefinitions.json`; `minimumHealthyPercent=100`, `maximumPercent=200`, circuit breaker with rollback |
| **Blue/green with CodeDeploy** | Optional variant | Service deployment controller `CODE_DEPLOY`, two target groups, `cicd/appspec.yml` + `ecs/task-definition.json` in the artifact |

`appspec.yml` is only needed for the blue/green variant; the rolling update path does not use it.

---

## 9. Security

- No long-lived AWS keys; every component uses an IAM role
- Least-privilege policies per role; `iam:PassRole` restricted to the task roles
- Tasks in private subnets; `ecs-tasks-sg` accepts traffic **only from `alb-sg`**
- ECR: scan on push, immutable commit-SHA tags, lifecycle policy
- Container runs as a non-root user
- Secrets via Secrets Manager / SSM referenced in the task definition `secrets` block, never committed
- Add HTTPS (ACM certificate on the ALB) for production

---

## 10. Troubleshooting

Full runbook: [`troubleshooting/deployment-failures.md`](troubleshooting/deployment-failures.md)

| Problem | Where to look |
|---|---|
| ECR authentication failure | CodeBuild role: `ecr:GetAuthorizationToken` on `*`, push actions on the repo |
| CodeBuild failure | Phase details, buildspec path, Docker privileged mode, YAML syntax |
| ECS tasks stopping | `describe-tasks` stopped reason, container exit code, CloudWatch logs |
| Image deployment failure | Image URI and tag exist in ECR, container name matches `imagedefinitions.json`, `iam:PassRole` |
| Application inaccessible | ALB target health, `ecs-tasks-sg` allows 5000 from `alb-sg`, target group type `ip` |

---

## 11. Cost Considerations

Approximate **us-east-1** prices; verify with the [AWS Pricing Calculator](https://calculator.aws/).

| Resource | Approx. monthly |
|---|---|
| Fargate, 2 tasks × 0.25 vCPU / 0.5 GB | ~$18 |
| Application Load Balancer | ~$16–20 + LCU usage |
| NAT Gateway (if tasks are private) | ~$33 + data. Use VPC endpoints or public subnets in dev to avoid it |
| CodePipeline | 1 active V1 pipeline per account is free tier eligible; otherwise ~$1 |
| CodeBuild | Pay per build minute; small builds cost cents |
| ECR | ~$0.10/GB-month. The lifecycle policy limits growth |
| CloudWatch Logs | Ingestion + storage; set retention |

To save money: scale the service to 0 or delete the ALB/NAT when not demoing.

---

## 12. Cleanup

Delete in this order:

1. CodePipeline pipeline and its S3 artifact bucket (empty it first)
2. CodeBuild project
3. ECS service (set desired count to 0, then delete), then the cluster
4. Deregister task definition revisions
5. ALB listener → ALB → target group
6. ECR repository (`aws ecr delete-repository --repository-name ecs-cicd-demo --force`)
7. CloudWatch log groups (`/ecs/ecs-cicd-demo`, `/aws/codebuild/*`)
8. IAM roles and policies
9. Security groups, then NAT Gateway (release its Elastic IP), subnets, VPC
10. GitHub CodeStar connection

Check **Billing → Cost Explorer** the next day to confirm nothing is still running.

## License

MIT
