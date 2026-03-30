#Requires -RunAsAdministrator
<#
.SYNOPSIS
    Installs GatewayMonitor.ps1 as a Windows Scheduled Task that runs every 30 seconds.

.DESCRIPTION
    Run this once on each VM (as Administrator) to set up recurring collection.
#>

param(
    [int]$IntervalSeconds = 30,
    [string]$ScriptPath = "$PSScriptRoot\GatewayMonitor.ps1"
)

$taskName = "PowerBI-GatewayMonitor"

# Validate script exists
if (-not (Test-Path $ScriptPath)) {
    Write-Error "GatewayMonitor.ps1 not found at $ScriptPath"
    exit 1
}

# Validate config exists
$configPath = "$PSScriptRoot\config.json"
if (-not (Test-Path $configPath)) {
    Write-Error "config.json not found. Copy config.sample.json to config.json and fill in your values."
    exit 1
}

# Remove existing task if present
$existing = Get-ScheduledTask -TaskName $taskName -ErrorAction SilentlyContinue
if ($existing) {
    Write-Host "Removing existing task '$taskName'..."
    Unregister-ScheduledTask -TaskName $taskName -Confirm:$false
}

# Create the task
# Windows Task Scheduler minimum repetition is 1 minute, so we use a trick:
# Register with 1-minute repetition, then patch the XML to use 30 seconds.
$action  = New-ScheduledTaskAction -Execute "powershell.exe" `
    -Argument "-NoProfile -ExecutionPolicy Bypass -File `"$ScriptPath`""

$trigger = New-ScheduledTaskTrigger -Once -At (Get-Date) `
    -RepetitionInterval (New-TimeSpan -Seconds 60) `
    -RepetitionDuration (New-TimeSpan -Days 9999)

$settings = New-ScheduledTaskSettingsSet `
    -AllowStartIfOnBatteries `
    -DontStopIfGoingOnBatteries `
    -StartWhenAvailable `
    -RestartCount 3 `
    -RestartInterval (New-TimeSpan -Minutes 1)

$principal = New-ScheduledTaskPrincipal -UserId "SYSTEM" -LogonType ServiceAccount -RunLevel Highest

Register-ScheduledTask -TaskName $taskName `
    -Action $action `
    -Trigger $trigger `
    -Settings $settings `
    -Principal $principal `
    -Description "Collects VM and Power BI Gateway metrics every $IntervalSeconds seconds"

# Patch repetition interval to 30 seconds via XML if requested
if ($IntervalSeconds -lt 60) {
    $task = Get-ScheduledTask -TaskName $taskName
    $xml = Export-ScheduledTask -TaskName $taskName
    $xml = $xml -replace 'PT1M</Interval>', "PT${IntervalSeconds}S</Interval>"
    Unregister-ScheduledTask -TaskName $taskName -Confirm:$false
    Register-ScheduledTask -TaskName $taskName -Xml $xml
}

Write-Host ""
Write-Host "Scheduled task '$taskName' installed successfully." -ForegroundColor Green
Write-Host "Interval: every $IntervalSeconds seconds"
Write-Host "Running as: SYSTEM"
Write-Host ""
Write-Host "To check status:  Get-ScheduledTask -TaskName '$taskName'"
Write-Host "To run now:       Start-ScheduledTask -TaskName '$taskName'"
Write-Host "To remove:        Unregister-ScheduledTask -TaskName '$taskName'"
