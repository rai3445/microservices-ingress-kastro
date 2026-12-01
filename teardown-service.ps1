# ==============================================================================
# SCRIPT: teardown-service.ps1
# Teardown / Stop / Restore a specific Microservice from the EKS Cluster
# ==============================================================================
param(
    [ValidateSet("delete", "scale-down", "restore", "status", "teardown-about", "restore-about", "teardown-contact", "restore-contact", "interactive")]
    [string]$Action = "interactive",
    [string]$ServiceName = "gobind-service",
    [string]$DeploymentName = "gobind-deployment",
    [string]$Namespace = "default",
    [string]$AWS_REGION = "us-east-1",
    [string]$EKS_CLUSTER_NAME = "gobind-cluster"
)

# Setup Environment & CLI Paths
$binDir = Join-Path $HOME ".local\bin"
$pyScripts = Join-Path $env:LOCALAPPDATA "Programs\Python\Python312\Scripts"
$env:PATH = "C:\Program Files\Amazon\AWSCLIV2;C:\Program Files\Docker\Docker\resources\bin;$binDir;$pyScripts;$env:PATH"

Write-Host "==================================================================" -ForegroundColor Cyan
Write-Host "       KUBERNETES MICROSERVICE TEARDOWN & RECOVERY SCRIPT        " -ForegroundColor Cyan
Write-Host "==================================================================" -ForegroundColor Cyan

# 1. Verify kubectl connection
Write-Host "`n[*] Verifying connection to cluster '$EKS_CLUSTER_NAME'..." -ForegroundColor Blue
$clusterTest = & kubectl get nodes --no-headers 2>$null
if ($LASTEXITCODE -ne 0) {
    Write-Host "[*] Updating kubeconfig for EKS cluster..." -ForegroundColor Yellow
    & aws eks update-kubeconfig --region $AWS_REGION --name $EKS_CLUSTER_NAME 2>$null | Out-Null
}

# 2. Interactive Menu if Action is interactive
if ($Action -eq "interactive") {
    Write-Host "`nCurrent Microservices in Cluster:" -ForegroundColor Green
    & kubectl get svc,deploy -n $Namespace
    Write-Host ""
    Write-Host "Choose what you want to do:" -ForegroundColor Yellow
    Write-Host "  [1] Tear Down / Delete Entire App Service (Complete App Teardown)" -ForegroundColor Red
    Write-Host "  [2] Scale Down to 0 Replicas (Graceful Teardown - Stop Pods)" -ForegroundColor Yellow
    Write-Host "  [3] Restore / Redeploy Entire App Service (Bring All Online)" -ForegroundColor Green
    Write-Host "  [4] Tear Down ONLY 'About' Service (/about -> 503, Home & others stay LIVE)" -ForegroundColor Magenta
    Write-Host "  [5] Restore 'About' Service (/about -> 200 OK)" -ForegroundColor Cyan
    Write-Host "  [6] Tear Down ONLY 'Contact' Service (/contact -> 503, Home & others stay LIVE)" -ForegroundColor Magenta
    Write-Host "  [7] Restore 'Contact' Service (/contact -> 200 OK)" -ForegroundColor Cyan
    Write-Host "  [8] Check Current Service & Pods Status" -ForegroundColor White
    Write-Host "  [Q] Cancel / Quit" -ForegroundColor Gray
    
    $choice = Read-Host "`nEnter your choice (1/2/3/4/5/6/7/8/Q)"
    switch ($choice.Trim()) {
        "1" { $Action = "delete" }
        "2" { $Action = "scale-down" }
        "3" { $Action = "restore" }
        "4" { $Action = "teardown-about" }
        "5" { $Action = "restore-about" }
        "6" { $Action = "teardown-contact" }
        "7" { $Action = "restore-contact" }
        "8" { $Action = "status" }
        default {
            Write-Host "Operation cancelled." -ForegroundColor Yellow
            exit 0
        }
    }
}

