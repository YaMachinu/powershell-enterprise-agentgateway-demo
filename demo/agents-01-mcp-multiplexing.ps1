#!/usr/bin/env pwsh
# Pillar 3 · Case 1: MCP multiplexing (federated MCP backend).
#
# ─────────────────────────────────────────────────────────────────────
# WHY THIS PATTERN
# ─────────────────────────────────────────────────────────────────────
# MCP clients (Claude Desktop, IDE plugins, agent frameworks) typically
# can only register ONE MCP server at a time. As an enterprise wiring
# up many tool servers, that's a non-starter — the platform team needs
# to surface 'all the tools the user is allowed to see' through one
# endpoint, regardless of how many backend MCP servers actually exist.
#
# The agentgateway's federated AgentgatewayBackend solves this: declare
# multiple upstream MCP servers under one backend resource, and the
# gateway acts as a single virtual MCP server. Clients see the UNION of
# every upstream server's tools, prefixed by source server name so
# names don't collide. To the client, it's one server.
#
# ─────────────────────────────────────────────────────────────────────
# FLOW DIAGRAM
# ─────────────────────────────────────────────────────────────────────
#
#                            ┌────────────────────────────┐
#                            │  /mcp HTTPRoute            │
#                            │  → mcp-federated backend   │
#                            └────────────┬───────────────┘
#                                         │ (gateway fans out)
#                       ┌─────────────────┼─────────────────┐
#                       ▼                                   ▼
#         ┌─────────────────────────┐         ┌─────────────────────────┐
#         │  mcp-server-everything  │         │  mcp-tools-extra        │
#         │  serves its OWN tools   │         │  serves its OWN tools   │
#         └─────────────────────────┘         └─────────────────────────┘
#
#  Client tools/list reply (union of both, name-prefixed):
#    mcp-server-everything-3001_echo
#    mcp-server-everything-3001_get-annotated-message
#    mcp-tools-extra-3001_<…>
#    …
#
# ─────────────────────────────────────────────────────────────────────
# MCP HANDSHAKE (why this script is 3 demo_steps not 1)
# ─────────────────────────────────────────────────────────────────────
# MCP streamable HTTP requires a session, established via:
#   ① POST /mcp method=initialize
#       → response carries Mcp-Session-Id header (the session ID we
#         capture and reuse on every subsequent request)
#   ② POST /mcp method=notifications/initialized (no body content;
#       acknowledges the server's capabilities — required by spec)
#   ③ tools/list / tools/call / etc, all with Mcp-Session-Id header
#
# The gateway's federated backend does the handshake to EACH upstream
# server transparently, then returns one merged response upstream-side.
# The client only sees a single session.

Set-StrictMode -Version Latest
$ErrorActionPreference = 'Continue'
$SCRIPT_DIR    = $PSScriptRoot
$MANIFESTS_DIR = (Resolve-Path (Join-Path $PSScriptRoot '..' 'manifests')).Path
. (Join-Path $PSScriptRoot '_common.ps1')
$CYAN="`e[0;36m"; $RED="`e[0;31m"; $GREEN="`e[0;32m"; $YELLOW="`e[0;33m"; $BOLD="`e[1m"; $NC="`e[0m"

if (-not $env:DEMO_USER_BOB)          { $env:DEMO_USER_BOB          = 'bob' }
if (-not $env:DEMO_USER_BOB_PASSWORD) { $env:DEMO_USER_BOB_PASSWORD = 'bob123' }

function Show-McpOverview {
    Write-Host ''
    Write-Host "${CYAN}─────────────────────────────────────────────────────────────────${NC}"
    Write-Host "${CYAN}  Why MCP federation${NC}"
    Write-Host "${CYAN}─────────────────────────────────────────────────────────────────${NC}"
    Write-Host '  MCP clients can typically register only ONE MCP server. To'
    Write-Host '  surface tools from many servers under one endpoint, the'
    Write-Host "  agentgateway exposes a ${YELLOW}federated AgentgatewayBackend${NC} that"
    Write-Host '  fans out to multiple upstream MCP servers. Clients see the'
    Write-Host '  UNION of every upstream''s tools through one /mcp route.'
    Write-Host ''
    Write-Host "${CYAN}─────────────────────────────────────────────────────────────────${NC}"
    Write-Host "${CYAN}  Flow${NC}"
    Write-Host "${CYAN}─────────────────────────────────────────────────────────────────${NC}"
    Write-Host @'

                    ┌────────────────────────────┐
                    │   /mcp HTTPRoute           │
                    │   → mcp-federated backend  │
                    └────────────┬───────────────┘
                                 │ (gateway fans out)
              ┌──────────────────┼──────────────────┐
              ▼                                     ▼
   ┌─────────────────────────┐         ┌─────────────────────────┐
   │  mcp-server-everything  │         │  mcp-tools-extra        │
   │  serves its OWN tools   │         │  serves its OWN tools   │
   └─────────────────────────┘         └─────────────────────────┘

  Client gets ONE merged tools/list with name-prefixed entries:
    mcp-server-everything-3001_echo
    mcp-tools-extra-3001_<…>
    …

'@
    Write-Host "${CYAN}  MCP requires a session handshake first. Steps below:${NC}"
    Write-Host "    ${YELLOW}①${NC} initialize → capture Mcp-Session-Id"
    Write-Host "    ${YELLOW}②${NC} notifications/initialized (required by spec)"
    Write-Host "    ${YELLOW}③${NC} tools/list → see the union"
    Write-Host ''
}

