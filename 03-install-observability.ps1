#!/usr/bin/env pwsh

# Installs the observability stack for the agentgateway demo:
#   - OpenTelemetry Collector (deployment mode)
#   - Prometheus
#   - Grafana, preloaded with:
#       * the official Agentgateway dashboard from the Solo docs
#       * a supplementary "Tokens / Cost / Latency" dashboard inline
#
# Only loads agentgateway-relevant dashboards (no Istio gnetIds, etc.).
#
# Usage: 03-install-observability.ps1 [--cleanup]
#
# Author: Brian Jimerson

[CmdletBinding()]
param([string]$Action)

Set-StrictMode -Version Latest
$ErrorActionPreference = 'Continue'

$BLUE = "`e[0;34m"
$RED  = "`e[0;31m"
$GREEN = "`e[0;32m"
$NC   = "`e[0m"

$SCRIPT_DIR = $PSScriptRoot

# Official Agentgateway Grafana dashboard (control-plane + data-plane).
# Ref: https://docs.solo.io/agentgateway/2.3.x/observability/otel-stack/
$AGW_DASHBOARD_URL = "https://raw.githubusercontent.com/agentgateway/website/main/content/docs/kubernetes/main/observability/agentgateway.json"

function Show-Usage { Write-Host "Usage: $($MyInvocation.ScriptName) [--cleanup]" }

function Require-Env {
    param([string[]]$Names)
    foreach ($n in $Names) {
        $val = (Get-Item "env:$n" -ErrorAction SilentlyContinue).Value
        if (-not $val) {
            Write-Host "${RED}ERROR: $n is not set. Source your env.ps1 first.${NC}"
            exit 1
        }
    }
}

