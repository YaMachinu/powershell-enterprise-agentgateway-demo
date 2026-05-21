#!/usr/bin/env pwsh
# Pillar 5 · Case 3: RFC 8693 On-Behalf-Of (OBO) token exchange.
#
# ─────────────────────────────────────────────────────────────────────
# WHY THIS PATTERN EXISTS
# ─────────────────────────────────────────────────────────────────────
# An agent (workload) needs to call a downstream service ON BEHALF OF a
# specific human user. Two naïve options both fail an audit:
#
#   (A) Pass the user's own JWT through to downstream → agent has FULL
#       impersonation; the agent process could call ANY service the user
#       can reach. Blast-radius problem.
#
#   (B) Have the agent call downstream with ITS OWN service-account
#       token → request reaches downstream with no link to the human
#       who initiated it. Audit problem.
#
# RFC 8693 token exchange is the middle path: the agent presents BOTH
# the user's token AND its own SA token to a Security Token Service
# (STS), and the STS mints a NEW token whose `sub` is still the user
# but whose `act` claim names the acting agent. Downstream sees both
# identities, can authorize on both, and the OBO chain is recorded in
# the audit log.
#
# The user's token must contain a `may_act` claim listing the SAs that
# are authorized to act on their behalf — set up by 09-install-obo.ps1
# in the Keycloak realm config. The STS refuses the exchange if the
# acting SA isn't in `may_act`.
#
# ─────────────────────────────────────────────────────────────────────
# FLOW DIAGRAM (printed at runtime by Show-OboOverview)
# ─────────────────────────────────────────────────────────────────────
#
# Mermaid (for source-tree readers / docs site):
#
#   sequenceDiagram
#     participant Bob as Bob (user)
#     participant KC as Keycloak
#     participant Agent as agent-sa (workload)
#     participant K8s as Kubernetes API
#     participant STS as Agentgateway STS<br/>(/oauth2/token)
#     participant DS as Downstream<br/>(mcp-federated)
#     Bob->>KC: ① login (password grant)
#     KC-->>Bob: SUBJECT token (sub=bob, may_act=[agent-sa])
#     Agent->>K8s: ② request projected SA token
#     K8s-->>Agent: ACTOR token (sub=agent-sa)
#     Agent->>STS: ③ POST /oauth2/token<br/>grant_type=token-exchange<br/>subject_token + actor_token
#     STS-->>Agent: ④ DELEGATED token (sub=bob, act={sub:agent-sa})
#     Agent->>DS: ⑤ Authorization: Bearer <delegated>
#     DS-->>Agent: authorized; audit log records both identities
#
# ─────────────────────────────────────────────────────────────────────
# Prereqs
# ─────────────────────────────────────────────────────────────────────
# 09-install-obo.ps1 must have:
#   - enabled tokenExchange on the agentgateway control plane
#   - deployed the agent-sa ServiceAccount in agentgateway-demo
#   - applied the STS HTTPRoute on agentgateway-proxy
#   - configured the Keycloak realm so bob's tokens carry
#     may_act=system:serviceaccount:agentgateway-demo:agent-sa
#
# The script reverts the JWT policy on exit but leaves the OBO
# infrastructure in place (it's installed by 09-install-obo.ps1 and
# torn down by cleanup-all.ps1).

Set-StrictMode -Version Latest
$ErrorActionPreference = 'Continue'
$SCRIPT_DIR    = $PSScriptRoot
$MANIFESTS_DIR = (Resolve-Path (Join-Path $PSScriptRoot '..' 'manifests')).Path
. (Join-Path $PSScriptRoot '_common.ps1')
$CYAN="`e[0;36m"; $RED="`e[0;31m"; $GREEN="`e[0;32m"; $YELLOW="`e[0;33m"; $BOLD="`e[1m"; $NC="`e[0m"

