#!/usr/bin/env pwsh
# Pillar 7 · Case 1: Grafana dashboards for agentgateway.
#
# Fires continuous background load through /chat, /a2a, AND MCP (with the
# proper initialize → notifications/initialized → tools/list handshake) so
# the dashboards have live, non-decaying data. Port-forwards Grafana and
# prints the URL + credentials + which dashboards/rows to inspect.
#
# Lessons from the v1 of this script (which produced an empty dashboard):
#
#   1. The load loop fired naive `tools/list` requests against /mcp
#      without doing the initialize handshake first. The proxy rejected
#      them with HTTP 422 ("session header is required"), and the proxy's
#      `agentgateway_mcp_requests_total` counter only ticks on requests
#      that pass into a session, so the MCP row stayed empty.
#   2. The load ran for 30s, then the user clicked around for minutes.
#      The dashboards use `rate(metric[5m])`, which decays to 0 once the
#      load stops. Result: empty graphs by the time the user looked.
#   3. Default Grafana time range (Last 6h / 24h) makes a 30s burst a
#      single-pixel spike. We tell the user upfront to set "Last 5m" +
#      auto-refresh 5s so the live load is visible.
#
# This version solves all three by keeping a background load loop alive
# until the user dismisses the script, with proper MCP sessions, mixed
# traffic shape (chat + a2a + mcp), and an upfront UX hint.

Set-StrictMode -Version Latest
$ErrorActionPreference = 'Continue'
$SCRIPT_DIR    = $PSScriptRoot
$MANIFESTS_DIR = (Resolve-Path (Join-Path $PSScriptRoot '..' 'manifests')).Path
. (Join-Path $PSScriptRoot '_common.ps1')
$CYAN="`e[0;36m"; $RED="`e[0;31m"; $GREEN="`e[0;32m"; $YELLOW="`e[0;33m"; $BOLD="`e[1m"; $NC="`e[0m"

if (-not $env:OBSERVABILITY_NAMESPACE) { $env:OBSERVABILITY_NAMESPACE = 'monitoring' }
if (-not $env:DEMO_USER_BOB)           { $env:DEMO_USER_BOB           = 'bob' }
if (-not $env:DEMO_USER_BOB_PASSWORD)  { $env:DEMO_USER_BOB_PASSWORD  = 'bob123' }

$LoadJob = $null

