#!/usr/bin/env pwsh
# Pillar 2 · Case 2: LLM failover across priority groups.
#
# ─────────────────────────────────────────────────────────────────────
# WHY THIS PATTERN
# ─────────────────────────────────────────────────────────────────────
# An AI gateway in front of multiple LLM providers can paper over a
# provider outage without the app knowing. The pattern: rank providers
# in priority groups (group 0 = primary, group 1 = fallback), and
# define a HEALTH POLICY that auto-evicts a misbehaving provider for
# a configurable cooldown. The next request silently routes to the
# next group; once the cooldown expires, traffic shifts back.
#
# The state machine is the part audiences trip over: a single bad
# response doesn't change ROUTING for that same request — it FAILS
# OUT. The eviction starts AFTER. So the FIRST broken response is
# unavoidable; reqs 2+ feel the failover. That's what we'll see live.
#
# ─────────────────────────────────────────────────────────────────────
# FLOW DIAGRAM
# ─────────────────────────────────────────────────────────────────────
#
#   ┌────────┐  POST /chat   ┌──────────────────────────────────┐
#   │ Client │ ────────────▶ │  Gateway (multi-provider backend)│
#   └────────┘               │                                  │
#                            │  group 0  primary (broken)       │
#                            │  group 1  mock-llm fallback      │
#                            └──────────────────────────────────┘
#
#   req 1:  group 0 → primary returns HTTP 500
#                   ↓
#           policy-health-retry detects 5xx, EVICTS group 0 for cooldown
#                   ↓
#           Client sees: HTTP 500 (the bad response)
#
#   req 2:  group 0 is evicted → routes to group 1 (mock-llm)
#                   ↓
#           Client sees: HTTP 200 from mock-llm-1
#
#   req 3:  group 0 still evicted → group 1 again
#                   ↓
#           Client sees: HTTP 200 from mock-llm-1
#
#   (after cooldown: group 0 re-tested; if healthy, traffic returns)
#
# Applies policy-health-retry.yaml (evicts primary on any 5xx/429/401)
# AND swaps the multi-provider backend to one whose primary routes to
# mock-llm's /v1/error endpoint (always 500). Reverts both on exit.

Set-StrictMode -Version Latest
$ErrorActionPreference = 'Continue'
$SCRIPT_DIR    = $PSScriptRoot
$MANIFESTS_DIR = (Resolve-Path (Join-Path $PSScriptRoot '..' 'manifests')).Path
. (Join-Path $PSScriptRoot '_common.ps1')
$CYAN="`e[0;36m"; $RED="`e[0;31m"; $GREEN="`e[0;32m"; $YELLOW="`e[0;33m"; $BOLD="`e[1m"; $NC="`e[0m"

if (-not $env:DEMO_USER_BOB)          { $env:DEMO_USER_BOB          = 'bob' }
if (-not $env:DEMO_USER_BOB_PASSWORD) { $env:DEMO_USER_BOB_PASSWORD = 'bob123' }

$POLICY_JWT     = Join-Path $MANIFESTS_DIR 'policy-jwt.yaml'
$POLICY_HEALTH  = Join-Path $MANIFESTS_DIR 'policy-health-retry.yaml'
$BACKEND_NORMAL = Join-Path $MANIFESTS_DIR 'agentgatewaybackend-multi.yaml'
$BACKEND_BROKEN = Join-Path $MANIFESTS_DIR 'agentgatewaybackend-multi-broken.yaml'

