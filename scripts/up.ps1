# Start a learning session: create VPC + EKS, point kubectl at it, install cluster add-ons.
# Usage (from repo root):  .\scripts\up.ps1
# Takes ~15-20 min. Costs ~$0.25/hr until you run .\scripts\down.ps1

# 'Continue': native-command failures are caught via $LASTEXITCODE in Invoke-Native.
$ErrorActionPreference = 'Continue'
$root = Split-Path -Parent $PSScriptRoot
$tf   = Join-Path $root 'infra\cluster'
if (-not $env:TF_CLOUD_ORGANIZATION) { $env:TF_CLOUD_ORGANIZATION = 'a-liaghati-org' }

function Invoke-Native([string]$what, [scriptblock]$cmd) {
    Write-Host "`n==> $what" -ForegroundColor Cyan
    & $cmd
    if ($LASTEXITCODE -ne 0) { throw "$what failed (exit $LASTEXITCODE)" }
}

$start = Get-Date

Invoke-Native 'terraform init'  { terraform "-chdir=$tf" init -input=false -upgrade=false }
Invoke-Native 'terraform apply' { terraform "-chdir=$tf" apply -input=false -auto-approve }

$cluster = terraform "-chdir=$tf" output -raw cluster_name
$region  = terraform "-chdir=$tf" output -raw region
$vpcId   = terraform "-chdir=$tf" output -raw vpc_id

Invoke-Native 'Update kubeconfig' { aws eks update-kubeconfig --region $region --name $cluster }
Invoke-Native 'Check nodes'       { kubectl get nodes -o wide }

# ---- AWS Load Balancer Controller (turns Ingress objects into ALBs) ----
Invoke-Native 'Helm repo: eks-charts' { helm repo add eks https://aws.github.io/eks-charts --force-update }
Invoke-Native 'Install AWS Load Balancer Controller' {
    helm upgrade --install aws-load-balancer-controller eks/aws-load-balancer-controller `
        --namespace kube-system --version 3.7.0 `
        --set clusterName=$cluster `
        --set region=$region `
        --set vpcId=$vpcId `
        --set serviceAccount.create=true `
        --set serviceAccount.name=aws-load-balancer-controller `
        --wait --timeout 5m
}

# ---- Argo CD ----
Invoke-Native 'Helm repo: argo' { helm repo add argo https://argoproj.github.io/argo-helm --force-update }
Invoke-Native 'Install Argo CD' {
    helm upgrade --install argocd argo/argo-cd `
        --namespace argocd --create-namespace --version 10.20.2 `
        --values (Join-Path $root 'argocd\values.yaml') `
        --wait --timeout 10m
}

# The one manual step of GitOps: tell Argo CD which repo/path to follow. Everything else syncs from Git.
Invoke-Native 'Apply bootstrap Application' { kubectl apply -f (Join-Path $root 'argocd\bootstrap.yaml') }

$pwB64 = kubectl -n argocd get secret argocd-initial-admin-secret -o jsonpath='{.data.password}'
$argoPw = [Text.Encoding]::UTF8.GetString([Convert]::FromBase64String($pwB64))

# Wait for Argo CD to sync the app and the ALB to get a DNS name (ALB creation takes ~2-3 min).
Write-Host "`n==> Waiting for Argo CD sync and ALB address" -ForegroundColor Cyan
$appUrl = $null
for ($i = 0; $i -lt 40 -and -not $appUrl; $i++) {
    $sync   = kubectl -n argocd get application demo-app -o jsonpath='{.status.sync.status}/{.status.health.status}' 2>$null
    $albDns = kubectl -n demo get ingress demo-app -o jsonpath='{.status.loadBalancer.ingress[0].hostname}' 2>$null
    if ($albDns) { $appUrl = "http://$albDns" } else { Write-Host "  app: $sync, ALB: pending..."; Start-Sleep -Seconds 15 }
}

$mins = [math]::Round(((Get-Date) - $start).TotalMinutes, 1)
Write-Host "`nCluster '$cluster' is up in $mins min." -ForegroundColor Green
Write-Host @"

Argo CD UI : run   kubectl port-forward svc/argocd-server -n argocd 8080:80
             open  http://localhost:8080   user: admin   password: $argoPw
Demo app   : $(if ($appUrl) { "$appUrl  (DNS can take 1-2 more min to resolve)" } else { 'ALB not ready yet - check: kubectl get ingress -n demo' })

When done: .\scripts\down.ps1
"@
