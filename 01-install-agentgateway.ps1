#!/usr/bin/env pwsh

# Installs Solo Enterprise for Agentgateway (control plane + data-plane Gateway)
# into an existing Kubernetes cluster.
#
# Usage: 01-install-agentgateway.ps1 [--cleanup]
#
# Arguments:
#   --cleanup  Uninstall agentgateway CRDs + control plane + Gateway API CRDs
#   -h         Show usage
#
# Required env vars (see env.ps1.sample):
#   AGENTGATEWAY_LICENSE_KEY, AGENTGATEWAY_VERSION, AGENTGATEWAY_NAMESPACE,
#   GATEWAY_API_VERSION, AGENTGATEWAY_CONTROLLER_REPLICAS, CLUSTER_CONTEXT
#
# Author: Brian Jimerson

[CmdletBinding()]
param([string]$Action)

Set-StrictMode -Version Latest
$ErrorActionPreference = 'Continue'

$BLUE = "`e[0;34m"
$RED  = "`e[0;31m"
$GREEN = "`e[0;32m"
$NC   = "`e[0m"

$SCRIPT_DIR = $PSScriptRoot

function Show-Usage {
    Write-Host "Usage: $($MyInvocation.ScriptName) [--cleanup]"
    Write-Host "  --cleanup  Uninstall control plane + CRDs"
    Write-Host "  -h         Show usage"
}

function Require-Env {
    param([string[]]$Names)
    foreach ($n in $Names) {
        $val = (Get-Item "env:$n" -ErrorAction SilentlyContinue).Value
        if (-not $val) {
            Write-Host "${RED}ERROR: $n is not set. Source your env.ps1 first.${NC}"
            exit 1
        }
    }
}

# Solo Enterprise products (agentgateway + kgateway) ship the same CRDs
# under these shared API groups. Whichever product installs first
# registers itself as the Helm owner via `meta.helm.sh/release-*`
# annotations; subsequent installs fail with "exists and cannot be
# imported". Transfer ownership to the current target release so
# `helm upgrade -i` on the CRDs chart succeeds.
function Transfer-SharedCrdOwnership {
    param(
        [string]$TargetRelease,
        [string]$TargetNamespace
    )
    $sharedGroups = @('extauth.solo.io', 'ratelimit.solo.io')
    $transferred = 0
    foreach ($group in $sharedGroups) {
        $crds = & kubectl --context $env:CLUSTER_CONTEXT get crd -o name 2>$null |
            Where-Object { $_ -match "\.$([regex]::Escape($group))$" } |
            ForEach-Object { $_ -replace '^customresourcedefinition\.apiextensions\.k8s\.io/', '' }
        foreach ($crd in $crds) {
            $currentRelease = & kubectl --context $env:CLUSTER_CONTEXT get crd $crd `
                -o "jsonpath={.metadata.annotations.meta\.helm\.sh/release-name}" 2>$null
            if ($currentRelease -and $currentRelease -ne $TargetRelease) {
                Write-Host "${BLUE}  transferring CRD ${crd}: '${currentRelease}' -> '${TargetRelease}'${NC}"
                & kubectl --context $env:CLUSTER_CONTEXT annotate crd $crd `
                    "meta.helm.sh/release-name=${TargetRelease}" `
                    "meta.helm.sh/release-namespace=${TargetNamespace}" `
                    --overwrite | Out-Null
                $transferred++
            }
        }
    }
    if ($transferred -gt 0) {
        Write-Host "${BLUE}Transferred ownership of ${transferred} shared CRD(s) to ${TargetRelease}.${NC}"
    }
}

function Invoke-Cleanup {
    Write-Host ""
    Write-Host "${RED}────────────────────────────────────────────────────────────${NC}"
    Write-Host "${RED}  Uninstalling Enterprise Agentgateway${NC}"
    Write-Host "${RED}────────────────────────────────────────────────────────────${NC}"
    if (-not [System.Console]::IsInputRedirected) {
        $reply = Read-Host 'Are you sure? (y/n)'
        if ($reply -notmatch '^[Yy]') { Write-Host 'Cleanup cancelled.'; exit 0 }
    }

    Write-Host "${RED}Deleting data-plane Gateway...${NC}"
    & kubectl --context $env:CLUSTER_CONTEXT delete -f (Join-Path $SCRIPT_DIR 'manifests' 'gateway.yaml') `
        --ignore-not-found 2>$null

    Write-Host "${RED}Uninstalling enterprise-agentgateway control plane...${NC}"
    & helm uninstall enterprise-agentgateway -n $env:AGENTGATEWAY_NAMESPACE `
        --kube-context $env:CLUSTER_CONTEXT 2>$null

    Write-Host "${RED}Uninstalling enterprise-agentgateway CRDs...${NC}"
    & helm uninstall enterprise-agentgateway-crds -n $env:AGENTGATEWAY_NAMESPACE `
        --kube-context $env:CLUSTER_CONTEXT 2>$null

    Write-Host "${RED}Removing agentgateway CRDs...${NC}"
    & kubectl --context $env:CLUSTER_CONTEXT get crd -o name 2>$null |
        Where-Object { $_ -match 'agentgateway|enterpriseagentgateway|ratelimit\.solo\.io|extauth\.solo\.io' } |
        ForEach-Object { & kubectl --context $env:CLUSTER_CONTEXT delete $_ 2>$null }

    Write-Host "${RED}Removing Gateway API CRDs...${NC}"
    & kubectl --context $env:CLUSTER_CONTEXT delete `
        -f "https://github.com/kubernetes-sigs/gateway-api/releases/download/$($env:GATEWAY_API_VERSION)/standard-install.yaml" `
        --ignore-not-found 2>$null

    Write-Host "${RED}Deleting namespace $($env:AGENTGATEWAY_NAMESPACE)...${NC}"
    & kubectl --context $env:CLUSTER_CONTEXT delete namespace $env:AGENTGATEWAY_NAMESPACE `
        --ignore-not-found 2>$null

    Write-Host "${GREEN}Cleanup complete.${NC}"
    exit 0
}

