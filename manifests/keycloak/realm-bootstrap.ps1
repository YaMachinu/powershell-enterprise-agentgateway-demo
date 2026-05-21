#!/usr/bin/env pwsh

# Bootstraps the "agentgateway" realm, a demo-client, and two users
# (alice, bob) in an already-running Keycloak instance.
#
# Run this from a pod that can reach keycloak.keycloak.svc:8080, or
# via port-forward from the host.
#
# Expected env: KEYCLOAK_URL, KEYCLOAK_ADMIN_USER, KEYCLOAK_ADMIN_PASSWORD,
#   KEYCLOAK_REALM, KEYCLOAK_CLIENT_ID,
#   DEMO_USER_ALICE, DEMO_USER_ALICE_PASSWORD,
#   DEMO_USER_BOB,   DEMO_USER_BOB_PASSWORD

Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'

foreach ($v in @('KEYCLOAK_URL','KEYCLOAK_ADMIN_USER','KEYCLOAK_ADMIN_PASSWORD',
                 'KEYCLOAK_REALM','KEYCLOAK_CLIENT_ID',
                 'DEMO_USER_ALICE','DEMO_USER_ALICE_PASSWORD',
                 'DEMO_USER_BOB','DEMO_USER_BOB_PASSWORD')) {
    if (-not (Get-Item "env:$v" -ErrorAction SilentlyContinue).Value) {
        Write-Error "ERROR: $v is not set."
        exit 1
    }
}

# Get admin token
try {
    $tokenResp = Invoke-RestMethod -Method Post -TimeoutSec 10 `
        -Uri "$($env:KEYCLOAK_URL)/realms/master/protocol/openid-connect/token" `
        -ContentType 'application/x-www-form-urlencoded' `
        -Body @{
            client_id  = 'admin-cli'
            username   = $env:KEYCLOAK_ADMIN_USER
            password   = $env:KEYCLOAK_ADMIN_PASSWORD
            grant_type = 'password'
        }
} catch {
    Write-Error "ERROR: could not obtain Keycloak admin token: $($_.Exception.Message)"
    exit 1
}

$TOKEN = $tokenResp.access_token
if (-not $TOKEN) {
    Write-Error 'ERROR: could not obtain Keycloak admin token'
    exit 1
}

function Invoke-Keycloak {
    param(
        [Parameter(Mandatory)][string]$Method,
        [Parameter(Mandatory)][string]$Url,
        $Body
    )
    try {
        $headers = @{ Authorization = "Bearer $TOKEN" }
        $params = @{
            Method      = $Method
            Uri         = $Url
            Headers     = $headers
            ContentType = 'application/json'
            TimeoutSec  = 10
        }
        if ($Body) { $params.Body = ($Body | ConvertTo-Json -Depth 10 -Compress) }
        Invoke-RestMethod @params
    } catch {
        # Idempotent: 409 means already exists — silently swallow like the bash version
    }
}

# Realm (idempotent)
Invoke-Keycloak -Method Post -Url "$($env:KEYCLOAK_URL)/admin/realms" -Body @{
    realm   = $env:KEYCLOAK_REALM
    enabled = $true
}

# Client — public for this demo so we can get tokens with password grant
Invoke-Keycloak -Method Post -Url "$($env:KEYCLOAK_URL)/admin/realms/$($env:KEYCLOAK_REALM)/clients" -Body @{
    clientId                  = $env:KEYCLOAK_CLIENT_ID
    enabled                   = $true
    publicClient              = $true
    directAccessGrantsEnabled = $true
    standardFlowEnabled       = $true
    redirectUris              = @('*')
    webOrigins                = @('*')
}

function New-DemoUser {
    param(
        [Parameter(Mandatory)][string]$UserName,
        [Parameter(Mandatory)][string]$Password,
        [Parameter(Mandatory)][string]$Scope
    )
    Invoke-Keycloak -Method Post `
        -Url "$($env:KEYCLOAK_URL)/admin/realms/$($env:KEYCLOAK_REALM)/users" `
        -Body @{
            username      = $UserName
            enabled       = $true
            emailVerified = $true
            firstName     = $UserName
            lastName      = 'Demo'
            email         = "$UserName@example.com"
            attributes    = @{ mcp_scope = @($Scope) }
            credentials   = @(@{ type = 'password'; value = $Password; temporary = $false })
        }
}

New-DemoUser -UserName $env:DEMO_USER_ALICE -Password $env:DEMO_USER_ALICE_PASSWORD -Scope 'restricted'
New-DemoUser -UserName $env:DEMO_USER_BOB   -Password $env:DEMO_USER_BOB_PASSWORD   -Scope 'all'

Write-Host "Keycloak realm '$($env:KEYCLOAK_REALM)' bootstrapped."
Write-Host "  client: $($env:KEYCLOAK_CLIENT_ID) (public, direct-access-grants enabled)"
Write-Host "  users:  $($env:DEMO_USER_ALICE) (scope=restricted), $($env:DEMO_USER_BOB) (scope=all)"
