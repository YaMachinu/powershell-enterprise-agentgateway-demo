#!/usr/bin/env pwsh
# Pillar 2 · Case 1: happy-path chat completion through the gateway.
#
# No policies required — this is the baseline path. The /chat HTTPRoute and
# multi-provider AgentgatewayBackend are installed by 06-install-llm-backends.ps1.
# Fetches a JWT (so the request carries an identity) and POSTs a small
# chat-completion request; OpenAI should reply.

Set-StrictMode -Version Latest
$ErrorActionPreference = 'Continue'
$SCRIPT_DIR    = $PSScriptRoot
$MANIFESTS_DIR = (Resolve-Path (Join-Path $PSScriptRoot '..' 'manifests')).Path
. (Join-Path $PSScriptRoot '_common.ps1')
$CYAN="`e[0;36m"; $RED="`e[0;31m"; $GREEN="`e[0;32m"; $YELLOW="`e[0;33m"; $BOLD="`e[1m"; $NC="`e[0m"

if (-not $env:DEMO_USER_BOB)          { $env:DEMO_USER_BOB          = 'bob' }
if (-not $env:DEMO_USER_BOB_PASSWORD) { $env:DEMO_USER_BOB_PASSWORD = 'bob123' }

try {
    Write-DemoHeader 'Pillar 2 · LLM Routing — Happy Path'

    Write-DemoStep "1. Fetch a JWT from Keycloak (as $($env:DEMO_USER_BOB))"
    $TOKEN = Get-Jwt $env:DEMO_USER_BOB $env:DEMO_USER_BOB_PASSWORD
    Write-Host "${CYAN}# decoded claims:${NC}"
    $claims = ConvertFrom-Jwt $TOKEN
    [pscustomobject]@{
        iss                = $claims['iss']
        sub                = $claims['sub']
        preferred_username = $claims['preferred_username']
        exp                = $claims['exp']
    } | ConvertTo-Json

    Write-DemoStep '2. POST /chat/v1/chat/completions'
    $body = @'
{
  "model": "gpt-4o",
  "messages": [
    {"role": "system", "content": "You are a concise assistant."},
    {"role": "user",   "content": "Say hello from Solo Agentgateway in one sentence."}
  ]
}
'@
    Invoke-GwPost '/chat/v1/chat/completions' `
        -H "Authorization: Bearer $TOKEN" `
        -H "x-user-id: $($env:DEMO_USER_BOB)" `
        -H 'Content-Type: application/json' `
        --data $body | Out-Null

    Write-Host ''
    Write-Host "${GREEN}Expected: a short assistant response from gpt-4o, model field set to gpt-4o.${NC}"
} finally {
    Stop-PortForwards
}
