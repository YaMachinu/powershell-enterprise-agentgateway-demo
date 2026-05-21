#!/usr/bin/env pwsh

# Thin wrapper around scripts/Keycloak-Install.ps1 that passes the
# agentgateway demo's realm JSON + summary-prints the demo users for the
# presenter. The realm JSON (manifests/keycloak/realm-agentgateway.json)
# is agentgateway-specific — it carries the `demo-client` OIDC client,
# the `alice` + `bob` users with the `mcp_scope` claim, and the
# `preferred_username` claim used by the /chat CEL RBAC demo.
#
# Usage: 04-install-keycloak.ps1 [--cleanup]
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
$COMMON_SCRIPT = (Join-Path $SCRIPT_DIR 'scripts' 'Keycloak-Install.ps1')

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

$mode = switch ($Action) {
    '--cleanup' { 'cleanup' }
    { $_ -in '-h','--help' } { Show-Usage; exit 1 }
    '' { 'install' }
    $null { 'install' }
    default { Show-Usage; exit 1 }
}

if (-not $env:CLUSTER_CONTEXT) { $env:CLUSTER_CONTEXT = (& kubectl config current-context 2>$null) }

Require-Env @('CLUSTER_CONTEXT','KEYCLOAK_NAMESPACE','KEYCLOAK_REALM',
              'KEYCLOAK_CLIENT_ID','KEYCLOAK_ADMIN_USER','KEYCLOAK_ADMIN_PASSWORD',
              'DEMO_USER_ALICE','DEMO_USER_ALICE_PASSWORD',
              'DEMO_USER_BOB','DEMO_USER_BOB_PASSWORD')

if ($mode -eq 'cleanup') {
    & $COMMON_SCRIPT `
        -Namespace $env:KEYCLOAK_NAMESPACE `
        -Context   $env:CLUSTER_CONTEXT `
        -Cleanup
    exit 0
}

& $COMMON_SCRIPT `
    -Namespace     $env:KEYCLOAK_NAMESPACE `
    -RealmJson     (Join-Path $SCRIPT_DIR 'manifests' 'keycloak' 'realm-agentgateway.json') `
    -RealmName     $env:KEYCLOAK_REALM `
    -Context       $env:CLUSTER_CONTEXT `
    -AdminUser     $env:KEYCLOAK_ADMIN_USER `
    -AdminPassword $env:KEYCLOAK_ADMIN_PASSWORD

# Agentgateway-specific summary for the presenter.
$realmPath = (Join-Path $SCRIPT_DIR 'manifests' 'keycloak' 'realm-agentgateway.json')
$lifespan = ''
if (Test-Path $realmPath) {
    $match = Select-String -Path $realmPath -Pattern '"accessTokenLifespan"\s*:\s*([0-9]+)' | Select-Object -First 1
    if ($match) { $lifespan = $match.Matches[0].Groups[1].Value }
}
$lifespanDisplay = if ($lifespan) { $lifespan } else { 'default' }
$lifespanForMin = if ($lifespan) { [int]$lifespan } else { 300 }
Write-Host ""
Write-Host "${GREEN}Agentgateway demo Keycloak ready.${NC}"
Write-Host "${GREEN}Realm:${NC}          $($env:KEYCLOAK_REALM)"
Write-Host "${GREEN}Client ID:${NC}      $($env:KEYCLOAK_CLIENT_ID)"
Write-Host "${GREEN}Token lifespan:${NC} ${lifespanDisplay}s ($([int]($lifespanForMin / 60)) min)"
Write-Host "${GREEN}Users:${NC}          $($env:DEMO_USER_ALICE) / $($env:DEMO_USER_ALICE_PASSWORD)  (mcp_scope=restricted)"
Write-Host "                 $($env:DEMO_USER_BOB) / $($env:DEMO_USER_BOB_PASSWORD)    (mcp_scope=all)"
