#!/usr/bin/env pwsh
# Pillar 5 · Case 1: JWT authentication.
#
# ─────────────────────────────────────────────────────────────────────
# WHY THIS PATTERN
# ─────────────────────────────────────────────────────────────────────
# The gateway should NEVER accept anonymous calls in production —
# every request needs to be tied to a verifiable identity so policies
# (rate-limit, RBAC, audit) have something to key off. JWT is the
# standard answer: a token signed by a trusted IDP, presented as a
# Bearer header, validated cryptographically at the gateway.
#
# Common audience confusion: validators do NOT sign tokens. They
# fetch the IDP's public keys (JWKS) and use them to verify the
# signature on tokens the IDP signed. The gateway holds no secrets;
# revoking trust is just a matter of removing the issuer from the
# JWT policy.
#
# ─────────────────────────────────────────────────────────────────────
# FLOW DIAGRAM (printed at runtime)
# ─────────────────────────────────────────────────────────────────────
#
#   ┌────────┐                                     ┌──────────────┐
#   │ Client │  ① POST + no Authorization header   │  Gateway     │
#   │        │ ──────────────────────────────────▶ │  (JWT policy │
#   │        │ ◀── 401 "no bearer token found" ─── │   strict)    │
#   └────────┘                                     └──────────────┘
#
#   ┌────────┐  ② mint JWT (password grant)        ┌──────────────┐
#   │ Client │ ──────────────────────────────────▶ │   Keycloak   │
#   │        │ ◀── access_token (signed RS256) ─── │              │
#   └────────┘                                     └──────────────┘
#
#                       (gateway fetches Keycloak's public keys
#                        on first use, caches per cacheDuration)
#                                       │
#                       ┌───────────────▼─────────┐
#                       │  Keycloak  /certs       │
#                       │  (JWKS — public keys)   │
#                       └─────────────────────────┘
#
#   ┌────────┐  ③ POST + Authorization: Bearer …   ┌──────────────┐
#   │ Client │ ──────────────────────────────────▶ │  Gateway     │
#   │        │                                     │  ┌────────┐  │
#   │        │                                     │  │ verify │  │
#   │        │                                     │  │ sig +  │  │
#   │        │                                     │  │ exp +  │  │
#   │        │                                     │  │ iss    │  │
#   │        │                                     │  └────────┘  │
#   │        │ ◀── 200 + LLM response ──────────── │              │
#   └────────┘                                     └──────────────┘
#
# Steps in this script: ① is demo_step 3 (the anonymous request);
# ② happens inside get_jwt; ③ is demo_step 4 (with-bearer).
#
# Applies policy-jwt.yaml at the Gateway level so every request is
# required to carry a bearer token issued by the Keycloak agentgateway
# realm.
#   1. Anonymous POST to /chat → 401
#   2. Re-POST with a valid bearer → 200
# Reverts on exit.

Set-StrictMode -Version Latest
$ErrorActionPreference = 'Continue'
$SCRIPT_DIR    = $PSScriptRoot
$MANIFESTS_DIR = (Resolve-Path (Join-Path $PSScriptRoot '..' 'manifests')).Path
. (Join-Path $PSScriptRoot '_common.ps1')
$CYAN="`e[0;36m"; $RED="`e[0;31m"; $GREEN="`e[0;32m"; $YELLOW="`e[0;33m"; $BOLD="`e[1m"; $NC="`e[0m"

if (-not $env:DEMO_USER_BOB)          { $env:DEMO_USER_BOB          = 'bob' }
if (-not $env:DEMO_USER_BOB_PASSWORD) { $env:DEMO_USER_BOB_PASSWORD = 'bob123' }

$POLICY = Join-Path $MANIFESTS_DIR 'policy-jwt.yaml'

# Show-JwtOverview: ASCII flow + key talking points. Printed at runtime
# so the audience sees the mental model before tokens start flying.
function Show-JwtOverview {
    Write-Host ''
    Write-Host "${CYAN}─────────────────────────────────────────────────────────────────${NC}"
    Write-Host "${CYAN}  How JWT validation works${NC}"
    Write-Host "${CYAN}─────────────────────────────────────────────────────────────────${NC}"
    Write-Host '  The gateway does NOT sign tokens — only the IDP (Keycloak) does.'
    Write-Host '  The gateway pulls the IDP''s public keys (JWKS) and uses them to'
    Write-Host '  verify signatures on tokens the IDP signed. The gateway holds'
    Write-Host "  no secrets; revoking trust = removing the issuer from ${YELLOW}policy-jwt${NC}."
    Write-Host ''
    Write-Host "${CYAN}─────────────────────────────────────────────────────────────────${NC}"
    Write-Host "${CYAN}  Flow${NC}"
    Write-Host "${CYAN}─────────────────────────────────────────────────────────────────${NC}"
    Write-Host @'

  ┌────────┐  ① POST + no Authorization      ┌──────────────┐
  │ Client │ ─────────────────────────────▶ │   Gateway    │
  │        │ ◀── 401 "no bearer token" ──── │  (JWT strict)│
  └────────┘                                 └──────────────┘

  ┌────────┐  ② password grant               ┌──────────────┐
  │ Client │ ─────────────────────────────▶ │   Keycloak   │
  │        │ ◀── signed access_token ────── │              │
  └────────┘                                 └──────────────┘
                  (gateway fetches  ┌──────────────────────┐
                   Keycloak public  │  Keycloak  /certs    │
                   keys on demand)  │  JWKS (public keys)  │
                                    └──────────────────────┘
  ┌────────┐  ③ POST + Authorization: Bearer ┌──────────────┐
  │ Client │ ─────────────────────────────▶ │   Gateway    │
  │        │                                 │  verify sig  │
  │        │                                 │  + exp + iss │
  │        │ ◀── 200 + LLM response ──────── │              │
  └────────┘                                 └──────────────┘

'@
    Write-Host "${CYAN}  Steps below: ${YELLOW}①${CYAN} = demo_step 3 (anonymous), ${YELLOW}②${CYAN} = inside"
    Write-Host "${CYAN}  Get-Jwt, ${YELLOW}③${CYAN} = demo_step 4 (with-bearer).${NC}"
    Write-Host ''
}