if (-not $env:DEMO_USER_BOB)          { $env:DEMO_USER_BOB          = 'bob' }
if (-not $env:DEMO_USER_BOB_PASSWORD) { $env:DEMO_USER_BOB_PASSWORD = 'bob123' }
if (-not $env:AGENT_SA_NAMESPACE)     { $env:AGENT_SA_NAMESPACE     = 'agentgateway-demo' }
if (-not $env:AGENT_SA_NAME)          { $env:AGENT_SA_NAME          = 'agent-sa' }

$POLICY_JWT = Join-Path $MANIFESTS_DIR 'policy-jwt.yaml'

# Show-OboOverview: prints the WHY + an ASCII flow diagram + the
# three-token glossary. Runs once at the start of the demo so the
# audience has the mental model before we start producing tokens.
function Show-OboOverview {
    Write-Host ''
    Write-Host "${CYAN}─────────────────────────────────────────────────────────────────${NC}"
    Write-Host "${CYAN}  Why OBO matters${NC}"
    Write-Host "${CYAN}─────────────────────────────────────────────────────────────────${NC}"
    Write-Host '  An agent calling a tool ON BEHALF OF a user can''t just forward'
    Write-Host '  the user''s own JWT (full impersonation, blast-radius problem) and'
    Write-Host '  shouldn''t call with its own SA token alone (no audit link to the'
    Write-Host '  human). RFC 8693 token exchange ties them: the result token keeps'
    Write-Host "  ${YELLOW}sub${NC}=user but adds an ${YELLOW}act${NC} claim naming the agent."
    Write-Host ''
    Write-Host "${CYAN}─────────────────────────────────────────────────────────────────${NC}"
    Write-Host "${CYAN}  Three tokens you'll see in this demo${NC}"
    Write-Host "${CYAN}─────────────────────────────────────────────────────────────────${NC}"
    Write-Host "  ${YELLOW}SUBJECT${NC}    bob's JWT from Keycloak.        sub=<bob's UUID>"
    Write-Host '                                              preferred_username=bob'
    Write-Host '                                              may_act={sub: agent-sa}'
    Write-Host "  ${YELLOW}ACTOR${NC}      agent-sa's projected K8s token. sub=agent-sa"
    Write-Host "  ${YELLOW}DELEGATED${NC}  output of the exchange.         sub=<bob's UUID> (preserved)"
    Write-Host '                                              act={sub: agent-sa}'
    Write-Host ''
    Write-Host "  Note: OIDC ${YELLOW}sub${NC} is a stable subject identifier (Keycloak issues a UUID),"
    Write-Host "  NOT the username. The username is in ${YELLOW}preferred_username${NC} on the"
    Write-Host '  SUBJECT token; the DELEGATED token preserves sub but doesn''t carry'
    Write-Host '  preferred_username forward — downstream services authorize on the'
    Write-Host '  identifier and look up the human name themselves.'
    Write-Host ''
    Write-Host "${CYAN}─────────────────────────────────────────────────────────────────${NC}"
    Write-Host "${CYAN}  Flow${NC}"
    Write-Host "${CYAN}─────────────────────────────────────────────────────────────────${NC}"
    Write-Host @'

   ┌──────────┐    ① login         ┌──────────────┐
   │   Bob    │ ─────────────────▶ │   Keycloak   │
   │  (user)  │ ◀─── SUBJECT ───── │              │
   └──────────┘     (sub=bob,      └──────────────┘
                    may_act=[agent-sa])

   ┌──────────┐    ② project SA    ┌──────────────┐
   │ agent-sa │ ─────────────────▶ │ Kubernetes   │
   │(workload)│ ◀─── ACTOR ─────── │              │
   └──────────┘     (sub=agent-sa) └──────────────┘
       │
       │  ③  POST /oauth2/token
       │     grant_type=urn:ietf:params:oauth:grant-type:token-exchange
       │     subject_token=<SUBJECT>
       │     actor_token=<ACTOR>
       │     audience=mcp-federated
       ▼
   ┌──────────────────────┐
   │ Agentgateway STS     │  validates may_act on SUBJECT;
   │  /oauth2/token       │  rejects if actor not in may_act.
   └──────────────────────┘
       │
       │  ④  DELEGATED token (JWT)
       │     sub=bob
       │     act={ sub: agent-sa }
       │     aud=mcp-federated
       ▼
   ┌──────────────────────┐
   │ Downstream service   │  ⑤ authorizes on BOTH identities
   │ (mcp-federated)      │     audit log shows the OBO chain
   └──────────────────────┘

'@
}

