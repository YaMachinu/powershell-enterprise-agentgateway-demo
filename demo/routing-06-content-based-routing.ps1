#!/usr/bin/env pwsh
# Pillar 2 · Case 6: content-based routing.
#
# Applies a demo-only HTTPRoute at /chat-content with two rules:
#   - x-model: mock   → mock-llm  AgentgatewayBackend
#   - (no header)     → openai    AgentgatewayBackend (fallback)
#
# Fires one request with each header value and shows the different
# `model` fields in the responses to prove the header drove the routing.

Set-StrictMode -Version Latest
$ErrorActionPreference = 'Continue'
$SCRIPT_DIR    = $PSScriptRoot
$MANIFESTS_DIR = (Resolve-Path (Join-Path $PSScriptRoot '..' 'manifests')).Path
. (Join-Path $PSScriptRoot '_common.ps1')
$CYAN="`e[0;36m"; $RED="`e[0;31m"; $GREEN="`e[0;32m"; $YELLOW="`e[0;33m"; $BOLD="`e[1m"; $NC="`e[0m"

if (-not $env:DEMO_USER_BOB)          { $env:DEMO_USER_BOB          = 'bob' }
if (-not $env:DEMO_USER_BOB_PASSWORD) { $env:DEMO_USER_BOB_PASSWORD = 'bob123' }

$ROUTE = Join-Path $MANIFESTS_DIR 'httproute-chat-content-based.yaml'

try {
    Write-DemoHeader 'Pillar 2 · LLM Routing — Content-Based Routing (by x-model header)'

    Write-DemoStep '1. Show the HTTPRoute'
    Show-File $ROUTE
    Wait-ForContinue

    Write-DemoStep '2. Apply the route'
    Invoke-ApplyAndWait $ROUTE

    Ensure-GatewayPortForward
    $TOKEN = Get-Jwt $env:DEMO_USER_BOB $env:DEMO_USER_BOB_PASSWORD

    Write-DemoStep '3. Request WITHOUT x-model — expect upstream model = openai (gpt-4o)'
    Invoke-GwPost '/chat-content/v1/chat/completions' `
        -H "Authorization: Bearer $TOKEN" `
        -H "x-user-id: $($env:DEMO_USER_BOB)" `
        -H 'Content-Type: application/json' `
        --data '{"model":"gpt-4o","messages":[{"role":"user","content":"hi"}]}' | Out-Null

    Write-DemoStep '4. Request WITH x-model: mock — expect mock-llm-1 as the model'
    Invoke-GwPost '/chat-content/v1/chat/completions' `
        -H "Authorization: Bearer $TOKEN" `
        -H "x-user-id: $($env:DEMO_USER_BOB)" `
        -H 'x-model: mock' `
        -H 'Content-Type: application/json' `
        --data '{"model":"gpt-4o","messages":[{"role":"user","content":"hi"}]}' | Out-Null

    Write-Host ''
    Write-Host "${GREEN}The model field flipped from gpt-* to mock-llm-1 just by setting x-model.${NC}"
    Write-Host "${YELLOW}Route is currently APPLIED. Press Enter to tear down.${NC}"
    Wait-ForContinue 'Press Enter to tear down and exit'
} finally {
    Invoke-DeleteAndWait $ROUTE
    Stop-PortForwards
}
