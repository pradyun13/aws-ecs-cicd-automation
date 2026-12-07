# IAM Roles

Five distinct roles keep permissions separated (least privilege). Confusing them is the most common cause of pipeline failures.

| Role | Assumed by | Purpose |
|---|---|---|
| `codepipeline-service-role` | `codepipeline.amazonaws.com` | Read source, start CodeBuild, deploy to ECS, use the artifact bucket |
| `codebuild-service-role` | `codebuild.amazonaws.com` | Log in/push to ECR, write logs, read/write artifacts |
| `ecsTaskExecutionRole` | `ecs-tasks.amazonaws.com` | ECS agent: pull image from ECR, write CloudWatch logs, read secrets |
| `ecsTaskRole` | `ecs-tasks.amazonaws.com` | The application's own AWS permissions (can be empty) |
| `codestar-connection` (not a role) | GitHub App connection | Lets CodePipeline read the GitHub repo |

## CodeBuild service role

Trust policy: `codebuild.amazonaws.com`.

```json
{
  "Version": "2012-10-17",
  "Statement": [
    {
      "Sid": "EcrAuth",
      "Effect": "Allow",
      "Action": "ecr:GetAuthorizationToken",
      "Resource": "*"
    },
    {
      "Sid": "EcrPush",
      "Effect": "Allow",
      "Action": [
        "ecr:BatchCheckLayerAvailability",
        "ecr:InitiateLayerUpload",
        "ecr:UploadLayerPart",
        "ecr:CompleteLayerUpload",
        "ecr:PutImage",
        "ecr:BatchGetImage",
        "ecr:GetDownloadUrlForLayer"
      ],
      "Resource": "arn:aws:ecr:<REGION>:<ACCOUNT_ID>:repository/ecs-cicd-demo"
    },
    {
      "Sid": "Logs",
      "Effect": "Allow",
      "Action": ["logs:CreateLogGroup", "logs:CreateLogStream", "logs:PutLogEvents"],
      "Resource": "arn:aws:logs:<REGION>:<ACCOUNT_ID>:log-group:/aws/codebuild/*"
    },
    {
      "Sid": "Artifacts",
      "Effect": "Allow",
      "Action": ["s3:GetObject", "s3:PutObject", "s3:GetBucketLocation"],
      "Resource": "arn:aws:s3:::<ARTIFACT_BUCKET>/*"
    }
  ]
}
```

`ecr:GetAuthorizationToken` does **not** support resource-level restriction; it must be `"Resource": "*"`.

## CodePipeline service role (key statements)

```json
{
  "Version": "2012-10-17",
  "Statement": [
    { "Effect": "Allow", "Action": ["s3:GetObject", "s3:PutObject", "s3:GetBucketVersioning"], "Resource": "arn:aws:s3:::<ARTIFACT_BUCKET>/*" },
    { "Effect": "Allow", "Action": ["codebuild:StartBuild", "codebuild:BatchGetBuilds"], "Resource": "arn:aws:codebuild:<REGION>:<ACCOUNT_ID>:project/ecs-cicd-build" },
    { "Effect": "Allow", "Action": "codestar-connections:UseConnection", "Resource": "<CONNECTION_ARN>" },
    { "Effect": "Allow", "Action": ["ecs:DescribeServices", "ecs:DescribeTaskDefinition", "ecs:DescribeTasks", "ecs:ListTasks", "ecs:RegisterTaskDefinition", "ecs:UpdateService"], "Resource": "*" },
    { "Effect": "Allow", "Action": "iam:PassRole", "Resource": [
        "arn:aws:iam::<ACCOUNT_ID>:role/ecsTaskExecutionRole",
        "arn:aws:iam::<ACCOUNT_ID>:role/ecsTaskRole" ],
      "Condition": { "StringEqualsIfExists": { "iam:PassedToService": ["ecs-tasks.amazonaws.com"] } } }
  ]
}
```

## ECS task execution role

Trust policy: `ecs-tasks.amazonaws.com`. Attach the AWS managed policy:

```bash
aws iam create-role --role-name ecsTaskExecutionRole \
  --assume-role-policy-document file://ecs-tasks-trust.json
aws iam attach-role-policy --role-name ecsTaskExecutionRole \
  --policy-arn arn:aws:iam::aws:policy/service-role/AmazonECSTaskExecutionRolePolicy
```

This grants `ecr:GetAuthorizationToken`, `ecr:BatchGetImage`, `ecr:GetDownloadUrlForLayer`, `logs:CreateLogStream`, `logs:PutLogEvents`. Add `secretsmanager:GetSecretValue` / `ssm:GetParameters` only if the task definition uses `secrets`.

## Common permission mistakes

| Mistake | Result |
|---|---|
| Missing `iam:PassRole` on CodePipeline role | Deploy stage fails: *not authorized to perform iam:PassRole* |
| Using the task role where the execution role is needed | Task stops: `CannotPullContainerError` / log stream errors |
| Missing `ecr:GetAuthorizationToken` on CodeBuild | `docker login` fails with `AccessDeniedException` |
| Resource-scoped `GetAuthorizationToken` | Still denied; it needs `*` |
