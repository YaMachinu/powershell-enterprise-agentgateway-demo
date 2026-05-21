# Shared helpers for demo scripts under demo/.
#
# PowerShell 7+ helpers shared by the demo scripts:
# - port-forward bootstrap for the data-plane gateway, Keycloak, and the
#   control-plane STS (svc/enterprise-agentgateway:7777)
# - gateway POST/curl wrappers
# - JWT decode/show helpers
# - apply-and-wait / delete-and-wait around kubectl
#
# Exports (dot-source this file from a demo script):
#   - Invoke-GwPost  <path> [extra args]    POST through the gateway, pretty-print JSON
#   - Invoke-GwCurl  <method> <path> [args] method-agnostic variant
#   - Get-Jwt        <user> <pass>          Keycloak password grant, returns access_token
#   - ConvertFrom-Jwt <token>               pretty-print JWT payload (returns hashtable)
#   - Get-McpFirstJson <file>               first JSON object out of an SSE-or-JSON body
#   - Ensure-GatewayPortForward             localhost:8080 -> svc/agentgateway-proxy
#   - Ensure-KeycloakPortForward            localhost:18080 -> svc/keycloak
#   - Ensure-StsPortForward                 localhost:17777 -> svc/enterprise-agentgateway:7777
#   - Show-File           <path>            cat with header/footer
#   - Invoke-ApplyAndWait <path>            kubectl apply + brief xDS settle
#   - Invoke-DeleteAndWait <path>           kubectl delete --ignore-not-found + settle
#   - Write-DemoHeader / Write-DemoStep     consistent ANSI output
#   - Write-Prompt        <text>            print user prompt banner
#   - Wait-ForContinue [msg]                pause unless $env:DEMO_AUTO=1
#   - Stop-PortForwards                     cleanup helper

Set-StrictMode -Version Latest
$ErrorActionPreference = 'Continue'

# Some PowerShell builds ship a `curl` alias pointing at Invoke-WebRequest.
# We want the real curl binary (Mac/Linux/Windows all have it now) because
# the demo scripts pass through curl-style flags verbatim (-H, --data,
# --data-urlencode, -o, -w, -D, ...). Strip the alias if present so `& curl`
# always means /usr/bin/curl (or %SystemRoot%\System32\curl.exe).
if (Test-Path Alias:curl) { Remove-Item Alias:curl -Force }

if (-not $env:AGENTGATEWAY_NAMESPACE) { $env:AGENTGATEWAY_NAMESPACE = 'agentgateway-system' }
if (-not $env:DEMO_APPS_NAMESPACE)    { $env:DEMO_APPS_NAMESPACE    = 'agentgateway-demo' }
if (-not $env:KEYCLOAK_NAMESPACE)     { $env:KEYCLOAK_NAMESPACE     = 'keycloak' }
if (-not $env:KEYCLOAK_REALM)         { $env:KEYCLOAK_REALM         = 'agentgateway' }
if (-not $env:KEYCLOAK_CLIENT_ID)     { $env:KEYCLOAK_CLIENT_ID     = 'demo-client' }
if (-not $env:CLUSTER_CONTEXT) {
    $env:CLUSTER_CONTEXT = (& kubectl config current-context 2>$null)
}

$script:BLUE   = "`e[0;34m"
$script:CYAN   = "`e[0;36m"
$script:RED    = "`e[0;31m"
$script:GREEN  = "`e[0;32m"
$script:YELLOW = "`e[0;33m"
$script:BOLD   = "`e[1m"
$script:NC     = "`e[0m"

# ---- port-forwarding -------------------------------------------------------

$script:PfProcesses = New-Object System.Collections.Generic.List[System.Diagnostics.Process]

function Stop-StalePortForwardOnPort {
    param([int]$Port)
    # cross-platform: find any kubectl process whose command line carries " ${Port}:" port-forward
    $pattern = "kubectl.* port-forward .* ${Port}:"
    if ($IsWindows) {
        Get-CimInstance Win32_Process -Filter "Name='kubectl.exe'" -ErrorAction SilentlyContinue |
            Where-Object { $_.CommandLine -match $pattern } |
            ForEach-Object { Stop-Process -Id $_.ProcessId -Force -ErrorAction SilentlyContinue }
    } else {
        & pkill -f $pattern 2>$null | Out-Null
    }
    Start-Sleep -Milliseconds 300
}

