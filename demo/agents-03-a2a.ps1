#!/usr/bin/env pwsh
# Pillar 3 · Case 3: Agent-to-Agent (A2A) task dispatch.
#
# No policies required — the a2a-agent Deployment + /a2a HTTPRoute are
# installed by 07-install-mcp-agents.ps1. The HTTPRoute has a URLRewrite
# filter that strips the /a2a prefix before the request reaches the agent.
# This script POSTs a JSON-RPC tasks/send message and shows the reply.

Set-StrictMode -Version Latest
$ErrorActionPreference = 'Continue'
$SCRIPT_DIR    = $PSScriptRoot
$MANIFESTS_DIR = (Resolve-Path (Join-Path $PSScriptRoot '..' 'manifests')).Path
. (Join-Path $PSScriptRoot '_common.ps1')
$CYAN="`e[0;36m"; $RED="`e[0;31m"; $GREEN="`e[0;32m"; $YELLOW="`e[0;33m"; $BOLD="`e[1m"; $NC="`e[0m"

if (-not $env:DEMO_USER_BOB)          { $env:DEMO_USER_BOB          = 'bob' }
if (-not $env:DEMO_USER_BOB_PASSWORD) { $env:DEMO_USER_BOB_PASSWORD = 'bob123' }

try {
    Write-DemoHeader 'Pillar 3 · Multi-Agent & Tool Workflows — A2A'

    Ensure-GatewayPortForward
    $TOKEN = Get-Jwt $env:DEMO_USER_BOB $env:DEMO_USER_BOB_PASSWORD

    $USER_PROMPT = 'hello from the demo — echo this back'
    $BODY = & jq -n --arg p $USER_PROMPT '{
      jsonrpc: "2.0",
      id: "1",
      method: "tasks/send",
      params: {
        id: "1",
        message: {
          role: "user",
          parts: [{type: "text", text: $p}]
        }
      }
    }'
    $BODY = $BODY -join "`n"

    Write-DemoStep '1. The outbound JSON-RPC request'
    Write-Prompt $USER_PROMPT
    $BODY | & jq .
    Wait-ForContinue

    Write-DemoStep '2. POST /a2a — extract just the result fields, not the full task history'
    Write-Host '  (the agent''s response includes the FULL task history, which after a few'
    Write-Host '   demo runs has hundreds of entries; we pull only what matters here.)'
    $OUT = [System.IO.Path]::GetTempFileName()
    try {
        $code = & curl -sS -o $OUT -w '%{http_code}' --max-time 15 -X POST `
            "$($env:GATEWAY_URL)/a2a" `
            -H "Authorization: Bearer $TOKEN" `
            -H 'Content-Type: application/json' `
            -d $BODY
        if ($code -match '^2..$') {
            Write-Host "  ${GREEN}→ HTTP $code${NC}"
        } else {
            Write-Host "  ${RED}→ HTTP $code${NC}"
        }
        try {
            & jq '{
              jsonrpc, id,
              state: .result.status.state,
              reply: .result.status.message.parts[0].text,
              history_messages: (.result.history | length)
            }' $OUT
            if ($LASTEXITCODE -ne 0) { throw 'jq failed' }
        } catch {
            $raw = Get-Content -Raw -LiteralPath $OUT -ErrorAction SilentlyContinue
            if ($raw) { Write-Host $raw.Substring(0, [Math]::Min(400, $raw.Length)) }
        }
    } finally {
        Remove-Item -LiteralPath $OUT -ErrorAction SilentlyContinue
    }

    Write-Host ''
    Write-Host "${GREEN}Expected:${NC} state=completed, reply echoes back our text, history grows by"
    Write-Host 'two messages (the user msg + the agent reply) on every tasks/send.'
} finally {
    Stop-PortForwards
}
