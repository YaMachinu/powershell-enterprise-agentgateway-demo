#!/usr/bin/env pwsh

# Installs the LLM backends for the demo:
#   - Mock LLM Deployment/Service (failover target)
#   - AgentgatewayBackend for OpenAI (primary)
#   - AgentgatewayBackend for mock (failover)
#   - AgentgatewayBackend with two priority groups (what the /chat route uses)
#   - HTTPRoute exposing /chat on the data-plane Gateway
#
# Usage: 06-install-llm-backends.ps1 [--cleanup]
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
    Write-Host "${RED}Removing LLM backends + chat HTTPRoute + mock-llm...${NC}"
    if (-not [System.Console]::IsInputRedirected) {
        $reply = Read-Host 'Are you sure? (y/n)'
        if ($reply -notmatch '^[Yy]') { Write-Host 'Cleanup cancelled.'; exit 0 }
    }

    & kubectl --context $env:CLUSTER_CONTEXT delete `
        -f (Join-Path $SCRIPT_DIR 'manifests' 'httproute-chat.yaml') --ignore-not-found 2>$null
    & kubectl --context $env:CLUSTER_CONTEXT delete `
        -f (Join-Path $SCRIPT_DIR 'manifests' 'agentgatewaybackend-multi.yaml') --ignore-not-found 2>$null
    & kubectl --context $env:CLUSTER_CONTEXT delete `
        -f (Join-Path $SCRIPT_DIR 'manifests' 'agentgatewaybackend-mock.yaml') --ignore-not-found 2>$null
    & kubectl --context $env:CLUSTER_CONTEXT delete `
        -f (Join-Path $SCRIPT_DIR 'manifests' 'agentgatewaybackend-openai.yaml') --ignore-not-found 2>$null
    & kubectl --context $env:CLUSTER_CONTEXT delete `
        -f (Join-Path $SCRIPT_DIR 'manifests' 'mock-llm-deployment.yaml') --ignore-not-found 2>$null
    & kubectl --context $env:CLUSTER_CONTEXT delete namespace $env:DEMO_APPS_NAMESPACE `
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

Require-Env @('CLUSTER_CONTEXT','AGENTGATEWAY_NAMESPACE','DEMO_APPS_NAMESPACE')

if ($mode -eq 'cleanup') { Invoke-Cleanup }

Write-Host ""
Write-Host "${BLUE}────────────────────────────────────────────────────────────${NC}"
Write-Host "${BLUE}  Installing LLM backends + /chat route${NC}"
Write-Host "${BLUE}────────────────────────────────────────────────────────────${NC}"

& kubectl --context $env:CLUSTER_CONTEXT create namespace $env:DEMO_APPS_NAMESPACE `
    --dry-run=client -o yaml | & kubectl --context $env:CLUSTER_CONTEXT apply -f -

Write-Host "${BLUE}Applying mock-llm Deployment + Service...${NC}"
& kubectl --context $env:CLUSTER_CONTEXT apply -f (Join-Path $SCRIPT_DIR 'manifests' 'mock-llm-deployment.yaml')
& kubectl --context $env:CLUSTER_CONTEXT -n $env:DEMO_APPS_NAMESPACE `
    rollout status deploy/mock-llm --timeout=180s

Write-Host "${BLUE}Applying AgentgatewayBackends (openai, mock, multi)...${NC}"
& kubectl --context $env:CLUSTER_CONTEXT apply -f (Join-Path $SCRIPT_DIR 'manifests' 'agentgatewaybackend-openai.yaml')
& kubectl --context $env:CLUSTER_CONTEXT apply -f (Join-Path $SCRIPT_DIR 'manifests' 'agentgatewaybackend-mock.yaml')
& kubectl --context $env:CLUSTER_CONTEXT apply -f (Join-Path $SCRIPT_DIR 'manifests' 'agentgatewaybackend-multi.yaml')

Write-Host "${BLUE}Applying /chat HTTPRoute...${NC}"
& kubectl --context $env:CLUSTER_CONTEXT apply -f (Join-Path $SCRIPT_DIR 'manifests' 'httproute-chat.yaml')

Write-Host ""
Write-Host "${GREEN}LLM backends installed.${NC}"
& kubectl --context $env:CLUSTER_CONTEXT -n $env:AGENTGATEWAY_NAMESPACE `
    get agentgatewaybackend,httproute