function Stop-PortForwards {
    foreach ($p in $script:PfProcesses) {
        if ($p -and -not $p.HasExited) {
            try { $p.Kill() } catch {}
        }
    }
    $script:PfProcesses.Clear()
}

# Best-effort cleanup on script exit. Each demo script also wires its own
# trap/finally if it needs to do extra teardown (e.g. revert a policy).
Register-EngineEvent PowerShell.Exiting -SupportEvent -Action { Stop-PortForwards } | Out-Null

function Start-BackgroundKubectl {
    param(
        [Parameter(Mandatory)][string[]]$ArgList,
        [Parameter(Mandatory)][string]$LogPath
    )
    $psi = New-Object System.Diagnostics.ProcessStartInfo
    $psi.FileName = 'kubectl'
    foreach ($a in $ArgList) { [void]$psi.ArgumentList.Add($a) }
    $psi.RedirectStandardOutput = $true
    $psi.RedirectStandardError  = $true
    $psi.UseShellExecute = $false
    $proc = [System.Diagnostics.Process]::Start($psi)
    # tee both streams to LogPath in the background
    $null = Start-Job -ScriptBlock {
        param($p, $log)
        $sw = [System.IO.StreamWriter]::new($log, $false)
        try {
            while (-not $p.StandardOutput.EndOfStream) { $sw.WriteLine($p.StandardOutput.ReadLine()) }
        } catch {}
    } -ArgumentList $proc, $LogPath -ErrorAction SilentlyContinue
    $script:PfProcesses.Add($proc) | Out-Null
    return $proc
}

function Test-TcpPort {
    param([string]$HostName = 'localhost', [int]$Port)
    try {
        $client = New-Object System.Net.Sockets.TcpClient
        $iar = $client.BeginConnect($HostName, $Port, $null, $null)
        $ok = $iar.AsyncWaitHandle.WaitOne(1000, $false)
        if ($ok -and $client.Connected) { $client.Close(); return $true }
        $client.Close()
    } catch {}
    return $false
}

function Ensure-GatewayPortForward {
    if ($env:GATEWAY_URL) { return }
    $svc = (& kubectl --context $env:CLUSTER_CONTEXT -n $env:AGENTGATEWAY_NAMESPACE `
        get svc -l 'gateway.networking.k8s.io/gateway-name=agentgateway-proxy' `
        -o 'jsonpath={.items[0].metadata.name}' 2>$null)
    if (-not $svc) { $svc = 'agentgateway-proxy' }
    Stop-StalePortForwardOnPort -Port 8080
    Start-BackgroundKubectl `
        -ArgList @('--context', $env:CLUSTER_CONTEXT, '-n', $env:AGENTGATEWAY_NAMESPACE,
                   'port-forward', "svc/$svc", '8080:8080') `
        -LogPath ([System.IO.Path]::Combine([System.IO.Path]::GetTempPath(), 'agw-gateway-pf.log')) | Out-Null
    for ($i = 0; $i -lt 20; $i++) {
        if (Test-TcpPort -Port 8080) { break }
        Start-Sleep -Milliseconds 500
    }
    $env:GATEWAY_URL = 'http://localhost:8080'
}

function Ensure-KeycloakPortForward {
    if ($env:KEYCLOAK_URL) { return }
    Stop-StalePortForwardOnPort -Port 18080
    Start-BackgroundKubectl `
        -ArgList @('--context', $env:CLUSTER_CONTEXT, '-n', $env:KEYCLOAK_NAMESPACE,
                   'port-forward', 'svc/keycloak', '18080:8080') `
        -LogPath ([System.IO.Path]::Combine([System.IO.Path]::GetTempPath(), 'agw-keycloak-pf.log')) | Out-Null
    for ($i = 0; $i -lt 40; $i++) {
        try {
            $r = Invoke-WebRequest -Uri 'http://localhost:18080/realms/master' -TimeoutSec 1 -ErrorAction Stop
            if ($r) { break }
        } catch {}
        Start-Sleep -Milliseconds 500
    }
    $env:KEYCLOAK_URL = 'http://localhost:18080'
}

# Port-forward the control-plane STS listener (RFC 8693 token exchange).
# Only works once 09-install-obo.ps1 has been run (enables tokenExchange).
function Ensure-StsPortForward {
    if ($env:STS_URL) { return }
    Stop-StalePortForwardOnPort -Port 17777
    Start-BackgroundKubectl `
        -ArgList @('--context', $env:CLUSTER_CONTEXT, '-n', $env:AGENTGATEWAY_NAMESPACE,
                   'port-forward', 'svc/enterprise-agentgateway', '17777:7777') `
        -LogPath ([System.IO.Path]::Combine([System.IO.Path]::GetTempPath(), 'agw-sts-pf.log')) | Out-Null
    for ($i = 0; $i -lt 20; $i++) {
        if (Test-TcpPort -Port 17777) { break }
        Start-Sleep -Milliseconds 500
    }
    $env:STS_URL = 'http://localhost:17777'
}

