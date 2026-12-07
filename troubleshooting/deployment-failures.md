# Deployment Failure Troubleshooting

Diagnose **stage by stage**: Source → Build → Push → Deploy → Runtime. Find the first red stage, then use the matching section.

> Each entry follows: **Symptom → Cause → How to diagnose → Fix → Prevention.**

---

## 1. ECR authentication failure

**Symptom (CodeBuild PRE_BUILD):**
```
An error occurred (AccessDeniedException) when calling the GetAuthorizationToken operation
Error: Cannot perform an interactive login from a non TTY device
denied: User ... is not authorized to perform: ecr:InitiateLayerUpload
no basic auth credentials
```

| Cause | Diagnose | Fix |
|---|---|---|
| CodeBuild role lacks `ecr:GetAuthorizationToken` | Build log of the PRE_BUILD phase; IAM policy simulator | Add it with `Resource: "*"` (cannot be resource-scoped) |
| Role lacks push actions on the repo | Failure happens at `docker push` | Add `PutImage`, `InitiateLayerUpload`, `UploadLayerPart`, `CompleteLayerUpload`, `BatchCheckLayerAvailability` for the repo ARN |
| Wrong region / account in the registry URL | Compare `$AWS_ACCOUNT_ID` / `$AWS_DEFAULT_REGION` env vars with the repo | Correct the CodeBuild environment variables |
| Old AWS CLI v1 syntax (`aws ecr get-login`) | Command not found / deprecated | Use `aws ecr get-login-password \| docker login --password-stdin` |

**Prevention:** keep `iam-roles.md` as the source of truth; test with `aws sts get-caller-identity` inside the build.

---

## 2. CodeBuild failure (buildspec / environment)

| Symptom | Cause | Fix |
|---|---|---|
| `YAML_FILE_ERROR: stat cicd/buildspec.yml: no such file` | Buildspec path not set; default is `buildspec.yml` at the repo root | Set **Buildspec name** to `cicd/buildspec.yml` in the CodeBuild project |
| `YAML_FILE_ERROR ... mapping values are not allowed` | YAML indentation or a `:` inside an unquoted command | Validate YAML; quote commands containing `:`; use `-` list items correctly |
| `Cannot connect to the Docker daemon at unix:///var/run/docker.sock` | **Privileged mode** not enabled | Enable *Privileged* in the CodeBuild environment |
| `COMMAND_EXECUTION_ERROR ... exit status 1` in BUILD | Dockerfile error | Reproduce locally: `docker build ./application`; check build context path |
| `toomanyrequests: You have reached your pull rate limit` (Docker Hub) | Anonymous pulls from shared CodeBuild IPs | Use an ECR Public / ECR pull-through cache mirror of the base image, or authenticate to Docker Hub |
| `$REPOSITORY_URI` empty → `invalid reference format` | Variable defined in a different phase/shell or env var missing | Define in the same phase or export via `env.exported-variables`; verify project env vars |
| Artifact stage: `no matching artifact paths found` | `artifacts.files` lists a file that was not generated | Check `imagedefinitions.json` is created in `post_build` at the working directory |
| Build succeeds but deploy uses old code | Pipeline not triggered / wrong branch | Check the source stage branch and CodeStar connection |

**Diagnose:** CodeBuild → Build run → *Phase details* (shows which phase failed) and the CloudWatch log `/aws/codebuild/<project>`.

---

## 3. ECS tasks stopping

Always start here:

```bash
aws ecs describe-services --cluster ecs-cicd-cluster --services ecs-cicd-service --query 'services[0].events[:10]'
aws ecs list-tasks --cluster ecs-cicd-cluster --desired-status STOPPED
aws ecs describe-tasks --cluster ecs-cicd-cluster --tasks <id> \
  --query 'tasks[0].{stopCode:stopCode,reason:stoppedReason,container:containers[0].{exit:exitCode,reason:reason}}'
aws logs tail /ecs/ecs-cicd-demo --since 30m
```

