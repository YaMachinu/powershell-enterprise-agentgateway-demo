#!/usr/bin/env pwsh

# Installs the Solo Enterprise UI for Agentgateway.
#
# The UI ships in a SEPARATE Helm chart — `management` under the Solo
# Enterprise Helm registry. It deploys:
#   - solo-enterprise-ui              (the UI frontend)
#   - solo-enterprise-telemetry-collector (OTel collector for traces)
#   - management-clickhouse-shard0-0   (trace storage)
#
# After install, an EnterpriseAgentgatewayPolicy named "tracing" is applied
# so the data-plane proxy sends traces into the collector.
#
# Ref: https://docs.solo.io/agentgateway/2.3.x/install/ui/setup/
#
# Usage: 02-install-ui.ps1 [--cleanup]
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

function Show-Usage {
    Write-Host "Usage: $($MyInvocation.ScriptName) [--cleanup]"
}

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
    Write-Host "${RED}Uninstalling Solo Enterprise UI (management chart) + tracing policy.${NC}"
    if (-not [System.Console]::IsInputRedirected) {
        $reply = Read-Host 'Are you sure? (y/n)'
        if ($reply -notmatch '^[Yy]') { Write-Host 'Cleanup cancelled.'; exit 0 }
    }

    & kubectl --context $env:CLUSTER_CONTEXT delete `
        -f (Join-Path $SCRIPT_DIR 'manifests' 'policy-tracing.yaml') --ignore-not-found 2>$null

    & helm uninstall management -n $env:AGENTGATEWAY_NAMESPACE `
        --kube-context $env:CLUSTER_CONTEXT 2>$null

    # ClickHouse PVCs are not deleted by `helm uninstall`. Remove them so a
    # re-install starts from a clean state.
    Write-Host "${RED}Deleting ClickHouse PVCs...${NC}"
    & kubectl --context $env:CLUSTER_CONTEXT -n $env:AGENTGATEWAY_NAMESPACE `
        delete pvc -l app.kubernetes.io/name=clickhouse --ignore-not-found 2>$null

    Write-Host "${GREEN}UI cleanup complete.${NC}"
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

Require-Env @('AGENTGATEWAY_NAMESPACE','CLUSTER_CONTEXT','UI_MANAGEMENT_VERSION',
              'UI_CLUSTER_NAME','AGENTGATEWAY_LICENSE_KEY')

if ($mode -eq 'cleanup') { Invoke-Cleanup }

Write-Host ""
Write-Host "${BLUE}────────────────────────────────────────────────────────────${NC}"
Write-Host "${BLUE}  Installing Solo Enterprise UI (management $($env:UI_MANAGEMENT_VERSION))${NC}"
Write-Host "${BLUE}────────────────────────────────────────────────────────────${NC}"

& helm upgrade -i management `
    oci://us-docker.pkg.dev/solo-public/solo-enterprise-helm/charts/management `
    --namespace $env:AGENTGATEWAY_NAMESPACE `
    --create-namespace `
    --version $env:UI_MANAGEMENT_VERSION `
    --kube-context $env:CLUSTER_CONTEXT `
    --set "cluster=$($env:UI_CLUSTER_NAME)" `
    --set products.agentgateway.enabled=true `
    --set-string "licensing.licenseKey=$($env:AGENTGATEWAY_LICENSE_KEY)" `
    --wait `
    --timeout 10m

Write-Host "${BLUE}Waiting for any remaining UI workloads...${NC}"
# Discover deployments and statefulsets by the Helm release label instead of
# hardcoded names (names can shift between chart versions).
$deploys = & kubectl --context $env:CLUSTER_CONTEXT -n $env:AGENTGATEWAY_NAMESPACE `
    get deploy -l app.kubernetes.io/instance=management -o name 2>$null
foreach ($d in $deploys) {
    & kubectl --context $env:CLUSTER_CONTEXT -n $env:AGENTGATEWAY_NAMESPACE `
        rollout status $d --timeout=300s
}
$ssets = & kubectl --context $env:CLUSTER_CONTEXT -n $env:AGENTGATEWAY_NAMESPACE `
    get statefulset -l app.kubernetes.io/instance=management -o name 2>$null
foreach ($s in $ssets) {
    & kubectl --context $env:CLUSTER_CONTEXT -n $env:AGENTGATEWAY_NAMESPACE `
        rollout status $s --timeout=600s
}

Write-Host "${BLUE}Applying tracing EnterpriseAgentgatewayPolicy (proxy -> telemetry collector)...${NC}"
& kubectl --context $env:CLUSTER_CONTEXT apply `
    -f (Join-Path $SCRIPT_DIR 'manifests' 'policy-tracing.yaml')

Write-Host ""
Write-Host "${GREEN}Solo Enterprise UI installed.${NC}"
Write-Host "${GREEN}Port-forward command:${NC}"
Write-Host "  kubectl --context $($env:CLUSTER_CONTEXT) -n $($env:AGENTGATEWAY_NAMESPACE) port-forward svc/solo-enterprise-ui 4000:80"
Write-Host "${GREEN}Then open:${NC} http://localhost:4000/age/"