# ---- JWT -------------------------------------------------------------------

function Get-Jwt {
    param(
        [Parameter(Mandatory)][string]$User,
        [Parameter(Mandatory)][string]$Password
    )
    Ensure-KeycloakPortForward
    $body = @{
        client_id  = $env:KEYCLOAK_CLIENT_ID
        username   = $User
        password   = $Password
        grant_type = 'password'
    }
    try {
        $resp = Invoke-RestMethod -Method Post -TimeoutSec 10 `
            -Uri "$($env:KEYCLOAK_URL)/realms/$($env:KEYCLOAK_REALM)/protocol/openid-connect/token" `
            -Body $body -ContentType 'application/x-www-form-urlencoded'
    } catch {
        Write-Error "ERROR: failed to reach Keycloak at $($env:KEYCLOAK_URL): $($_.Exception.Message)"
        return $null
    }
    if (-not $resp.access_token) {
        Write-Error "ERROR: Keycloak did not return an access_token. Raw response: $($resp | ConvertTo-Json -Depth 5)"
        return $null
    }
    return $resp.access_token
}

function ConvertFrom-Jwt {
    param([Parameter(Mandatory)][string]$Token)
    if (-not $Token -or $Token -eq 'null') {
        Write-Error '(empty or null token)'
        return $null
    }
    $payload = $Token.Split('.')[1]
    $pad = (4 - ($payload.Length % 4)) % 4
    $payload = $payload + ('=' * $pad)
    $payload = $payload.Replace('-', '+').Replace('_', '/')
    $bytes = [Convert]::FromBase64String($payload)
    $json  = [System.Text.Encoding]::UTF8.GetString($bytes)
    return ($json | ConvertFrom-Json -AsHashtable)
}

# Pretty-printed JWT payload to stdout (mirrors `jwt_decode | jq .` from bash).
function Show-Jwt {
    param([Parameter(Mandatory)][string]$Token)
    ConvertFrom-Jwt $Token | ConvertTo-Json -Depth 10
}

# ---- gateway requests ------------------------------------------------------

# Invoke-GwPost <path> [extra curl-style args]
# Delegates to curl so callers can pass through -H / --data / --data-urlencode
# verbatim, matching the bash demo ergonomics.
function Invoke-GwPost {
    param(
        [Parameter(Mandatory, Position=0)][string]$Path,
        [Parameter(ValueFromRemainingArguments=$true)][string[]]$ExtraArgs
    )
    Ensure-GatewayPortForward
    $out = [System.IO.Path]::GetTempFileName()
    try {
        $curlArgs = @('-sS', '-o', $out, '-w', '%{http_code}', '-X', 'POST', "$($env:GATEWAY_URL)$Path")
        if ($ExtraArgs) { $curlArgs += $ExtraArgs }
        $status = & curl @curlArgs 2>$null
        if (-not $status) { $status = '000' }
        Write-Host "${script:CYAN}# HTTP $status${script:NC}"
        $body = Get-Content -Raw -LiteralPath $out -ErrorAction SilentlyContinue
        if ($body) {
            try { ($body | ConvertFrom-Json -Depth 50 -ErrorAction Stop) | ConvertTo-Json -Depth 50 }
            catch { Write-Host $body }
        }
        if ($status -match '^2..$') { return $true } else { return $false }
    } finally {
        Remove-Item -LiteralPath $out -ErrorAction SilentlyContinue
    }
}

