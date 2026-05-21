#!/usr/bin/env pwsh
# Pillar 2 · Case 5: weighted load balancing across LLM backends.
#
# Applies a demo-only HTTPRoute at /chat-split that splits 80/20 between
# the OpenAI AgentgatewayBackend and mock-llm. Fires 20 requests and
# tallies how many hit each backend by looking at the `model` field in
# the response JSON. With 80/20 weights, expect ~16 gpt-4o responses
# and ~4 mock-llm-1 responses (probabilistic — small samples will vary).

Set-StrictMode -Version Latest
$ErrorActionPreference = 'Continue'
$SCRIPT_DIR    = $PSScriptRoot
$MANIFESTS_DIR = (Resolve-Path (Join-Path $PSScriptRoot '..' 'manifests')).Path
. (Join-Path $PSScriptRoot '_common.ps1')
$CYAN="`e[0;36m"; $RED="`e[0;31m"; $GREEN="`e[0;32m"; $YELLOW="`e[0;33m"; $BOLD="`e[1m"; $NC="`e[0m"

if (-not $env:DEMO_USER_BOB)          { $env:DEMO_USER_BOB          = 'bob' }
if (-not $env:DEMO_USER_BOB_PASSWORD) { $env:DEMO_USER_BOB_PASSWORD = 'bob123' }

$ROUTE    = Join-Path $MANIFESTS_DIR 'httproute-chat-weighted.yaml'
$REQUESTS = 20

try {
    Write-DemoHeader 'Pillar 2 · LLM Routing — Weighted Split (80/20 openai/mock)'

    Write-DemoStep '1. Show the HTTPRoute'
    Show-File $ROUTE
    Wait-ForContinue

    Write-DemoStep '2. Apply the route'
    Invoke-ApplyAndWait $ROUTE

    Write-DemoStep "3. Fire $REQUESTS requests through /chat-split and tally by model field"
    Ensure-GatewayPortForward
    $TOKEN = Get-Jwt $env:DEMO_USER_BOB $env:DEMO_USER_BOB_PASSWORD
    [int]$openai = 0
    [int]$mock   = 0
    [int]$other  = 0
    [int]$errors = 0
    $OUT = [System.IO.Path]::GetTempFileName()

    # Header for the per-request line: index, HTTP code, model, content snippet.
    ("${CYAN}  {0,-6} {1,-4}  {2,-26}  {3}${NC}" -f '#', 'HTTP', 'model', 'response') | Write-Host
    ("  {0,-6} {1,-4}  {2,-26}  {3}" -f '------', '----', '--------------------------', '------------------------------------------------') | Write-Host

    try {
        for ($i = 1; $i -le $REQUESTS; $i++) {
            $code = & curl -sS -o $OUT -w '%{http_code}' --max-time 10 -X POST `
                "$($env:GATEWAY_URL)/chat-split/v1/chat/completions" `
                -H "Authorization: Bearer $TOKEN" `
                -H "x-user-id: $($env:DEMO_USER_BOB)" `
                -H 'Content-Type: application/json' `
                -d '{"model":"gpt-4o","messages":[{"role":"user","content":"hi"}]}'
            if (-not $code) { $code = '000' }

            # Index of the form "01/20" so columns line up.
            $idx = "{0:D2}/{1:D2}" -f $i, $REQUESTS

            if ($code -ne '200') {
                $errors++
                # Show the first ~60 chars of the error body so the failure mode
                # is visible (timeout / 401 / upstream-down / etc.).
                $raw = Get-Content -Raw -LiteralPath $OUT -ErrorAction SilentlyContinue
                if (-not $raw) { $raw = '' }
                $snippet = ($raw -replace "`n", ' ')
                $snippet = $snippet.Substring(0, [Math]::Min(60, $snippet.Length))
                ("${RED}  {0,-6} {1,-4}  {2,-26}  {3}${NC}" -f $idx, $code, '(error)', $snippet) | Write-Host
                continue
            }

            # On 200, parse model + first content line.
            $model = $(& jq -r '.model // "—"' $OUT 2>$null)
            if (-not $model) { $model = '—' }
            $content = $(& jq -r '.choices[0].message.content // ""' $OUT 2>$null)
            if (-not $content) { $content = '' }
            $content = ($content -replace "`n", ' ')
            $content = $content.Substring(0, [Math]::Min(50, $content.Length))

            switch -Regex ($model) {
                '^(gpt-|openai)' { $openai++; $color = $GREEN; break }
                '^mock-'         { $mock++;   $color = $CYAN;  break }
                default          { $other++;  $color = $YELLOW }
            }
            ("${color}  {0,-6} {1,-4}  {2,-26}  `"{3}`"${NC}" -f $idx, $code, $model, $content) | Write-Host
        }
    } finally {
        Remove-Item -LiteralPath $OUT -ErrorAction SilentlyContinue
    }

    Write-Host ''
    Write-Host "${CYAN}# Tally:${NC}"
    Write-Host "  ${GREEN}openai (gpt-*):   ${openai}${NC}"
    Write-Host "  ${CYAN}mock-llm:         ${mock}${NC}"
    Write-Host "  ${YELLOW}other/unknown:    ${other}${NC}"
    Write-Host "  ${RED}errors:           ${errors}${NC}"

    Write-Host ''
    Write-Host "${GREEN}Expected: roughly 16 openai + 4 mock-llm. Small runs are noisy.${NC}"
    Write-Host "${YELLOW}Route is currently APPLIED. Inspect state now, then press Enter to tear down.${NC}"
    Wait-ForContinue 'Press Enter to tear down and exit'
} finally {
    Invoke-DeleteAndWait $ROUTE
    Stop-PortForwards
}
