#!/usr/bin/env pwsh

# Enables on-behalf-of (RFC 8693) token exchange on the Enterprise
# Agentgateway control plane, applies the actor ServiceAccount, and exposes
# the STS endpoint through the admin Gateway on port 7777.
#
# The token-exchange configuration:
#   - issuer:            enterprise-agentgateway.<ns>.svc.cluster.local:7777
#   - subject validator: Keycloak remote JWKS (KEYCLOAK_JWKS_URL)
#   - actor validator:   k8s (accepts ServiceAccount tokens)
#   - api validator:     k8s
#
# Usage: 09-install-obo.ps1 [--cleanup]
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
    Write-Host "  --cleanup  Disable tokenExchange + remove SA + STS route"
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

function Invoke-Cleanup {
    Write-Host ""
    Write-Host "${RED}Disabling tokenExchange + removing OBO resources...${NC}"
    if (-not [System.Console]::IsInputRedirected) {
        $reply = Read-Host 'Are you sure? (y/n)'
        if ($reply -notmatch '^[Yy]') { Write-Host 'Cleanup cancelled.'; exit 0 }
    }

    & kubectl --context $env:CLUSTER_CONTEXT delete `
        -f (Join-Path $SCRIPT_DIR 'manifests' 'admin-route-sts.yaml') --ignore-not-found 2>$null
    & kubectl --context $env:CLUSTER_CONTEXT delete `
        -f (Join-Path $SCRIPT_DIR 'manifests' 'agent-service-account.yaml') --ignore-not-found 2>$null

    # Drop the sts listener from admin-proxy. Re-applying admin-gateway.yaml is
    # not a reversal — we have to remove the listener via kubectl patch.
    & kubectl --context $env:CLUSTER_CONTEXT -n $env:AGENTGATEWAY_NAMESPACE `
        patch gateway admin-proxy --type=json `
        -p='[{"op":"remove","path":"/spec/listeners/3"}]' 2>$null

    & helm upgrade -i enterprise-agentgateway `
        oci://us-docker.pkg.dev/solo-public/enterprise-agentgateway/charts/enterprise-agentgateway `
        -n $env:AGENTGATEWAY_NAMESPACE `
        --version $env:AGENTGATEWAY_VERSION `
        --kube-context $env:CLUSTER_CONTEXT `
        --reuse-values `
        --set tokenExchange.enabled=false 2>$null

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
              'AGENTGATEWAY_NAMESPACE','CLUSTER_CONTEXT',
              'KEYCLOAK_JWKS_URL')

if ($mode -eq 'cleanup') { Invoke-Cleanup }

Write-Host ""
Write-Host "${BLUE}────────────────────────────────────────────────────────────${NC}"
Write-Host "${BLUE}  Installing OBO / RFC 8693 token exchange${NC}"
Write-Host "${BLUE}────────────────────────────────────────────────────────────${NC}"

Write-Host "${BLUE}Re-applying agent gateway chart with tokenExchange.enabled=true...${NC}"
# --reuse-values keeps the license key + replica count + UI toggle from the
# earlier installs; we only flip on the tokenExchange block here.
& helm upgrade -i enterprise-agentgateway `
    oci://us-docker.pkg.dev/solo-public/enterprise-agentgateway/charts/enterprise-agentgateway `
    -n $env:AGENTGATEWAY_NAMESPACE `
    --version $env:AGENTGATEWAY_VERSION `
    --kube-context $env:CLUSTER_CONTEXT `
    --reuse-values `
    --set tokenExchange.enabled=true `
    --set "tokenExchange.issuer=enterprise-agentgateway.$($env:AGENTGATEWAY_NAMESPACE).svc.cluster.local:7777" `
    --set tokenExchange.tokenExpiration=4h `
    --set tokenExchange.subjectValidator.validatorType=remote `
    --set "tokenExchange.subjectValidator.remoteConfig.url=$($env:KEYCLOAK_JWKS_URL)" `
    --set tokenExchange.actorValidator.validatorType=k8s `
    --set tokenExchange.apiValidator.validatorType=k8s

Write-Host "${BLUE}Waiting for control plane to re-roll with tokenExchange...${NC}"
& kubectl --context $env:CLUSTER_CONTEXT -n $env:AGENTGATEWAY_NAMESPACE `
    rollout status deploy/enterprise-agentgateway --timeout=300s

Write-Host "${BLUE}Applying agent ServiceAccount (agentgateway-demo/agent-sa)...${NC}"
& kubectl --context $env:CLUSTER_CONTEXT apply `
    -f (Join-Path $SCRIPT_DIR 'manifests' 'agent-service-account.yaml')

Write-Host "${BLUE}Adding STS listener to admin-proxy + HTTPRoute...${NC}"
& kubectl --context $env:CLUSTER_CONTEXT apply `
    -f (Join-Path $SCRIPT_DIR 'manifests' 'admin-gateway.yaml')
& kubectl --context $env:CLUSTER_CONTEXT apply `
    -f (Join-Path $SCRIPT_DIR 'manifests' 'admin-route-sts.yaml')

$ADMIN_LB = & kubectl --context $env:CLUSTER_CONTEXT -n $env:AGENTGATEWAY_NAMESPACE `
    get gateway admin-proxy `
    -o "jsonpath={.status.addresses[0].value}" 2>$null
if (-not $ADMIN_LB) { $ADMIN_LB = '<pending>' }

Write-Host ""
Write-Host "${GREEN}OBO token exchange installed.${NC}"
Write-Host "${GREEN}STS endpoint:${NC} http://${ADMIN_LB}:7777"
Write-Host "${GREEN}Actor SA:${NC}     agentgateway-demo/agent-sa"
Write-Host ""
Write-Host "${BLUE}# Paste this so demo/security-03-obo.ps1 hits the LB directly:${NC}"
Write-Host "`$env:STS_URL = 'http://${ADMIN_LB}:7777'"