# Compact request/response printer: echoes the curl command (with the
# auth header obfuscated to a fingerprint), fires it, and shows
# HTTP code + a snippet of the response body.
function Invoke-Fire {
    param([string]$Label, [string]$AuthHeader, [string]$Body)
    Write-Host "${CYAN}# $Label${NC}"
    if ($AuthHeader) {
        $short = $AuthHeader.Substring(0, [Math]::Min(25, $AuthHeader.Length)) + '…'
        Write-Host "  curl -X POST $($env:GATEWAY_URL)/chat/v1/chat/completions \"
        Write-Host "    -H 'Authorization: $short' \"
        Write-Host "    -H 'Content-Type: application/json' \"
        Write-Host "    --data '$Body'"
    } else {
        Write-Host "  curl -X POST $($env:GATEWAY_URL)/chat/v1/chat/completions \"
        Write-Host "    -H 'Content-Type: application/json' \"
        Write-Host "    --data '$Body'"
    }
    $out = [System.IO.Path]::GetTempFileName()
    try {
        $curlArgs = @('-sS', '-o', $out, '-w', '%{http_code}', '--max-time', '10',
            '-X', 'POST', "$($env:GATEWAY_URL)/chat/v1/chat/completions",
            '-H', 'Content-Type: application/json',
            '-H', "x-user-id: $($env:DEMO_USER_BOB)",
            '--data', $Body)
        if ($AuthHeader) { $curlArgs += @('-H', "Authorization: $AuthHeader") }
        $code = & curl @curlArgs
        if ($code -match '^2..$') {
            Write-Host "  ${GREEN}→ HTTP $code${NC}"
        } else {
            Write-Host "  ${RED}→ HTTP $code${NC}"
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
    Write-DemoHeader 'Pillar 5 · Security — JWT Authentication'

    Show-JwtOverview
    Wait-ForContinue 'Got the picture? Press Enter to start.'

    Write-DemoStep '1. Show the JWT policy'
    Show-File $POLICY
    Wait-ForContinue

    Write-DemoStep '2. Apply the policy'
    Invoke-ApplyAndWait $POLICY

    Ensure-GatewayPortForward

    $USER_PROMPT = 'hi'
    $BODY = & jq -n --arg p $USER_PROMPT '{model:"gpt-4o",messages:[{role:"user",content:$p}]}'
    $BODY = $BODY -join "`n"

    Write-DemoStep '3. Anonymous request — no Authorization header (expect HTTP 401)'
    Write-Prompt $USER_PROMPT
    Invoke-Fire 'anonymous' '' $BODY
    Write-Host ''

    Write-DemoStep '4. Mint a JWT from Keycloak and retry (expect HTTP 200)'
    $TOKEN = Get-Jwt $env:DEMO_USER_BOB $env:DEMO_USER_BOB_PASSWORD
    Write-Host "${CYAN}# Bearer JWT minted via Keycloak password grant. Decoded payload:${NC}"
    try {
        $claims = ConvertFrom-Jwt $TOKEN
        [pscustomobject]@{
            iss                = $claims['iss']
            sub                = $claims['sub']
            preferred_username = $claims['preferred_username']
            aud                = $claims['aud']
            exp                = $claims['exp']
        } | ConvertTo-Json
    } catch {
        Write-Host '  (ConvertFrom-Jwt helper unavailable)'
    }
    Write-Host ''
    Invoke-Fire 'with bearer' "Bearer $TOKEN" $BODY

    Write-Host ''
    Write-Host "${GREEN}Expected: first request 401, second request 200.${NC}"
    Write-Host "${YELLOW}Policy APPLIED. Inspect, then press Enter to revert.${NC}"
    Wait-ForContinue 'Press Enter to tear down and exit'
} finally {
    Invoke-DeleteAndWait $POLICY
    Stop-PortForwards
}
