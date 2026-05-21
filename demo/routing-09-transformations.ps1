#!/usr/bin/env pwsh
# Pillar 2 · Case 9: request/response transformations.
#
# ─────────────────────────────────────────────────────────────────────
# WHY THIS PATTERN
# ─────────────────────────────────────────────────────────────────────
# The gateway sits IN-LINE with every LLM request, so it can rewrite
# both the outbound request and the inbound response without the app
# or the LLM provider knowing. Two common use cases:
#
#   - Compliance overrides: force temperature=0 (deterministic) for
#     auditability, regardless of what the app asks for. The app's
#     temperature: 0.9 still ships, but `backend.ai.overrides` rewrites
#     the field before it leaves the gateway.
#
#   - Header hygiene: strip provider-specific identifiers from the
#     response (x-request-id leaks OpenAI's internal request ID),
#     and add gateway-owned identity headers (x-served-by) so clients
#     know which gateway served them.
#
# ─────────────────────────────────────────────────────────────────────
# FLOW DIAGRAM
# ─────────────────────────────────────────────────────────────────────
#
#                   ┌────────────────────────────────────────┐
#                   │  Gateway with chat-transformations     │
#   ┌────────┐      │                                        │       ┌─────────┐
#   │ Client │ ───▶ │ ① REQUEST transform                    │ ───▶ │ OpenAI  │
#   │        │      │   backend.ai.overrides                 │       │         │
#   │ temp:  │      │   forces temperature: 0                │       │ sees    │
#   │  0.9   │      │   (app stays unchanged)                │       │ temp:0  │
#   └────────┘      │                                        │       └─────────┘
#                   │ ② RESPONSE transform                   │            │
#                   │   traffic.headerModifiers.response     │            │
#                   │   - add x-served-by: enterprise-agw    │            │
#                   │   - remove x-request-id (upstream)     │            ▼
#                   │                                        │  upstream returns
#                   │ ◀──────────────────────────────────────│  response w/ headers
#                   └────────────────────────────────────────┘
#                                        │
#                                        ▼
#                          Client receives:
#                            x-served-by: enterprise-agw  (added)
#                            <no x-request-id>            (stripped)
#                            content: deterministic answer
#
# Two notes that always come up in audience questions:
#
#   - `backend.ai.overrides` vs `defaults`: 'defaults' only sets fields
#     that are ABSENT; 'overrides' force-overwrites. Use overrides for
#     compliance, defaults for sensible-baseline behavior.
#
#   - `traffic.headerModifiers` vs `traffic.transformation`:
#     `transformation` is for HTTP routes; `headerModifiers` is the
#     Gateway-API-style filter that runs on the LLM-protocol path. We
#     use headerModifiers here because /chat goes through the AI-aware
#     backend, not the plain HTTP path.

Set-StrictMode -Version Latest
$ErrorActionPreference = 'Continue'
$SCRIPT_DIR    = $PSScriptRoot
$MANIFESTS_DIR = (Resolve-Path (Join-Path $PSScriptRoot '..' 'manifests')).Path
. (Join-Path $PSScriptRoot '_common.ps1')
$CYAN="`e[0;36m"; $RED="`e[0;31m"; $GREEN="`e[0;32m"; $YELLOW="`e[0;33m"; $BOLD="`e[1m"; $NC="`e[0m"

if (-not $env:DEMO_USER_BOB)          { $env:DEMO_USER_BOB          = 'bob' }
if (-not $env:DEMO_USER_BOB_PASSWORD) { $env:DEMO_USER_BOB_PASSWORD = 'bob123' }

$POLICY = Join-Path $MANIFESTS_DIR 'policy-transformation.yaml'

function Show-XformOverview {
    Write-Host ''
    Write-Host "${CYAN}─────────────────────────────────────────────────────────────────${NC}"
    Write-Host "${CYAN}  Why request/response transformations${NC}"
    Write-Host "${CYAN}─────────────────────────────────────────────────────────────────${NC}"
    Write-Host '  The gateway sits in-line with every LLM call, so it can rewrite'
    Write-Host '  both the outbound request and the inbound response without the'
    Write-Host '  app or LLM provider knowing. Demo covers:'
    Write-Host "    - ${YELLOW}Request transform${NC}: force temperature=0 (compliance)."
    Write-Host "    - ${YELLOW}Response transform${NC}: strip provider-specific x-request-id,"
    Write-Host '      add gateway-owned x-served-by header.'
    Write-Host ''
    Write-Host "${CYAN}─────────────────────────────────────────────────────────────────${NC}"
    Write-Host "${CYAN}  Flow${NC}"
    Write-Host "${CYAN}─────────────────────────────────────────────────────────────────${NC}"
    Write-Host @'

                ┌────────────────────────────────────────┐
                │  Gateway (chat-transformations)        │
  ┌────────┐    │                                        │   ┌─────────┐
  │ Client │ ─▶ │ ① REQUEST transform                    │ ─▶│ OpenAI  │
  │ temp:  │    │   backend.ai.overrides                 │   │ sees    │
  │  0.9   │    │   force temperature: 0                 │   │ temp: 0 │
  └────────┘    │                                        │   └─────────┘
                │ ② RESPONSE transform                   │        │
                │   traffic.headerModifiers.response     │        │
                │   - add x-served-by                    │        │
                │   - remove x-request-id (upstream)     │        ▼
                │ ◀──────────────────────────────────────│  upstream reply
                └────────────────────────────────────────┘

  Client receives:
    x-served-by: enterprise-agw  (added)
    <no x-request-id>            (stripped)
    content: deterministic answer

'@
    Write-Host "${CYAN}  Two FAQs the audience always asks:${NC}"
    Write-Host "    - ${YELLOW}defaults${NC} sets only ABSENT fields; ${YELLOW}overrides${NC} force-overwrites."
    Write-Host "    - We use ${YELLOW}headerModifiers${NC} (Gateway-API filter) on the AI path,"
    Write-Host "      not ${YELLOW}transformation${NC} which only runs on the plain HTTP path."
    Write-Host ''
}

