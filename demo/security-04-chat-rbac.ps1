#!/usr/bin/env pwsh
# Pillar 5 · Case 4: CEL-based RBAC on /chat.
#
# Applies policy-jwt (required for RBAC to see claims) + policy-rbac-chat.
# The RBAC policy denies every request whose JWT preferred_username is
# "alice"; bob and everyone else pass through.
#
#   1. Request as alice  → HTTP 403 (RBAC deny)
#   2. Request as bob    → HTTP 200 (allowed)

Set-StrictMode -Version Latest
$ErrorActionPreference = 'Continue'
$SCRIPT_DIR    = $PSScriptRoot
$MANIFESTS_DIR = (Resolve-Path (Join-Path $PSScriptRoot '..' 'manifests')).Path
. (Join-Path $PSScriptRoot '_common.ps1')
$CYAN="`e[0;36m"; $RED="`e[0;31m"; $GREEN="`e[0;32m"; $YELLOW="`e[0;33m"; $BOLD="`e[1m"; $NC="`e[0m"

if (-not $env:DEMO_USER_ALICE)          { $env:DEMO_USER_ALICE          = 'alice' }
if (-not $env:DEMO_USER_ALICE_PASSWORD) { $env:DEMO_USER_ALICE_PASSWORD = 'alice123' }
if (-not $env:DEMO_USER_BOB)            { $env:DEMO_USER_BOB            = 'bob' }
if (-not $env:DEMO_USER_BOB_PASSWORD)   { $env:DEMO_USER_BOB_PASSWORD   = 'bob123' }

$POLICY_JWT  = Join-Path $MANIFESTS_DIR 'policy-jwt.yaml'
$POLICY_RBAC = Join-Path $MANIFESTS_DIR 'policy-rbac-chat.yaml'

# Invoke-FireAs: shows the user, fires the request as that user, color-codes
# the HTTP code, and prints a snippet of the response body.
function Invoke-FireAs {
    param([string]$User, [string]$Password, [string]$Expect, [string]$Body)
    Write-Host "${CYAN}# user:${NC} $User    ${CYAN}expecting:${NC} $Expect"
    $token = Get-Jwt $User $Password
    $out = [System.IO.Path]::GetTempFileName()
    try {
        $code = & curl -sS -o $out -w '%{http_code}' --max-time 10 -X POST `
            "$($env:GATEWAY_URL)/chat/v1/chat/completions" `
            -H "Authorization: Bearer $token" `
            -H "x-user-id: $User" `
            -H 'Content-Type: application/json' `
            -d $Body
        switch ($code) {
            '200'   { Write-Host "  ${GREEN}→ HTTP $code${NC}" }
            '403'   { Write-Host "  ${GREEN}→ HTTP $code (denied — exactly what we want)${NC}" }
            default { Write-Host "  ${RED}→ HTTP $code${NC}" }
        }
        if ((Test-Path $out) -and (Get-Item $out).Length -gt 0) {
            try {
                & jq '{model: (.model // null), content: (.choices[0].message.content // null), error: (.error // null)}' $out 2>$null
                if ($LASTEXITCODE -ne 0) { throw 'jq fail' }
            } catch {
                $raw = Get-Content -Raw -LiteralPath $out
                if ($raw) { Write-Host $raw.Substring(0, [Math]::Min(200, $raw.Length)) }
            }
        }
    } finally {
        Remove-Item -LiteralPath $out -ErrorAction SilentlyContinue
    }
}

try {
    Write-DemoHeader 'Pillar 5 · Security — CEL-based /chat RBAC'

    Write-DemoStep '1. Show the RBAC policy'
    Show-File $POLICY_RBAC
    Wait-ForContinue

    Write-DemoStep '2. Apply JWT + RBAC policies'
    Invoke-ApplyAndWait $POLICY_JWT
    Invoke-ApplyAndWait $POLICY_RBAC

    Ensure-GatewayPortForward

    $USER_PROMPT = 'hi'
    $BODY = & jq -n --arg p $USER_PROMPT '{model:"gpt-4o",messages:[{role:"user",content:$p}]}'
    $BODY = $BODY -join "`n"

    Write-Prompt $USER_PROMPT
    Write-Host ''

    Write-DemoStep "3. Request as $($env:DEMO_USER_ALICE) — RBAC matches preferred_username==alice → Deny"
    Invoke-FireAs $env:DEMO_USER_ALICE $env:DEMO_USER_ALICE_PASSWORD 'HTTP 403' $BODY
    Write-Host ''

    Write-DemoStep "4. Request as $($env:DEMO_USER_BOB) — RBAC rule does not match → Allow"
    Invoke-FireAs $env:DEMO_USER_BOB $env:DEMO_USER_BOB_PASSWORD 'HTTP 200' $BODY

    Write-Host ''
    Write-Host "${GREEN}Same CEL engine that powers MCP tool RBAC — attaches to any HTTPRoute${NC}"
    Write-Host "${GREEN}and evaluates against jwt.* / request.headers[] / context vars.${NC}"
    Write-Host "${YELLOW}Policies APPLIED. Press Enter to revert.${NC}"
    Wait-ForContinue 'Press Enter to tear down and exit'
} finally {
    Invoke-DeleteAndWait $POLICY_RBAC
    Invoke-DeleteAndWait $POLICY_JWT
    Stop-PortForwards
}
