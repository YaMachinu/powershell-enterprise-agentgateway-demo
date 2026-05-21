#!/usr/bin/env pwsh
# Pillar 2 · Case 3: per-user rate limit (5 req/min by x-user-id).
#
# Applies policy-jwt + policy-ratelimit + ratelimitconfig. Fires 10 requests
# back-to-back — first 5 should succeed (200), requests 6–10 should be
# rate-limited (429). Reverts on exit.

Set-StrictMode -Version Latest
$ErrorActionPreference = 'Continue'
$SCRIPT_DIR    = $PSScriptRoot
$MANIFESTS_DIR = (Resolve-Path (Join-Path $PSScriptRoot '..' 'manifests')).Path
. (Join-Path $PSScriptRoot '_common.ps1')
$CYAN="`e[0;36m"; $RED="`e[0;31m"; $GREEN="`e[0;32m"; $YELLOW="`e[0;33m"; $BOLD="`e[1m"; $NC="`e[0m"

if (-not $env:DEMO_USER_BOB)          { $env:DEMO_USER_BOB          = 'bob' }
if (-not $env:DEMO_USER_BOB_PASSWORD) { $env:DEMO_USER_BOB_PASSWORD = 'bob123' }

$POLICY_JWT       = Join-Path $MANIFESTS_DIR 'policy-jwt.yaml'
$POLICY_RATELIMIT = Join-Path $MANIFESTS_DIR 'policy-ratelimit.yaml'
$RATELIMIT_CONFIG = Join-Path $MANIFESTS_DIR 'ratelimitconfig.yaml'

try {
    Write-DemoHeader 'Pillar 2 · LLM Routing — Rate Limit (5 req/min per x-user-id)'

    Write-DemoStep '1. Show the policy + RateLimitConfig'
    Show-File $POLICY_RATELIMIT
    Show-File $RATELIMIT_CONFIG
    Wait-ForContinue

    Write-DemoStep '2. Apply JWT + rate-limit policies'
    Invoke-ApplyAndWait $POLICY_JWT
    Invoke-ApplyAndWait $RATELIMIT_CONFIG
    Invoke-ApplyAndWait $POLICY_RATELIMIT

    Write-DemoStep "3. Fire 10 requests back-to-back as $($env:DEMO_USER_BOB)"
    Ensure-GatewayPortForward
    $TOKEN = Get-Jwt $env:DEMO_USER_BOB $env:DEMO_USER_BOB_PASSWORD
    for ($i = 1; $i -le 10; $i++) {
        $code = & curl -s -o /dev/null -w '%{http_code}' -X POST `
            "$($env:GATEWAY_URL)/chat/v1/chat/completions" `
            -H "Authorization: Bearer $TOKEN" `
            -H "x-user-id: $($env:DEMO_USER_BOB)" `
            -H 'Content-Type: application/json' `
            -d '{"model":"gpt-4o","messages":[{"role":"user","content":"hi"}]}'
        Write-Host "  request ${i}: HTTP $code"
    }

    Write-Host ''
    Write-Host "${GREEN}Expected: first 5 = 200, requests 6-10 = 429 (rate limited).${NC}"
    Write-Host "${YELLOW}Policies APPLIED. Inspect, then press Enter to revert.${NC}"
    Wait-ForContinue 'Press Enter to tear down and exit'
} finally {
    Invoke-DeleteAndWait $POLICY_RATELIMIT
    Invoke-DeleteAndWait $RATELIMIT_CONFIG
    Invoke-DeleteAndWait $POLICY_JWT
    Stop-PortForwards
}
