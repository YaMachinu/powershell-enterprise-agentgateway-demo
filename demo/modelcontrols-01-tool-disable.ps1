#!/usr/bin/env pwsh
# Pillar 8 · Case 1: per-route model-feature controls — tool-calling off.
#
# Applies policy-tool-disable.yaml, which uses spec.backend.ai.overrides to
# force every request to have `tools: []` and `tool_choice: "none"` before
# it reaches the provider. The client can ship any tool definitions it
# wants — the gateway strips them, and the response comes back as a plain
# assistant message (no tool_calls).
#
# Reverts the policy on exit.

Set-StrictMode -Version Latest
$ErrorActionPreference = 'Continue'
$SCRIPT_DIR    = $PSScriptRoot
$MANIFESTS_DIR = (Resolve-Path (Join-Path $PSScriptRoot '..' 'manifests')).Path
. (Join-Path $PSScriptRoot '_common.ps1')
$CYAN="`e[0;36m"; $RED="`e[0;31m"; $GREEN="`e[0;32m"; $YELLOW="`e[0;33m"; $BOLD="`e[1m"; $NC="`e[0m"

if (-not $env:DEMO_USER_BOB)          { $env:DEMO_USER_BOB          = 'bob' }
if (-not $env:DEMO_USER_BOB_PASSWORD) { $env:DEMO_USER_BOB_PASSWORD = 'bob123' }

$POLICY = Join-Path $MANIFESTS_DIR 'policy-tool-disable.yaml'

# Invoke-FireChat: send the request, show finish_reason / has_tool_calls /
# tool name (if any) / content preview. Same shape regardless of policy
# state so before/after are visually comparable.
function Invoke-FireChat {
    param([string]$Label, [string]$Body, [string]$Token)
    Write-Host "${CYAN}# $Label${NC}"
    $out = [System.IO.Path]::GetTempFileName()
    try {
        $code = & curl -sS -o $out -w '%{http_code}' --max-time 15 -X POST `
            "$($env:GATEWAY_URL)/chat/v1/chat/completions" `
            -H "Authorization: Bearer $Token" `
            -H "x-user-id: $($env:DEMO_USER_BOB)" `
            -H 'Content-Type: application/json' `
            -d $Body
        if ($code -match '^2..$') {
            Write-Host "  ${GREEN}→ HTTP $code${NC}"
        } else {
            Write-Host "  ${RED}→ HTTP $code${NC}"
        }
        try {
            & jq '{
              finish_reason: .choices[0].finish_reason,
              has_tool_calls: (.choices[0].message.tool_calls != null),
              tool_call: (.choices[0].message.tool_calls[0].function.name // null),
              content: (.choices[0].message.content | tostring | .[0:160])
            }' $out
            if ($LASTEXITCODE -ne 0) { throw 'jq fail' }
        } catch {
            $raw = Get-Content -Raw -LiteralPath $out -ErrorAction SilentlyContinue
            if ($raw) { Write-Host $raw.Substring(0, [Math]::Min(300, $raw.Length)) }
        }
    } finally {
        Remove-Item -LiteralPath $out -ErrorAction SilentlyContinue
    }
}

try {
    Write-DemoHeader 'Pillar 8 · Model Feature Controls — Tool Calling Disabled'

    Ensure-GatewayPortForward
    $TOKEN = Get-Jwt $env:DEMO_USER_BOB $env:DEMO_USER_BOB_PASSWORD

    $USER_PROMPT = 'What time is it? Use a tool if you have one.'
    $BODY = & jq -n --arg p $USER_PROMPT '{
      model: "gpt-4o",
      messages: [{role: "user", content: $p}],
      tools: [{
        type: "function",
        function: {
          name: "get_time",
          description: "gets the current time",
          parameters: {type: "object", properties: {}}
        }
      }],
      tool_choice: "auto"
    }'
    $BODY = $BODY -join "`n"

    Write-DemoStep '1. Show the user prompt + the outbound request body (client asks for tool-calling)'
    Write-Prompt $USER_PROMPT
    $BODY | & jq .
    Wait-ForContinue

    Write-DemoStep '2. BEFORE the policy — fire the request; tool_calls comes back'
    Write-Host '  (no policy active — gateway forwards the request unchanged)'
    Invoke-FireChat 'baseline (no policy)' $BODY $TOKEN
    Write-Host ''
    Write-Host "  ${YELLOW}Expected:${NC} finish_reason=tool_calls, has_tool_calls=true,"
    Write-Host '  tool_call=get_time. The model wants to invoke our tool.'
    Write-Host ''
    Wait-ForContinue "Now we'll apply the tool-disable policy."

    Write-DemoStep '3. Show + apply the tool-disable policy'
    Show-File $POLICY
    Invoke-ApplyAndWait $POLICY

    Write-DemoStep '4. AFTER the policy — same request, tools stripped before reaching OpenAI'
    Invoke-FireChat 'policy active (tools stripped)' $BODY $TOKEN
    Write-Host ''
    Write-Host "  ${YELLOW}Expected:${NC} finish_reason=stop, has_tool_calls=false,"
    Write-Host '  tool_call=null, content=plain-text answer. The gateway forced'
    Write-Host '  tools=[] + tool_choice=none on the way out, so the model'
    Write-Host '  couldn''t ask for a tool even if it wanted to.'

    Write-Host ''
    Write-Host "${GREEN}─────────────────────────────────────────────────────────────────${NC}"
    Write-Host "${GREEN}  What just happened${NC}"
    Write-Host "${GREEN}─────────────────────────────────────────────────────────────────${NC}"
    Write-Host '  - The CLIENT request body was identical for both calls.'
    Write-Host "  - The gateway's ${YELLOW}backend.ai.overrides${NC} forces ${YELLOW}tools: []${NC} +"
    Write-Host "    ${YELLOW}tool_choice: `"none`"${NC} before the request leaves the gateway."
    Write-Host '  - Use case: stop a misbehaving app from invoking tools you'
    Write-Host '    haven''t approved, without changing the app''s source code.'
    Write-Host ''
    Write-Host "${YELLOW}Policy APPLIED. Inspect both responses above, then press Enter to revert.${NC}"
    Wait-ForContinue 'Press Enter to tear down and exit'
} finally {
    Invoke-DeleteAndWait $POLICY
    Stop-PortForwards
}
