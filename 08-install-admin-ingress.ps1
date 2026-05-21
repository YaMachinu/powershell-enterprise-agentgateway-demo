#!/usr/bin/env pwsh

# Stands up a second Gateway (admin-proxy) in the enterprise-agentgateway
# class with listeners for Keycloak (18080), Grafana (3000), and the Solo
# Enterprise UI (4000). One LoadBalancer with three ports replaces the
# three `kubectl port-forward` tabs from the old pre-flight.
#
# Usage: 08-install-admin-ingress.ps1 [--cleanup]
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

$MANIFESTS = @(
    'admin-gateway.yaml',
    'admin-route-keycloak.yaml',
    'admin-route-grafana.yaml',
    'admin-route-ui.yaml'
)

function Show-Usage {
    Write-Host "Usage: $($MyInvocation.ScriptName) [--cleanup]"
    Write-Host "  --cleanup  Delete the admin Gateway + 3 admin HTTPRoutes"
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
    Write-Host "${RED}Removing admin-proxy Gateway + admin HTTPRoutes...${NC}"
    if (-not [System.Console]::IsInputRedirected) {
        $reply = Read-Host 'Are you sure? (y/n)'
        if ($reply -notmatch '^[Yy]') { Write-Host 'Cleanup cancelled.'; exit 0 }
    }
    # Delete in reverse apply order (routes before Gateway).
    for ($i = $MANIFESTS.Count - 1; $i -ge 0; $i--) {
        & kubectl --context $env:CLUSTER_CONTEXT delete `
            -f (Join-Path $SCRIPT_DIR 'manifests' $MANIFESTS[$i]) `
            --ignore-not-found 2>$null
    }
    Write-Host "${GREEN}Cleanup complete.${NC}"
    exit 0
}

# Poll `kubectl get gateway -o jsonpath=...` until an address appears or
# we run out of attempts. Returns the address on success, empty on timeout.
function Wait-ForLb {
    param(
        [string]$Namespace,
        [string]$Name,
        [int]$MaxAttempts = 60  # 60 × 5s = 5 minutes
    )
    for ($i = 1; $i -le $MaxAttempts; $i++) {
        $addr = & kubectl --context $env:CLUSTER_CONTEXT -n $Namespace `
            get gateway $Name `
            -o "jsonpath={.status.addresses[0].value}" 2>$null
        if ($addr) { return $addr }
        Start-Sleep -Seconds 5
    }
    return ''
}

$mode = switch ($Action) {
    '--cleanup' { 'cleanup' }
    { $_ -in '-h','--help' } { Show-Usage; exit 1 }
    '' { 'install' }
    $null { 'install' }
    default { Show-Usage; exit 1 }
}

if (-not $env:CLUSTER_CONTEXT) { $env:CLUSTER_CONTEXT = (& kubectl config current-context 2>$null) }

Require-Env @('CLUSTER_CONTEXT','AGENTGATEWAY_NAMESPACE')

if ($mode -eq 'cleanup') { Invoke-Cleanup }

Write-Host ""
Write-Host "${BLUE}────────────────────────────────────────────────────────────${NC}"
Write-Host "${BLUE}  Installing admin ingress (Gateway + 3 HTTPRoutes)${NC}"
Write-Host "${BLUE}────────────────────────────────────────────────────────────${NC}"

foreach ($m in $MANIFESTS) {
    Write-Host "${BLUE}Applying ${m}...${NC}"
    & kubectl --context $env:CLUSTER_CONTEXT apply `
        -f (Join-Path $SCRIPT_DIR 'manifests' $m)
}

Write-Host ""
Write-Host "${BLUE}Waiting for admin-proxy LoadBalancer address (up to 5 min)...${NC}"
$ADMIN_LB = Wait-ForLb -Namespace $env:AGENTGATEWAY_NAMESPACE -Name 'admin-proxy'
if (-not $ADMIN_LB) {
    Write-Host "${RED}WARNING: admin-proxy never got a LoadBalancer address.${NC}"
    Write-Host "${RED}Check 'kubectl -n $($env:AGENTGATEWAY_NAMESPACE) get gateway admin-proxy' and 'kubectl get svc'.${NC}"
    $ADMIN_LB = '<pending>'
}

Write-Host "${BLUE}Looking up main agentgateway-proxy address...${NC}"
$MAIN_LB = & kubectl --context $env:CLUSTER_CONTEXT -n $env:AGENTGATEWAY_NAMESPACE `
    get gateway agentgateway-proxy `
    -o "jsonpath={.status.addresses[0].value}" 2>$null
if (-not $MAIN_LB) { $MAIN_LB = '<pending>' }

Write-Host ""
Write-Host "${GREEN}────────────────────────────────────────────────────────────${NC}"
Write-Host "${GREEN}  Admin ingress installed.${NC}"
Write-Host "${GREEN}────────────────────────────────────────────────────────────${NC}"
Write-Host ""
Write-Host "${GREEN}Main gateway:       ${NC}http://${MAIN_LB}:8080"
Write-Host "${GREEN}Keycloak:           ${NC}http://${ADMIN_LB}:18080"
Write-Host "${GREEN}Grafana:            ${NC}http://${ADMIN_LB}:3000   (admin / admin)"
Write-Host "${GREEN}Solo Enterprise UI: ${NC}http://${ADMIN_LB}:4000/age/"
Write-Host "${GREEN}STS (OBO):          ${NC}http://${ADMIN_LB}:7777   (active after 09-install-obo.ps1)"
Write-Host ""
Write-Host "${BLUE}# Paste this into your shell so demo/*.ps1 scripts hit the LB${NC}"
Write-Host "${BLUE}# directly (skipping kubectl port-forward):${NC}"
Write-Host ""
Write-Host "`$env:GATEWAY_URL = 'http://${MAIN_LB}:8080'"
Write-Host "`$env:KEYCLOAK_URL = 'http://${ADMIN_LB}:18080'"
Write-Host "`$env:STS_URL = 'http://${ADMIN_LB}:7777'"