# Invoke-GwCurl <method> <path> [extra curl args]
function Invoke-GwCurl {
    param(
        [Parameter(Mandatory, Position=0)][string]$Method,
        [Parameter(Mandatory, Position=1)][string]$Path,
        [Parameter(ValueFromRemainingArguments=$true)][string[]]$ExtraArgs
    )
    Ensure-GatewayPortForward
    $out = [System.IO.Path]::GetTempFileName()
    try {
        $curlArgs = @('-sS', '-o', $out, '-w', '%{http_code}', '-X', $Method, "$($env:GATEWAY_URL)$Path")
        if ($ExtraArgs) { $curlArgs += $ExtraArgs }
        $status = & curl @curlArgs 2>$null
        if (-not $status) { $status = '000' }
        Write-Host "${script:CYAN}# HTTP $status${script:NC}"
        $body = Get-Content -Raw -LiteralPath $out -ErrorAction SilentlyContinue
        if ($body) {
            try { ($body | ConvertFrom-Json -Depth 50 -ErrorAction Stop) | ConvertTo-Json -Depth 50 }
            catch { Write-Host $body }
        }
        if ($status -match '^2..$') { return $true } else { return $false }
    } finally {
        Remove-Item -LiteralPath $out -ErrorAction SilentlyContinue
    }
}

# MCP streamable responses can be either plain JSON or SSE (`data: {...}`).
# Return the first JSON object either way.
function Get-McpFirstJson {
    param([Parameter(Mandatory)][string]$Path)
    $content = Get-Content -LiteralPath $Path -ErrorAction SilentlyContinue
    foreach ($line in $content) {
        if ($line.StartsWith('{')) { return $line }
    }
    foreach ($line in $content) {
        if ($line.StartsWith('data: ')) { return $line.Substring(6) }
    }
    return $null
}

# ---- ui helpers ------------------------------------------------------------

function Write-DemoHeader {
    param([Parameter(ValueFromRemainingArguments=$true)][string[]]$Text)
    $msg = $Text -join ' '
    Write-Host ''
    Write-Host "${script:BLUE}${script:BOLD}════════════════════════════════════════════════════════════${script:NC}"
    Write-Host "${script:BLUE}${script:BOLD}  $msg${script:NC}"
    Write-Host "${script:BLUE}${script:BOLD}════════════════════════════════════════════════════════════${script:NC}"
}

function Write-DemoStep {
    param([Parameter(ValueFromRemainingArguments=$true)][string[]]$Text)
    $msg = $Text -join ' '
    Write-Host ''
    Write-Host "${script:YELLOW}${script:BOLD}▶ $msg${script:NC}"
}

function Show-File {
    param([Parameter(Mandatory)][string]$Path)
    Write-Host ''
    Write-Host "${script:CYAN}--- $Path ---${script:NC}"
    # bat (https://github.com/sharkdp/bat) gives syntax-highlighted output
    # with line numbers — much easier to follow during a live demo than raw
    # Get-Content. Fall back when bat isn't installed.
    $bat = $null
    if (Get-Command bat    -ErrorAction SilentlyContinue) { $bat = 'bat' }
    elseif (Get-Command batcat -ErrorAction SilentlyContinue) { $bat = 'batcat' }
    if ($bat) {
        & $bat --style=numbers --paging=never --color=always --language=yaml $Path
    } else {
        Get-Content -LiteralPath $Path
    }
    Write-Host "${script:CYAN}--- end ---${script:NC}"
}

# Write-Prompt: echo a user prompt in a recognizable banner so the audience
# sees what the request is asking the LLM. Used by demos where the prompt
# content is part of the narrative (prompt-guard, prompt enrichment,
# transformations, etc.) — not for trivial 'hi' prompts.
function Write-Prompt {
    param([Parameter(Mandatory)][string]$Prompt)
    Write-Host "${script:CYAN}user prompt →${script:NC} $Prompt"
}

function Invoke-ApplyAndWait {
    param([Parameter(Mandatory)][string]$Path)
    # Bail loudly on apply failure. Without this, a failed apply lets the
    # script keep running and the subsequent demo steps test the WRONG state
    # — e.g. an RBAC demo printing "HTTP 200" for a user that should have
    # been 403 because the manifest with the typo never landed.
    & kubectl --context $env:CLUSTER_CONTEXT apply -f $Path
    if ($LASTEXITCODE -ne 0) {
        Write-Host "${script:RED}ERROR: kubectl apply failed for $Path${script:NC}"
        Write-Host "${script:RED}       The demo cannot continue meaningfully — exiting.${script:NC}"
        exit 1
    }
    Start-Sleep -Seconds 3
}

function Invoke-DeleteAndWait {
    param([Parameter(Mandatory)][string]$Path)
    & kubectl --context $env:CLUSTER_CONTEXT delete -f $Path --ignore-not-found 2>$null | Out-Null
    Start-Sleep -Seconds 2
}

function Wait-ForContinue {
    param([string]$Message = 'Press Enter to continue')
    if ($env:DEMO_AUTO -eq '1') { return }
    Read-Host "`n$Message"
}
