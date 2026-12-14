<#
.SYNOPSIS
    Audits native DLLs in the Windows ARM64 release directory and replaces non-ARM64 DLLs when ARM64 replacements are available.
.DESCRIPTION
    Checks PE Machine headers for all *.dll files in ReleaseDir.
    If any DLL is not ARM64 (0xAA64), checks Arm64CacheDir or optional download URLs (parameters / env vars)
    for an ARM64 replacement, validates that the replacement is 0xAA64, and replaces the DLL in-place.
#>
[CmdletBinding()]
param(
    [Parameter(Mandatory = $true)]
    [string]$ReleaseDir,

    [string]$Arm64CacheDir = "",

    [string]$MpvArm64Url = $env:ARM64_MPV_DLL_URL,

    [string]$SqliteArm64Url = $env:ARM64_SQLITE_DLL_URL,

    [switch]$Strict
)

Set-StrictMode -Version Latest
$ErrorActionPreference = "Stop"

. (Join-Path $PSScriptRoot "lib\PeHeader.ps1")

if (-not (Test-Path -LiteralPath $ReleaseDir -PathType Container)) {
    throw "Release directory not found: $ReleaseDir"
}
$ReleaseDir = (Resolve-Path $ReleaseDir).Path

if ([string]::IsNullOrWhiteSpace($Arm64CacheDir)) {
    $Arm64CacheDir = Join-Path (Resolve-Path (Join-Path $PSScriptRoot "..")).Path "third_party\arm64-dlls"
}

function Install-Arm64DllFromUrl {
    param(
        [string]$DllName,
        [string]$Url,
        [string]$DestinationPath
    )

    if ([string]::IsNullOrWhiteSpace($Url)) {
        return $false
    }

    $tempRoot = Join-Path ([System.IO.Path]::GetTempPath()) ("fladder_arm64_dll_" + [Guid]::NewGuid().ToString("N"))
    New-Item -ItemType Directory -Path $tempRoot -Force | Out-Null
    try {
        $fileName = [System.IO.Path]::GetFileName(([Uri]$Url).AbsolutePath)
        if ([string]::IsNullOrWhiteSpace($fileName)) { $fileName = "$DllName.download" }
        $downloadPath = Join-Path $tempRoot $fileName

        Write-Host "  [DOWNLOAD] Fetching ARM64 replacement for $DllName from $Url"
        Invoke-WebRequest -Uri $Url -OutFile $downloadPath -UseBasicParsing

        $candidatePath = $null
        if ($downloadPath -match '\.zip$') {
            $extractDir = Join-Path $tempRoot "extracted"
            Expand-Archive -LiteralPath $downloadPath -DestinationPath $extractDir -Force
            $match = Get-ChildItem -LiteralPath $extractDir -Filter $DllName -Recurse -File | Select-Object -First 1
            if ($null -ne $match) {
                $candidatePath = $match.FullName
            }
        }
        else {
            $candidatePath = $downloadPath
        }

        if ($null -eq $candidatePath -or -not (Test-Path -LiteralPath $candidatePath)) {
            Write-Warning "  [WARN] Downloaded package did not contain $DllName"
            return $false
        }

        $info = Get-PeMachineInfo -FilePath $candidatePath
        if (-not $info.IsArm64) {
            Write-Warning "  [WARN] Replacement for $DllName is not ARM64 ($($info.Arch), $($info.MachineCode))"
            return $false
        }

        Copy-Item -LiteralPath $candidatePath -Destination $DestinationPath -Force
        Write-Host "  [FIXED] Replaced $DllName with verified ARM64 binary ($($info.MachineCode))"
        return $true
    }
    finally {
        Remove-Item -LiteralPath $tempRoot -Recurse -Force -ErrorAction SilentlyContinue
    }
}

$dllFiles = @(Get-ChildItem -LiteralPath $ReleaseDir -Filter "*.dll" -Recurse -File)
Write-Host "[fix-arm64-dlls] Auditing $($dllFiles.Count) DLL(s) in $ReleaseDir"

$unresolved = New-Object System.Collections.Generic.List[object]

foreach ($dll in $dllFiles) {
    $pe = Get-PeMachineInfo -FilePath $dll.FullName
    if ($pe.IsArm64) {
        continue
    }

    $relPath = $dll.FullName.Substring($ReleaseDir.Length).TrimStart('\', '/')
    Write-Warning "[MISMATCH] $relPath is $($pe.Arch) ($($pe.MachineCode)), expected ARM64 (0xAA64)"

    $replaced = $false

    # 1. Local cache directory override
    if (Test-Path -LiteralPath $Arm64CacheDir -PathType Container) {
        $cached = Join-Path $Arm64CacheDir $dll.Name
        if (Test-Path -LiteralPath $cached -PathType Leaf) {
            $cachedPe = Get-PeMachineInfo -FilePath $cached
            if ($cachedPe.IsArm64) {
                Copy-Item -LiteralPath $cached -Destination $dll.FullName -Force
                Write-Host "  [FIXED] Replaced $relPath from local cache ($cached)"
                $replaced = $true
            }
            else {
                Write-Warning "  [WARN] Cached file $cached is also not ARM64 ($($cachedPe.Arch))"
            }
        }
    }

    # 2. Configured remote fallback URLs for known problematic third-party DLLs
    if (-not $replaced) {
        if ($dll.Name -imatch '^(lib)?mpv-2\.dll$') {
            $replaced = Install-Arm64DllFromUrl -DllName $dll.Name -Url $MpvArm64Url -DestinationPath $dll.FullName
        }
        elseif ($dll.Name -ieq 'sqlite3.dll') {
            $replaced = Install-Arm64DllFromUrl -DllName $dll.Name -Url $SqliteArm64Url -DestinationPath $dll.FullName
        }
    }

    if (-not $replaced) {
        $unresolved.Add([PSCustomObject]@{
            File        = $relPath
            Arch        = $pe.Arch
            MachineCode = $pe.MachineCode
        })
    }
}

if ($unresolved.Count -eq 0) {
    Write-Host "[fix-arm64-dlls] All DLLs are ARM64 (0xAA64)."
}
else {
    Write-Warning "[fix-arm64-dlls] $($unresolved.Count) non-ARM64 DLL(s) remain unresolved:"
    $unresolved | Format-Table -AutoSize | Out-String | Write-Host
    Write-Host "Provide ARM64 replacements in '$Arm64CacheDir' or set ARM64_MPV_DLL_URL / ARM64_SQLITE_DLL_URL."
    if ($Strict) {
        exit 1
    }
}
