#Requires -RunAsAdministrator
<#
.SYNOPSIS
    Silently installs and configures RustDesk Client on Windows PCs in a corporate LAN.

.DESCRIPTION
    1. Installs RustDesk silently (if not already installed or when -ForceInstall is set).
    2. Applies the exported self-hosted server configuration string (--config).
    3. Optionally sets a permanent unattended access password (--password).
    4. Optionally opens Windows Firewall TCP 21118 for LAN Direct IP fallback.
    5. Prints Hostname, Static IPv4, and RustDesk ID for IT inventory tracking.

.EXAMPLE
    .\deploy-windows-client.ps1 `
        -InstallerPath "\\192.168.1.10\IT-Share\rustdesk-1.3.x-x86_64.exe" `
        -ConfigString "<EXPORTED_CONFIG_STRING>" `
        -PermanentPassword "StrongUnattendedPass!2026"
#>

[CmdletBinding()]
param(
    [Parameter(Mandatory = $false)]
    [string]$InstallerPath = "",

    [Parameter(Mandatory = $true)]
    [string]$ConfigString,

    [Parameter(Mandatory = $false)]
    [string]$PermanentPassword = "",

    [Parameter(Mandatory = $false)]
    [switch]$ForceInstall,

    [Parameter(Mandatory = $false)]
    [switch]$EnableDirectIPFirewall,

    [Parameter(Mandatory = $false)]
    [string]$LanSubnet = "LocalSubnet"
)

$ErrorActionPreference = "Stop"
$RustDeskExe = "C:\Program Files\RustDesk\rustdesk.exe"

# 1. Install RustDesk silently if needed
if (-not (Test-Path $RustDeskExe) -or $ForceInstall) {
    if ([string]::IsNullOrWhiteSpace($InstallerPath) -or -not (Test-Path $InstallerPath)) {
        throw "RustDesk is not installed yet. Provide a valid -InstallerPath to the RustDesk .exe installer."
    }

    Write-Host "[1/4] Installing RustDesk silently from $InstallerPath..." -ForegroundColor Cyan
    Start-Process -FilePath $InstallerPath -ArgumentList "--silent-install" -Wait -NoNewWindow

    # Wait for executable and RustDesk Windows service to finish registering
    $maxWait = 30
    $elapsed = 0
    while ((-not (Test-Path $RustDeskExe) -or -not (Get-Service -Name "RustDesk" -ErrorAction SilentlyContinue)) -and $elapsed -lt $maxWait) {
        Start-Sleep -Seconds 1
        $elapsed++
    }

    if (-not (Test-Path $RustDeskExe)) {
        throw "RustDesk executable not found at $RustDeskExe after silent install."
    }
    Start-Sleep -Seconds 3
} else {
    Write-Host "[1/4] RustDesk already installed at $RustDeskExe. Skipping install." -ForegroundColor Yellow
}

# 2. Apply self-hosted server configuration
Write-Host "[2/4] Applying self-hosted server config..." -ForegroundColor Cyan
& $RustDeskExe --config $ConfigString
Start-Sleep -Seconds 2

# 3. Optional permanent password for unattended remote from PC / Tablet
if (-not [string]::IsNullOrWhiteSpace($PermanentPassword)) {
    Write-Host "[3/4] Setting permanent unattended access password..." -ForegroundColor Cyan
    & $RustDeskExe --password $PermanentPassword
    Start-Sleep -Seconds 1
} else {
    Write-Host "[3/4] Skipping permanent password (not provided)." -ForegroundColor Yellow
}

# 4. Optional Windows Firewall rule for Direct IP fallback (TCP 21118)
if ($EnableDirectIPFirewall) {
    Write-Host "[4/4] Adding Windows Firewall rule for Direct IP (TCP 21118, RemoteAddress=$LanSubnet)..." -ForegroundColor Cyan
    $ruleName = "RustDesk Direct IP (LAN)"
    if (-not (Get-NetFirewallRule -DisplayName $ruleName -ErrorAction SilentlyContinue)) {
        New-NetFirewallRule `
            -DisplayName $ruleName `
            -Direction Inbound `
            -Protocol TCP `
            -LocalPort 21118 `
            -RemoteAddress $LanSubnet `
            -Action Allow `
            -Profile Domain,Private | Out-Null
    }
} else {
    Write-Host "[4/4] Skipping Direct IP firewall rule." -ForegroundColor Yellow
}

# Ensure RustDesk service is running
$svc = Get-Service -Name "RustDesk" -ErrorAction SilentlyContinue
if ($svc -and $svc.Status -ne "Running") {
    Start-Service -Name "RustDesk"
    Start-Sleep -Seconds 2
}

# Output inventory info
$hostname = $env:COMPUTERNAME
$ip = (Get-NetIPAddress -AddressFamily IPv4 -ErrorAction SilentlyContinue |
    Where-Object { $_.InterfaceAlias -notlike "*Loopback*" -and $_.IPAddress -notlike "169.254.*" } |
    Select-Object -First 1 -ExpandProperty IPAddress)
$rustdeskId = (& $RustDeskExe --get-id | Out-String).Trim()

Write-Host ""
Write-Host "==================================================" -ForegroundColor Green
Write-Host "RustDesk Client Configured Successfully" -ForegroundColor Green
Write-Host "==================================================" -ForegroundColor Green
Write-Host "Hostname    : $hostname"
Write-Host "IPv4        : $ip"
Write-Host "RustDesk ID : $(if ($rustdeskId) { $rustdeskId } else { '(Mo app RustDesk 1 lan de khoi tao ID)' })"
Write-Host "==================================================" -ForegroundColor Green
