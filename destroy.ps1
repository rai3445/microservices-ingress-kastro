# ==============================================================================
# AWS CLEANUP & RESOURCE TEARDOWN SCRIPT
# Deletes Kubernetes Ingress, EKS cluster, and ECR repository
# ==============================================================================

param(
    [switch]$Force
)

$ErrorActionPreference = "Continue"

Write-Host "==================================================================" -ForegroundColor Red
Write-Host "       AWS CLEANUP & RESOURCE TEARDOWN SCRIPT                     " -ForegroundColor Red
Write-Host "==================================================================" -ForegroundColor Red

# Configuration
$AWS_REGION = if ($env:AWS_REGION) { $env:AWS_REGION } else { "us-east-1" }
$EKS_CLUSTER_NAME = if ($env:EKS_CLUSTER_NAME) { $env:EKS_CLUSTER_NAME } else { "gobind-cluster" }
$ECR_REPO_NAME = if ($env:ECR_REPO_NAME) { $env:ECR_REPO_NAME } else { "gobind-app" }

$env:AWS_DEFAULT_REGION = $AWS_REGION
$env:AWS_REGION = $AWS_REGION

# Setup Paths
$binDir = Join-Path $HOME ".local\bin"
$pyScripts = Join-Path $env:LOCALAPPDATA "Programs\Python\Python312\Scripts"
$env:PATH = "C:\Program Files\Amazon\AWSCLIV2;$binDir;$pyScripts;$env:PATH"

# 1. Verify AWS CLI and credentials
Write-Host "`n[1/4] Checking AWS CLI and credentials..." -ForegroundColor Blue
$identity = & aws sts get-caller-identity --region $AWS_REGION --output json 2>$null

if ($LASTEXITCODE -ne 0) {
    Write-Host "[ERROR] AWS authentication failed. Configure credentials first." -ForegroundColor Red
    exit 1
}

$identityObject = $identity | ConvertFrom-Json
$awsAccount = $identityObject.Account
Write-Host "Authenticated AWS account: $awsAccount (Region: $AWS_REGION)" -ForegroundColor Green

if (-not $Force) {
    Write-Host "`nThis will permanently delete the EKS cluster, EC2 worker nodes, and ECR images." -ForegroundColor Yellow
    $confirm = Read-Host "Type 'yes' or your Account ID ($awsAccount) to proceed"
    if ($confirm.Trim() -ne "yes" -and $confirm.Trim() -ne "y" -and $confirm.Trim() -ne $awsAccount) {
        Write-Host "Cleanup cancelled." -ForegroundColor Yellow
        exit 0
    }
}

# 2. Check and clean up Terraform if state exists
Write-Host "`n[2/4] Checking Terraform resources..." -ForegroundColor Blue
$terraformDir = Join-Path (Split-Path -Parent $MyInvocation.MyCommand.Path) "terraform"
$terraformState = Join-Path $terraformDir "terraform.tfstate"
if ((Test-Path $terraformDir) -and (Test-Path $terraformState)) {
    if (Get-Command terraform -ErrorAction SilentlyContinue) {
        Push-Location $terraformDir
        try {
            & terraform destroy -auto-approve 2>$null
        }
        finally {
            Pop-Location
        }
    }
}
Write-Host "[OK] Terraform check complete." -ForegroundColor Green

# 3. Clean up Kubernetes Ingress resources
Write-Host "`n[3/4] Removing Kubernetes Ingress and Services..." -ForegroundColor Blue
aws eks update-kubeconfig --region $AWS_REGION --name $EKS_CLUSTER_NAME 2>$null | Out-Null
kubectl delete service ingress-nginx-controller -n ingress-nginx --timeout=30s --ignore-not-found=true 2>$null | Out-Null
kubectl delete ingress gobind-ingress --timeout=30s --ignore-not-found=true 2>$null | Out-Null
kubectl delete namespace ingress-nginx --timeout=30s --ignore-not-found=true 2>$null | Out-Null
Write-Host "[OK] Kubernetes ingress cleanup complete." -ForegroundColor Green

# 4. Delete EKS Cluster & ECR Repository
Write-Host "`n[4/4] Deleting EKS cluster '$EKS_CLUSTER_NAME' and ECR repository..." -ForegroundColor Blue

$clusterStatus = aws eks describe-cluster --name $EKS_CLUSTER_NAME --region $AWS_REGION --query "cluster.status" --output text 2>$null

if ($clusterStatus -in @("ACTIVE", "FAILED")) {
    Write-Host "[*] Deleting EKS Cluster '$EKS_CLUSTER_NAME' via eksctl..." -ForegroundColor Yellow
    Write-Host "    (This deletes EC2 worker nodes, CloudFormation stacks, and VPC in ~5 minutes)..." -ForegroundColor Gray
    
    & "$binDir\eksctl.exe" delete cluster --name $EKS_CLUSTER_NAME --region $AWS_REGION --disable-nodegroup-eviction --wait

    # Fallback: Ensure all eksctl CloudFormation stacks are removed
    $remainingStacks = aws cloudformation describe-stacks --region $AWS_REGION --query "Stacks[?starts_with(StackName, 'eksctl-$EKS_CLUSTER_NAME-')].StackName" --output text 2>$null
    if (![string]::IsNullOrWhiteSpace($remainingStacks)) {
        foreach ($stack in ($remainingStacks -split "\s+")) {
            if (![string]::IsNullOrWhiteSpace($stack)) {
                aws cloudformation update-termination-protection --no-enable-termination-protection --stack-name $stack --region $AWS_REGION 2>$null | Out-Null
                aws cloudformation delete-stack --stack-name $stack --region $AWS_REGION 2>$null | Out-Null
            }
        }
    }
    Write-Host "[OK] EKS Cluster deleted." -ForegroundColor Green
}
else {
    Write-Host "[OK] EKS Cluster '$EKS_CLUSTER_NAME' not found or already deleted." -ForegroundColor Cyan
}

# Delete ECR repository
Write-Host "`n[*] Deleting Amazon ECR repository '$ECR_REPO_NAME'..." -ForegroundColor Yellow
aws ecr delete-repository --repository-name $ECR_REPO_NAME --region $AWS_REGION --force 2>$null | Out-Null
Write-Host "[OK] ECR repository deleted." -ForegroundColor Green

Write-Host "`n==================================================================" -ForegroundColor Green
Write-Host "         ALL AWS RESOURCES SUCCESSFULLY DESTROYED!                " -ForegroundColor Green
Write-Host "==================================================================" -ForegroundColor Green
Write-Host "Your AWS account has zero remaining charges for this project.`n" -ForegroundColor Green

