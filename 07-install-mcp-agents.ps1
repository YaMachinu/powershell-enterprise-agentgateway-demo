#!/usr/bin/env pwsh

# Installs the MCP multiplexing + A2A demo workloads and their routes.
#
# Deploys:
#   - mcp-server-everything (time/weather/math tools)
#   - mcp-tools-extra        (2nd mcp-server-everything instance for multiplexing)
#   - a2a-agent             (Solo sample A2A echo agent)
#   - AgentgatewayBackend federating both MCP servers
#   - HTTPRoutes for /mcp and /a2a on the data-plane proxy
#
# Usage: 07-install-mcp-agents.ps1 [--cleanup]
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

function Show-Usage { Write-Host "Usage: $($MyInvocation.ScriptName) [--cleanup]" }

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
    Write-Host "${RED}Removing MCP + A2A resources...${NC}"
    if (-not [System.Console]::IsInputRedirected) {
        $reply = Read-Host 'Are you sure? (y/n)'
        if ($reply -notmatch '^[Yy]') { Write-Host 'Cleanup cancelled.'; exit 0 }
    }
    foreach ($f in @('httproute-a2a.yaml','httproute-mcp.yaml','referencegrant-a2a.yaml',
                     'agentgatewaybackend-mcp.yaml',
                     'a2a-agent.yaml','mcp-tools-extra.yaml','mcp-everything.yaml')) {
        & kubectl --context $env:CLUSTER_CONTEXT delete `
            -f (Join-Path $SCRIPT_DIR 'manifests' $f) --ignore-not-found 2>$null
    }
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

Require-Env @('CLUSTER_CONTEXT','AGENTGATEWAY_NAMESPACE','DEMO_APPS_NAMESPACE')

if ($mode -eq 'cleanup') { Invoke-Cleanup }

Write-Host ""
Write-Host "${BLUE}────────────────────────────────────────────────────────────${NC}"
Write-Host "${BLUE}  Installing MCP servers + A2A agent${NC}"
Write-Host "${BLUE}────────────────────────────────────────────────────────────${NC}"

& kubectl --context $env:CLUSTER_CONTEXT create namespace $env:DEMO_APPS_NAMESPACE `
    --dry-run=client -o yaml | & kubectl --context $env:CLUSTER_CONTEXT apply -f -

Write-Host "${BLUE}Deploying mcp-server-everything...${NC}"
& kubectl --context $env:CLUSTER_CONTEXT apply -f (Join-Path $SCRIPT_DIR 'manifests' 'mcp-everything.yaml')

Write-Host "${BLUE}Deploying mcp-tools-extra...${NC}"
& kubectl --context $env:CLUSTER_CONTEXT apply -f (Join-Path $SCRIPT_DIR 'manifests' 'mcp-tools-extra.yaml')

Write-Host "${BLUE}Deploying a2a-agent...${NC}"
& kubectl --context $env:CLUSTER_CONTEXT apply -f (Join-Path $SCRIPT_DIR 'manifests' 'a2a-agent.yaml')

foreach ($d in @('mcp-server-everything','mcp-tools-extra','a2a-agent')) {
    & kubectl --context $env:CLUSTER_CONTEXT -n $env:DEMO_APPS_NAMESPACE `
        rollout status "deploy/$d" --timeout=300s
}

Write-Host "${BLUE}Applying mcp-federated AgentgatewayBackend...${NC}"
& kubectl --context $env:CLUSTER_CONTEXT apply -f (Join-Path $SCRIPT_DIR 'manifests' 'agentgatewaybackend-mcp.yaml')

Write-Host "${BLUE}Applying ReferenceGrant (agentgateway-system HTTPRoute -> a2a-agent Service)...${NC}"
& kubectl --context $env:CLUSTER_CONTEXT apply -f (Join-Path $SCRIPT_DIR 'manifests' 'referencegrant-a2a.yaml')

Write-Host "${BLUE}Applying /mcp and /a2a HTTPRoutes...${NC}"
& kubectl --context $env:CLUSTER_CONTEXT apply -f (Join-Path $SCRIPT_DIR 'manifests' 'httproute-mcp.yaml')
& kubectl --context $env:CLUSTER_CONTEXT apply -f (Join-Path $SCRIPT_DIR 'manifests' 'httproute-a2a.yaml')

Write-Host ""
Write-Host "${GREEN}MCP + A2A workloads installed.${NC}"
& kubectl --context $env:CLUSTER_CONTEXT -n $env:DEMO_APPS_NAMESPACE get pods,svc
