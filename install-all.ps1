#!/usr/bin/env pwsh

# Master installer — runs 01 through 09 (infrastructure only) in order,
# stopping on the first failure.
#
# No demo policies are applied by install. Each demo script under `demo/`
# owns its own policy lifecycle (show -> apply -> test -> revert-on-exit).
#
# Usage: install-all.ps1
#
# Pair with cleanup-all.ps1 (which runs the same scripts in reverse with
# --cleanup).
#
# Author: Brian Jimerson

Set-StrictMode -Version Latest
$ErrorActionPreference = 'Continue'

$BLUE = "`e[0;34m"
$RED  = "`e[0;31m"
$GREEN = "`e[0;32m"
$NC   = "`e[0m"

$SCRIPT_DIR = $PSScriptRoot

# Basic sanity check: env.ps1 must be loaded — the individual installers all
# require at least AGENTGATEWAY_LICENSE_KEY + OPENAI_API_KEY. Failing fast
# here is nicer than watching step 1 die after the Helm pull.
foreach ($v in @('AGENTGATEWAY_LICENSE_KEY','OPENAI_API_KEY')) {
    $val = (Get-Item "env:$v" -ErrorAction SilentlyContinue).Value
    if (-not $val) {
        Write-Host "${RED}ERROR: $v is not set. Source your env.ps1 in ${SCRIPT_DIR} first.${NC}"
        exit 1
    }
}

Write-Host ""
Write-Host "${BLUE}────────────────────────────────────────────────────────────${NC}"
Write-Host "${BLUE}  Installing the full Enterprise Agentgateway infrastructure${NC}"
Write-Host "${BLUE}  (01 -> 09 in order; stops on first failure)${NC}"
Write-Host "${BLUE}────────────────────────────────────────────────────────────${NC}"

$STEPS = @(
    '01-install-agentgateway.ps1',
    '02-install-ui.ps1',
    '03-install-observability.ps1',
    '04-install-keycloak.ps1',
    '05-install-eso.ps1',
    '06-install-llm-backends.ps1',
    '07-install-mcp-agents.ps1',
    '08-install-admin-ingress.ps1',
    '09-install-obo.ps1'
)

$start = Get-Date
foreach ($step in $STEPS) {
    Write-Host ""
    Write-Host "${BLUE}▶ Running ${step}${NC}"
    & (Join-Path $SCRIPT_DIR $step)
    if ($LASTEXITCODE -ne 0) {
        Write-Host ""
        Write-Host "${RED}✗ ${step} failed. Aborting.${NC}"
        exit 1
    }
}
$elapsed = [int]((Get-Date) - $start).TotalSeconds

$agwNs = if ($env:AGENTGATEWAY_NAMESPACE) { $env:AGENTGATEWAY_NAMESPACE } else { 'agentgateway-system' }

Write-Host ""
Write-Host "${GREEN}────────────────────────────────────────────────────────────${NC}"
Write-Host "${GREEN}  Install complete in ${elapsed}s.${NC}"
Write-Host "${GREEN}────────────────────────────────────────────────────────────${NC}"
Write-Host ""
Write-Host "${GREEN}Next:${NC}"
Write-Host "  kubectl -n ${agwNs} get pods"
Write-Host "  ./demo/routing-01-happy-path.ps1"
Write-Host "  ./demo/security-01-jwt.ps1"
Write-Host "  ./demo/observability-01-grafana.ps1"
Write-Host ""
Write-Host "${GREEN}See demo-walkthrough.md for the presenter script.${NC}"