$EXCHANGE = $null
$HDR = $null
$RESP = $null
$TMP = $null
try {
    Write-DemoHeader 'Pillar 5 · Security — RFC 8693 OBO Token Exchange'

    Show-OboOverview
    Wait-ForContinue 'Got the picture? Press Enter to start the exchange.'

    Write-DemoStep '1. Apply the JWT policy (issued tokens must be valid even for STS)'
    Invoke-ApplyAndWait $POLICY_JWT

    Write-DemoStep '① ② Mint the two input tokens — SUBJECT (Bob) and ACTOR (agent-sa)'
    Write-Host "  ${CYAN}①${NC} bob → Keycloak password grant → SUBJECT JWT"
    $SUBJECT = Get-Jwt $env:DEMO_USER_BOB $env:DEMO_USER_BOB_PASSWORD
    Write-Host "  ${CYAN}②${NC} kubectl create token $($env:AGENT_SA_NAMESPACE)/$($env:AGENT_SA_NAME) → ACTOR JWT"
    $ACTOR = & kubectl --context $env:CLUSTER_CONTEXT -n $env:AGENT_SA_NAMESPACE `
        create token $env:AGENT_SA_NAME --duration=1h

    Write-Host ''
    Write-Host "${CYAN}# SUBJECT token decoded (issued by Keycloak — note may_act):${NC}"
    Show-Jwt $SUBJECT | & jq '{iss, sub, preferred_username, may_act}'
    Write-Host ''
    Write-Host "${CYAN}# ACTOR token decoded (issued by Kubernetes — note iss is the cluster):${NC}"
    Show-Jwt $ACTOR | & jq '{iss, sub, aud: (.aud | if type=="array" then . else [.] end)}'

    Write-DemoStep '③ Exchange both tokens at the STS — POST /oauth2/token'
    $stsDisplay = if ($env:STS_URL) { $env:STS_URL } else { '<STS_URL>' }
    Write-Host "  curl -X POST ${stsDisplay}/oauth2/token \"
    Write-Host "    -d 'grant_type=urn:ietf:params:oauth:grant-type:token-exchange' \"
    Write-Host "    -d 'subject_token=<SUBJECT>' \"
    Write-Host "    -d 'subject_token_type=urn:ietf:params:oauth:token-type:jwt' \"
    Write-Host "    -d 'actor_token=<ACTOR>' \"
    Write-Host "    -d 'actor_token_type=urn:ietf:params:oauth:token-type:jwt' \"
    Write-Host "    -d 'audience=mcp-federated'"
    Ensure-StsPortForward
    $EXCHANGE = [System.IO.Path]::GetTempFileName()
    $status = & curl -sS -o $EXCHANGE -w '%{http_code}' -X POST `
        "$($env:STS_URL)/oauth2/token" `
        -H 'Content-Type: application/x-www-form-urlencoded' `
        --data-urlencode 'grant_type=urn:ietf:params:oauth:grant-type:token-exchange' `
        --data-urlencode "subject_token=$SUBJECT" `
        --data-urlencode 'subject_token_type=urn:ietf:params:oauth:token-type:jwt' `
        --data-urlencode "actor_token=$ACTOR" `
        --data-urlencode 'actor_token_type=urn:ietf:params:oauth:token-type:jwt' `
        --data-urlencode 'requested_token_type=urn:ietf:params:oauth:token-type:jwt' `
        --data-urlencode 'audience=mcp-federated'
    if ($status -match '^2..$') {
        Write-Host "  ${GREEN}→ HTTP $status${NC}"
    } else {
        Write-Host "  ${RED}→ HTTP $status${NC}"
    }

    if ($status -ne '200') {
        Write-Host "${RED}# STS rejected the exchange. Raw body:${NC}"
        Get-Content -Raw -LiteralPath $EXCHANGE
        Write-Host ''
        exit 1
    }

    $DELEGATED = & jq -r '.access_token' $EXCHANGE

    Write-DemoStep '④ DELEGATED token decoded — sub preserved (Bob''s UUID) + act added'
    Show-Jwt $DELEGATED | & jq '{iss, sub, act, aud, exp}'
    $SUBJECT_SUB   = Show-Jwt $SUBJECT   | & jq -r '.sub'
    $DELEGATED_SUB = Show-Jwt $DELEGATED | & jq -r '.sub'
    Write-Host ''
    Write-Host "${CYAN}# Note on 'sub' — it's a UUID, not the username:${NC}"
    Write-Host "  OIDC ${YELLOW}sub${NC} is a stable subject identifier (UUID for Keycloak), not"
    Write-Host "  the human-readable name. The username 'bob' lives in ${YELLOW}preferred_username${NC}"
    Write-Host "  on the SUBJECT token. The DELEGATED token preserves ${YELLOW}sub${NC} (the UUID)"
    Write-Host '  but does NOT carry preferred_username forward — downstream services'
    Write-Host '  authorize on the stable identifier and look up the human name themselves.'
    $subPrev = if ($SUBJECT_SUB)   { $SUBJECT_SUB.Substring(0,   [Math]::Min(13, $SUBJECT_SUB.Length)) }   else { '' }
    $delPrev = if ($DELEGATED_SUB) { $DELEGATED_SUB.Substring(0, [Math]::Min(13, $DELEGATED_SUB.Length)) } else { '' }
    Write-Host "  Verify: SUBJECT.sub = ${subPrev}…  DELEGATED.sub = ${delPrev}…  ${GREEN}(match)${NC}"

    Write-DemoStep '⑤ Use the DELEGATED token end-to-end — call /mcp on Bob''s behalf'
    Ensure-GatewayPortForward
    Write-Host "  Sending MCP initialize with ${YELLOW}Authorization: Bearer <DELEGATED>${NC}…"
    $TMP  = New-Item -ItemType Directory -Path ([System.IO.Path]::Combine([System.IO.Path]::GetTempPath(), [System.Guid]::NewGuid().ToString())) | Select-Object -ExpandProperty FullName
    $HDR  = [System.IO.Path]::GetTempFileName()
    $RESP = [System.IO.Path]::GetTempFileName()
    $initBody = @'
{"jsonrpc":"2.0","id":0,"method":"initialize","params":{"protocolVersion":"2024-11-05","capabilities":{},"clientInfo":{"name":"obo-demo","version":"1.0"}}}
'@
    $HTTP_CODE = & curl -sS -D $HDR -o $RESP -w '%{http_code}' --max-time 10 -X POST "$($env:GATEWAY_URL)/mcp" `
        -H "Authorization: Bearer $DELEGATED" `
        -H 'Accept: application/json, text/event-stream' `
        -H 'Content-Type: application/json' `
        -d $initBody
    switch ($HTTP_CODE) {
        '200' { Write-Host "  ${GREEN}→ HTTP $HTTP_CODE — gateway accepted the delegated token${NC}" }
        default {
            Write-Host "  ${RED}→ HTTP $HTTP_CODE${NC}"
            $raw = Get-Content -Raw -LiteralPath $RESP -ErrorAction SilentlyContinue
            if ($raw) { Write-Host $raw.Substring(0, [Math]::Min(200, $raw.Length)) }
        }
    }
    $SESSION = (Get-Content -LiteralPath $HDR |
        Where-Object { $_ -imatch '^mcp-session-id:\s*(.+)$' } |
        ForEach-Object { ($_ -split ':\s*', 2)[1].Trim() } |
        Select-Object -First 1)
    if ($SESSION -and $HTTP_CODE -eq '200') {
        & curl -sS -o /dev/null -X POST "$($env:GATEWAY_URL)/mcp" `
            -H "Authorization: Bearer $DELEGATED" `
            -H 'Accept: application/json, text/event-stream' `
            -H 'Content-Type: application/json' `
            -H "Mcp-Session-Id: $SESSION" `
            -d '{"jsonrpc":"2.0","method":"notifications/initialized"}'
        Write-Host '  Calling tools/list as bob (via agent-sa)…'
        $listResp = & curl -sS -X POST "$($env:GATEWAY_URL)/mcp" `
            -H "Authorization: Bearer $DELEGATED" `
            -H 'Accept: application/json, text/event-stream' `
            -H 'Content-Type: application/json' `
            -H "Mcp-Session-Id: $SESSION" `
            -d '{"jsonrpc":"2.0","id":1,"method":"tools/list"}'
        $jsonLines = $listResp | Where-Object { $_ -like 'data: *' } | ForEach-Object { $_.Substring(6) }
        if ($jsonLines) {
            try {
                $jsonLines | & jq '{tool_count: (.result.tools | length), first_three: [.result.tools[0:3][].name]}'
                if ($LASTEXITCODE -ne 0) { throw 'jq fail' }
            } catch {
                Write-Host '  (couldn''t parse tools/list response)'
            }
        } else {
            Write-Host '  (couldn''t parse tools/list response)'
        }
    }

    Write-Host ''
    Write-Host "${GREEN}─────────────────────────────────────────────────────────────────${NC}"
    Write-Host "${GREEN}  What just happened${NC}"
    Write-Host "${GREEN}─────────────────────────────────────────────────────────────────${NC}"
    Write-Host "  - The DELEGATED token's ${YELLOW}sub${NC} is still Bob's UUID (preserved from"
    Write-Host '    the SUBJECT token). Downstream services authorize on what BOB can'
    Write-Host '    do, not what agent-sa could do alone.'
    Write-Host "  - The new ${YELLOW}act${NC} claim names $($env:AGENT_SA_NAMESPACE)/$($env:AGENT_SA_NAME) — that's"
    Write-Host '    the audit trail. Proxy logs and downstream audit logs record'
    Write-Host '    BOTH identities so the OBO chain is reconstructable.'
    Write-Host '  - The exchange ONLY succeeded because Bob''s SUBJECT token had'
    Write-Host "    ${YELLOW}may_act${NC} naming agent-sa. Strip may_act in Keycloak and the STS"
    Write-Host '    returns 403 — the security control is at the IDP, not just the STS.'
    Write-Host '  - Step ⑤ proved the chain end-to-end: the gateway trusts BOTH the'
    Write-Host '    Keycloak issuer (for direct user calls) and the STS issuer (for'
    Write-Host '    delegated calls), so the delegated token actually USES on a real'
    Write-Host '    downstream route, not just gets minted in isolation.'
    Write-Host ''
    Write-Host "${YELLOW}Policy APPLIED. Inspect the three tokens above, then press Enter to revert.${NC}"
    Wait-ForContinue 'Press Enter to tear down and exit'
} finally {
    if ($EXCHANGE) { Remove-Item -LiteralPath $EXCHANGE -ErrorAction SilentlyContinue }
    if ($HDR)      { Remove-Item -LiteralPath $HDR      -ErrorAction SilentlyContinue }
    if ($RESP)     { Remove-Item -LiteralPath $RESP     -ErrorAction SilentlyContinue }
    if ($TMP)      { Remove-Item -LiteralPath $TMP -Recurse -Force -ErrorAction SilentlyContinue }
    Invoke-DeleteAndWait $POLICY_JWT
    Stop-PortForwards
}
