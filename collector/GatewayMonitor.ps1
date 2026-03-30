#Requires -Version 5.1
<#
.SYNOPSIS
    Collects VM health and Power BI Gateway status, sends to Fabric Eventhouse.

.DESCRIPTION
    Runs on each VM hosting a Power BI On-Premises Data Gateway.
    Collects: VM online status, gateway service status, CPU %, RAM %.
    Posts JSON to a Fabric Eventhouse ingestion endpoint.

.NOTES
    Deploy via Scheduled Task running every 30-60 seconds.
#>

param(
    [Parameter(Mandatory = $false)]
    [string]$ConfigPath = "$PSScriptRoot\config.json"
)

# ── Load config ──────────────────────────────────────────────────────────────
if (-not (Test-Path $ConfigPath)) {
    Write-Error "Config file not found at $ConfigPath. Copy config.sample.json and fill in values."
    exit 1
}

$config = Get-Content $ConfigPath -Raw | ConvertFrom-Json
$IngestionUrl  = $config.IngestionUrl
$ClusterName   = $config.ClusterName
$DatabaseName  = $config.DatabaseName
$TableName     = $config.TableName
$TenantId      = $config.TenantId
$ClientId      = $config.ClientId
$ClientSecret  = $config.ClientSecret

if ([string]::IsNullOrWhiteSpace($IngestionUrl)) {
    Write-Error "IngestionUrl is not set in config.json"
    exit 1
}

foreach ($field in @('TenantId', 'ClientId', 'ClientSecret')) {
    if ([string]::IsNullOrWhiteSpace($config.$field)) {
        Write-Error "$field is not set in config.json"
        exit 1
    }
}

# ── Acquire bearer token via Service Principal (client credentials) ──────────
# Token is cached in a script-scoped variable and reused until near expiry

$tokenCachePath = "$PSScriptRoot\.tokencache"
$token = $null

if (Test-Path $tokenCachePath) {
    try {
        $cached = Get-Content $tokenCachePath -Raw | ConvertFrom-Json
        $expiry = [datetime]::Parse($cached.ExpiresOn)
        if ($expiry -gt (Get-Date).AddMinutes(5)) {
            $token = $cached.AccessToken
        }
    } catch {
        # Cache corrupt, will re-acquire
    }
}

if (-not $token) {
    $tokenUrl = "https://login.microsoftonline.com/$TenantId/oauth2/v2.0/token"
    $body = @{
        grant_type    = "client_credentials"
        client_id     = $ClientId
        client_secret = $ClientSecret
        scope         = "https://kusto.kusto.windows.net/.default"
    }

    try {
        $tokenResponse = Invoke-RestMethod -Uri $tokenUrl -Method Post -Body $body -ContentType "application/x-www-form-urlencoded" -TimeoutSec 15
        $token = $tokenResponse.access_token
        $expiresIn = $tokenResponse.expires_in  # seconds
        $expiresOn = (Get-Date).AddSeconds($expiresIn).ToString("o")

        # Cache token to disk so subsequent runs (every 30s) don't re-auth each time
        @{ AccessToken = $token; ExpiresOn = $expiresOn } | ConvertTo-Json | Set-Content $tokenCachePath
    } catch {
        Write-Error "Failed to acquire auth token: $_"
        $errorLog = "$PSScriptRoot\error.log"
        "[$((Get-Date).ToUniversalTime().ToString('o'))] TOKEN ERROR: $_" | Out-File -Append -FilePath $errorLog
        exit 1
    }
}

# ── Collect metrics ──────────────────────────────────────────────────────────

$vmName = $env:COMPUTERNAME

# CPU usage (average across all cores over ~2 seconds)
try {
    $cpuCounter = Get-Counter '\Processor(_Total)\% Processor Time' -SampleInterval 2 -MaxSamples 1
    $cpuPercent = [math]::Round($cpuCounter.CounterSamples[0].CookedValue, 1)
} catch {
    $cpuPercent = -1
}

# RAM usage and last boot time
try {
    $os = Get-CimInstance Win32_OperatingSystem
    $totalMemoryGB = [math]::Round($os.TotalVisibleMemorySize / 1MB, 2)
    $freeMemoryGB  = [math]::Round($os.FreePhysicalMemory / 1MB, 2)
    $usedMemoryGB  = [math]::Round($totalMemoryGB - $freeMemoryGB, 2)
    $ramPercent    = [math]::Round(($usedMemoryGB / $totalMemoryGB) * 100, 1)
    $lastBootTime  = $os.LastBootUpTime.ToUniversalTime().ToString("yyyy-MM-ddTHH:mm:ss.fffZ")
} catch {
    $totalMemoryGB = -1
    $freeMemoryGB  = -1
    $usedMemoryGB  = -1
    $ramPercent    = -1
    $lastBootTime  = $null
}

# Power BI Gateway service status
# The service name is "PBIEgwService" for the standard gateway
$gatewayServiceName = "PBIEgwService"
try {
    $gatewaySvc = Get-Service -Name $gatewayServiceName -ErrorAction Stop
    $gatewayStatus = $gatewaySvc.Status.ToString()   # Running, Stopped, etc.
    $gatewayRunning = ($gatewaySvc.Status -eq 'Running')
} catch {
    # Service not found — try the personal mode gateway service name
    try {
        $gatewaySvc = Get-Service -Name "PBIEgwService - personal mode" -ErrorAction Stop
        $gatewayStatus = $gatewaySvc.Status.ToString()
        $gatewayRunning = ($gatewaySvc.Status -eq 'Running')
    } catch {
        $gatewayStatus  = "NotFound"
        $gatewayRunning = $false
    }
}

# Build payload
$timestamp = (Get-Date).ToUniversalTime().ToString("yyyy-MM-ddTHH:mm:ss.fffZ")

$payload = @(
    [ordered]@{
        Timestamp       = $timestamp
        VMName          = $vmName
        IsOnline        = $true
        GatewayStatus   = $gatewayStatus
        GatewayRunning  = $gatewayRunning
        CpuPercent      = $cpuPercent
        RamPercent      = $ramPercent
        RamUsedGB       = $usedMemoryGB
        RamTotalGB      = $totalMemoryGB
        LastBootTime    = $lastBootTime
    }
)

$json = $payload | ConvertTo-Json -Depth 3

# ── Send to Fabric Eventhouse ────────────────────────────────────────────────

try {
    $headers = @{
        "Content-Type"  = "application/json"
        "Authorization" = "Bearer $token"
    }

    Invoke-RestMethod -Uri $IngestionUrl -Method Post -Body $json -Headers $headers -TimeoutSec 10
    Write-Output "[$timestamp] Sent metrics for $vmName — CPU: ${cpuPercent}%, RAM: ${ramPercent}%, Gateway: $gatewayStatus"
} catch {
    Write-Error "Failed to send metrics: $_"
    # Log locally so we don't lose data
    $errorLog = "$PSScriptRoot\error.log"
    "[$timestamp] ERROR: $_" | Out-File -Append -FilePath $errorLog
}
