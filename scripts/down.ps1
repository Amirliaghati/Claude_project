# End a learning session: remove things Kubernetes created in AWS, then destroy VPC + EKS.
# Usage (from repo root):  .\scripts\down.ps1
#
# Why the cleanup first: ALBs and their security groups are created by the AWS Load Balancer
# Controller, not Terraform. If they are left behind, `terraform destroy` hangs on the VPC
# and the ALB keeps billing.

# 'Continue' because Windows PowerShell 5.1 turns redirected native stderr into terminating
# errors under 'Stop'; failures are caught via $LASTEXITCODE instead.
$ErrorActionPreference = 'Continue'
$root = Split-Path -Parent $PSScriptRoot
$tf   = Join-Path $root 'infra\cluster'

function Invoke-Native([string]$what, [scriptblock]$cmd) {
    Write-Host "`n==> $what" -ForegroundColor Cyan
    & $cmd
    if ($LASTEXITCODE -ne 0) { throw "$what failed (exit $LASTEXITCODE)" }
}

$start = Get-Date
terraform "-chdir=$tf" init -input=false | Out-Null
$cluster = terraform "-chdir=$tf" output -raw cluster_name 2>$null
$region  = terraform "-chdir=$tf" output -raw region 2>$null

if ($LASTEXITCODE -eq 0 -and $cluster) {
    aws eks update-kubeconfig --region $region --name $cluster | Out-Null
    kubectl get nodes 2>$null | Out-Null
    if ($LASTEXITCODE -eq 0) {
        Write-Host "`n==> Cleaning up Kubernetes-created AWS resources" -ForegroundColor Cyan

        # Argo CD would re-create anything we delete (self-heal), so remove its Applications first.
        # Cascading delete also removes the apps' Ingresses/Services.
        kubectl get crd applications.argoproj.io 2>$null | Out-Null
        if ($LASTEXITCODE -eq 0) {
            kubectl delete applications.argoproj.io --all -n argocd --wait=true --timeout=5m
        }

        kubectl delete ingress --all --all-namespaces --wait=true --timeout=5m
        # Parse JSON in PowerShell: Windows PowerShell 5.1 strips the inner double quotes from a
        # jsonpath filter like ?(@.spec.type=="LoadBalancer") when calling kubectl, which breaks it.
        $svcs = kubectl get svc -A -o json | ConvertFrom-Json
        foreach ($s in ($svcs.items | Where-Object { $_.spec.type -eq 'LoadBalancer' })) {
            kubectl delete svc $s.metadata.name -n $s.metadata.namespace --wait=true --timeout=5m
        }

        # Wait until the controller has actually removed the ALBs/NLBs it owns.
        for ($i = 0; $i -lt 30; $i++) {
            $arns = aws elbv2 describe-load-balancers --region $region --query 'LoadBalancers[].LoadBalancerArn' --output text
            $owned = @()
            foreach ($arn in ($arns -split '\s+' | Where-Object { $_ })) {
                $tag = aws elbv2 describe-tags --region $region --resource-arns $arn `
                    --query "TagDescriptions[0].Tags[?Key=='elbv2.k8s.aws/cluster'].Value" --output text
                if ($tag -eq $cluster) { $owned += $arn }
            }
            if ($owned.Count -eq 0) { Write-Host 'No controller-owned load balancers left.'; break }
            Write-Host "Waiting for $($owned.Count) load balancer(s) to be deleted..."
            Start-Sleep -Seconds 10
        }
    } else {
        Write-Host 'Cluster not reachable; skipping Kubernetes cleanup.' -ForegroundColor Yellow
    }
}

Invoke-Native 'terraform destroy' { terraform "-chdir=$tf" destroy -input=false -auto-approve }

$mins = [math]::Round(((Get-Date) - $start).TotalMinutes, 1)
Write-Host "`nEverything in infra/cluster is destroyed ($mins min). ECR + GitHub OIDC role (infra/persistent) are kept." -ForegroundColor Green