| Stopped reason | Cause | Fix |
|---|---|---|
| `Essential container in task exited` (exit 1) | App crash on start: missing env var, bad import, wrong CMD | Read CloudWatch logs; reproduce with `docker run` locally |
| Exit code `137` / `OutOfMemoryError: Container killed` | Memory limit (512 MiB) exceeded | Increase task `memory` (valid CPU/memory pair) or reduce gunicorn workers |
| `Task failed ELB health checks` | Health path/port wrong, or app slow to start | Align `/health`, port 5000, target group port; increase health check grace period |
| `Task failed container health checks` | `curl` missing in image or wrong port | Install curl in the image (done in this Dockerfile) or use a different check |
| `ResourceInitializationError: unable to pull secrets or registry auth` | Task has no route to ECR/Secrets Manager/CloudWatch | Private subnet needs NAT or VPC endpoints (`ecr.api`, `ecr.dkr`, `s3` gateway, `logs`); or public subnet with `assignPublicIp=ENABLED` |
| Logs empty / `failed to create Cloud Watch log stream` | Log group missing or execution role lacks log permissions | Create `/ecs/ecs-cicd-demo`; attach `AmazonECSTaskExecutionRolePolicy` |
| Tasks repeatedly start and stop during deployment | Bad image rolled out | Circuit breaker will roll back; fix, then push a new commit |

---

## 4. Image deployment failure (image URI / task definition)

| Symptom | Cause | Fix |
|---|---|---|
| `CannotPullContainerError: ... not found` / `manifest unknown` | Tag does not exist in ECR (typo, push failed, wrong repo/region) | `aws ecr describe-images --repository-name ecs-cicd-demo`; compare with the task definition image |
| `CannotPullContainerError: pull access denied` | Execution role cannot read ECR, or image in another account | Check `ecsTaskExecutionRole` and repo policy |
| Deploy stage: `imagedefinitions.json` invalid / container name not found | `name` in the file ≠ container name in task definition | `CONTAINER_NAME` must be `app` (matches `containerDefinitions[0].name`) |
| Task definition registered but service unchanged | Image tag same as before (`latest`) so ECS sees no change | Deploy immutable commit-SHA tags, not `latest` |
| `exec format error` | Image built on ARM (Apple Silicon) but task runs X86_64 | `docker buildx build --platform linux/amd64`, or set `cpuArchitecture: ARM64` consistently |
| `<IMAGE_URI>` appears in the registered task definition | Placeholder not replaced | Ensure the buildspec `sed` ran, or use `imagedefinitions.json` instead |
| `not authorized to perform iam:PassRole` | CodePipeline role cannot pass the task roles | Add `iam:PassRole` for both roles |
| Deployment stuck "IN_PROGRESS" | New tasks never healthy, old tasks kept (min healthy 100%) | Inspect stopped tasks (section 3); circuit breaker will eventually roll back |

---

## 5. Application inaccessible (ALB / networking)

Work **outside-in**:

```bash
curl -i http://<ALB_DNS>/health
aws elbv2 describe-target-health --target-group-arn <TG_ARN>
```

| Symptom | Cause | Fix |
|---|---|---|
| Browser timeout | `alb-sg` doesn't allow 80/443 from the internet, or ALB in private subnets | Fix SG; ALB must be internet-facing in public subnets with an IGW route |
| **503** | No healthy/registered targets (service desired count 0, tasks failing) | Check ECS service events and target health |
| **502** | Container closed connection or listens on a different interface | Bind gunicorn to `0.0.0.0`, not `127.0.0.1` |
| **504** | Tasks unreachable from the ALB | `ecs-tasks-sg` must allow 5000 **from `alb-sg`** |
| Target `unhealthy` – *Request timed out* | SG rule missing or wrong port | Allow 5000 from `alb-sg`; port matches the target group |
| Target `unhealthy` – *Health checks failed with these codes: [404]* | Wrong health path | Set path `/health`, matcher `200` |
| Targets never appear | Target group type is `instance` instead of `ip` | Recreate the target group with type **ip** (required for awsvpc) |
| Works for some requests only | One task unhealthy | Check each task's logs; confirm both AZs have subnets with routes |

**Tools:** VPC Reachability Analyzer (ALB ENI → task ENI on 5000), ALB access logs, CloudWatch `HTTPCode_Target_5XX_Count`, `UnHealthyHostCount`.

---

## 6. Pipeline-level issues

| Symptom | Cause | Fix |
|---|---|---|
| Source stage fails: *connection not available* | CodeStar/GitHub connection in `PENDING` state | Complete the handshake in Developer Tools → Connections |
| Pipeline doesn't trigger on push | Wrong branch / trigger filters / connection lacks repo access | Verify branch name and GitHub App permissions |
| Build stage: *not authorized to start build* | CodePipeline role missing `codebuild:StartBuild` | Update the role (see `iam-roles.md`) |
| S3 artifact access denied | Bucket policy or KMS key blocks the roles | Allow both service roles on the artifact bucket |

---

## Incident template

```
Stage that failed:
Error message (exact):
Root cause:
Fix applied:
How to prevent it:
```

> Tip for your portfolio: replace or extend these entries with failures you personally hit, including the real error text and the commands that led you to the fix.
