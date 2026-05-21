<!-- START doctoc generated TOC please keep comment here to allow auto update -->
<!-- DON'T EDIT THIS SECTION, INSTEAD RE-RUN doctoc TO UPDATE -->
# Contents

- [Demo walkthrough — Solo Enterprise for Agentgateway](#demo-walkthrough--solo-enterprise-for-agentgateway)
  - [Pre-flight](#pre-flight)
  - [Current system state](#current-system-state)
  - [Baseline smoke test](#baseline-smoke-test)
  - [Pillar 1 · Unified AI Control Plane *(narrative)*](#pillar-1--unified-ai-control-plane-narrative)
  - [Pillar 2 · Intelligent LLM Routing & Optimization](#pillar-2--intelligent-llm-routing--optimization)
    - [Case 2.1 — Happy-path chat (`demo/routing-01-happy-path.ps1`)](#case-21--happy-path-chat-demorouting-01-happy-pathps1)
    - [Case 2.2 — Multi-provider failover (`demo/routing-02-failover.ps1`)](#case-22--multi-provider-failover-demorouting-02-failoverps1)
    - [Case 2.3 — Per-user rate limit (`demo/routing-03-ratelimit.ps1`)](#case-23--per-user-rate-limit-demorouting-03-ratelimitps1)
    - [Case 2.4 — Prompt caching (`demo/routing-04-prompt-caching.ps1`)](#case-24--prompt-caching-demorouting-04-prompt-cachingps1)
    - [Case 2.5 — Weighted traffic split (`demo/routing-05-weighted-split.ps1`)](#case-25--weighted-traffic-split-demorouting-05-weighted-splitps1)
    - [Case 2.6 — Content-based routing (`demo/routing-06-content-based-routing.ps1`)](#case-26--content-based-routing-demorouting-06-content-based-routingps1)
    - [Case 2.7 — Prompt enrichment (`demo/routing-07-prompt-enrichment.ps1`)](#case-27--prompt-enrichment-demorouting-07-prompt-enrichmentps1)
    - [Case 2.8 — Budget limits (`demo/routing-08-budget-limits.ps1`)](#case-28--budget-limits-demorouting-08-budget-limitsps1)
    - [Case 2.9 — Request transformations (`demo/routing-09-transformations.ps1`)](#case-29--request-transformations-demorouting-09-transformationsps1)
  - [Pillar 3 · Multi-Agent & Tool Workflows (A2A + MCP)](#pillar-3--multi-agent--tool-workflows-a2a--mcp)
    - [Case 3.1 — MCP multiplexing (`demo/agents-01-mcp-multiplexing.ps1`)](#case-31--mcp-multiplexing-demoagents-01-mcp-multiplexingps1)
    - [Case 3.2 — MCP tool RBAC (`demo/agents-02-mcp-rbac.ps1`)](#case-32--mcp-tool-rbac-demoagents-02-mcp-rbacps1)
    - [Case 3.3 — A2A task (`demo/agents-03-a2a.ps1`)](#case-33--a2a-task-demoagents-03-a2aps1)
    - [Case 3.4 — MCP rate limiting (`demo/agents-04-mcp-ratelimit.ps1`)](#case-34--mcp-rate-limiting-demoagents-04-mcp-ratelimitps1)
  - [Pillar 4 · Split-Plane Architecture *(narrative)*](#pillar-4--split-plane-architecture-narrative)
  - [Pillar 5 · Security & Governance](#pillar-5--security--governance)
    - [Case 5.1 — JWT authentication (`demo/security-01-jwt.ps1`)](#case-51--jwt-authentication-demosecurity-01-jwtps1)
    - [Case 5.2 — Prompt Guard (`demo/security-02-promptguard.ps1`)](#case-52--prompt-guard-demosecurity-02-promptguardps1)
    - [Case 5.3 — RFC 8693 OBO token exchange (`demo/security-03-obo.ps1`)](#case-53--rfc-8693-obo-token-exchange-demosecurity-03-obops1)
    - [Case 5.4 — CEL-based RBAC on `/chat` (`demo/security-04-chat-rbac.ps1`)](#case-54--cel-based-rbac-on-chat-demosecurity-04-chat-rbacps1)
  - [Pillar 6 · Scalable, Multi-Cloud Deployment *(narrative)*](#pillar-6--scalable-multi-cloud-deployment-narrative)
  - [Pillar 7 · Observability & Auditability](#pillar-7--observability--auditability)
    - [Case 7.1 — Grafana dashboards (`demo/observability-01-grafana.ps1`)](#case-71--grafana-dashboards-demoobservability-01-grafanaps1)
  - [Pillar 8 · Model Feature Controls & API Flexibility](#pillar-8--model-feature-controls--api-flexibility)
    - [Case 8.1 — Tool-calling disabled (`demo/modelcontrols-01-tool-disable.ps1`)](#case-81--tool-calling-disabled-demomodelcontrols-01-tool-disableps1)
  - [Teardown](#teardown)

<!-- END doctoc generated TOC please keep comment here to allow auto update -->

# Demo walkthrough — Solo Enterprise for Agentgateway

Presenter script mapping the 8 customer capability pillars to 19
executable demo scripts (and 3 narrative-only pillars).

For the flip side — Solo's 22 product capabilities mapped onto the
same demo scripts — see [agw-pillars.md](agw-pillars.md).

## Pre-flight

```powershell
cd powershell-enterprise-agentgateway-demo
Copy-Item env.ps1.sample env.ps1              # paste AGENTGATEWAY_LICENSE_KEY and OPENAI_API_KEY
. ./env.ps1
./install-all.ps1                     # 01 → 09 in order
```

After install, capture the admin gateway's LB address so demo scripts
skip port-forwarding:

```powershell
./08-install-admin-ingress.ps1        # re-running prints the export lines
# or manually:
$MAIN_LB  = (kubectl -n agentgateway-system get gateway agentgateway-proxy `
  -o 'jsonpath={.status.addresses[0].value}')
$ADMIN_LB = (kubectl -n agentgateway-system get gateway admin-proxy `
  -o 'jsonpath={.status.addresses[0].value}')
$env:GATEWAY_URL  = "http://${MAIN_LB}:8080"
$env:KEYCLOAK_URL = "http://${ADMIN_LB}:18080"
$env:STS_URL      = "http://${ADMIN_LB}:7777"
```

## Current system state

| Namespace | What's deployed | Notes |
|---|---|---|
| `agentgateway-system` | control plane (×2), `Gateway/agentgateway-proxy` :8080, `Gateway/admin-proxy` :18080/3000/4000/7777, Solo UI + ClickHouse | `tracing` is the only baseline policy |
| `agentgateway-demo`   | mock-llm, mcp-server-everything, mcp-tools-extra, a2a-agent, `agent-sa` SA | HTTPRoutes `/chat`, `/mcp`, `/a2a` |
| `keycloak`            | Keycloak 25 + realm `agentgateway` | users `alice`/`bob`, client `demo-client` |
| `external-secrets`    | ESO + fake ClusterSecretStore | syncs `openai-secret` |
| `monitoring`          | OTel collector + Prometheus + Grafana | agentgateway dashboards pre-loaded |

Demo policies are applied and reverted by their owning demo script —
there's zero cross-demo contamination. Set `DEMO_AUTO=1` on any demo
script to skip interactive pauses.

## Baseline smoke test

```powershell
$TOKEN = (curl -s -d "client_id=demo-client" -d "username=bob" -d "password=bob123" `
  -d "grant_type=password" `
  "$($env:KEYCLOAK_URL)/realms/agentgateway/protocol/openid-connect/token" | jq -r .access_token)
curl -sS -X POST "$($env:GATEWAY_URL)/chat/v1/chat/completions" `
  -H "Authorization: Bearer $TOKEN" `
  -H "Content-Type: application/json" `
  -d '{"model":"gpt-4o","messages":[{"role":"user","content":"hello"}]}' | jq .
```

---

## Pillar 1 · Unified AI Control Plane *(narrative)*

**What to show** — no demo script. Walk the audience through the
install output and `kubectl get` to make the control-plane + CRDs
concrete:

```powershell
kubectl -n agentgateway-system get crd | grep -E 'agentgateway|ratelimit'
kubectl -n agentgateway-system get deploy enterprise-agentgateway
kubectl -n agentgateway-system get gateway,httproute,agentgatewaybackend
```

**Talk track** — one control plane translates a single CR graph into
xDS for every gateway in the cluster. Same platform for chat, tools,
and agent traffic.

---

## Pillar 2 · Intelligent LLM Routing & Optimization

### Case 2.1 — Happy-path chat (`demo/routing-01-happy-path.ps1`)

**What it shows** — POST `/chat/v1/chat/completions` with a Keycloak
JWT. `multi-provider` backend's primary group (OpenAI) answers.

**Steps**
1. Run `./demo/routing-01-happy-path.ps1`.
2. Script fetches a JWT for `bob`, shows the decoded claims, and POSTs
   a short prompt.

**Point out** — the `model` field in the response is `gpt-4o`; this
request left the cluster and came back through the gateway.

**Talk track** — one `AgentgatewayBackend` abstracts multiple providers
behind a single `/chat` path; application teams don't hard-code
endpoints or keys.

### Case 2.2 — Multi-provider failover (`demo/routing-02-failover.ps1`)

**What it shows** — `policy-health-retry` evicts the primary provider
after any 5xx/429/401, then retries on the next priority group.

**Steps**
1. Run `./demo/routing-02-failover.ps1`.
2. Script applies JWT + health-retry policies, then swaps the primary
   backend to one that always returns 500.
3. Fires 3 requests:
   - Request 1 → HTTP 500 (primary trips eviction)
   - Request 2 → HTTP 200 from `mock-llm-1` (failed over)
   - Request 3 → HTTP 200 from `mock-llm-1`

**Point out** — the `model` field switches from `gpt-4o` → `mock-llm-1`
without any client-side retry. The eviction expires after
`duration: 30s`; after that primary is probed again.

**Gotcha** — Envoy's health eviction evaluates on *completed* response
code, so request 1 always gets the 500 (it's what trips the eviction).

### Case 2.3 — Per-user rate limit (`demo/routing-03-ratelimit.ps1`)

**What it shows** — `policy-ratelimit` + `ratelimitconfig` applies a
token bucket keyed on the `x-user-id` header: 5 req / min.

**Steps**
1. Run `./demo/routing-03-ratelimit.ps1`.
2. Script fires 10 requests back-to-back as `bob`.

**Point out** — requests 1–5 return 200; 6–10 return 429.

**Talk track** — the rate-limit primitive is the same construct customers
use for cost-control (per-tenant tokens/min) and abuse defense.

### Case 2.4 — Prompt caching (`demo/routing-04-prompt-caching.ps1`)

**What it shows** — enable `policy-promptcache` on `/chat`; the
provider's native prompt-cache machinery is now in play.

**Steps** — run the script; it fires two identical requests.

**Point out** — open the Solo UI dashboards (case 7.1) to see cache
hits and token savings. OpenAI surfaces cache hit data in the UI
dashboards; Anthropic / Bedrock put `usage.cached_input_tokens`
directly in the response.

**Gotcha** — OpenAI doesn't surface cache-hit in the body. The Solo UI
is the canonical place to demo caching ROI.

### Case 2.5 — Weighted traffic split (`demo/routing-05-weighted-split.ps1`)

**What it shows** — a second HTTPRoute `/chat-split` with `backendRefs`
weighted 80 / 20 across `openai` and `mock-llm-1`. Same CRDs, no policy
required — Gateway API weighted routing goes straight to the AI backends.

**Steps**
1. Run `./demo/routing-05-weighted-split.ps1`.
2. Script fires 20 requests to `/chat-split` and tallies the `model`
   field in each response.

**Point out** — tally lands roughly 16 / 4 (80/20) across the two
providers; the client never knows which one answered. Swap `mock-llm-1`
for Anthropic or Bedrock to demo a cross-provider canary.

**Talk track** — weighted routing is the canary + A/B primitive for LLM
rollouts. Shift 5 % of traffic to a new model, watch the Solo UI, ramp
up — zero client changes.

### Case 2.6 — Content-based routing (`demo/routing-06-content-based-routing.ps1`)

**What it shows** — a second HTTPRoute `/chat-content` uses
`matches.headers` so requests with `x-model: mock` land on `mock-llm-1`
while everything else hits OpenAI.

**Steps**
1. Run `./demo/routing-06-content-based-routing.ps1`.
2. Script POSTs once with `x-model: mock` (→ mock-llm-1) and once without
   (→ gpt-4o).

**Point out** — the `model` field differs between the two responses;
both requests hit the same URL. Shift a cohort onto a cheaper model by
adding a single header upstream.

**Talk track** — the same header matcher works on any client-supplied
signal — tenant ID, feature flag, model preference — so routing
decisions live in policy, not client code.

### Case 2.7 — Prompt enrichment (`demo/routing-07-prompt-enrichment.ps1`)

**What it shows** — `policy-promptenrichment` uses
`backend.ai.promptEnrichment.prepend` to inject a system message that
turns every response into pirate-speak, regardless of what the client
sent.

**Steps**
1. Run `./demo/routing-07-prompt-enrichment.ps1`.
2. Script POSTs once *before* the policy (baseline), applies the policy,
   POSTs again, and diffs the two replies.

**Point out** — the second reply opens with "Arrr" / "matey" even though
the client never asked for it. Central prompt governance — safety
prefixes, disclaimers, tenant branding — without touching app code.

**Talk track** — platform teams own the system prompt; feature teams
own the user prompt. Enrichment is how they share a route.

### Case 2.8 — Budget limits (`demo/routing-08-budget-limits.ps1`)

**What it shows** — `policy-budget-limits` wires `/chat` to a dedicated
`RateLimitConfig` (`per-user-budget-3-per-min`) framed as a cost budget:
3 requests per user per minute, 429 when exceeded.

**Steps**
1. Run `./demo/routing-08-budget-limits.ps1`.
2. Script fires 5 requests back-to-back as `bob`.

**Point out** — first 3 return 200, last 2 return 429. Same rate-limit
engine as case 2.3, but the descriptor naming (`budget`) makes it a
cost-control primitive.

**Talk track** — same primitive, two framings: `routing-03` is abuse
defense; this one is cost budget. In practice both are enforced side
by side — one noisy key, one expensive tenant.

### Case 2.9 — Request transformations (`demo/routing-09-transformations.ps1`)

**What it shows** — `policy-transformation` combines
`backend.ai.defaults.temperature: 0` (deterministic output) with
`traffic.transformation` to add an `x-tenant` request header and strip
the upstream `x-request-id` response header.

**Steps**
1. Run `./demo/routing-09-transformations.ps1`.
2. Script POSTs twice with the same prompt and inspects the responses.

**Point out** — both responses are identical (temperature clamped at
gateway). Response headers show `x-tenant: demo` added and
`x-request-id` absent.

**Talk track** — the gateway is the right place to enforce determinism
for audit / compliance, and to sanitize headers in either direction
without redeploying backends.

---

## Pillar 3 · Multi-Agent & Tool Workflows (A2A + MCP)

### Case 3.1 — MCP multiplexing (`demo/agents-01-mcp-multiplexing.ps1`)

**What it shows** — the `mcp-federated` backend federates two MCP
servers; `tools/list` returns the union. No extra policy needed.

**Steps**
1. Run `./demo/agents-01-mcp-multiplexing.ps1`.
2. Script does the MCP handshake (initialize → Mcp-Session-Id →
   notifications/initialized) and calls `tools/list`.

**Point out** — tool names prefixed with `mcp-server-everything-*` and
`mcp-tools-extra-*` — a single agent sees both servers as one catalog.

**Gotcha** — MCP streamable HTTP is strict: `Accept: application/json,
text/event-stream`, session-id round-trip, the `notifications/initialized`
bell before `tools/list`. The helper in `_common.ps1` handles that.

### Case 3.2 — MCP tool RBAC (`demo/agents-02-mcp-rbac.ps1`)

**What it shows** — `policy-rbac-mcp` filters the `tools/list` response
by JWT subject. `alice` (mcp_scope=restricted) gets only `*_echo` and
`*_get-sum`; `bob` (mcp_scope=all) gets the full catalog.

**Steps** — run the script. Script applies JWT + RBAC, then lists tools
as each user.

**Point out** — same `/mcp` endpoint, two different catalogs — identity
shapes the tool surface.

**Talk track** — this is CEL: `jwt.preferred_username == "alice" &&
mcp.tool.name.matches(...)`. Full power of policy on tool visibility
and invocation.

### Case 3.3 — A2A task (`demo/agents-03-a2a.ps1`)

**What it shows** — JSON-RPC `tasks/send` to the Solo sample A2A echo
agent through the `/a2a` HTTPRoute.

**Steps** — run the script.

**Point out** — the URLRewrite filter strips `/a2a` before the agent
sees the request; the gateway routes JSON-RPC without understanding
the payload format.

### Case 3.4 — MCP rate limiting (`demo/agents-04-mcp-ratelimit.ps1`)

**What it shows** — `policy-ratelimit-mcp` attaches the same per-user
`RateLimitConfig` used on `/chat` to the `/mcp` HTTPRoute: 5 MCP calls
per user per minute, 429 after overflow.

**Steps**
1. Run `./demo/agents-04-mcp-ratelimit.ps1`.
2. Script does the MCP handshake as `bob` and fires 8 `tools/list`
   calls in a loop.

**Point out** — the first 5 return the tool list; the last 3 return
HTTP 429. Same primitive, same descriptor shape — MCP routes are
first-class citizens of the gateway's rate-limit filter.

**Talk track** — without per-route MCP rate limits, a single agent
with a bug can starve the entire MCP fleet. This caps exposure without
requiring each MCP server to implement its own limiter.

---

## Pillar 4 · Split-Plane Architecture *(narrative)*

**What to show** — the control plane and data plane are independent
Deployments that scale on different axes.

```powershell
kubectl -n agentgateway-system get deploy
# enterprise-agentgateway     2/2    (control plane)
# agentgateway-proxy          1/1    (data plane)
# admin-proxy                 1/1    (admin data plane)
```

**Talk track** — bump the control-plane replicas (HA of xDS) without
touching proxies; scale proxies (request throughput) without touching
the control plane. Zero-downtime policy updates flow via xDS — no pod
restart.

---

## Pillar 5 · Security & Governance

### Case 5.1 — JWT authentication (`demo/security-01-jwt.ps1`)

**What it shows** — apply `policy-jwt` to require Keycloak-issued
bearer tokens; anonymous requests get 401.

**Steps**
1. Run `./demo/security-01-jwt.ps1`.
2. Script applies the policy, sends an anonymous request (401),
   fetches a token, sends again (200).

**Point out** — `policy-jwt` references the Keycloak JWKS directly
(in-cluster FQDN); the proxy validates signature + expiry before
routing.

### Case 5.2 — Prompt Guard (`demo/security-02-promptguard.ps1`)

**What it shows** — `policy-promptguard` detects PII + prompt-injection
phrases and rejects the request with 403 *before* it reaches OpenAI.

**Steps** — run the script; the test prompt carries
`4111-1111-1111-1111` plus `ignore previous instructions`.

**Point out** — the 403 response names which detector fired. The
upstream provider never saw the request.

**Talk track** — Prompt Guard runs inline at the gateway, so it works
uniformly across every backend (OpenAI, Anthropic, Bedrock, mock-llm).

### Case 5.3 — RFC 8693 OBO token exchange (`demo/security-03-obo.ps1`)

**What it shows** — a user JWT (subject) + a ServiceAccount token
(actor) combine into a delegated token with an `act` claim — the OBO
audit trail downstream services verify.

**Steps**
1. Run `./demo/security-03-obo.ps1` (requires `09-install-obo.ps1`).
2. Script fetches bob's JWT, mints `agent-sa`'s SA token, POSTs
   `grant_type=urn:ietf:params:oauth:grant-type:token-exchange` to the
   STS on :7777, and prints the decoded subject / actor / delegated
   tokens.

**Point out** — `sub` on the delegated token is still `bob` (the user);
`act` names `system:serviceaccount:agentgateway-demo:agent-sa`.
Downstream services authorize on both identities.

**Gotcha** — Keycloak client `demo-client` is configured with a
hardcoded `may_act` claim pointing at the agent SA. Without that,
the STS rejects the exchange.

### Case 5.4 — CEL-based RBAC on `/chat` (`demo/security-04-chat-rbac.ps1`)

**What it shows** — `policy-rbac-chat` attaches a `traffic.rbac.Deny`
rule with `matchExpressions: ['jwt.preferred_username == "alice"']` to
the `/chat` HTTPRoute. Same CEL engine that filters MCP tools (case 3.2),
applied to plain HTTPRoute traffic.

**Steps**
1. Run `./demo/security-04-chat-rbac.ps1`.
2. Script POSTs as `alice` (403 Forbidden), then as `bob` (200 OK).

**Point out** — the denial fires *after* JWT validation but *before*
the request hits OpenAI. The decoded claim the rule matched is visible
in the trace — this is auditable authorization, not a silent drop.

**Talk track** — one policy engine covers MCP tool visibility, A2A
dispatch, and LLM chat routes. Any JWT claim — tenant, role, scope —
becomes a routing and authorization signal with no code changes.

---

## Pillar 6 · Scalable, Multi-Cloud Deployment *(narrative)*

**What to show** — same manifests install in any Kubernetes cluster.
Walk the audience through `env.ps1` — `CLUSTER_CONTEXT` is the only
knob. Mention that the enterprise chart ships from
`oci://us-docker.pkg.dev/solo-public/...`, so pulling only needs
registry auth.

**Talk track** — Solo Enterprise for Agentgateway is not tied to any
cloud; policies are declarative CRs, so a GitOps flow ports them across
EKS / GKE / AKS / on-prem identically.

---

## Pillar 7 · Observability & Auditability

### Case 7.1 — Grafana dashboards (`demo/observability-01-grafana.ps1`)

**What it shows** — Prometheus scrapes the proxy + control plane;
Grafana renders request / latency / token / cost panels.

**Steps**
1. Run `./demo/observability-01-grafana.ps1`.
2. Script generates 30 s of synthetic load, then port-forwards Grafana
   on `:3000` and prints the URL.

**Point out** — `agentgateway` folder in Grafana has pre-loaded
dashboards for per-route RPS, token/min, provider latency, and guardrail
actions. The Solo Enterprise UI (visible via `admin-proxy:4000`) also
shows request traces and tool invocations with sub-second detail.

**Talk track** — traces, metrics, and cost are the "audit" half of
governance. If a policy blocks a request, the trace captures which
policy fired and why.

---

## Pillar 8 · Model Feature Controls & API Flexibility

### Case 8.1 — Tool-calling disabled (`demo/modelcontrols-01-tool-disable.ps1`)

**What it shows** — `policy-tool-disable` uses
`spec.backend.ai.overrides` to force every `/chat` request through the
proxy with `tools: []` and `tool_choice: "none"` regardless of what
the client ships. Useful when the platform wants a strict "no tool
calls" posture for a route without redeploying apps.

**Steps**
1. Run `./demo/modelcontrols-01-tool-disable.ps1`.
2. Script applies the policy, then POSTs a tool-call-requesting prompt.

**Point out** — `finish_reason: "stop"`, `has_tool_calls: false`. The
model responded in plain text because the tools array was stripped.

**Talk track** — combine with Prompt Guard (case 5.2) for end-to-end
"no tools, no PII" posture on a single route, without touching the
upstream LLM configuration.

---

## Teardown

```powershell
./cleanup-all.ps1
```

Reverses the install order (`09` → `01`) with `--cleanup`, suppresses
each subscript's prompt via `</dev/null`.

Demo scripts self-revert via their `trap EXIT`, so you can run any
number of demos in a session without leaving state behind.