try {
    Write-DemoHeader 'Pillar 7 · Observability — Grafana'

    Write-DemoStep '1. Verify Grafana + Prometheus are running'
    & kubectl --context $env:CLUSTER_CONTEXT -n $env:OBSERVABILITY_NAMESPACE get pods 2>&1 |
        Where-Object { $_ -match 'NAME|grafana|prometheus' } |
        Select-Object -First 10

    Write-DemoStep '2. Start continuous load (chat + a2a + mcp) in the background'
    Ensure-GatewayPortForward
    $TOKEN = Get-Jwt $env:DEMO_USER_BOB $env:DEMO_USER_BOB_PASSWORD
    if (-not $TOKEN) {
        Write-Host "${RED}ERROR: could not mint a JWT for $($env:DEMO_USER_BOB).${NC}"
        exit 1
    }

    # load_loop: fires /chat, /a2a, and proper-MCP traffic in a loop.
    # Running this as a background job lets the script proceed to
    # port-forward Grafana while load is sustained. The finally block
    # kills it on exit. JWT is captured by closure; if it expires
    # (Keycloak access token TTL ≈ 5min), the demo is intended to wrap
    # up anyway.
    $LoadJob = Start-Job -ScriptBlock {
        param($GatewayUrl, $Token, $User)
        $accept = 'application/json, text/event-stream'
        # MCP needs a session — do the handshake once, then reuse.
        $mcpH = [System.IO.Path]::GetTempFileName()
        $mcpB = [System.IO.Path]::GetTempFileName()
        $initBody = '{"jsonrpc":"2.0","id":0,"method":"initialize","params":{"protocolVersion":"2024-11-05","capabilities":{},"clientInfo":{"name":"obs-load","version":"1.0"}}}'
        & curl -sS -D $mcpH -o $mcpB -X POST "$GatewayUrl/mcp" `
            -H "Authorization: Bearer $Token" -H "Accept: $accept" `
            -H 'Content-Type: application/json' `
            -d $initBody 2>$null | Out-Null
        $session = (Get-Content -LiteralPath $mcpH |
            Where-Object { $_ -imatch '^mcp-session-id:\s*(.+)$' } |
            ForEach-Object { ($_ -split ':\s*', 2)[1].Trim() } |
            Select-Object -First 1)
        & curl -sS -o /dev/null -X POST "$GatewayUrl/mcp" `
            -H "Authorization: Bearer $Token" -H "Accept: $accept" `
            -H 'Content-Type: application/json' -H "Mcp-Session-Id: $session" `
            -d '{"jsonrpc":"2.0","method":"notifications/initialized"}' 2>$null
        Remove-Item -LiteralPath $mcpH, $mcpB -ErrorAction SilentlyContinue

        $chatBody = '{"model":"gpt-4o","messages":[{"role":"user","content":"hi"}]}'
        $a2aBody  = '{"jsonrpc":"2.0","id":"1","method":"tasks/send","params":{"id":"1","message":{"role":"user","parts":[{"type":"text","text":"ping"}]}}}'
        $listBody = '{"jsonrpc":"2.0","id":1,"method":"tools/list"}'

        while ($true) {
            # /chat — populates Requests + LLM rows.
            & curl -sS -o /dev/null --max-time 5 -X POST "$GatewayUrl/chat/v1/chat/completions" `
                -H "Authorization: Bearer $Token" -H "x-user-id: $User" `
                -H 'Content-Type: application/json' `
                -d $chatBody 2>$null
            # /a2a — populates Requests row with route=a2a label.
            & curl -sS -o /dev/null --max-time 5 -X POST "$GatewayUrl/a2a" `
                -H "Authorization: Bearer $Token" -H 'Content-Type: application/json' `
                -d $a2aBody 2>$null
            # /mcp — populates MCP row. Must use the captured session.
            & curl -sS -o /dev/null --max-time 5 -X POST "$GatewayUrl/mcp" `
                -H "Authorization: Bearer $Token" -H "Accept: $accept" `
                -H 'Content-Type: application/json' -H "Mcp-Session-Id: $session" `
                -d $listBody 2>$null
            Start-Sleep -Seconds 1
        }
    } -ArgumentList $env:GATEWAY_URL, $TOKEN, $env:DEMO_USER_BOB
    Write-Host "  load loop job id: ${CYAN}$($LoadJob.Id)${NC} (will be killed on exit)"

    Write-DemoStep '3. Port-forward Grafana on localhost:3000'
    Stop-StalePortForwardOnPort -Port 3000
    Start-BackgroundKubectl `
        -ArgList @('--context', $env:CLUSTER_CONTEXT, '-n', $env:OBSERVABILITY_NAMESPACE,
                   'port-forward', 'svc/grafana', '3000:80') `
        -LogPath ([System.IO.Path]::Combine([System.IO.Path]::GetTempPath(), 'agw-grafana-pf.log')) | Out-Null
    for ($i = 0; $i -lt 40; $i++) {
        try {
            $r = Invoke-WebRequest -Uri 'http://localhost:3000/api/health' -TimeoutSec 1 -ErrorAction Stop
            if ($r) { break }
        } catch {}
        Start-Sleep -Milliseconds 500
    }

    Write-Host ''
    Write-Host "${GREEN}Grafana is up; load is firing in the background.${NC}"
    Write-Host "  URL:        ${CYAN}http://localhost:3000${NC}"
    Write-Host "  User/pass:  ${CYAN}admin / admin${NC}"
    Write-Host ''
    Write-Host "${CYAN}# What to look at${NC}"
    Write-Host "  Dashboards → Agentgateway → ${YELLOW}Agentgateway${NC}"
    Write-Host '    rows: Overview · Requests · LLM · MCP'
    Write-Host "  Dashboards → ${YELLOW}Agentgateway — Tokens, Cost, Latency${NC}"
    Write-Host ''
    Write-Host "${CYAN}# Important${NC}"
    Write-Host "  Set time range to ${YELLOW}Last 5 minutes${NC} (top right)."
    Write-Host "  Set refresh to ${YELLOW}5s${NC} (icon next to the range)."
    Write-Host '  Otherwise the live load is a thin spike inside a wide window.'
    Write-Host ''

    Wait-ForContinue 'Press Enter to stop load + port-forward and exit'
} finally {
    if ($LoadJob) {
        try { Stop-Job -Job $LoadJob -ErrorAction SilentlyContinue } catch {}
        try { Remove-Job -Job $LoadJob -Force -ErrorAction SilentlyContinue } catch {}
    }
    Stop-PortForwards
}
