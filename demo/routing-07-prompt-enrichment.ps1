#!/usr/bin/env pwsh
# Pillar 2 · Case 7: prompt enrichment.
#
# Applies `EnterpriseAgentgatewayPolicy.backend.ai.promptEnrichment` with
# a prepended system message instructing the model to respond in pirate
# speak. Fires a plain user question; the response should be visibly
# pirate-themed — proving the system message landed before the app's
# request reached the provider.
#
# If the installed chart version doesn't expose the promptEnrichment
# field, applying the policy will fail with "unknown field
# spec.backend.ai.promptEnrichment". In that case the feature needs a
# newer chart — the rest of this script won't run.

Set-StrictMode -Version Latest
$ErrorActionPreference = 'Continue'
$SCRIPT_DIR    = $PSScriptRoot
$MANIFESTS_DIR = (Resolve-Path (Join-Path $PSScriptRoot '..' 'manifests')).Path
. (Join-Path $PSScriptRoot '_common.ps1')
$CYAN="`e[0;36m"; $RED="`e[0;31m"; $GREEN="`e[0;32m"; $YELLOW="`e[0;33m"; $BOLD="`e[1m"; $NC="`e[0m"

if (-not $env:DEMO_USER_BOB)          { $env:DEMO_USER_BOB          = 'bob' }
if (-not $env:DEMO_USER_BOB_PASSWORD) { $env:DEMO_USER_BOB_PASSWORD = 'bob123' }

$POLICY = Join-Path $MANIFESTS_DIR 'policy-promptenrichment.yaml'

try {
    Write-DemoHeader 'Pillar 2 · LLM Routing — Prompt Enrichment (pirate mode)'

    Ensure-GatewayPortForward
    $TOKEN = Get-Jwt $env:DEMO_USER_BOB $env:DEMO_USER_BOB_PASSWORD

    $USER_PROMPT = 'Describe a sunset in one sentence.'

    # Compact one-shot helper: POST + extract just {model, content}.
    # We do NOT pipe Invoke-GwPost into jq — Invoke-GwPost emits a colored "# HTTP 200"
    # preamble before the JSON, which jq can't parse. Use a focused curl
    # that returns just the body so jq can chew it.
    function Invoke-Chat {
        Write-Prompt $USER_PROMPT
        $body = (@{ model = 'gpt-4o'; messages = @(@{ role = 'user'; content = $USER_PROMPT }) } | ConvertTo-Json -Compress -Depth 10)
        $resp = & curl -sS --max-time 15 -X POST `
            "$($env:GATEWAY_URL)/chat/v1/chat/completions" `
            -H "Authorization: Bearer $TOKEN" `
            -H "x-user-id: $($env:DEMO_USER_BOB)" `
            -H 'Content-Type: application/json' `
            --data $body
        $resp | & jq '{model, content: .choices[0].message.content}'
    }

    Write-DemoStep '1. Baseline response (no enrichment applied)'
    Invoke-Chat

    Write-DemoStep '2. Show the prompt-enrichment policy'
    Show-File $POLICY
    Wait-ForContinue

    Write-DemoStep '3. Apply the policy'
    Invoke-ApplyAndWait $POLICY
    # Give the controller a beat to push the new policy to the proxy.
    Start-Sleep -Seconds 2

    Write-DemoStep '4. Same request — same user prompt, but the policy now prepends'
    Write-Host "${CYAN}prepended system →${NC} You are a pirate. Always respond in pirate speak..."
    Invoke-Chat

    Write-Host ''
    Write-Host "${GREEN}The enriched response should be in pirate speak — the app's user message was${NC}"
    Write-Host "${GREEN}unchanged, but a platform-owned system message shaped the model's response.${NC}"
    Write-Host "${YELLOW}Policy APPLIED. Press Enter to revert.${NC}"
    Wait-ForContinue 'Press Enter to tear down and exit'
} finally {
    Invoke-DeleteAndWait $POLICY
    Stop-PortForwards
}
