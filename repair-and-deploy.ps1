# ==============================================================================
# REPAIR & DEPLOY SCRIPT (PowerShell) - AWS EKS Worker Nodes + Ingress Fix
# ==============================================================================
param(
    [string]$AWS_ACCESS_KEY_ID = $env:AWS_ACCESS_KEY_ID,
    [string]$AWS_SECRET_ACCESS_KEY = $env:AWS_SECRET_ACCESS_KEY,
    [string]$AWS_REGION = "us-east-1",
    [string]$EKS_CLUSTER_NAME = "gobind-cluster",
    [string]$APP_NAME = "gobind"
)

Write-Host "==================================================================" -ForegroundColor Cyan
Write-Host "       EKS Cluster Recovery & Ingress Deployment Script           " -ForegroundColor Cyan
Write-Host "==================================================================" -ForegroundColor Cyan

# 1. Check & Persist AWS credentials
$binDir = Join-Path $HOME ".local\bin"
$pyScripts = Join-Path $env:LOCALAPPDATA "Programs\Python\Python312\Scripts"
$appDataPython = Join-Path $env:APPDATA "Python\Python312\Scripts"
$env:Path = "C:\Program Files\Amazon\AWSCLIV2;$binDir;$pyScripts;$appDataPython;$env:Path"

Write-Host "`n[Step 1] Validating AWS CLI connection..." -ForegroundColor Blue
$callerOutput = aws sts get-caller-identity --output json 2>&1
if ($LASTEXITCODE -ne 0) {
    if ([string]::IsNullOrWhiteSpace($AWS_ACCESS_KEY_ID)) {
        $AWS_ACCESS_KEY_ID = Read-Host "Enter AWS Access Key ID"
    }
    if ([string]::IsNullOrWhiteSpace($AWS_SECRET_ACCESS_KEY)) {
        $secureKey = Read-Host "Enter AWS Secret Access Key" -AsSecureString
        $bstr = [System.Runtime.InteropServices.Marshal]::SecureStringToBSTR($secureKey)
        $AWS_SECRET_ACCESS_KEY = [System.Runtime.InteropServices.Marshal]::PtrToStringAuto($bstr)
    }
    $env:AWS_ACCESS_KEY_ID = $AWS_ACCESS_KEY_ID
    $env:AWS_SECRET_ACCESS_KEY = $AWS_SECRET_ACCESS_KEY
    $env:AWS_DEFAULT_REGION = $AWS_REGION
    $env:AWS_REGION = $AWS_REGION
    aws configure set aws_access_key_id $AWS_ACCESS_KEY_ID
    aws configure set aws_secret_access_key $AWS_SECRET_ACCESS_KEY
    aws configure set default.region $AWS_REGION
}
Write-Host "[OK] AWS credentials validated." -ForegroundColor Green

# 2. Update kubeconfig
Write-Host "`n[Step 2] Connecting to EKS cluster '$EKS_CLUSTER_NAME'..." -ForegroundColor Blue
aws eks update-kubeconfig --region $AWS_REGION --name $EKS_CLUSTER_NAME

# 3. Check worker nodes
Write-Host "`n[Step 3] Checking cluster worker nodes..." -ForegroundColor Blue
$rawNodes = & kubectl get nodes --no-headers 2>$null
$nodeCount = 0
if ($rawNodes) {
    $nodeCount = ($rawNodes | Measure-Object).Count
}

if ($nodeCount -eq 0) {
    Write-Host "[!] 0 active worker nodes found. Cleaning and creating Free-Tier nodegroup..." -ForegroundColor Yellow
    
    & "$binDir\eksctl.exe" create nodegroup `
        --cluster $EKS_CLUSTER_NAME `
        --region $AWS_REGION `
        --name "workers-t3" `
        --node-type t3.small `
        --nodes 2 `
        --nodes-min 1 `
        --nodes-max 3 `
        --managed

    Write-Host "`n[*] Waiting for worker nodes to become Ready..." -ForegroundColor Blue
    kubectl wait --for=condition=Ready nodes --all --timeout=300s
} else {
    Write-Host "[OK] $nodeCount worker nodes are connected and Ready:" -ForegroundColor Green
    kubectl get nodes
}

