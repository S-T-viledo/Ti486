# JTAG SRAM only. Only use after guest shutdown or at cold boot.
param(
    [Parameter(Mandatory)][ValidateSet('freedos','linux','win95')][string]$System,
    [string]$Efinity = 'C:\Efinity\2026.1',
    [switch]$ResetHost,
    [string]$StLink = 'C:\Program Files (x86)\STMicroelectronics\STM32 ST-LINK Utility\ST-LINK Utility\ST-LINK_CLI.exe',
    [ValidatePattern('^[0-9a-fA-F]+$')][string]$ProbeSerial,
    [switch]$CheckOnly
)
$ErrorActionPreference = 'Stop'
$System = $System.ToLowerInvariant()
$release = Join-Path $PSScriptRoot '..\artifacts'
$manifest = Get-Content -LiteralPath (Join-Path $release 'SHA256SUMS')
foreach ($name in "bitstreams/$System.bit","firmware/$System.bin") {
    $file = Join-Path $release $name
    $hash = (Get-FileHash -LiteralPath $file -Algorithm SHA256).Hash
    if ($manifest -notcontains "$hash  $name") { throw "SHA-256 mismatch: $name" }
    Write-Host "Verified $name"
}
if ($CheckOnly) { return }
$pgm = Join-Path $Efinity 'pgm\bin\ftdi_pgm.bat'
$bit = (Resolve-Path -LiteralPath (Join-Path $release "bitstreams/$System.bit")).Path
if (!(Test-Path -LiteralPath $pgm)) { throw "Missing Efinity programmer: $pgm" }
if ($ResetHost -and !(Test-Path -LiteralPath $StLink)) { throw "Missing ST-Link utility: $StLink" }
$verified = $false
foreach ($hz in @(3000000,1000000,3000000)) {
    $log = & $pgm -m jtag -b 'Generic Board Profile Using FT4232H' --jtag_clock_freq $hz $bit 2>&1
    $log | ForEach-Object { Write-Host $_ }
    if ($LASTEXITCODE -eq 0 -and ($log -join ' ') -match 'efx_ti.*0x10660A79.*finished with JTAG programming') {
        $verified = $true
        break
    }
    Start-Sleep -Milliseconds 500
}
if (!$verified) { throw "JTAG verification failed. STM32 was left alone." }
if ($ResetHost) {
    $probe = @()
    if ($ProbeSerial) { $probe += "SN=$ProbeSerial" }
    & $StLink -c @probe SWD UR -Rst -Run
    if ($LASTEXITCODE) { throw 'STM32 reset failed' }
}
