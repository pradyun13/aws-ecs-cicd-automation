# Screenshots

Add real screenshots from **your** pipeline run. They prove it works end to end.

| File | What to capture |
|---|---|
| `codepipeline-success.png` | Pipeline view with Source, Build and Deploy stages all green |
| `codebuild-success.png` | Build run *Succeeded* with the phase details (PRE_BUILD, BUILD, POST_BUILD) |
| `ecr-image.png` | ECR repository listing the commit-SHA tagged image(s) |
| `ecs-running-tasks.png` | ECS service Tasks tab: desired = running, status RUNNING / healthy |
| `application-health.png` | Browser or `curl` showing the live app via the ALB DNS name and `/health` |

Tips: blur account IDs; use PNG; keep each under ~500 KB.