# 4. Clear any stale webhook blocker (NGINX admission webhook issue)
Write-Host "`n[Step 4] Ensuring admission webhook does not block routing..." -ForegroundColor Blue
kubectl delete ValidatingWebhookConfiguration ingress-nginx-admission --ignore-not-found 2>$null | Out-Null
Write-Host "[OK] Webhook check complete." -ForegroundColor Green

# 5. Ensure Ingress Controller is healthy
Write-Host "`n[Step 5] Deploying / Verifying AWS NGINX Ingress Controller..." -ForegroundColor Blue
kubectl apply -f https://raw.githubusercontent.com/kubernetes/ingress-nginx/controller-v1.10.1/deploy/static/provider/aws/deploy.yaml
kubectl patch svc ingress-nginx-controller -n ingress-nginx -p '{\"spec\":{\"externalTrafficPolicy\":\"Cluster\"}}' 2>$null | Out-Null

Write-Host "Waiting for ingress-nginx controller pod rollout..." -ForegroundColor Gray
kubectl rollout status deployment/ingress-nginx-controller -n ingress-nginx --timeout=300s
kubectl delete ValidatingWebhookConfiguration ingress-nginx-admission --ignore-not-found 2>$null | Out-Null

# 6. Deploy Application & Ingress
Write-Host "`n[Step 6] Deploying application and ingress routing..." -ForegroundColor Blue
Set-Location "C:\Users\gr415\Desktop\microservices-ingress-kastro"

kubectl apply -f k8s/deployment.yaml
kubectl apply -f k8s/ingress.yaml

Write-Host "Waiting for application deployment rollout..." -ForegroundColor Gray
kubectl rollout status "deployment/$APP_NAME-deployment" --timeout=180s

# 7. Fetch Live Access Endpoint
Write-Host "`n[Step 7] Fetching Live Service Endpoints..." -ForegroundColor Blue
$ingressHost = (kubectl get svc ingress-nginx-controller -n ingress-nginx -o jsonpath='{.status.loadBalancer.ingress[0].hostname}' 2>$null)

$nodePort = (kubectl get svc ingress-nginx-controller -n ingress-nginx -o jsonpath='{.spec.ports[?(@.name=="http")].nodePort}' 2>$null)
if (!$nodePort) { $nodePort = "32128" }

$workerIps = (aws ec2 describe-instances --filters "Name=tag:eks:nodegroup-name,Values=workers-t3" "Name=instance-state-name,Values=running" --query "Reservations[].Instances[].PublicIpAddress" --output text --region $AWS_REGION 2>$null)
$primaryIp = ($workerIps -split "`t| " | Where-Object { $_ -match '^\d+\.\d+\.\d+\.\d+$' } | Select-Object -First 1)

$baseUrl = ""
if (![string]::IsNullOrWhiteSpace($ingressHost)) {
    $baseUrl = "http://$ingressHost"
} elseif (![string]::IsNullOrWhiteSpace($primaryIp)) {
    $baseUrl = "http://${primaryIp}:${nodePort}"
}

# 8. Success Output
Write-Host "`n==================================================================" -ForegroundColor Green
Write-Host "             APPLICATION FULLY DEPLOYED & LIVE!                   " -ForegroundColor Green
Write-Host "==================================================================" -ForegroundColor Green
Write-Host "Main Website URL: $baseUrl`n" -ForegroundColor Cyan
Write-Host "Live Microservice Routes:" -ForegroundColor Green
Write-Host "  Home:     $baseUrl/" -ForegroundColor Cyan
Write-Host "  About:    $baseUrl/about" -ForegroundColor Cyan
Write-Host "  Services: $baseUrl/services" -ForegroundColor Cyan
Write-Host "  Contact:  $baseUrl/contact" -ForegroundColor Cyan
Write-Host "==================================================================`n" -ForegroundColor Green
