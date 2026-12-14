<#
.SYNOPSIS
    PE architecture gate: ensures every .exe and .dll in TargetDir is native Windows ARM64 (0xAA64).
#>
[CmdletBinding()]
param(
    [Parameter(Mandatory = $true)]
    [string]$TargetDir,

    [switch]$VerboseList
)

Set-StrictMode -Version Latest
$ErrorActionPreference = "Stop"

. (Join-Path $PSScriptRoot "lib\PeHeader.ps1")

if (-not (Test-Path -LiteralPath $TargetDir -PathType Container)) {
    throw "Target directory not found: $TargetDir"
}
$TargetDir = (Resolve-Path $TargetDir).Path

$binaries = @(Get-ChildItem -LiteralPath $TargetDir -Recurse -File | Where-Object {
    $_.Extension -in @(".exe", ".dll")
} | Sort-Object FullName)

if ($binaries.Count -eq 0) {
    throw "No .exe or .dll files found in $TargetDir"
}

$results = New-Object System.Collections.Generic.List[object]
$failures = New-Object System.Collections.Generic.List[object]

foreach ($bin in $binaries) {
    $pe = Get-PeMachineInfo -FilePath $bin.FullName
    $relPath = $bin.FullName.Substring($TargetDir.Length).TrimStart('\', '/')
    $entry = [PSCustomObject]@{
        File        = $relPath
        Arch        = $pe.Arch
        MachineCode = $pe.MachineCode
        Status      = if ($pe.IsArm64) { "PASS" } else { "FAIL" }
    }
    $results.Add($entry)
    if (-not $pe.IsArm64) {
        $failures.Add($entry)
    }
}

Write-Host "[verify-arm64] Scanned $($results.Count) PE binary file(s) in $TargetDir"
if ($VerboseList) {
    $results | Format-Table -AutoSize | Out-String | Write-Host
}

if ($failures.Count -gt 0) {
    Write-Host ""
    Write-Host "ERROR: Non-ARM64 binaries detected ($($failures.Count)):" -ForegroundColor Red
    $failures | Format-Table -AutoSize | Out-String | Write-Host
    exit 1
}

Write-Host "[verify-arm64] PASS: All $($results.Count) .exe/.dll file(s) are native ARM64 (0xAA64)."
