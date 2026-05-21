#!/usr/bin/env pwsh

# Shared Keycloak installer for the demos. Called from a demo-specific
# wrapper (e.g. 04-install-keycloak.ps1) that supplies the demo's realm
# JSON and prints its own summary.
#
# What this script does:
#   - Creates the target namespace.
#   - Imports the caller-supplied realm JSON into a ConfigMap.
#   - Applies a minimal in-cluster Keycloak Deployment + Service (dev
#     mode, in-memory H2 DB) that mounts the ConfigMap + --import-realm's
#     from it on every pod start.
#   - If -RealmName is passed, reconciles the realm's token lifespan
#     via the Keycloak admin REST API so ConfigMap edits to the realm
#     JSON take effect on a rolling restart (Keycloak only imports on
#     fresh H2, so we also push updates live).
#
# Usage:
#   Keycloak-Install.ps1 -Namespace <ns> -RealmJson <path> [options]
#
# NOT for production — dev mode, no persistence, plaintext HTTP.

[CmdletBinding(DefaultParameterSetName='Install')]
param(
    [Parameter(Mandatory)][string]$Namespace,
    [Parameter(ParameterSetName='Install')][string]$RealmJson,
    [Parameter(ParameterSetName='Install')][string]$RealmName,
    [string]$Context,
    [string]$AdminUser     = 'admin',
    [string]$AdminPassword = 'admin',
    [Parameter(ParameterSetName='Cleanup')][switch]$Cleanup
)

Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'

$BLUE  = "`e[0;34m"
$RED   = "`e[0;31m"
$GREEN = "`e[0;32m"
$NC    = "`e[0m"

if (-not $Context) { $Context = (& kubectl config current-context 2>$null) }
if (-not $Context) {
    Write-Host "${RED}ERROR: no kubectl context${NC}"
    exit 1
}

if ($Cleanup) {
    Write-Host "${RED}Removing Keycloak namespace '${Namespace}'...${NC}"
    & kubectl --context $Context delete namespace $Namespace --ignore-not-found 2>$null | Out-Null
    Write-Host "${GREEN}Cleanup complete.${NC}"
    exit 0
}

if (-not $RealmJson) {
    Write-Host "${RED}ERROR: -RealmJson is required for install${NC}"
    exit 1
}
if (-not (Test-Path -LiteralPath $RealmJson)) {
    Write-Host "${RED}ERROR: realm JSON not found at ${RealmJson}${NC}"
    exit 1
}

Write-Host ''
Write-Host "${BLUE}────────────────────────────────────────────────────────────${NC}"
Write-Host "${BLUE}  Installing Keycloak in namespace '${Namespace}'${NC}"
Write-Host "${BLUE}────────────────────────────────────────────────────────────${NC}"

# 1. Namespace
@"
apiVersion: v1
kind: Namespace
metadata:
  name: ${Namespace}
"@ | & kubectl --context $Context apply -f -

# 2. Realm ConfigMap (demo-specific content, generic key name).
#    Use create --dry-run | apply so updates are idempotent.
Write-Host "${BLUE}Creating/updating keycloak-realm-import ConfigMap...${NC}"
$cmYaml = & kubectl --context $Context -n $Namespace `
    create configmap keycloak-realm-import `
    --from-file=realm.json=$RealmJson `
    --dry-run=client -o yaml
$cmYaml | & kubectl --context $Context apply -f -

# 3. Keycloak Deployment + Service. KC_HOSTNAME is pinned to the
#    in-cluster Service FQDN so tokens minted via port-forward still
#    carry the correct iss= claim that in-cluster JWT validators expect.
Write-Host "${BLUE}Applying Keycloak Deployment + Service...${NC}"
@"
---
apiVersion: apps/v1
kind: Deployment
metadata:
  name: keycloak
  namespace: ${Namespace}
spec:
  replicas: 1
  selector:
    matchLabels: {app: keycloak}
  template:
    metadata:
      labels: {app: keycloak}
      annotations:
        checksum/realm-import: v1
    spec:
      containers:
        - name: keycloak
          image: quay.io/keycloak/keycloak:25.0
          args: ["start-dev", "--import-realm"]
          env:
            - name: KEYCLOAK_ADMIN
              value: ${AdminUser}
            - name: KEYCLOAK_ADMIN_PASSWORD
              value: ${AdminPassword}
            - name: KC_HTTP_ENABLED
              value: "true"
            - name: KC_HOSTNAME
              value: http://keycloak.${Namespace}.svc.cluster.local:8080
            - name: KC_HOSTNAME_STRICT
              value: "false"
            - name: KC_HOSTNAME_BACKCHANNEL_DYNAMIC
              value: "false"
            - name: KC_PROXY
              value: edge
          ports:
            - containerPort: 8080
          readinessProbe:
            httpGet: {path: /realms/master, port: 8080}
            initialDelaySeconds: 20
            periodSeconds: 5
            failureThreshold: 60
          resources:
            requests: {cpu: 200m, memory: 512Mi}
            limits:   {cpu: 1,    memory: 1Gi}
          volumeMounts:
            - name: realm-import
              mountPath: /opt/keycloak/data/import
              readOnly: true
      volumes:
        - name: realm-import
          configMap:
            name: keycloak-realm-import
---
apiVersion: v1
kind: Service
metadata:
  name: keycloak
  namespace: ${Namespace}
spec:
  type: ClusterIP
  selector: {app: keycloak}
  ports:
    - name: http
      port: 8080
      targetPort: 8080
"@ | & kubectl --context $Context apply -f -

# Roll the Deployment if it was already running so the ConfigMap change
# (if any) is picked up. No-op on a fresh install.
& kubectl --context $Context -n $Namespace `
    rollout restart deploy/keycloak *>$null

