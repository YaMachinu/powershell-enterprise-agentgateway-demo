#!/usr/bin/env pwsh
# Pillar 2 · Case 4: prompt caching.
#
# Applies policy-promptcache.yaml, which enables provider-native prompt
# caching on /chat (useful for long system prompts + repeated tool defs).
# Effective metrics are provider-dependent:
#   - Anthropic / Bedrock will surface cached_input_tokens in usage.
#   - OpenAI's cache_hit telemetry is opaque through the API; the Solo
#     Enterprise UI surfaces it on the latency dashboard.
#
# This demo shows the policy is applied and fires two identical requests.
# Inspect Solo UI → Dashboards → Token & Cost to see cache-hit reporting.

Set-StrictMode -Version Latest
$ErrorActionPreference = 'Continue'
$SCRIPT_DIR    = $PSScriptRoot
$MANIFESTS_DIR = (Resolve-Path (Join-Path $PSScriptRoot '..' 'manifests')).Path
. (Join-Path $PSScriptRoot '_common.ps1')
$CYAN="`e[0;36m"; $RED="`e[0;31m"; $GREEN="`e[0;32m"; $YELLOW="`e[0;33m"; $BOLD="`e[1m"; $NC="`e[0m"

if (-not $env:DEMO_USER_BOB)          { $env:DEMO_USER_BOB          = 'bob' }
if (-not $env:DEMO_USER_BOB_PASSWORD) { $env:DEMO_USER_BOB_PASSWORD = 'bob123' }

$POLICY_CACHE = Join-Path $MANIFESTS_DIR 'policy-promptcache.yaml'

try {
    Write-DemoHeader 'Pillar 2 · LLM Routing — Prompt Caching'

    Write-DemoStep '1. Show the prompt-cache policy'
    Show-File $POLICY_CACHE
    Wait-ForContinue

    Write-DemoStep '2. Apply the policy'
    Invoke-ApplyAndWait $POLICY_CACHE

    Write-DemoStep '3. Fire two identical /chat requests — second one is a cache candidate'
    Ensure-GatewayPortForward
    $TOKEN = Get-Jwt $env:DEMO_USER_BOB $env:DEMO_USER_BOB_PASSWORD
    $SYSTEM_PROMPT = 'You are an assistant that repeats the system context verbatim then answers briefly. The system context is: Solo Enterprise for Agentgateway provides a unified AI control plane with LLM routing, policy-driven governance, MCP + A2A support, and deep observability.'
    $USER_PROMPT   = 'List two benefits of an AI gateway in one short sentence each.'
    $sysHead = $SYSTEM_PROMPT.Substring(0, [Math]::Min(100, $SYSTEM_PROMPT.Length))
    Write-Host "${CYAN}system prompt →${NC} ${sysHead}…"
    Write-Prompt $USER_PROMPT
    $BODY = (@{
        model    = 'gpt-4o'
        messages = @(
            @{ role = 'system'; content = $SYSTEM_PROMPT }
            @{ role = 'user';   content = $USER_PROMPT }
        )
    } | ConvertTo-Json -Compress -Depth 10)
    for ($i = 1; $i -le 2; $i++) {
        Write-Host ''
        Write-Host "${CYAN}# request ${i}:${NC}"
        Invoke-GwPost '/chat/v1/chat/completions' `
            -H "Authorization: Bearer $TOKEN" `
            -H "x-user-id: $($env:DEMO_USER_BOB)" `
            -H 'Content-Type: application/json' `
            --data $BODY | Out-Null
    }

    Write-Host ''
    Write-Host "${GREEN}Caching metrics surface in the Solo Enterprise UI's dashboards.${NC}"
    Write-Host "${GREEN}Hitting a Bedrock/Anthropic backend makes the cache hit visible in usage.cached_input_tokens.${NC}"
    Write-Host "${YELLOW}Policy APPLIED. Inspect, then press Enter to revert.${NC}"
    Wait-ForContinue 'Press Enter to tear down and exit'
} finally {
    Invoke-DeleteAndWait $POLICY_CACHE
    Stop-PortForwards
}