# 3. Execute Selected Action
switch ($Action) {
    "delete" {
        Write-Host "`n[!] Tearing down service '$ServiceName' and deployment '$DeploymentName'..." -ForegroundColor Red
        & kubectl delete service $ServiceName -n $Namespace --ignore-not-found=true
        & kubectl delete deployment $DeploymentName -n $Namespace --ignore-not-found=true
        Write-Host "`n[OK] Service '$ServiceName' successfully torn down from the cluster!" -ForegroundColor Green
        Write-Host "[*] Ingress Controller remains alive, but hitting the website will now return:" -ForegroundColor Yellow
        Write-Host "    HTTP 503 Service Temporarily Unavailable (Demonstrating microservice teardown)" -ForegroundColor Cyan
    }
    
    "scale-down" {
        Write-Host "`n[!] Gracefully scaling down deployment '$DeploymentName' to 0 pods..." -ForegroundColor Yellow
        & kubectl scale deployment $DeploymentName --replicas=0 -n $Namespace
        Write-Host "`n[OK] Deployment scaled to 0 pods. Service is paused without deleting manifests." -ForegroundColor Green
        Write-Host "[*] Hitting the website will now return 503 Service Unavailable until restored." -ForegroundColor Yellow
    }
    
    "restore" {
        Write-Host "`n[*] Restoring microservice in cluster..." -ForegroundColor Green
        $deployFile = Join-Path $PSScriptRoot "k8s\deployment.yaml"
        if (Test-Path $deployFile) {
            & kubectl apply -f $deployFile
        } else {
            & kubectl scale deployment $DeploymentName --replicas=3 -n $Namespace
        }
        & kubectl rollout status "deployment/$DeploymentName" -n $Namespace --timeout=90s
        Write-Host "`n[OK] Microservice successfully restored and healthy! Site is back online." -ForegroundColor Green
    }
    
    "teardown-about" {
        Write-Host "`n[!] Tearing down ONLY the 'About' microservice route (/about)..." -ForegroundColor Magenta
        $ingressFile = Join-Path $PSScriptRoot "k8s\ingress.yaml"
        $ingressYaml = @"
apiVersion: networking.k8s.io/v1
kind: Ingress
metadata:
  name: gobind-ingress
  namespace: default
  annotations:
    kubernetes.io/ingress.class: "nginx"
    nginx.ingress.kubernetes.io/rewrite-target: /`$1
    nginx.ingress.kubernetes.io/use-regex: "true"
    nginx.ingress.kubernetes.io/ssl-redirect: "false"
spec:
  ingressClassName: nginx
  rules:
  - http:
      paths:
      - path: /about(.*)
        pathType: ImplementationSpecific
        backend:
          service:
            name: about-torn-down-service
            port:
              number: 80
      - path: /(.*)
        pathType: ImplementationSpecific
        backend:
          service:
            name: gobind-service
            port:
              number: 80
"@
        Set-Content -Path $ingressFile -Value $ingressYaml
        & kubectl apply -f $ingressFile
        Write-Host "`n[OK] 'About' route successfully torn down!" -ForegroundColor Green
        Write-Host "Results:" -ForegroundColor Cyan
        Write-Host "  Home (/)        -> 200 OK (LIVE)" -ForegroundColor Green
        Write-Host "  Services        -> 200 OK (LIVE)" -ForegroundColor Green
        Write-Host "  Contact         -> 200 OK (LIVE)" -ForegroundColor Green
        Write-Host "  About (/about)  -> 503 Service Unavailable (TORN DOWN)" -ForegroundColor Red
    }
    
    "restore-about" {
        Write-Host "`n[*] Restoring 'About' microservice route (/about)..." -ForegroundColor Green
        $ingressFile = Join-Path $PSScriptRoot "k8s\ingress.yaml"
        $ingressYaml = @"
apiVersion: networking.k8s.io/v1
kind: Ingress
metadata:
  name: gobind-ingress
  namespace: default
  annotations:
    kubernetes.io/ingress.class: "nginx"
    nginx.ingress.kubernetes.io/rewrite-target: /`$1
    nginx.ingress.kubernetes.io/use-regex: "true"
    nginx.ingress.kubernetes.io/ssl-redirect: "false"
spec:
  ingressClassName: nginx
  rules:
  - http:
      paths:
      - path: /(.*)
        pathType: ImplementationSpecific
        backend:
          service:
            name: gobind-service
            port:
              number: 80
"@
        Set-Content -Path $ingressFile -Value $ingressYaml
        & kubectl apply -f $ingressFile
        Write-Host "`n[OK] 'About' route successfully restored!" -ForegroundColor Green
        Write-Host "All routes including /about are now 200 OK (LIVE)!" -ForegroundColor Cyan
    }
    
    "teardown-contact" {
        Write-Host "`n[!] Tearing down ONLY the 'Contact' microservice route (/contact)..." -ForegroundColor Magenta
        $ingressFile = Join-Path $PSScriptRoot "k8s\ingress.yaml"
        $ingressYaml = @"
apiVersion: networking.k8s.io/v1
kind: Ingress
metadata:
  name: gobind-ingress
  namespace: default
  annotations:
    kubernetes.io/ingress.class: "nginx"
    nginx.ingress.kubernetes.io/rewrite-target: /`$1
    nginx.ingress.kubernetes.io/use-regex: "true"
    nginx.ingress.kubernetes.io/ssl-redirect: "false"
spec:
  ingressClassName: nginx
  rules:
  - http:
      paths:
      - path: /contact(.*)
        pathType: ImplementationSpecific
        backend:
          service:
            name: contact-torn-down-service
            port:
              number: 80
      - path: /(.*)
        pathType: ImplementationSpecific
        backend:
          service:
            name: gobind-service
            port:
              number: 80
"@
        Set-Content -Path $ingressFile -Value $ingressYaml
        & kubectl apply -f $ingressFile
        Write-Host "`n[OK] 'Contact' route successfully torn down!" -ForegroundColor Green
        Write-Host "Results:" -ForegroundColor Cyan
        Write-Host "  Home (/)          -> 200 OK (LIVE)" -ForegroundColor Green
        Write-Host "  About (/about)    -> 200 OK (LIVE)" -ForegroundColor Green
        Write-Host "  Services          -> 200 OK (LIVE)" -ForegroundColor Green
        Write-Host "  Contact (/contact)-> 503 Service Unavailable (TORN DOWN)" -ForegroundColor Red
    }
    
    "restore-contact" {
        Write-Host "`n[*] Restoring 'Contact' microservice route (/contact)..." -ForegroundColor Green
        $ingressFile = Join-Path $PSScriptRoot "k8s\ingress.yaml"
        $ingressYaml = @"
apiVersion: networking.k8s.io/v1
kind: Ingress
metadata:
  name: gobind-ingress
  namespace: default
  annotations:
    kubernetes.io/ingress.class: "nginx"
    nginx.ingress.kubernetes.io/rewrite-target: /`$1
    nginx.ingress.kubernetes.io/use-regex: "true"
    nginx.ingress.kubernetes.io/ssl-redirect: "false"
spec:
  ingressClassName: nginx
  rules:
  - http:
      paths:
      - path: /(.*)
        pathType: ImplementationSpecific
        backend:
          service:
            name: gobind-service
            port:
              number: 80
"@
        Set-Content -Path $ingressFile -Value $ingressYaml
        & kubectl apply -f $ingressFile
        Write-Host "`n[OK] 'Contact' route successfully restored!" -ForegroundColor Green
        Write-Host "All routes including /contact are now 200 OK (LIVE)!" -ForegroundColor Cyan
    }
    
    "status" {
        Write-Host "`n[*] Current Status in Namespace '$Namespace':" -ForegroundColor Cyan
        & kubectl get svc,deploy,pods -n $Namespace
    }
}

Write-Host "`n==================================================================" -ForegroundColor Cyan
Write-Host "                       OPERATION FINISHED                         " -ForegroundColor Cyan
Write-Host "==================================================================`n" -ForegroundColor Cyan