Write-Host "${BLUE}Waiting for Keycloak to be ready...${NC}"
& kubectl --context $Context -n $Namespace `
    rollout status deploy/keycloak --timeout=300s

# 4. Realm token-lifespan reconcile via admin REST API.
#    Keycloak's --import-realm only seeds a fresh H2 DB; on a rolling
#    restart with an existing DB, ConfigMap changes to the realm JSON
#    (like a token-lifespan bump) are ignored. Push them through with
#    PUT /admin/realms/<name> so the realm always matches the JSON.
if ($RealmName) {
    $lifespanMatch = Select-String -Path $RealmJson `
        -Pattern '"accessTokenLifespan"\s*:\s*([0-9]+)' | Select-Object -First 1
    if ($lifespanMatch) {
        $lifespan = [int]$lifespanMatch.Matches[0].Groups[1].Value
        Write-Host "${BLUE}Reconciling realm '${RealmName}' token lifespans -> ${lifespan}s...${NC}"
        $pfPort = 18090

        $psi = New-Object System.Diagnostics.ProcessStartInfo
        $psi.FileName = 'kubectl'
        foreach ($a in @('--context', $Context, '-n', $Namespace, 'port-forward',
                         'svc/keycloak', "${pfPort}:8080")) {
            [void]$psi.ArgumentList.Add($a)
        }
        $psi.RedirectStandardOutput = $true
        $psi.RedirectStandardError  = $true
        $psi.UseShellExecute = $false
        $pf = [System.Diagnostics.Process]::Start($psi)
        try {
            for ($i = 0; $i -lt 30; $i++) {
                try {
                    Invoke-WebRequest -Uri "http://localhost:${pfPort}/realms/master" `
                        -TimeoutSec 2 -ErrorAction Stop | Out-Null
                    break
                } catch { Start-Sleep -Seconds 1 }
            }

            $adminToken = $null
            try {
                $tokenResp = Invoke-RestMethod -Method Post -TimeoutSec 10 `
                    -Uri "http://localhost:${pfPort}/realms/master/protocol/openid-connect/token" `
                    -Body @{
                        client_id  = 'admin-cli'
                        username   = $AdminUser
                        password   = $AdminPassword
                        grant_type = 'password'
                    } -ContentType 'application/x-www-form-urlencoded'
                $adminToken = $tokenResp.access_token
            } catch {
                Write-Host "${RED}  WARNING: could not fetch admin token: $($_.Exception.Message)${NC}"
            }

            if ($adminToken) {
                $body = @{
                    accessTokenLifespan   = $lifespan
                    ssoSessionIdleTimeout = $lifespan
                    ssoSessionMaxLifespan = $lifespan
                } | ConvertTo-Json -Compress
                try {
                    Invoke-RestMethod -Method Put -TimeoutSec 10 `
                        -Uri "http://localhost:${pfPort}/admin/realms/${RealmName}" `
                        -Headers @{ Authorization = "Bearer $adminToken" } `
                        -ContentType 'application/json' `
                        -Body $body | Out-Null
                    Write-Host "  realm PUT: HTTP 204"
                } catch {
                    $status = $_.Exception.Response.StatusCode.value__
                    Write-Host "  realm PUT: HTTP ${status}"
                }
            }
        } finally {
            try { $pf.Kill() } catch {}
        }
    }
}

Write-Host ''
Write-Host "${GREEN}Keycloak installed in '${Namespace}'.${NC}"
Write-Host "${GREEN}In-cluster URL: http://keycloak.${Namespace}.svc.cluster.local:8080${NC}"