try {
    Write-DemoHeader 'Pillar 2 · LLM Routing — Request / Response Transformations'

    Show-XformOverview
    Wait-ForContinue 'Got the picture? Press Enter to start.'

    Write-DemoStep '1. Show the transformation policy'
    Show-File $POLICY
    Wait-ForContinue

    Write-DemoStep '2. Apply the policy'
    Invoke-ApplyAndWait $POLICY

    Ensure-GatewayPortForward
    $TOKEN = Get-Jwt $env:DEMO_USER_BOB $env:DEMO_USER_BOB_PASSWORD

    Write-DemoStep '3. Request with temperature=0.9 — upstream will see temperature=0'
    $USER_PROMPT = 'Pick a random number between 1 and 100.'
    Write-Prompt $USER_PROMPT
    $BODY = (@{
        model       = 'gpt-4o'
        temperature = 0.9
        messages    = @(@{ role = 'user'; content = $USER_PROMPT })
    } | ConvertTo-Json -Compress -Depth 10)
    Write-Host "${CYAN}# App sends (note temperature=0.9):${NC}"
    $BODY | & jq .
    Write-Host ''

    Write-Host "${CYAN}# Response headers — looking for x-served-by added, x-request-id stripped:${NC}"
    $HDRS = [System.IO.Path]::GetTempFileName()
    $bodyOut = Join-Path ([System.IO.Path]::GetTempPath()) 'xform.json'
    & curl -sS -D $HDRS -o $bodyOut --max-time 10 -X POST `
        "$($env:GATEWAY_URL)/chat/v1/chat/completions" `
        -H "Authorization: Bearer $TOKEN" `
        -H "x-user-id: $($env:DEMO_USER_BOB)" `
        -H 'Content-Type: application/json' `
        -d $BODY | Out-Null

    # Status line + just the two headers we care about — keeps the demo
    # focused regardless of how many headers OpenAI returns.
    $hdrLines = Get-Content -LiteralPath $HDRS -ErrorAction SilentlyContinue
    if ($hdrLines -and $hdrLines.Count -gt 0) {
        Write-Host $hdrLines[0]
    }
    $servedBy = $hdrLines | Where-Object { $_ -imatch '^x-served-by:' }
    if ($servedBy) {
        $servedBy | ForEach-Object { Write-Host $_ }
    } else {
        Write-Host "${YELLOW}  (x-served-by NOT present — policy may not have attached)${NC}"
    }
    $reqId = $hdrLines | Where-Object { $_ -imatch '^x-request-id:' }
    if ($reqId) {
        Write-Host "${YELLOW}  x-request-id leaked — policy didn't strip it:${NC}"
        $reqId | ForEach-Object { Write-Host $_ }
    } else {
        Write-Host "${GREEN}  x-request-id correctly stripped (or not sent by upstream).${NC}"
    }
    Remove-Item -LiteralPath $HDRS -ErrorAction SilentlyContinue
    Write-Host ''
    Write-Host "${CYAN}# Response body:${NC}"
    try {
        & jq '{model, content: .choices[0].message.content}' $bodyOut 2>$null
        if ($LASTEXITCODE -ne 0) { Get-Content -LiteralPath $bodyOut }
    } catch {
        Get-Content -LiteralPath $bodyOut
    }
    Remove-Item -LiteralPath $bodyOut -ErrorAction SilentlyContinue

    Write-Host ''
    Write-Host "${GREEN}The model response will be deterministic because temperature was forced to 0${NC}"
    Write-Host "${GREEN}on the request side, even though the app requested 0.9.${NC}"
    Write-Host "${YELLOW}Policy APPLIED. Press Enter to revert.${NC}"
    Wait-ForContinue 'Press Enter to tear down and exit'
} finally {
    Invoke-DeleteAndWait $POLICY
    Stop-PortForwards
}
