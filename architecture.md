# Architecture — Solo Enterprise for Agentgateway demo

## Topology

```mermaid
flowchart LR
  classDef ns fill:#f8f8f8,stroke:#aaa,color:#333
  classDef cp fill:#e6f0ff,stroke:#2b66c2,color:#0b2a5b
  classDef app fill:#eafbea,stroke:#2aa84e,color:#0b3f1c
  classDef sec fill:#fff2e0,stroke:#d68b00,color:#5a3900
  classDef obs fill:#f3e8ff,stroke:#7a34bf,color:#3a175a
  classDef ext fill:#f8f8f8,stroke:#666,color:#333,stroke-dasharray: 3 3

  client([curl / browser]):::ext
  operator([operator / browser]):::ext

  subgraph AGS[agentgateway-system]
    direction TB
    cp[enterprise-agentgateway<br/>control plane × 2]:::cp
    proxy[Gateway: agentgateway-proxy<br/>data-plane<br/>:8080]:::cp
    admin[Gateway: admin-proxy<br/>data-plane<br/>:18080 / :3000 / :4000 / :7777]:::cp
    ui[solo-enterprise-ui<br/>telemetry-collector<br/>ClickHouse]:::cp
  end
  class AGS ns

  subgraph DEMO[agentgateway-demo]
    direction TB
    mocklm[mock-llm<br/>OpenAI-shape mock]:::app
    mcp1[mcp-server-everything]:::app
    mcp2[mcp-tools-extra]:::app
    a2a[a2a-agent]:::app
    sa[ServiceAccount<br/>agent-sa]:::sec
    backends[AgentgatewayBackends<br/>multi-provider · mcp-federated]:::app
    routes[HTTPRoutes<br/>/chat · /mcp · /a2a]:::app
    demopolicies[Demo-owned policies<br/>jwt · rbac-mcp · ratelimit<br/>promptguard · health-retry<br/>promptcache · tool-disable]:::sec
  end
  class DEMO ns

  subgraph KC[keycloak]
    direction TB
    kc[Keycloak<br/>realm agentgateway<br/>users alice / bob]:::sec
  end
  class KC ns

  subgraph ESO[external-secrets]
    direction TB
    eso[External Secrets Operator<br/>fake ClusterSecretStore → openai-secret]:::sec
  end
  class ESO ns

  subgraph MON[monitoring]
    direction TB
    otel[OTel Collector]:::obs
    prom[Prometheus]:::obs
    graf[Grafana<br/>agentgateway dashboards]:::obs
  end
  class MON ns

  subgraph EXT[external providers]
    direction TB
    openai((OpenAI<br/>gpt-4o)):::ext
  end

  client -->|HTTP :8080| proxy
  operator -->|:18080 / :3000 / :4000| admin
  cp -. xDS .-> proxy
  cp -. xDS .-> admin
  proxy --> backends
  backends --> mocklm
  backends --> mcp1
  backends --> mcp2
  backends --> openai
  routes --> a2a
  proxy -. validates JWT / STS .-> kc
  admin --> kc
  admin --> graf
  admin --> ui
  eso --> backends
  otel --> prom --> graf
  cp -. metrics .-> prom
  proxy -. metrics .-> prom
  proxy -. traces .-> ui

  routes --- proxy
  demopolicies --- routes
  backends --- mcp1
  backends --- mcp2
```

## Component inventory

| Namespace | Component | Chart / image | Purpose |
|---|---|---|---|
| `agentgateway-system` | `enterprise-agentgateway-crds` + `enterprise-agentgateway` | `oci://us-docker.pkg.dev/solo-public/enterprise-agentgateway/charts/...` | Control plane (2 replicas); translates Gateway API + `AgentgatewayBackend` + `EnterpriseAgentgatewayPolicy` into proxy xDS |
| `agentgateway-system` | `Gateway/agentgateway-proxy` | `GatewayClass: enterprise-agentgateway` | Data-plane proxy on LB :8080 — carries all demo traffic (`/chat`, `/mcp`, `/a2a`) |
| `agentgateway-system` | `Gateway/admin-proxy` | same `GatewayClass` | Separate Gateway for admin UIs — one LB with listeners 18080 (Keycloak) · 3000 (Grafana) · 4000 (Solo UI) · 7777 (STS / OBO) |
| `agentgateway-system` | `solo-enterprise-ui` + telemetry collector + ClickHouse | `oci://us-docker.pkg.dev/solo-public/solo-enterprise-helm/charts/management` | Solo UI, OTel trace ingest, trace store. Installed by step 02 which also applies the baseline `tracing` policy. |
| `keycloak` | Keycloak 25 | `quay.io/keycloak/keycloak:25.0` | OIDC provider (realm `agentgateway`, users `alice`, `bob`, client `demo-client`) |
| `external-secrets` | External Secrets Operator | `external-secrets/external-secrets` | Syncs `openai-secret` from the fake `ClusterSecretStore` (swap for Vault in real envs) |
| `agentgateway-demo` | mock-llm | Python HTTP server | OpenAI-shape mock; failover target and /v1/error endpoint for the failover demo |
| `agentgateway-demo` | mcp-server-everything + mcp-tools-extra | `node:20-alpine` running `@modelcontextprotocol/server-everything streamableHttp` | Two MCP upstreams multiplexed by the `mcp-federated` backend |
| `agentgateway-demo` | a2a-agent | Solo sample echo agent | Target for `/a2a` demo |
| `agentgateway-demo` | `agent-sa` ServiceAccount | K8s | Actor identity for the RFC 8693 OBO demo (installed by step 09) |
| `monitoring` | OTel Collector + Prometheus + Grafana | standard charts | Metrics + dashboards (token counts, latency, cost) |