function Invoke-Cleanup {
    Write-Host ""
    Write-Host "${RED}Uninstalling observability stack from $($env:OBSERVABILITY_NAMESPACE)...${NC}"
    if (-not [System.Console]::IsInputRedirected) {
        $reply = Read-Host 'Are you sure? (y/n)'
        if ($reply -notmatch '^[Yy]') { Write-Host 'Cleanup cancelled.'; exit 0 }
    }

    foreach ($rel in @('grafana','prometheus','opentelemetry-collector')) {
        & helm uninstall $rel -n $env:OBSERVABILITY_NAMESPACE `
            --kube-context $env:CLUSTER_CONTEXT 2>$null
    }
    & kubectl --context $env:CLUSTER_CONTEXT -n $env:OBSERVABILITY_NAMESPACE `
        delete configmap agentgateway-scrape-config agentgateway-tokens-dashboard `
        --ignore-not-found 2>$null
    & kubectl --context $env:CLUSTER_CONTEXT delete namespace $env:OBSERVABILITY_NAMESPACE `
        --ignore-not-found 2>$null
    Write-Host "${GREEN}Cleanup complete.${NC}"
    exit 0
}

$mode = switch ($Action) {
    '--cleanup' { 'cleanup' }
    { $_ -in '-h','--help' } { Show-Usage; exit 1 }
    '' { 'install' }
    $null { 'install' }
    default { Show-Usage; exit 1 }
}

if (-not $env:CLUSTER_CONTEXT) { $env:CLUSTER_CONTEXT = (& kubectl config current-context 2>$null) }

Require-Env @('OBSERVABILITY_NAMESPACE','AGENTGATEWAY_NAMESPACE','CLUSTER_CONTEXT')

if ($mode -eq 'cleanup') { Invoke-Cleanup }

Write-Host ""
Write-Host "${BLUE}────────────────────────────────────────────────────────────${NC}"
Write-Host "${BLUE}  Installing observability stack (agentgateway dashboards)${NC}"
Write-Host "${BLUE}────────────────────────────────────────────────────────────${NC}"

& kubectl --context $env:CLUSTER_CONTEXT create namespace $env:OBSERVABILITY_NAMESPACE `
    --dry-run=client -o yaml | & kubectl --context $env:CLUSTER_CONTEXT apply -f -

Write-Host "${BLUE}Adding Helm repositories...${NC}"
& helm repo add open-telemetry https://open-telemetry.github.io/opentelemetry-helm-charts 2>$null
& helm repo add prometheus-community https://prometheus-community.github.io/helm-charts 2>$null
& helm repo add grafana https://grafana.github.io/helm-charts 2>$null
& helm repo update open-telemetry prometheus-community grafana | Out-Null

Write-Host "${BLUE}Installing OpenTelemetry Collector (deployment mode)...${NC}"
& helm upgrade -i opentelemetry-collector open-telemetry/opentelemetry-collector `
    --namespace $env:OBSERVABILITY_NAMESPACE `
    --kube-context $env:CLUSTER_CONTEXT `
    --set mode=deployment `
    --set image.repository=otel/opentelemetry-collector-contrib `
    --set 'config.exporters.prometheus.endpoint=0.0.0.0:8889' `
    --set 'config.service.pipelines.metrics.exporters[0]=prometheus' `
    --set ports.prometheus.enabled=true `
    --set ports.prometheus.containerPort=8889 `
    --set ports.prometheus.servicePort=8889 `
    --set ports.prometheus.protocol=TCP

& kubectl --context $env:CLUSTER_CONTEXT -n $env:OBSERVABILITY_NAMESPACE `
    rollout status deployment/opentelemetry-collector --timeout=180s

if (-not $env:PROMETHEUS_URL) {
    Write-Host "${BLUE}Installing Prometheus...${NC}"
    & helm upgrade -i prometheus prometheus-community/prometheus `
        --namespace $env:OBSERVABILITY_NAMESPACE `
        --kube-context $env:CLUSTER_CONTEXT `
        --set server.persistentVolume.enabled=false `
        --set alertmanager.enabled=false
    & kubectl --context $env:CLUSTER_CONTEXT -n $env:OBSERVABILITY_NAMESPACE `
        rollout status deployment/prometheus-server --timeout=300s
    $env:PROMETHEUS_URL = "http://prometheus-server.$($env:OBSERVABILITY_NAMESPACE).svc.cluster.local"
} else {
    Write-Host "${BLUE}Skipping Prometheus install; using external datasource: $($env:PROMETHEUS_URL)${NC}"
}

Write-Host "${BLUE}Installing Grafana with agentgateway dashboard...${NC}"
# Load the official agentgateway dashboard by URL. Grafana's helm chart
# supports `dashboards.<provider>.<name>.url` as a first-class option.
& helm upgrade -i grafana grafana/grafana `
    --namespace $env:OBSERVABILITY_NAMESPACE `
    --kube-context $env:CLUSTER_CONTEXT `
    --set persistence.enabled=false `
    --set adminPassword=admin `
    --set 'datasources.datasources\.yaml.apiVersion=1' `
    --set 'datasources.datasources\.yaml.datasources[0].name=Prometheus' `
    --set 'datasources.datasources\.yaml.datasources[0].type=prometheus' `
    --set "datasources.datasources\.yaml.datasources[0].url=$($env:PROMETHEUS_URL)" `
    --set 'datasources.datasources\.yaml.datasources[0].access=proxy' `
    --set 'datasources.datasources\.yaml.datasources[0].isDefault=true' `
    --set 'dashboardProviders.dashboardproviders\.yaml.apiVersion=1' `
    --set 'dashboardProviders.dashboardproviders\.yaml.providers[0].name=default' `
    --set 'dashboardProviders.dashboardproviders\.yaml.providers[0].orgId=1' `
    --set 'dashboardProviders.dashboardproviders\.yaml.providers[0].folder=Agentgateway' `
    --set 'dashboardProviders.dashboardproviders\.yaml.providers[0].type=file' `
    --set 'dashboardProviders.dashboardproviders\.yaml.providers[0].disableDeletion=false' `
    --set 'dashboardProviders.dashboardproviders\.yaml.providers[0].editable=true' `
    --set 'dashboardProviders.dashboardproviders\.yaml.providers[0].options.path=/var/lib/grafana/dashboards/default' `
    --set "dashboards.default.agentgateway.url=$AGW_DASHBOARD_URL" `
    --set 'dashboards.default.agentgateway.datasource=Prometheus' `
    --set 'sidecar.dashboards.enabled=true' `
    --set 'sidecar.dashboards.label=grafana_dashboard' `
    --set "sidecar.dashboards.searchNamespace=$($env:OBSERVABILITY_NAMESPACE)"

& kubectl --context $env:CLUSTER_CONTEXT -n $env:OBSERVABILITY_NAMESPACE `
    rollout status deployment/grafana --timeout=300s

Write-Host ""
Write-Host "${BLUE}Adding Prometheus scrape config for agentgateway (control plane + proxies)...${NC}"
@"
apiVersion: v1
kind: ConfigMap
metadata:
  name: agentgateway-scrape-config
  namespace: $($env:OBSERVABILITY_NAMESPACE)
  labels:
    app: agentgateway-scrape
data:
  extra-scrape-configs.yaml: |
    - job_name: agentgateway-control-plane
      kubernetes_sd_configs:
        - role: pod
          namespaces:
            names: [$($env:AGENTGATEWAY_NAMESPACE)]
      relabel_configs:
        - source_labels: [__meta_kubernetes_pod_label_app]
          regex: enterprise-agentgateway
          action: keep
        - source_labels: [__meta_kubernetes_pod_container_port_number]
          regex: "9092"
          action: keep
    - job_name: agentgateway-data-plane
      kubernetes_sd_configs:
        - role: pod
          namespaces:
            names: [$($env:AGENTGATEWAY_NAMESPACE)]
      relabel_configs:
        - source_labels: [__meta_kubernetes_pod_label_gateway_networking_k8s_io_gateway_name]
          regex: agentgateway-proxy
          action: keep
"@ | & kubectl --context $env:CLUSTER_CONTEXT apply -f -

Write-Host "${BLUE}Adding supplementary Tokens/Cost/Latency dashboard via sidecar ConfigMap...${NC}"
@'
apiVersion: v1
kind: ConfigMap
metadata:
  name: agentgateway-tokens-dashboard
  labels:
    grafana_dashboard: "1"
data:
  agentgateway-tokens.json: |
    {
      "title": "Agentgateway — Tokens, Cost, Latency",
      "uid": "agentgateway-tokens",
      "schemaVersion": 38,
      "timezone": "",
      "tags": ["agentgateway"],
      "panels": [
        {
          "type": "stat",
          "title": "Input tokens (5m rate)",
          "targets": [{"expr": "sum(rate(agentgateway_gen_ai_client_token_usage_sum{gen_ai_token_type=\"input\"}[5m]))"}],
          "gridPos": {"h":4,"w":6,"x":0,"y":0}
        },
        {
          "type": "stat",
          "title": "Output tokens (5m rate)",
          "targets": [{"expr": "sum(rate(agentgateway_gen_ai_client_token_usage_sum{gen_ai_token_type=\"output\"}[5m]))"}],
          "gridPos": {"h":4,"w":6,"x":6,"y":0}
        },
        {
          "type": "stat",
          "title": "MCP requests (5m rate)",
          "targets": [{"expr": "sum(rate(agentgateway_mcp_requests_total[5m]))"}],
          "gridPos": {"h":4,"w":6,"x":12,"y":0}
        },
        {
          "type": "stat",
          "title": "Error ratio (5m)",
          "targets": [{"expr": "sum(rate(agentgateway_requests_total{status=~\"4..|5..\"}[5m])) / sum(rate(agentgateway_requests_total[5m]))"}],
          "fieldConfig": {"defaults": {"unit": "percentunit"}},
          "gridPos": {"h":4,"w":6,"x":18,"y":0}
        },
        {
          "type": "timeseries",
          "title": "Requests by provider (per sec, 5m avg)",
          "targets": [{"expr": "sum by (gen_ai_system) (rate(agentgateway_gen_ai_server_request_duration_count[5m]))", "legendFormat": "{{gen_ai_system}}"}],
          "fieldConfig": {"defaults": {"unit": "reqps"}},
          "gridPos": {"h":8,"w":12,"x":0,"y":4}
        },
        {
          "type": "timeseries",
          "title": "LLM latency p95 by provider",
          "targets": [{"expr": "histogram_quantile(0.95, sum by (gen_ai_system, le) (rate(agentgateway_gen_ai_server_request_duration_bucket[5m])))"}],
          "fieldConfig": {"defaults": {"unit": "s"}},
          "gridPos": {"h":8,"w":12,"x":12,"y":4}
        },
        {
          "type": "timeseries",
          "title": "Guardrail actions",
          "targets": [{"expr": "sum by (phase, action) (rate(agentgateway_guardrail_checks_total[5m]))", "legendFormat": "{{phase}} / {{action}}"}],
          "gridPos": {"h":8,"w":12,"x":0,"y":12}
        },
        {
          "type": "timeseries",
          "title": "HTTP request duration p95 by route",
          "targets": [{"expr": "histogram_quantile(0.95, sum by (route, le) (rate(agentgateway_request_duration_seconds_bucket[5m])))", "legendFormat": "{{route}}"}],
          "fieldConfig": {"defaults": {"unit": "s"}},
          "gridPos": {"h":8,"w":12,"x":12,"y":12}
        },
        {
          "type": "timeseries",
          "title": "Retries by status/reason",
          "targets": [{"expr": "sum by (status, reason) (rate(agentgateway_retries_total[5m]))", "legendFormat": "{{status}} / {{reason}}"}],
          "gridPos": {"h":8,"w":12,"x":0,"y":20}
        },
        {
          "type": "timeseries",
          "title": "Requests by status code",
          "targets": [{"expr": "sum by (status, route) (rate(agentgateway_requests_total[5m]))", "legendFormat": "{{route}} · {{status}}"}],
          "gridPos": {"h":8,"w":12,"x":12,"y":20}
        }
      ]
    }
'@ | & kubectl --context $env:CLUSTER_CONTEXT apply -n $env:OBSERVABILITY_NAMESPACE -f -

Write-Host ""
Write-Host "${GREEN}Observability stack installed.${NC}"
Write-Host "${GREEN}Grafana port-forward:${NC}"
Write-Host "  kubectl --context $($env:CLUSTER_CONTEXT) -n $($env:OBSERVABILITY_NAMESPACE) port-forward svc/grafana 3000:80"
Write-Host "${GREEN}Login:${NC} admin / admin"
Write-Host "${GREEN}Dashboards:${NC}"
Write-Host "  - Agentgateway (official, from $AGW_DASHBOARD_URL)"
Write-Host "  - Agentgateway — Tokens, Cost, Latency (supplementary)"
Write-Host ""
Write-Host "${BLUE}Prometheus picks up agentgateway metrics automatically via the default${NC}"
Write-Host "${BLUE}kubernetes-pods job + pod annotations from the enterprise-agentgateway chart.${NC}"
Write-Host "${BLUE}The $($env:OBSERVABILITY_NAMESPACE)/agentgateway-scrape-config ConfigMap is kept for${NC}"
Write-Host "${BLUE}reference in case you later migrate to kube-prometheus-stack ServiceMonitors.${NC}"