$mode = switch ($Action) {
    '--cleanup' { 'cleanup' }
    { $_ -in '-h','--help' } { Show-Usage; exit 1 }
    '' { 'install' }
    $null { 'install' }
    default { Show-Usage; exit 1 }
}

if (-not $env:CLUSTER_CONTEXT) { $env:CLUSTER_CONTEXT = (& kubectl config current-context 2>$null) }

Require-Env @('AGENTGATEWAY_LICENSE_KEY','AGENTGATEWAY_VERSION',
              'AGENTGATEWAY_NAMESPACE','GATEWAY_API_VERSION',
              'AGENTGATEWAY_CONTROLLER_REPLICAS','CLUSTER_CONTEXT')

if ($mode -eq 'cleanup') { Invoke-Cleanup }

Write-Host ""
Write-Host "${BLUE}────────────────────────────────────────────────────────────${NC}"
Write-Host "${BLUE}  Installing Enterprise Agentgateway $($env:AGENTGATEWAY_VERSION)${NC}"
Write-Host "${BLUE}────────────────────────────────────────────────────────────${NC}"

Write-Host "${BLUE}Installing Kubernetes Gateway API CRDs ($($env:GATEWAY_API_VERSION))...${NC}"
& kubectl apply --context $env:CLUSTER_CONTEXT `
    -f "https://github.com/kubernetes-sigs/gateway-api/releases/download/$($env:GATEWAY_API_VERSION)/standard-install.yaml"

Write-Host "${BLUE}Checking for shared-CRD ownership conflicts with other Solo products...${NC}"
Transfer-SharedCrdOwnership -TargetRelease 'enterprise-agentgateway-crds' -TargetNamespace $env:AGENTGATEWAY_NAMESPACE

Write-Host "${BLUE}Installing Enterprise Agentgateway CRDs...${NC}"
& helm upgrade -i enterprise-agentgateway-crds `
    oci://us-docker.pkg.dev/solo-public/enterprise-agentgateway/charts/enterprise-agentgateway-crds `
    --create-namespace `
    --namespace $env:AGENTGATEWAY_NAMESPACE `
    --version $env:AGENTGATEWAY_VERSION `
    --kube-context $env:CLUSTER_CONTEXT

Write-Host "${BLUE}Installing Enterprise Agentgateway control plane (replicas=$($env:AGENTGATEWAY_CONTROLLER_REPLICAS))...${NC}"
& helm upgrade -i enterprise-agentgateway `
    oci://us-docker.pkg.dev/solo-public/enterprise-agentgateway/charts/enterprise-agentgateway `
    -n $env:AGENTGATEWAY_NAMESPACE `
    --version $env:AGENTGATEWAY_VERSION `
    --kube-context $env:CLUSTER_CONTEXT `
    --set-string "licensing.licenseKey=$($env:AGENTGATEWAY_LICENSE_KEY)" `
    --set "controller.replicaCount=$($env:AGENTGATEWAY_CONTROLLER_REPLICAS)"

Write-Host "${BLUE}Waiting for control plane rollout...${NC}"
& kubectl --context $env:CLUSTER_CONTEXT `
    rollout status -n $env:AGENTGATEWAY_NAMESPACE deployment/enterprise-agentgateway --timeout=300s

Write-Host "${BLUE}Applying data-plane Gateway (agentgateway-proxy)...${NC}"
& kubectl --context $env:CLUSTER_CONTEXT apply -f (Join-Path $SCRIPT_DIR 'manifests' 'gateway.yaml')

Write-Host "${BLUE}Waiting for data-plane Gateway to be programmed...${NC}"
& kubectl --context $env:CLUSTER_CONTEXT wait -n $env:AGENTGATEWAY_NAMESPACE `
    gateway/agentgateway-proxy --for=condition=Programmed --timeout=180s

Write-Host ""
Write-Host "${GREEN}Enterprise Agentgateway $($env:AGENTGATEWAY_VERSION) installed.${NC}"
Write-Host "${GREEN}Control plane pods:${NC}"
& kubectl --context $env:CLUSTER_CONTEXT -n $env:AGENTGATEWAY_NAMESPACE get pods
Write-Host ""
Write-Host "${GREEN}Data-plane Gateway:${NC}"
& kubectl --context $env:CLUSTER_CONTEXT -n $env:AGENTGATEWAY_NAMESPACE get gateway agentgateway-proxy
