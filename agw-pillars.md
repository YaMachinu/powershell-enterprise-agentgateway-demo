<!-- START doctoc generated TOC please keep comment here to allow auto update -->
<!-- DON'T EDIT THIS SECTION, INSTEAD RE-RUN doctoc TO UPDATE -->
# Contents

- [Solo Agentgateway capability coverage](#solo-agentgateway-capability-coverage)
  - [LLM Consumption](#llm-consumption)
  - [MCP Connectivity](#mcp-connectivity)
  - [Agent Connectivity](#agent-connectivity)
  - [Observability](#observability)
  - [Summary](#summary)
  - [Mapping to the walkthrough's customer pillars](#mapping-to-the-walkthroughs-customer-pillars)

<!-- END doctoc generated TOC please keep comment here to allow auto update -->

# Solo Agentgateway capability coverage

Two pillar models exist side-by-side in this demo:

- **Solo's product-capability pillars** — the 22-item list below, taken
  from Solo's agentgateway docs. These are *what the product can do*.
- **Customer-narrative pillars** — the 8-pillar story in
  [demo-walkthrough.md](demo-walkthrough.md) (Unified AI Control Plane
  through Model Feature Controls). These are *why a customer cares*.

This file is the canonical map: every Solo capability below is either
✅ demoed, 🟡 partially covered / only baseline-installed, or ⚪ a
gap (with a reason). The cross-reference column links each line to the
demo script (and its walkthrough case number) that exercises it.

**Status legend**

- ✅ fully demoed via its own `demo/<script>.ps1`
- 🟡 partially covered, or installed as baseline infrastructure without
  a dedicated interactive demo
- ⚪ gap — not yet demoed; reason given inline

---

## LLM Consumption

| # | Capability | Status | Demo / install | Walkthrough case |
|---|---|:-:|---|:-:|
| 1 | **API Keys** — provider credentials synced into the cluster and injected into the backend | 🟡 | Baseline — [05-install-eso.ps1](05-install-eso.ps1) deploys ESO + a fake `ClusterSecretStore` that hydrates `openai-secret`. No dedicated demo script; every LLM demo depends on it. | — |
| 2 | **Load balancing** — split traffic across backends by weight | ✅ | [demo/routing-05-weighted-split.ps1](demo/routing-05-weighted-split.ps1) (80/20 openai / mock via weighted `backendRefs`) | 2.5 |
| 3 | **Model failover** — evict primary on errors, fall through to secondary | ✅ | [demo/routing-02-failover.ps1](demo/routing-02-failover.ps1) | 2.2 |
| 4 | **Content-based routing** — route by header / body content | ✅ | [demo/routing-06-content-based-routing.ps1](demo/routing-06-content-based-routing.ps1) (`x-model` header switches backend) | 2.6 |
| 5 | **Guardrails** — PII, prompt-injection detection, response masking | ✅ | [demo/security-02-promptguard.ps1](demo/security-02-promptguard.ps1) | 5.2 |
| 6 | **Prompt enrichment** — prepend / append platform-owned system messages | ✅ | [demo/routing-07-prompt-enrichment.ps1](demo/routing-07-prompt-enrichment.ps1) | 2.7 |
| 7 | **Request transformations** — modify body / headers before they hit the provider | ✅ | [demo/routing-09-transformations.ps1](demo/routing-09-transformations.ps1) (temperature override via `ai.defaults`, add/remove headers) + narrower [demo/modelcontrols-01-tool-disable.ps1](demo/modelcontrols-01-tool-disable.ps1) | 2.9, 8.1 |
| 8 | **Budget limits** — cost-control rate limit per user | ✅ | [demo/routing-08-budget-limits.ps1](demo/routing-08-budget-limits.ps1) (3 req / min per `x-user-id`, same descriptor shape as the rate-limit demo but framed as cost control) | 2.8 |
| 9 | **LLM rate limiting** — abuse-defence rate limit | ✅ | [demo/routing-03-ratelimit.ps1](demo/routing-03-ratelimit.ps1) | 2.3 |
| 10 | **CEL-based RBAC** — identity-aware authorization on LLM routes | ✅ | [demo/security-04-chat-rbac.ps1](demo/security-04-chat-rbac.ps1) (denies `alice` on `/chat`); CEL RBAC also demoed for MCP tools in [demo/agents-02-mcp-rbac.ps1](demo/agents-02-mcp-rbac.ps1) | 5.4, 3.2 |

## MCP Connectivity

| # | Capability | Status | Demo / install | Walkthrough case |
|---|---|:-:|---|:-:|
| 11 | **Static MCP** — MCP servers registered via static config | ✅ | [demo/agents-01-mcp-multiplexing.ps1](demo/agents-01-mcp-multiplexing.ps1) (the `mcp-federated` `AgentgatewayBackend` composes two statically-registered MCP endpoints) | 3.1 |
| 12 | **Dynamic MCP** — MCP servers discovered at runtime | ⚪ | **Gap.** Requires a selector-based or service-discovery `AgentgatewayBackend.mcp` pattern not installed by this demo (the existing backend is static-only). Add if the CRD supports it in a newer chart. | — |
| 13 | **Virtual MCP** — multiple MCP servers aggregated into one virtual catalog | ✅ | [demo/agents-01-mcp-multiplexing.ps1](demo/agents-01-mcp-multiplexing.ps1) — the `mcp-federated` backend IS the virtual-MCP pattern (one `/mcp` endpoint, union of `tools/list` from two upstream servers, name-prefixed to disambiguate) | 3.1 |
| 14 | **MCP authentication / authorization** — require JWT + tool-level authz | ✅ | [demo/security-01-jwt.ps1](demo/security-01-jwt.ps1) + [demo/agents-02-mcp-rbac.ps1](demo/agents-02-mcp-rbac.ps1) | 5.1, 3.2 |
| 15 | **OBO token exchange** — RFC 8693 delegated identity | ✅ | [demo/security-03-obo.ps1](demo/security-03-obo.ps1) | 5.3 |
| 16 | **Secure token elicitation** — MCP server prompts user to provide a per-tool token | ⚪ | **Gap.** MCP-protocol-level feature that requires the upstream MCP server to implement elicitation. `mcp-server-everything` (this demo's upstream) doesn't. Add when an elicitation-capable upstream is added to `07-install-mcp-agents.ps1`. | — |
| 17 | **MCP tool RBAC** — per-user / per-claim tool visibility and invocation control | ✅ | [demo/agents-02-mcp-rbac.ps1](demo/agents-02-mcp-rbac.ps1) (alice sees a subset, bob sees all) | 3.2 |
| 18 | **MCP rate limiting** — rate limit applied to the `/mcp` HTTPRoute | ✅ | [demo/agents-04-mcp-ratelimit.ps1](demo/agents-04-mcp-ratelimit.ps1) (5 `tools/list` per minute per user, same per-user bucket the `/chat` rate limit uses) | 3.4 |

## Agent Connectivity

| # | Capability | Status | Demo / install | Walkthrough case |
|---|---|:-:|---|:-:|
| 19 | **Connect to an agent** — JSON-RPC A2A task dispatch through the gateway | ✅ | [demo/agents-03-a2a.ps1](demo/agents-03-a2a.ps1) | 3.3 |

## Observability

| # | Capability | Status | Demo / install | Walkthrough case |
|---|---|:-:|---|:-:|
| 20 | **OTel Stack** — OTel Collector receiving traces/metrics | 🟡 | Baseline — [03-install-observability.ps1](03-install-observability.ps1) deploys the collector; the UI install ([02-install-ui.ps1](02-install-ui.ps1)) applies `policy-tracing.yaml` so the data-plane proxy exports traces to the collector. No dedicated interactive demo. | — |
| 21 | **Prometheus / Grafana** — metrics scraping + dashboards | ✅ | [demo/observability-01-grafana.ps1](demo/observability-01-grafana.ps1) | 7.1 |
| 22 | **Solo UI / Tracing** — Solo Enterprise UI renders traces + token/cost panels | 🟡 | Baseline — UI installed by [02-install-ui.ps1](02-install-ui.ps1) with the `tracing` policy pre-applied. Reachable via `admin-proxy:4000` after [08-install-admin-ingress.ps1](08-install-admin-ingress.ps1). No dedicated demo; [demo/observability-01-grafana.ps1](demo/observability-01-grafana.ps1) fills the equivalent visual role. | 7.1 |

---

## Summary

- **18 / 22 ✅** fully covered by an interactive demo
- **3 / 22 🟡** installed as baseline infrastructure (no dedicated demo, but exercised by every demo that uses the route / UI)
- **2 / 22 ⚪** gap — documented above with the specific blocker

Two ⚪ gaps (Dynamic MCP, Secure token elicitation) depend on features
the current chart / upstream MCP server don't expose; fill them when
that plumbing is in place.

---

## Mapping to the walkthrough's customer pillars

The walkthrough organizes cases by the customer-narrative pillars. Use
this cross-reference when switching vocabularies mid-conversation:

| Walkthrough pillar | Scripted cases (`demo/*.ps1`) | Solo capabilities touched |
|---|---|---|
| 1 · Unified AI Control Plane | *narrative* | (shows every capability below as CRDs) |
| 2 · Intelligent LLM Routing & Optimization | `routing-01` … `routing-09` | 2, 3, 4, 6, 7, 8, 9 |
| 3 · Multi-Agent & Tool Workflows | `agents-01` … `agents-04` | 11, 13, 14, 17, 18, 19 |
| 4 · Split-Plane Architecture | *narrative* | — |
| 5 · Security & Governance | `security-01` … `security-04` | 5, 10, 14, 15 |
| 6 · Scalable, Multi-Cloud Deployment | *narrative* | — |
| 7 · Observability & Auditability | `observability-01` | 20, 21, 22 |
| 8 · Model Feature Controls & API Flexibility | `modelcontrols-01` | 7 |
