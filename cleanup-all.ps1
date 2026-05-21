#!/usr/bin/env pwsh

# Master cleanup — runs each installer in reverse order with --cleanup.
#
# Usage: cleanup-all.ps1
#
# Author: Brian Jimerson

Set-StrictMode -Version Latest
$ErrorActionPreference = 'Continue'

$BLUE = "`e[0;34m"
$RED  = "`e[0;31m"
$GREEN = "`e[0;32m"
$NC   = "`e[0m"

$SCRIPT_DIR = $PSScriptRoot

Write-Host ""
Write-Host "${RED}────────────────────────────────────────────────────────────${NC}"
Write-Host "${RED}  FULL TEARDOWN — Solo Enterprise for Agentgateway demo${NC}"
Write-Host "${RED}  Removes OBO, admin ingress, MCP/A2A apps, LLM backends,${NC}"
Write-Host "${RED}  ESO, Keycloak, observability, UI, and control plane.${NC}"
Write-Host "${RED}────────────────────────────────────────────────────────────${NC}"
$reply = Read-Host 'Are you sure? (y/n)'
if ($reply -notmatch '^[Yy]') { Write-Host 'Cleanup cancelled.'; exit 0 }

# Reverse order. Child scripts detect IsInputRedirected and skip their own prompts
# when invoked as a child process (stdin is not a TTY).
$steps = @(
    '09-install-obo',
    '08-install-admin-ingress',
    '07-install-mcp-agents',
    '06-install-llm-backends',
    '05-install-eso',
    '04-install-keycloak',
    '03-install-observability',
    '02-install-ui',
    '01-install-agentgateway'
)

foreach ($step in $steps) {
    Write-Host ""
    Write-Host "${BLUE}Running ${step}.ps1 --cleanup${NC}"
    # Pipe $null into the script so stdin is not a TTY → IsInputRedirected = $true,
    # which causes each cleanup function to skip its interactive confirmation.
    $null | & (Join-Path $SCRIPT_DIR "$step.ps1") --cleanup
}

Write-Host ""
Write-Host "${GREEN}Full cleanup complete.${NC}"
