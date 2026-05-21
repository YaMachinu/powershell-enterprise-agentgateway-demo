#!/usr/bin/env pwsh
# Pillar 2 · Case 8: per-user budget limits.
#
# Applies a tighter rate-limit policy framed as a cost-control "budget"
# rather than a fair-use rate limit: 3 /chat requests per minute per
# x-user-id. Fires 5 requests — first 3 return 200, next 2 return 429.
#
# The descriptor shape is identical to the routing-03-ratelimit demo;
# the framing difference is intent: rate-limit = abuse defence, budget
# = cost control. For a true token-count budget (tokens/min instead of
# requests/min), swap the descriptor's unit when agentgateway exposes
# the token-metric descriptor in the installed chart.

Set-StrictMode -Version Latest
$ErrorActionPreference = 'Continue'
$SCRIPT_DIR    = $PSScriptRoot
$MANIFESTS_DIR = (Resolve-Path (Join-Path $PSScriptRoot '..' 'manifests')).Path
. (Join-Path $PSScriptRoot '_common.ps1')
$CYAN="`e[0;36m"; $RED="`e[0;31m"; $GREEN="`e[0;32m"; $YELLOW="`e[0;33m"; $BOLD="`e[1m"; $NC="`e[0m"

if (-not $env:DEMO_USER_BOB)          { $env:DEMO_USER_BOB          = 'bob' }
if (-not $env:DEMO_USER_BOB_PASSWORD) { $env:DEMO_USER_BOB_PASSWORD = 'bob123' }

$POLICY = Join-Path $MANIFESTS_DIR 'policy-budget-limits.yaml'
$CONFIG = Join-Path $MANIFESTS_DIR 'ratelimitconfig-budget.yaml'

try {
    Write-DemoHeader 'Pillar 2 · LLM Routing — Per-User Budget (3 req/min)'

    Write-DemoStep '1. Pre-flight — clear any conflicting rate-limit policy on /chat'
    # Two policies that target /chat with entRateLimit can collide (most-
    # permissive wins, or the proxy's effective limit becomes
    # non-deterministic). Routing-03 leaves a 5/min limit; if its cleanup
    # didn't fully run, the budget demo below would produce 5x 200s with
    # no enforcement. Drop chat-ratelimit pre-flight; harmless if absent.
    & kubectl --context $env:CLUSTER_CONTEXT -n agentgateway-system `
        delete enterpriseagentgatewaypolicy chat-ratelimit `
        --ignore-not-found 2>$null | Out-Null
    & kubectl --context $env:CLUSTER_CONTEXT -n agentgateway-system `
        delete ratelimitconfig per-user-5-per-min `
        --ignore-not-found 2>$null | Out-Null
    Write-Host '  any pre-existing chat-ratelimit / per-user-5-per-min: removed.'

    Write-DemoStep '2. Show the RateLimitConfig and the attaching policy'
    Show-File $CONFIG
    Show-File $POLICY
    Wait-ForContinue

    Write-DemoStep '3. Apply both'
    Invoke-ApplyAndWait $CONFIG
    Invoke-ApplyAndWait $POLICY

    # Wait for the policy to report Attached AND the rate-limit config to
    # report ACCEPTED. Without this, fast first-out requests can race the
    # config push to the proxy and pass through unfiltered.
    Write-Host '  waiting up to 30s for policy attachment + config acceptance...'
    for ($i = 0; $i -lt 30; $i++) {
        $attached = & kubectl --context $env:CLUSTER_CONTEXT -n agentgateway-system `
            get enterpriseagentgatewaypolicy chat-budget-limits `
            -o 'jsonpath={.status.ancestors[0].conditions[?(@.type=="Attached")].status}' 2>$null
        $accepted = & kubectl --context $env:CLUSTER_CONTEXT -n agentgateway-system `
            get ratelimitconfig per-user-budget-3-per-min `
            -o 'jsonpath={.status.state}' 2>$null
        if ($attached -eq 'True' -and $accepted -eq 'ACCEPTED') {
            Write-Host '  policy Attached=True, ratelimitconfig state=ACCEPTED.'
            break
        }
        Start-Sleep -Seconds 1
    }
    Start-Sleep -Seconds 2  # one more beat for the proxy to pick up the latest envoy snapshot

    Write-DemoStep "4. Fire 5 requests back-to-back as $($env:DEMO_USER_BOB) — expect 3 × 200 then 2 × 429"
    Ensure-GatewayPortForward
    $TOKEN = Get-Jwt $env:DEMO_USER_BOB $env:DEMO_USER_BOB_PASSWORD
    [int]$ok      = 0
    [int]$limited = 0
    [int]$errs    = 0
    $OUT = [System.IO.Path]::GetTempFileName()
    try {
        for ($i = 1; $i -le 5; $i++) {
            $code = & curl -sS -o $OUT -w '%{http_code}' --max-time 10 -X POST `
                "$($env:GATEWAY_URL)/chat/v1/chat/completions" `
                -H "Authorization: Bearer $TOKEN" `
                -H "x-user-id: $($env:DEMO_USER_BOB)" `
                -H 'Content-Type: application/json' `
                -d '{"model":"gpt-4o","messages":[{"role":"user","content":"hi"}]}'
            $raw = Get-Content -Raw -LiteralPath $OUT -ErrorAction SilentlyContinue
            if (-not $raw) { $raw = '' }
            $snippet = $raw.Substring(0, [Math]::Min(80, $raw.Length))
            switch ($code) {
                '200' { $ok++;      Write-Host ("  request {0}: ${GREEN}HTTP {1}${NC}" -f $i, $code) }
                '429' { $limited++; Write-Host ("  request {0}: ${YELLOW}HTTP {1} — {2}${NC}" -f $i, $code, $snippet) }
                default { $errs++;  Write-Host ("  request {0}: ${RED}HTTP {1} — {2}${NC}" -f $i, $code, $snippet) }
            }
        }
    } finally {
        Remove-Item -LiteralPath $OUT -ErrorAction SilentlyContinue
    }

    Write-Host ''
    Write-Host "${CYAN}# Tally${NC}"
    Write-Host "  ok 200:    ${ok}"
    Write-Host "  limited 429: ${limited}"
    Write-Host "  errors:    ${errs}"
    Write-Host ''
    if ($ok -eq 3 -and $limited -eq 2) {
        Write-Host "${GREEN}✓ Budget policy enforced: first 3 succeeded, next 2 429'd as designed.${NC}"
    } elseif ($limited -gt 0) {
        Write-Host "${YELLOW}Partial enforcement (${ok}×200 + ${limited}×429). Counter may have been${NC}"
        Write-Host "${YELLOW}partly consumed by a prior demo run; wait 60s for the per-minute${NC}"
        Write-Host "${YELLOW}window to reset and re-run for a clean 3+2 split.${NC}"
    } else {
        Write-Host "${RED}✗ Rate limit did NOT enforce. Likely causes:${NC}"
        Write-Host '  - A prior chat-ratelimit policy (5/min) is shadowing this one.'
        Write-Host '    Check: kubectl -n agentgateway-system get enterpriseagentgatewaypolicy'
        Write-Host '  - The rate-limiter pod is unhealthy.'
        Write-Host '    Check: kubectl -n agentgateway-system get pods | grep rate-limiter'
    }
    Write-Host "${YELLOW}Policy APPLIED. Press Enter to revert.${NC}"
    Wait-ForContinue 'Press Enter to tear down and exit'
} finally {
    Invoke-DeleteAndWait $POLICY
    Invoke-DeleteAndWait $CONFIG
    Stop-PortForwards
}