$TMP = $null
try {
    Write-DemoHeader 'Pillar 3 · Multi-Agent & Tool Workflows — MCP Multiplexing'

    Show-McpOverview
    Wait-ForContinue 'Got the picture? Press Enter to start.'

    Ensure-GatewayPortForward
    $TOKEN = Get-Jwt $env:DEMO_USER_BOB $env:DEMO_USER_BOB_PASSWORD
    $ACCEPT = 'application/json, text/event-stream'
    $TMP = New-Item -ItemType Directory -Path ([System.IO.Path]::Combine([System.IO.Path]::GetTempPath(), [System.Guid]::NewGuid().ToString())) | Select-Object -ExpandProperty FullName

    Write-DemoStep '① MCP initialize handshake — capture Mcp-Session-Id'
    $initBody = @'
{"jsonrpc":"2.0","id":0,"method":"initialize","params":{"protocolVersion":"2024-11-05","capabilities":{},"clientInfo":{"name":"demo-curl","version":"1.0"}}}
'@
    & curl -sS -D (Join-Path $TMP 'init-h') -o (Join-Path $TMP 'init-b') -X POST "$($env:GATEWAY_URL)/mcp" `
        -H "Authorization: Bearer $TOKEN" `
        -H "Accept: $ACCEPT" `
        -H 'Content-Type: application/json' `
        -d $initBody | Out-Null
    $SESSION = (Get-Content -LiteralPath (Join-Path $TMP 'init-h') |
        Where-Object { $_ -imatch '^mcp-session-id:\s*(.+)$' } |
        ForEach-Object { ($_ -split ':\s*', 2)[1].Trim() } |
        Select-Object -First 1)
    if (-not $SESSION) {
        Write-Host "${RED}ERROR: no Mcp-Session-Id header returned.${NC}"
        Get-Content -LiteralPath (Join-Path $TMP 'init-h')
        exit 1
    }
    Write-Host "${CYAN}# Mcp-Session-Id: $SESSION${NC}"

    Write-DemoStep '② notifications/initialized (required by MCP spec)'
    & curl -sS -o /dev/null -X POST "$($env:GATEWAY_URL)/mcp" `
        -H "Authorization: Bearer $TOKEN" `
        -H "Accept: $ACCEPT" `
        -H 'Content-Type: application/json' `
        -H "Mcp-Session-Id: $SESSION" `
        -d '{"jsonrpc":"2.0","method":"notifications/initialized"}' 2>$null

    Write-DemoStep '③ tools/list — expect union of mcp-server-everything + mcp-tools-extra'
    $toolsBody = @'
{"jsonrpc":"2.0","id":1,"method":"tools/list","params":{}}
'@
    $status = & curl -sS -o (Join-Path $TMP 'tools-b') -w '%{http_code}' -X POST "$($env:GATEWAY_URL)/mcp" `
        -H "Authorization: Bearer $TOKEN" `
        -H "Accept: $ACCEPT" `
        -H 'Content-Type: application/json' `
        -H "Mcp-Session-Id: $SESSION" `
        -d $toolsBody
    Write-Host "${CYAN}# HTTP $status${NC}"

    $payload = Get-McpFirstJson (Join-Path $TMP 'tools-b')
    if (-not $payload) {
        Write-Host "${RED}# (non-JSON response)${NC}"
        Get-Content -LiteralPath (Join-Path $TMP 'tools-b')
        exit 1
    }
    $payload | & jq -r '.result.tools[].name' | Sort-Object

    Write-Host ''
    Write-Host "${GREEN}Names prefixed with mcp-server-everything-* and mcp-tools-extra-* confirm the federation.${NC}"
} finally {
    if ($TMP) { Remove-Item -LiteralPath $TMP -Recurse -Force -ErrorAction SilentlyContinue }
    Stop-PortForwards
}
