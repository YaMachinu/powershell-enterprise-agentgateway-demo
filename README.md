<!-- START doctoc generated TOC please keep comment here to allow auto update -->
<!-- DON'T EDIT THIS SECTION, INSTEAD RE-RUN doctoc TO UPDATE -->
# Contents

- [Solo Enterprise for Agentgateway — Demo](#solo-enterprise-for-agentgateway--demo)
  - [Prerequisites](#prerequisites)
  - [Environment](#environment)
  - [Install — infrastructure only](#install--infrastructure-only)
  - [Validation](#validation)
  - [Demo cases](#demo-cases)
  - [Cleanup](#cleanup)
  - [Notes & scope](#notes--scope)
  - [Layout](#layout)

<!-- END doctoc generated TOC please keep comment here to allow auto update -->

# Solo Enterprise for Agentgateway — Demo (PowerShell edition)

PowerShell 7 port of [btjimerson/enterprise-agentgateway-demo](https://github.com/btjimerson/enterprise-agentgateway-demo).
Every installer + demo script is a `.ps1` that runs on `pwsh` (macOS, Linux, Windows).
The Kubernetes manifests are unchanged.

A single-cluster, self-contained demo of Solo Enterprise for Agentgateway
covering the eight customer capability pillars:

1. Unified AI Control Plane
2. Intelligent LLM Routing & Optimization
3. Multi-Agent & Tool Workflows (A2A + MCP)
4. Split-Plane Architecture
5. Security & Governance
6. Scalable, Multi-Cloud Deployment *(told narratively — see note below)*
7. Observability & Auditability
8. Model Feature Controls & API Flexibility

See [architecture.md](architecture.md) for the component diagram and
[demo-walkthrough.md](demo-walkthrough.md) for the presenter talk track.

## Prerequisites

- An existing Kubernetes cluster you can reach with your current
  `kubectl` context. EKS/GKE/AKS/kind all work.
- PowerShell 7+ (`pwsh`) — cross-platform (macOS, Linux, Windows).
- `kubectl`, `helm` 3.x, `curl`, `jq`.
- A Solo Enterprise for Agentgateway license key.
- An OpenAI API key (the primary provider). Any account with access to
  `gpt-4o` will do.

## Environment

```powershell
cd powershell-enterprise-agentgateway-demo
Copy-Item env.ps1.sample env.ps1
# Edit env.ps1: paste AGENTGATEWAY_LICENSE_KEY and OPENAI_API_KEY
. ./env.ps1
```

## Install — infrastructure only

Every script is idempotent (`helm upgrade -i`) and supports `--cleanup`.
**No demo policies are applied by install** — each demo script owns the
policy it demonstrates.

| # | Script | Namespace(s) | What it does |
|---|---|---|---|
| 1 | `./01-install-agentgateway.ps1` | `agentgateway-system` | Gateway API CRDs + Enterprise Agentgateway CRDs + control plane (2 replicas) + data-plane `Gateway/agentgateway-proxy` |
| 2 | `./02-install-ui.ps1`           | `agentgateway-system` | Solo Enterprise UI (`management` chart) — `solo-enterprise-ui`, telemetry collector, ClickHouse, plus the baseline `tracing` policy the UI needs to ingest traces |
| 3 | `./03-install-observability.ps1`| `monitoring`          | OTel collector + Prometheus + Grafana with pre-loaded agentgateway dashboards |
| 4 | `./04-install-keycloak.ps1`     | `keycloak`            | Keycloak + pre-imported realm `agentgateway` with users `alice` / `bob` |
| 5 | `./05-install-eso.ps1`          | `external-secrets`, `agentgateway-system` | External Secrets Operator + fake `ClusterSecretStore` + `openai-secret` |
| 6 | `./06-install-llm-backends.ps1` | `agentgateway-system`, `agentgateway-demo` | OpenAI + mock-llm `AgentgatewayBackend`s; multi-provider priority group; `/chat` HTTPRoute |
| 7 | `./07-install-mcp-agents.ps1`   | `agentgateway-demo`   | Two `mcp-server-everything` instances + `a2a-agent`; `mcp-federated` backend; `/mcp` and `/a2a` HTTPRoutes |
| 8 | `./08-install-admin-ingress.ps1`| `agentgateway-system` | Second `Gateway` (`admin-proxy`) with listeners 18080/3000/4000 → Keycloak / Grafana / UI. One LoadBalancer replaces three port-forward tabs |
| 9 | `./09-install-obo.ps1`          | `agentgateway-system`, `agentgateway-demo` | Flips on `tokenExchange` in the control plane (RFC 8693 STS), deploys `agent-sa`, and adds a 4th listener (`sts`:7777) + HTTPRoute on `admin-proxy` |

One-liner for the happy path:

```powershell
./install-all.ps1
```

(Runs `01` → `09` in order, stops on the first failure. Pairs with
`./cleanup-all.ps1` for teardown.)

## Validation

```powershell
kubectl -n agentgateway-system get pods,gateway,httproute,agentgatewaybackend
kubectl -n agentgateway-demo   get pods,svc
kubectl -n keycloak            get pods,svc
kubectl -n monitoring          get pods,svc
```

After install, the only `EnterpriseAgentgatewayPolicy` in the cluster is
the baseline `tracing` policy (Solo UI prerequisite). Every other policy
is applied and reverted by its owning demo script.

## Demo cases

19 scripts under `demo/`. Each follows **show → apply → test → revert**:
prints the policy YAML, applies the manifest, runs the test, and deletes
the manifest on exit via a `trap`. Most are interactive (`Press Enter
to continue`); set `DEMO_AUTO=1` to skip prompts.

| Pillar | Case | Script | Effect |
|---|---|---|---|
| **2 · LLM Routing** | Happy-path chat | `demo/routing-01-happy-path.ps1`      | POST `/chat` with a JWT; OpenAI answers |
|                     | Multi-provider failover | `demo/routing-02-failover.ps1`        | health-retry policy + broken primary → failover to mock-llm |
|                     | Rate limit     | `demo/routing-03-ratelimit.ps1`       | 5 req/min per `x-user-id` → 429 after overflow |
|                     | Prompt caching | `demo/routing-04-prompt-caching.ps1`  | Enable prompt-cache on `/chat`; Solo UI surfaces hits |
|                     | Weighted load balancing | `demo/routing-05-weighted-split.ps1`  | 80/20 split across openai + mock-llm via weighted backendRefs |
|                     | Content-based routing   | `demo/routing-06-content-based-routing.ps1` | `x-model` header switches backend |
|                     | Prompt enrichment       | `demo/routing-07-prompt-enrichment.ps1` | Prepend a system message via `backend.ai.promptEnrichment` |
|                     | Budget limits           | `demo/routing-08-budget-limits.ps1`     | Per-user 3 req/min cost budget (429 after 3) |
|                     | Request transformations | `demo/routing-09-transformations.ps1`   | temperature override + add/remove headers |
| **3 · Multi-Agent** | MCP multiplexing | `demo/agents-01-mcp-multiplexing.ps1` | `tools/list` returns union of two MCP servers |
|                     | MCP tool RBAC    | `demo/agents-02-mcp-rbac.ps1`         | alice sees restricted tool set; bob sees all |
|                     | A2A task         | `demo/agents-03-a2a.ps1`              | `tasks/send` to echo agent through `/a2a` |
|                     | MCP rate limit   | `demo/agents-04-mcp-ratelimit.ps1`    | 5 `tools/list` per user per min → 429 |
| **5 · Security**    | JWT auth required | `demo/security-01-jwt.ps1`           | 401 without bearer, 200 with valid Keycloak JWT |
|                     | Prompt Guard      | `demo/security-02-promptguard.ps1`   | 403 on PII + prompt-injection content |
|                     | RFC 8693 OBO      | `demo/security-03-obo.ps1`           | User + SA tokens exchanged for a delegated token with `act` claim |
|                     | CEL-based /chat RBAC | `demo/security-04-chat-rbac.ps1`  | Deny-by-JWT-claim on `/chat` (alice denied, bob allowed) |
| **7 · Observability** | Grafana dashboards | `demo/observability-01-grafana.ps1` | Generate load, port-forward Grafana at :3000 |
| **8 · Model Controls** | Disable tool calling | `demo/modelcontrols-01-tool-disable.ps1` | `ai.overrides` strips `tools`/`tool_choice` pre-upstream |

Pillars 1 / 4 / 6 are narrative-only in the walkthrough (no demo script).

For the capability-by-capability view (22 Solo product capabilities
mapped to the demo scripts + install steps that cover each one), see
[agw-pillars.md](agw-pillars.md).

Example:

```powershell
./demo/security-01-jwt.ps1
# interactive — press Enter at each step; policy is removed on exit

$env:DEMO_AUTO='1'; ./demo/routing-03-ratelimit.ps1
# non-interactive (CI friendly)
```

## Cleanup

```powershell
./cleanup-all.ps1
```

Or one component at a time, in reverse order:

```powershell
./09-install-obo.ps1             --cleanup
./08-install-admin-ingress.ps1   --cleanup
./07-install-mcp-agents.ps1      --cleanup
./06-install-llm-backends.ps1    --cleanup
./05-install-eso.ps1             --cleanup
./04-install-keycloak.ps1        --cleanup
./03-install-observability.ps1   --cleanup
./02-install-ui.ps1              --cleanup
./01-install-agentgateway.ps1    --cleanup
```

## Notes & scope

- **Multi-cloud is told narratively.** The customer pillar "Scalable,
  Multi-Cloud Deployment" is covered in the walkthrough as "same YAML runs
  on any cluster in any cloud". This demo does **not** stand up AWS +
  Azure + GCP clusters — swap `CLUSTER_CONTEXT` in `env.ps1` and re-run to
  demo a second cloud.
- **Vault integration is told via ESO.** `manifests/eso-fake-store.yaml`
  uses the ESO fake provider for portability; swap the `ClusterSecretStore`
  to a real Vault with no other manifest changes.
- **Second LLM provider** is `mock-llm` (a local HTTP service) to avoid
  requiring a second paid API key. Swap the second entry in
  `manifests/agentgatewaybackend-multi.yaml` for Anthropic or Bedrock to
  exercise cross-provider behaviour.
- **UI is a separate chart.** The UI ships as the `management` chart from
  `oci://us-docker.pkg.dev/solo-public/solo-enterprise-helm/charts/management`
  — NOT a toggle on the agentgateway chart. `02-install-ui.ps1` also
  applies the `tracing` policy so traces flow into ClickHouse.
- **Admin UIs on a public LB.** `08-install-admin-ingress.ps1` exposes
  Keycloak, Grafana, and the Solo UI on a LoadBalancer over plain HTTP
  for demo simplicity. In any real environment, front them with TLS +
  a source-IP allow-list.
- **OBO needs step 09.** `demo/security-03-obo.ps1` expects `09-install-obo.ps1`
  to have enabled `tokenExchange` on the control plane. If step 09 was
  skipped, the demo exits with a clear error.
- **MCP multiplexing can hang** if one upstream MCP server is down
  (agentgateway issue #97). Verify both MCP pods are `Ready` before
  running the agents demos.

## Layout

```
powershell-enterprise-agentgateway-demo/
├── README.md                          ← this file
├── architecture.md
├── demo-walkthrough.md
├── env.ps1.sample
├── .gitignore
├── 01-install-agentgateway.ps1
├── 02-install-ui.ps1
├── 03-install-observability.ps1
├── 04-install-keycloak.ps1
├── 05-install-eso.ps1
├── 06-install-llm-backends.ps1
├── 07-install-mcp-agents.ps1
├── 08-install-admin-ingress.ps1
├── 09-install-obo.ps1
├── install-all.ps1
├── cleanup-all.ps1
├── agw-pillars.md                     (22-item capability coverage map)
├── scripts/
│   └── Keycloak-Install.ps1           (shared keycloak installer called by 04)
├── demo/
│   ├── _common.ps1
│   ├── routing-*.ps1                   (9)
│   ├── agents-*.ps1                    (4)
│   ├── security-*.ps1                  (4)
│   ├── observability-*.ps1             (1)
│   └── modelcontrols-*.ps1             (1)
└── manifests/
    ├── gateway.yaml
    ├── admin-gateway.yaml
    ├── httproute-*.yaml
    ├── agentgatewaybackend-*.yaml
    ├── policy-*.yaml
    ├── ratelimitconfig.yaml
    ├── mock-llm-deployment.yaml
    ├── mcp-*.yaml
    ├── a2a-agent.yaml
    ├── eso-*.yaml
    ├── agent-service-account.yaml
    ├── referencegrant-a2a.yaml
    └── keycloak/
        ├── realm-agentgateway.json
        └── realm-bootstrap.ps1
```
