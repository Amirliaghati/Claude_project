# Prototype: GitOps CI/CD on AWS EKS with Argo CD

Goal: learn Argo CD + EKS by building a small, end-to-end GitOps pipeline:
**push code to GitHub → CI builds an image → Argo CD deploys it to EKS**.

## Architecture

```mermaid
flowchart LR
    dev([Developer]) -->|git push| gh

    subgraph gh[GitHub repo: Claude_project]
        app[app/ - source + Dockerfile]
        k8s[k8s/ - Kustomize manifests<br/>base + overlays/dev]
        infra[infra/ - Terraform]
        gha[GitHub Actions]
    end

    app -->|on change| gha
    gha -->|1. OIDC assume role| iam[IAM role<br/>gha-ecr-push]
    gha -->|2. docker build + push :sha| ecr[(Amazon ECR)]
    gha -->|3. commit new image tag| k8s

    subgraph aws[AWS account - us-east-2]
        subgraph vpc[VPC 10.0.0.0/16 - 2 AZs]
            subgraph pub[Public subnets]
                alb[ALB]
                nat[NAT Gateway x1]
            end
            subgraph priv[Private subnets]
                subgraph eks[EKS cluster: proto-eks]
                    subgraph argons[ns: argocd]
                        argo[Argo CD<br/>repo-server / app-controller / UI]
                    end
                    subgraph demons[ns: demo]
                        pods[demo-app Deployment<br/>2 replicas + Service]
                    end
                    lbc[AWS Load Balancer Controller]
                end
                nodes[Managed node group<br/>2 x t3.medium]
            end
        end
        ecr
        iam
    end

    argo -->|poll / webhook, read-only deploy key| k8s
    argo -->|kubectl apply / sync + self-heal| pods
    pods -->|pull image| ecr
    lbc -.->|provisions| alb
    user([Browser]) --> alb --> pods
    admin([You]) -->|kubectl port-forward| argo
```

## Flow

1. **Push** – you change `app/` and push to `main`.
2. **CI (GitHub Actions)** – authenticates to AWS via **OIDC** (no stored AWS keys), builds the Docker image, pushes `demo-app:<git-sha>` to **ECR**.
3. **Promote** – the workflow bumps the image tag in `k8s/overlays/dev/kustomization.yaml` and commits it (path filters stop it re-triggering itself).
4. **CD (Argo CD)** – Argo CD watches `k8s/overlays/dev`, sees the new commit, and syncs the cluster to match Git. `selfHeal` + `prune` are on.
5. **Serve** – the AWS Load Balancer Controller turns the app's Ingress into an **ALB**; you hit the app from a browser.

Key idea: **CI never touches the cluster.** Git is the single source of truth; Argo CD pulls from it.

## Components and choices

| Area | Choice | Why (for a prototype) |
|---|---|---|
| Infra as code | Terraform + `terraform-aws-modules` (vpc, eks) | Reproducible; easy `terraform destroy` to stop costs |
| Cluster | EKS, 1 managed node group, 2 × t3.medium | Enough for Argo CD + demo app |
| Networking | 2 AZs, public + private subnets, **1** NAT gateway | Single NAT saves ~$32/mo vs one per AZ |
| Registry | Amazon ECR | Native IAM auth from nodes |
| CI | GitHub Actions + OIDC → IAM role | No long-lived AWS keys in GitHub |
| CD | Argo CD (Helm chart), `Application` CRD | Industry-standard GitOps |
| Repo access | Read-only GitHub deploy key (or public repo) | Least privilege for Argo CD |
| Ingress | AWS Load Balancer Controller → ALB | Standard EKS pattern |
| Argo CD UI | `kubectl port-forward` | Not exposed to the internet |
| Manifests | Kustomize base + `overlays/dev` | Simple image-tag bumps, room for `prod` later |

## Repo layout (to be built)

```
infra/            Terraform: VPC, EKS, ECR, IAM (OIDC role), LB controller
k8s/base/         Deployment, Service, Ingress
k8s/overlays/dev/ Kustomization with image tag
argocd/           Argo CD Helm values + Application manifest
app/              Tiny web app + Dockerfile
.github/workflows/ci.yaml
```

## Test scenarios

1. **First deploy** – create the Argo CD `Application`, watch it sync, open the ALB URL.
2. **Continuous delivery** – change the app's message, push, watch CI → new tag → Argo CD sync → new version live.
3. **Drift / self-heal** – `kubectl scale deploy demo-app --replicas=5`; Argo CD reverts it to Git's value.
4. **Rollback** – `git revert` the bad commit (or roll back in the Argo CD UI); see the old version return.
5. **Broken release** – push an image tag that doesn't exist; see the app go *Degraded* in Argo CD while old pods keep serving.

## Cost (rough, us-east-2)

| Item | ~ per hour | ~ per month if left on |
|---|---|---|
| EKS control plane (standard support) | $0.10 | $73 |
| 2 × t3.medium on-demand | $0.083 | $61 |
| NAT gateway (+ $0.045/GB processed) | $0.045 | $33 |
| ALB (+ ~1 LCU) | $0.031 | $22 |
| Public IPv4 (~3: NAT + ALB) | $0.015 | $11 |
| EBS gp3, 2 × 20 GB | $0.004 | $3 |
| ECR, logs, data transfer | ~$0 | < $1 |
| **Total** | **~$0.28/hr** | **~$205/mo** |

Unverified list prices; check the AWS Pricing Calculator. A 4-hour session costs about $1.10.

Plan: build up in sessions and run `terraform destroy` when you're done each time.

## Prerequisites (local, Windows)

Have: `aws` CLI. Need: `terraform`, `kubectl`, `helm`, `argocd` CLI, `docker` (optional – CI builds images), `gh` (optional).
Also: an AWS account with admin access for setup, and `aws configure` done.

## Session runbook

Terraform is split in two stacks. Both run from your laptop and keep state in an **S3 bucket**
(versioned, encrypted, public access blocked) with S3-native locking (`use_lockfile`):

| Stack | Contents | State key | Lifecycle | Cost |
|---|---|---|---|---|
| `infra/persistent` | ECR repo, GitHub OIDC + CI push role, the state bucket itself | `persistent/terraform.tfstate` | apply once, keep | cents/month |
| `infra/cluster` | VPC, NAT, EKS, node group, LB controller IAM | `cluster/terraform.tfstate` | up/down every session | ~$0.25/hr |

One-time bootstrap (already done): the bucket is defined in `infra/persistent`, so that stack was
first applied with local state, then moved into the bucket:

```powershell
terraform -chdir=infra/persistent init      # (backend.tf absent at first -> local state)
terraform -chdir=infra/persistent apply     # creates ECR, CI role, state bucket
# add backend.tf, then:
terraform -chdir=infra/persistent init -migrate-state
```

HCP Terraform was tried as the state/run backend but is blocked by an account issue
(standalone account not linked to the HCP org). It can be revisited later.

Each session:

```powershell
.\scripts\up.ps1     # ~15-20 min
.\scripts\down.ps1   # ~10-15 min; removes ALBs first, then terraform destroy
```

## Build phases

1. Tooling + AWS credentials check
2. `infra/`: VPC + EKS + ECR + OIDC role (Terraform)
3. Install Argo CD (Helm), log in via port-forward
4. Demo app + Kustomize manifests + Argo CD `Application` → connect GitHub repo
5. GitHub Actions CI pipeline
6. Run the five test scenarios
7. Tear down