## Request paths exercised in demo scripts

| Path prefix | HTTPRoute | Upstream | Demo case |
|---|---|---|---|
| `/chat/*` | `chat` | `multi-provider` AgentgatewayBackend → OpenAI (primary) + mock-llm (failover) | `routing-01` · `routing-02` · `routing-03` · `routing-04` · `routing-07` · `routing-08` · `routing-09` · `security-01` · `security-02` · `security-04` · `modelcontrols-01` |
| `/chat-split/*` | `chat-split` (demo-only) | 80 OpenAI / 20 mock-llm-1 weighted `backendRefs` | `routing-05` |
| `/chat-content/*` | `chat-content` (demo-only) | `x-model: mock` → mock-llm-1; otherwise → OpenAI | `routing-06` |
| `/mcp` | `mcp` | `mcp-federated` AgentgatewayBackend → `mcp-server-everything` + `mcp-tools-extra` | `agents-01` · `agents-02` · `agents-04` |
| `/a2a` | `a2a` (URLRewrite strips prefix) | `a2a-agent` Service | `agents-03` |
| `/oauth2/token` (admin :7777) | STS HTTPRoute | `enterprise-agentgateway` control plane :7777 | `security-03` (OBO) |
| `:18080`, `:3000`, `:4000` (admin) | admin-route-keycloak / grafana / ui | Keycloak / Grafana / Solo UI Services | operator browser access |

## Control vs data plane

The Solo Enterprise Agentgateway control plane runs as a 2-replica
Deployment in `agentgateway-system`. It watches Gateway API resources
cluster-wide and produces Envoy-xDS config. The **data plane** is a
separate Deployment auto-provisioned by the control plane for each
`Gateway` object (one proxy pod set per Gateway by default — in this
demo that's `agentgateway-proxy` and `admin-proxy`). Traffic policies,
auth extensions, failover rules, etc. are applied via
`EnterpriseAgentgatewayPolicy` CRs attached to `Gateway` /
`HTTPRoute` / `AgentgatewayBackend` through `targetRefs`.

Scale control and data planes independently. `AGENTGATEWAY_CONTROLLER_REPLICAS`
in `env.ps1.sample` sets control-plane HA; the data-plane proxy scales via
the Gateway's `spec.infrastructure` (or the chart's default replica count).

## Policy ownership

| Policy / HTTPRoute | Applied by |
|---|---|
| `policy-tracing.yaml` | **baseline** — `02-install-ui.ps1` (UI requires it) |
| `policy-jwt.yaml` | `demo/security-01-jwt.ps1`, `security-02-promptguard.ps1`, `security-03-obo.ps1`, `security-04-chat-rbac.ps1`, `routing-02-failover.ps1`, `routing-03-ratelimit.ps1`, `routing-08-budget-limits.ps1`, `agents-02-mcp-rbac.ps1`, `agents-04-mcp-ratelimit.ps1` |
| `policy-rbac-mcp.yaml` | `demo/agents-02-mcp-rbac.ps1` |
| `policy-rbac-chat.yaml` | `demo/security-04-chat-rbac.ps1` |
| `policy-ratelimit.yaml` + `ratelimitconfig.yaml` | `demo/routing-03-ratelimit.ps1` |
| `policy-ratelimit-mcp.yaml` (reuses `ratelimitconfig.yaml`) | `demo/agents-04-mcp-ratelimit.ps1` |
| `policy-budget-limits.yaml` + `ratelimitconfig-budget.yaml` | `demo/routing-08-budget-limits.ps1` |
| `policy-promptguard.yaml` | `demo/security-02-promptguard.ps1` |
| `policy-health-retry.yaml` | `demo/routing-02-failover.ps1` |
| `policy-promptcache.yaml` | `demo/routing-04-prompt-caching.ps1` |
| `policy-promptenrichment.yaml` | `demo/routing-07-prompt-enrichment.ps1` |
| `policy-transformation.yaml` | `demo/routing-09-transformations.ps1` |
| `policy-tool-disable.yaml` | `demo/modelcontrols-01-tool-disable.ps1` |
| `httproute-chat-weighted.yaml` | `demo/routing-05-weighted-split.ps1` |
| `httproute-chat-content-based.yaml` | `demo/routing-06-content-based-routing.ps1` |

Every non-baseline policy is applied + reverted by its owning demo
script's `trap EXIT`, so running any demo leaves the cluster state
exactly as it was before.

## What is intentionally not here

- **No external rate-limit service.** The rate-limit demo uses the
  inline `RateLimitConfig` + `EnterpriseAgentgatewayPolicy.traffic.entRateLimit`.
  For global enforcement across multiple proxy pods, point
  `entRateLimit.global.rateLimitConfigRefs` at an external rate-limit
  service.
- **Single-cluster only.** "Scalable, Multi-Cloud Deployment" is told
  narratively. Swap `CLUSTER_CONTEXT` in `env.ps1` and re-run to demo a
  second cloud; no cross-cluster plumbing is installed.
- **OAuth / OIDC redirect-based login** is not wired for human users of
  `/chat`, `/mcp`, `/a2a`. The demo scripts use Keycloak's password
  grant to fetch tokens non-interactively. For a full browser flow, swap
  to the OAuth2 GatewayExtension path (Solo Gateway docs).
