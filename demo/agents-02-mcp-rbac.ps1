#!/usr/bin/env pwsh
# Pillar 3 · Case 2: MCP tool RBAC by JWT subject.
#
# Applies policy-jwt + policy-rbac-mcp. The RBAC policy reads the JWT's
# preferred_username claim and restricts what tools show up in tools/list:
#   - alice (mcp_scope=restricted) only sees tools ending in `_echo` or `_get-sum`
#   - bob   (mcp_scope=all)        sees every tool
# Reverts both policies on exit.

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
$POLICY_RBAC = Join-Path $MANIFESTS_DIR 'policy-rbac-mcp.yaml'

$TMP = $null

function Invoke-ToolsListForUser {
    param([string]$User, [string]$Password)
    $token = Get-Jwt $User $Password

    $initBody = @'
{"jsonrpc":"2.0","id":0,"method":"initialize","params":{"protocolVersion":"2024-11-05","capabilities":{},"clientInfo":{"name":"demo-curl","version":"1.0"}}}
'@
    & curl -sS -D (Join-Path $TMP "${User}-init-h") -o (Join-Path $TMP "${User}-init-b") `
        -X POST "$($env:GATEWAY_URL)/mcp" `
        -H "Authorization: Bearer $token" `
        -H "Accept: $ACCEPT" `
        -H 'Content-Type: application/json' `
        -d $initBody | Out-Null
    $session = (Get-Content -LiteralPath (Join-Path $TMP "${User}-init-h") |
        Where-Object { $_ -imatch '^mcp-session-id:\s*(.+)$' } |
        ForEach-Object { ($_ -split ':\s*', 2)[1].Trim() } |
        Select-Object -First 1)
    if (-not $session) {
        Write-Host "  (failed to initialize MCP session for $User)"
        Get-Content -LiteralPath (Join-Path $TMP "${User}-init-h")
        return
    }
    & curl -sS -o /dev/null -X POST "$($env:GATEWAY_URL)/mcp" `
        -H "Authorization: Bearer $token" `
        -H "Accept: $ACCEPT" `
        -H 'Content-Type: application/json' `
        -H "Mcp-Session-Id: $session" `
        -d '{"jsonrpc":"2.0","method":"notifications/initialized"}' 2>$null

    $toolsBody = @'
{"jsonrpc":"2.0","id":1,"method":"tools/list","params":{}}
'@
    $status = & curl -sS -o (Join-Path $TMP "${User}-tools") -w '%{http_code}' `
        -X POST "$($env:GATEWAY_URL)/mcp" `
        -H "Authorization: Bearer $token" `
        -H "Accept: $ACCEPT" `
        -H 'Content-Type: application/json' `
        -H "Mcp-Session-Id: $session" `
        -d $toolsBody
    Write-Host "${CYAN}# HTTP $status${NC}"

    $payload = Get-McpFirstJson (Join-Path $TMP "${User}-tools")
    if (-not $payload) {
        Write-Host '  (non-JSON response)'
        Get-Content -LiteralPath (Join-Path $TMP "${User}-tools")
        return
    }
    $payload | & jq -r '.result.tools[].name' | Sort-Object
}

try {
    Write-DemoHeader 'Pillar 3 · Multi-Agent & Tool Workflows — MCP RBAC'

    Write-DemoStep '1. Show the MCP RBAC policy'
    Show-File $POLICY_RBAC
    Wait-ForContinue

    Write-DemoStep '2. Apply JWT + MCP RBAC policies'
    Invoke-ApplyAndWait $POLICY_JWT
    Invoke-ApplyAndWait $POLICY_RBAC

    Ensure-GatewayPortForward
    $ACCEPT = 'application/json, text/event-stream'
    $TMP = New-Item -ItemType Directory -Path ([System.IO.Path]::Combine([System.IO.Path]::GetTempPath(), [System.Guid]::NewGuid().ToString())) | Select-Object -ExpandProperty FullName

    Write-DemoStep "3. tools/list as $($env:DEMO_USER_ALICE) (restricted)"
    Invoke-ToolsListForUser $env:DEMO_USER_ALICE $env:DEMO_USER_ALICE_PASSWORD

    Write-DemoStep "4. tools/list as $($env:DEMO_USER_BOB) (unrestricted)"
    Invoke-ToolsListForUser $env:DEMO_USER_BOB $env:DEMO_USER_BOB_PASSWORD

    Write-Host ''
    Write-Host "${GREEN}Expected: alice's list is a strict subset of bob's.${NC}"
    Write-Host "${YELLOW}Policies APPLIED. Inspect, then press Enter to revert.${NC}"
    Wait-ForContinue 'Press Enter to tear down and exit'
} finally {
    Invoke-DeleteAndWait $POLICY_RBAC
    Invoke-DeleteAndWait $POLICY_JWT
    if ($TMP) { Remove-Item -LiteralPath $TMP -Recurse -Force -ErrorAction SilentlyContinue }
    Stop-PortForwards
}