function Show-FailoverOverview {
    Write-Host ''
    Write-Host "${CYAN}─────────────────────────────────────────────────────────────────${NC}"
    Write-Host "${CYAN}  How priority-group failover works${NC}"
    Write-Host "${CYAN}─────────────────────────────────────────────────────────────────${NC}"
    Write-Host '  Multiple providers ranked into priority groups (0 = primary,'
    Write-Host '  1 = fallback). A health policy watches responses for 5xx/429/401.'
    Write-Host '  When it sees a failure, it EVICTS the offending provider for a'
    Write-Host '  cooldown window. Next request routes to the next group silently.'
    Write-Host ''
    Write-Host "  ${YELLOW}Important:${NC} the request that TRIPS the eviction still gets the"
    Write-Host '  bad response. Eviction is the policy''s reaction AFTER the failure'
    Write-Host '  — req 1 will see 500. Reqs 2+ will see fallback''s 200.'
    Write-Host ''
    Write-Host "${CYAN}─────────────────────────────────────────────────────────────────${NC}"
    Write-Host "${CYAN}  Flow${NC}"
    Write-Host "${CYAN}─────────────────────────────────────────────────────────────────${NC}"
    Write-Host @'

  ┌────────┐  POST /chat ┌────────────────────────────────────┐
  │ Client │ ──────────▶ │ Gateway (multi-provider backend)   │
  └────────┘             │   group 0  primary (broken in demo)│
                         │   group 1  mock-llm fallback       │
                         └────────────────────────────────────┘

  req 1:  group 0 → primary returns HTTP 500
                  ↓
          policy-health-retry  ▶  EVICT group 0 (cooldown)
                  ↓
          Client sees: HTTP 500   ← the bad response is unavoidable

  req 2:  group 0 evicted → group 1 (mock-llm)
          Client sees: HTTP 200 from mock-llm-1

  req 3:  group 0 still evicted → group 1
          Client sees: HTTP 200 from mock-llm-1

  (after cooldown: group 0 retested; if healthy, traffic returns)

'@
}

try {
    Write-DemoHeader 'Pillar 2 · LLM Routing — Failover'

    Show-FailoverOverview
    Wait-ForContinue 'Got the picture? Press Enter to start.'

    Write-DemoStep '1. Show the health-and-retry policy'
    Show-File $POLICY_HEALTH
    Wait-ForContinue

    Write-DemoStep '2. Apply JWT + health-retry policies'
    Invoke-ApplyAndWait $POLICY_JWT
    Invoke-ApplyAndWait $POLICY_HEALTH

    Write-DemoStep '3. Swap the multi-provider backend to the broken spec (primary → mock-llm /v1/error)'
    Invoke-ApplyAndWait $BACKEND_BROKEN

    Write-DemoStep '4. Fire 3 requests — #1 primes eviction, #2+ fail over'
    Ensure-GatewayPortForward
    $TOKEN = Get-Jwt $env:DEMO_USER_BOB $env:DEMO_USER_BOB_PASSWORD
    $USER_PROMPT = 'who is serving this response?'
    Write-Prompt $USER_PROMPT
    $OUT = [System.IO.Path]::GetTempFileName()
    try {
        for ($i = 1; $i -le 3; $i++) {
            $body = (@{ model = 'gpt-4o'; messages = @(@{ role = 'user'; content = $USER_PROMPT }) } | ConvertTo-Json -Compress -Depth 10)
            $code = & curl -sS -o $OUT -w '%{http_code}' -X POST `
                "$($env:GATEWAY_URL)/chat/v1/chat/completions" `
                -H "Authorization: Bearer $TOKEN" `
                -H "x-user-id: $($env:DEMO_USER_BOB)" `
                -H 'Content-Type: application/json' `
                --data $body 2>$null
            if (-not $code) { $code = '000' }
            $model = $(& jq -r '.model // .error.type // "—"' $OUT 2>$null)
            if (-not $model) { $model = '—' }
            $msg = $(& jq -r '.choices[0].message.content // .error.message // "—"' $OUT 2>$null)
            if (-not $msg) { $msg = '—' }
            "  req {0}: HTTP {1}  model={2}  {3}" -f $i, $code, $model, $msg | Write-Host
            Start-Sleep -Seconds 1
        }
    } finally {
        Remove-Item -LiteralPath $OUT -ErrorAction SilentlyContinue
    }

    Write-Host ''
    Write-Host "${GREEN}Expected: req 1 = 500 (primary), req 2+ = 200 from mock-llm-1.${NC}"
    Write-Host "${YELLOW}Broken backend + policies APPLIED. Inspect, then press Enter to revert.${NC}"
    Wait-ForContinue 'Press Enter to restore and exit'
} finally {
    # Re-apply the normal multi-provider spec before deleting the policies.
    & kubectl --context $env:CLUSTER_CONTEXT apply -f $BACKEND_NORMAL 2>$null | Out-Null
    Invoke-DeleteAndWait $POLICY_HEALTH
    Invoke-DeleteAndWait $POLICY_JWT
    Stop-PortForwards
}
