#!/usr/bin/env pwsh
# Pillar 3 · Case 4: MCP rate limiting.
#
# Applies policy-ratelimit-mcp.yaml, which attaches the shared
# per-user-5-per-min RateLimitConfig to the /mcp HTTPRoute. Fires 8
# tools/list calls back-to-back; first 5 succeed, next 3 hit 429.

Set-StrictMode -Version Latest
$ErrorActionPreference = 'Continue'
$SCRIPT_DIR    = $PSScriptRoot
$MANIFESTS_DIR = (Resolve-Path (Join-Path $PSScriptRoot '..' 'manifests')).Path
. (Join-Path $PSScriptRoot '_common.ps1')
$CYAN="`e[0;36m"; $RED="`e[0;31m"; $GREEN="`e[0;32m"; $YELLOW="`e[0;33m"; $BOLD="`e[1m"; $NC="`e[0m"

if (-not $env:DEMO_USER_BOB)          { $env:DEMO_USER_BOB          = 'bob' }
if (-not $env:DEMO_USER_BOB_PASSWORD) { $env:DEMO_USER_BOB_PASSWORD = 'bob123' }

$POLICY = Join-Path $MANIFESTS_DIR 'policy-ratelimit-mcp.yaml'
$CONFIG = Join-Path $MANIFESTS_DIR 'ratelimitconfig.yaml'

$TMP = $null
try {
    Write-DemoHeader 'Pillar 3 · Multi-Agent & Tool Workflows — MCP Rate Limit'

    Write-DemoStep '1. Show the RateLimitConfig + policy'
    Show-File $CONFIG
    Show-File $POLICY
    Wait-ForContinue

    Write-DemoStep '2. Apply both'
    Invoke-ApplyAndWait $CONFIG
    Invoke-ApplyAndWait $POLICY

    Ensure-GatewayPortForward
    $TOKEN = Get-Jwt $env:DEMO_USER_BOB $env:DEMO_USER_BOB_PASSWORD
    $ACCEPT = 'application/json, text/event-stream'
    $TMP = New-Item -ItemType Directory -Path ([System.IO.Path]::Combine([System.IO.Path]::GetTempPath(), [System.Guid]::NewGuid().ToString())) | Select-Object -ExpandProperty FullName

    Write-DemoStep '3. MCP handshake: initialize → capture Mcp-Session-Id'
    $initBody = @'
{"jsonrpc":"2.0","id":0,"method":"initialize","params":{"protocolVersion":"2024-11-05","capabilities":{},"clientInfo":{"name":"demo-curl","version":"1.0"}}}
'@
    & curl -sS -D (Join-Path $TMP 'init-h') -o (Join-Path $TMP 'init-b') -X POST "$($env:GATEWAY_URL)/mcp" `
        -H "Authorization: Bearer $TOKEN" `
        -H "x-user-id: $($env:DEMO_USER_BOB)" `
        -H "Accept: $ACCEPT" `
        -H 'Content-Type: application/json' `
        -d $initBody | Out-Null
    $SESSION = (Get-Content -LiteralPath (Join-Path $TMP 'init-h') |
        Where-Object { $_ -imatch '^mcp-session-id:\s*(.+)$' } |
        ForEach-Object { ($_ -split ':\s*', 2)[1].Trim() } |
        Select-Object -First 1)
    if (-not $SESSION) {
        Write-Host "${RED}ERROR: no Mcp-Session-Id header returned${NC}"
        Get-Content -LiteralPath (Join-Path $TMP 'init-h')
        exit 1
    }
    & curl -sS -o /dev/null -X POST "$($env:GATEWAY_URL)/mcp" `
        -H "Authorization: Bearer $TOKEN" `
        -H "x-user-id: $($env:DEMO_USER_BOB)" `
        -H "Accept: $ACCEPT" `
        -H 'Content-Type: application/json' `
        -H "Mcp-Session-Id: $SESSION" `
        -d '{"jsonrpc":"2.0","method":"notifications/initialized"}' 2>$null

    Write-DemoStep "4. Fire 8 tools/list calls back-to-back as $($env:DEMO_USER_BOB)"
    for ($i = 1; $i -le 8; $i++) {
        $body = "{`"jsonrpc`":`"2.0`",`"id`":$i,`"method`":`"tools/list`",`"params`":{}}"
        $code = & curl -sS -o /dev/null -w '%{http_code}' --max-time 5 -X POST "$($env:GATEWAY_URL)/mcp" `
            -H "Authorization: Bearer $TOKEN" `
            -H "x-user-id: $($env:DEMO_USER_BOB)" `
            -H "Accept: $ACCEPT" `
            -H 'Content-Type: application/json' `
            -H "Mcp-Session-Id: $SESSION" `
            -d $body
        Write-Host "  call ${i}: HTTP $code"
    }

    Write-Host ''
    Write-Host "${GREEN}Expected: first 5 = 200, next 3 = 429 (budget exhausted — same per-user bucket${NC}"
    Write-Host "${GREEN}as the /chat rate-limit demo, so a client can't switch surfaces to get extra quota).${NC}"
    Write-Host "${YELLOW}Policy APPLIED. Press Enter to revert.${NC}"
    Wait-ForContinue 'Press Enter to tear down and exit'
} finally {
    Invoke-DeleteAndWait $POLICY
    # ratelimitconfig.yaml may also be used by the /chat ratelimit demo;
    # delete it safely — apply is idempotent and both demos apply it on
    # entry, so losing it here doesn't break the other demo.
    Invoke-DeleteAndWait $CONFIG
    if ($TMP) { Remove-Item -LiteralPath $TMP -Recurse -Force -ErrorAction SilentlyContinue }
    Stop-PortForwards
}
