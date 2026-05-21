#!/usr/bin/env pwsh

# Installs the External Secrets Operator (ESO) and wires it up to materialize
# the OpenAI API key into a K8s Secret that the agentgateway AI backend reads.
#
# Uses the fake provider so the demo is portable. For a real Vault / AWS
# Secrets Manager / GCP Secret Manager hookup, swap the ClusterSecretStore.
#
# Usage: 05-install-eso.ps1 [--cleanup]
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
    Write-Host "${RED}Uninstalling ESO + deleting external-secrets namespace...${NC}"
    if (-not [System.Console]::IsInputRedirected) {
        $reply = Read-Host 'Are you sure? (y/n)'
        if ($reply -notmatch '^[Yy]') { Write-Host 'Cleanup cancelled.'; exit 0 }
    }

    & kubectl --context $env:CLUSTER_CONTEXT -n $env:AGENTGATEWAY_NAMESPACE `
        delete externalsecret openai-secret --ignore-not-found 2>$null
    & kubectl --context $env:CLUSTER_CONTEXT `
        delete clustersecretstore fake-store --ignore-not-found 2>$null
    & helm uninstall external-secrets -n $env:ESO_NAMESPACE `
        --kube-context $env:CLUSTER_CONTEXT 2>$null
    & kubectl --context $env:CLUSTER_CONTEXT delete namespace $env:ESO_NAMESPACE `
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

Require-Env @('CLUSTER_CONTEXT','ESO_NAMESPACE','ESO_VERSION',
              'AGENTGATEWAY_NAMESPACE','OPENAI_API_KEY')

if ($mode -eq 'cleanup') { Invoke-Cleanup }

Write-Host ""
Write-Host "${BLUE}────────────────────────────────────────────────────────────${NC}"
Write-Host "${BLUE}  Installing External Secrets Operator $($env:ESO_VERSION)${NC}"
Write-Host "${BLUE}────────────────────────────────────────────────────────────${NC}"

& helm repo add external-secrets https://charts.external-secrets.io 2>$null
& helm repo update external-secrets | Out-Null

& helm upgrade -i external-secrets external-secrets/external-secrets `
    -n $env:ESO_NAMESPACE --create-namespace `
    --version $env:ESO_VERSION `
    --kube-context $env:CLUSTER_CONTEXT `
    --wait

Write-Host "${BLUE}Creating ClusterSecretStore (fake provider, preloaded with OPENAI_API_KEY)...${NC}"
# Inline the store so we don't have to pipe the real API key through sed
# (which struggles with special characters like /, & and \). The reference
# manifest at manifests/eso-fake-store.yaml remains as documentation.
#
# The ESO fake provider only returns a value when BOTH `key` and `version`
# match the remoteRef. Our ExternalSecret leaves version unset, so we do
# the same here.
@"
apiVersion: external-secrets.io/v1beta1
kind: ClusterSecretStore
metadata:
  name: fake-store
spec:
  provider:
    fake:
      data:
        - key: openai/api-key
          value: "$($env:OPENAI_API_KEY)"
"@ | & kubectl --context $env:CLUSTER_CONTEXT apply -f -

Write-Host "${BLUE}Creating ExternalSecret -> openai-secret in $($env:AGENTGATEWAY_NAMESPACE)...${NC}"
& kubectl --context $env:CLUSTER_CONTEXT apply `
    -f (Join-Path $SCRIPT_DIR 'manifests' 'eso-openai-externalsecret.yaml')

Write-Host "${BLUE}Waiting for the ExternalSecret to sync...${NC}"
for ($i = 1; $i -le 30; $i++) {
    & kubectl --context $env:CLUSTER_CONTEXT -n $env:AGENTGATEWAY_NAMESPACE `
        get secret openai-secret *>$null
    if ($LASTEXITCODE -eq 0) { break }
    Start-Sleep -Seconds 2
}

& kubectl --context $env:CLUSTER_CONTEXT -n $env:AGENTGATEWAY_NAMESPACE `
    get secret openai-secret *>$null
if ($LASTEXITCODE -eq 0) {
    Write-Host "${GREEN}openai-secret materialized by ESO.${NC}"
} else {
    Write-Host "${RED}WARNING: openai-secret not yet present. Check 'kubectl describe externalsecret openai-secret -n $($env:AGENTGATEWAY_NAMESPACE)'${NC}"
}

Write-Host ""
Write-Host "${GREEN}ESO + fake ClusterSecretStore installed.${NC}"
Write-Host "${GREEN}To demo Vault instead, replace manifests/eso-fake-store.yaml with a${NC}"
Write-Host "${GREEN}SecretStore of type 'vault:' pointing at your Vault cluster.${NC}"
