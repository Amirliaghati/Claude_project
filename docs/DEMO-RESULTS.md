# Demo results: session 1 (2026-11-30)

First end-to-end run of the GitOps prototype described in [ARCHITECTURE.md](ARCHITECTURE.md):
EKS 1.36 in us-east-2, Argo CD v3.6.3, demo app = podinfo 6.7.1 behind an ALB.

## Scorecard

| # | Scenario | What we did | What Argo CD did | Time to converge | Result |
|---|---|---|---|---|---|
| 1 | First deploy | `up.ps1` applies one bootstrap `Application` | Pulled `k8s/overlays/dev` from GitHub, created Deployment, Service, Ingress | ~2 min (incl. ALB) | ✅ |
| 2 | Continuous delivery | Pushed `376da74`: message v1 → v2 | Detected commit, rolled out new ReplicaSet | **3 s** to start rollout | ✅ |
| 3 | Drift / self-heal | `kubectl scale --replicas=5` by hand | OutOfSync → automated sync → back to 2 | **4 s** | ✅ |
| 4 | Rollback | `git revert` → `aa119c9` | Re-scaled the original v1 ReplicaSet | **~25 s** until ALB served v1 | ✅ |
| 5 | Broken release | – | – | – | next session |

## Time to converge per scenario

```mermaid
xychart-beta
    title "Seconds from change to cluster matching Git"
    x-axis ["Push v2 (start)", "Self-heal", "Rollback (served)"]
    y-axis "seconds" 0 --> 30
    bar [3, 4, 25]
```

Why so different:

- **Push → deploy** depends on when Argo CD next **polls Git** (every ~60 s here). 3 s was lucky timing;
  expect up to ~70 s. A GitHub webhook would make it instant.
- **Self-heal** is fast because Argo CD **watches the cluster** continuously; drift is seen in about a second.
- **Rollback (served)** includes the Git poll, pod readiness and the ALB target health check, measured
  at the ALB, i.e. what a user sees.

## Session timeline (local time, UTC-7)

```mermaid
gantt
    title Session 1: build, test, tear down
    dateFormat HH:mm:ss
    axisFormat %H:%M
    section Build (up.ps1)
    Terraform: VPC, EKS, nodes (55 resources) :a1, 10:54:00, 12m
    LB controller + Argo CD (Helm)            :a2, after a1, 2m
    Argo CD sync + ALB provisioned            :a3, 11:08:20, 2m
    ALB DNS resolves                          :a4, after a3, 2m
    section Tests
    Test 2: push v2                           :milestone, t2, 11:22:24, 0m
    Test 3: manual scale → self-heal          :milestone, t3, 11:23:45, 0m
    Test 4: git revert → v1                   :milestone, t4, 11:24:53, 0m
    section Teardown (down.ps1)
    Delete Application + ALB                    :d0, 11:26:09, 1m
    terraform destroy (55 resources)            :d1, after d0, 11m
```

## Change flow exercised in tests 2–4

```mermaid
sequenceDiagram
    autonumber
    actor You
    participant GH as GitHub (main)
    participant Argo as Argo CD (in EKS)
    participant K8s as Kubernetes (ns demo)
    participant ALB

    You->>GH: git push (v2) / git revert (v1)
    Argo->>GH: poll every ~60s
    GH-->>Argo: new commit
    Argo->>K8s: apply manifests (automated sync)
    K8s->>K8s: rolling update, maxUnavailable 0
    ALB->>K8s: health checks, shift traffic
    You->>K8s: kubectl scale --replicas=5 (drift)
    K8s-->>Argo: watch event: live != Git
    Argo->>K8s: self-heal back to 2 replicas
```

## Cost

| Item | Value |
|---|---|
| Build time (`up.ps1`) | 14 min |
| Teardown time (`down.ps1`) | 11.8 min |
| Cluster lifetime (up started 10:54 → destroyed 11:37:47) | ~44 min |
| Estimated cost of the session (~$0.28/hr × 0.73 hr) | **~$0.20** |
| Left running after teardown | nothing billable: 0 EKS, 0 NAT, 0 LB, 0 EIP, 0 EC2, 0 EBS (checked) |
| Budget | $10/month, alerts at $5 / $10 / forecast $10 |

## Lessons

- **Git is the only door to production.** Manual `kubectl` changes are reverted within seconds (test 3).
- **Rollback = `git revert`.** It keeps the audit trail; UI rollback only works with auto-sync off.
- **Kubernetes reuses ReplicaSets.** Reverting to an identical pod spec scaled the original v1
  ReplicaSet back up instead of building a new one.
- **Teardown order matters.** The ALB is created by Kubernetes, not Terraform, so `down.ps1` deletes
  the Argo CD Application (finalizer removes the Ingress → ALB) before `terraform destroy`.
