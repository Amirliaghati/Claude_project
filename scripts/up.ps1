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
        --namespace kube-system `
        --set clusterName=$cluster `
        --set region=$region `
        --set vpcId=$vpcId `
        --set serviceAccount.create=true `
        --set serviceAccount.name=aws-load-balancer-controller `
        --wait --timeout 5m
}

# ---- Argo CD (added in phase 3) ----

$mins = [math]::Round(((Get-Date) - $start).TotalMinutes, 1)
Write-Host "`nCluster '$cluster' is up in $mins min. Remember: .\scripts\down.ps1 when done." -ForegroundColor Green
