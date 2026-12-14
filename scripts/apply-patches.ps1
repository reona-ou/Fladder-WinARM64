<#
.SYNOPSIS
    Applies overlay files and git patches onto an upstream DonutWare/Fladder checkout.
.DESCRIPTION
    1. Copies all files under overlay/ into UpstreamDir (preserving relative paths).
    2. Applies sorted *.patch files under patches/ with git apply --check before applying.
    3. On conflict, writes detailed diagnostics (and optional ConflictLogPath) and exits non-zero.
#>
[CmdletBinding()]
param(
    [Parameter(Mandatory = $true)]
    [string]$UpstreamDir,

    [string]$RepoRoot = "",

    [string]$ConflictLogPath = "",

    [switch]$SkipOverlay,

    [switch]$SkipPatches
)

Set-StrictMode -Version Latest
$ErrorActionPreference = "Stop"

if ([string]::IsNullOrWhiteSpace($RepoRoot)) {
    $RepoRoot = (Resolve-Path (Join-Path $PSScriptRoot "..")).Path
}
else {
    $RepoRoot = (Resolve-Path $RepoRoot).Path
}

if (-not (Test-Path -LiteralPath $UpstreamDir -PathType Container)) {
    throw "Upstream directory not found: $UpstreamDir"
}
$UpstreamDir = (Resolve-Path $UpstreamDir).Path

function Write-ConflictLog {
    param([string]$Message)
    Write-Error $Message
    if (-not [string]::IsNullOrWhiteSpace($ConflictLogPath)) {
        $parent = Split-Path -Parent $ConflictLogPath
        if ($parent -and -not (Test-Path -LiteralPath $parent)) {
            New-Item -ItemType Directory -Path $parent -Force | Out-Null
        }
        Set-Content -LiteralPath $ConflictLogPath -Value $Message -Encoding UTF8
    }
}

# 1. Inject overlay files
if (-not $SkipOverlay) {
    $overlayRoot = Join-Path $RepoRoot "overlay"
    if (Test-Path -LiteralPath $overlayRoot -PathType Container) {
        $overlayFiles = @(Get-ChildItem -LiteralPath $overlayRoot -Recurse -File)
        Write-Host "[overlay] Injecting $($overlayFiles.Count) file(s) from $overlayRoot -> $UpstreamDir"
        foreach ($file in $overlayFiles) {
            $relPath = $file.FullName.Substring($overlayRoot.Length).TrimStart('\', '/')
            $destPath = Join-Path $UpstreamDir $relPath
            $destDir = Split-Path -Parent $destPath
            if (-not (Test-Path -LiteralPath $destDir)) {
                New-Item -ItemType Directory -Path $destDir -Force | Out-Null
            }
            Copy-Item -LiteralPath $file.FullName -Destination $destPath -Force
            Write-Host "  + $relPath"
        }
    }
    else {
        Write-Host "[overlay] Directory not found, skipping: $overlayRoot"
    }
}

# 2. Apply git patches
if (-not $SkipPatches) {
    $patchesRoot = Join-Path $RepoRoot "patches"
    if (Test-Path -LiteralPath $patchesRoot -PathType Container) {
        $patchFiles = @(Get-ChildItem -LiteralPath $patchesRoot -Filter "*.patch" -File | Sort-Object Name)
        Write-Host "[patches] Found $($patchFiles.Count) patch file(s) in $patchesRoot"

        foreach ($patch in $patchFiles) {
            $raw = Get-Content -LiteralPath $patch.FullName -Raw -Encoding UTF8
            if ([string]::IsNullOrWhiteSpace($raw) -or ($raw -notmatch '(?m)^(diff --git |---\s+\S+)')) {
                Write-Host "  [SKIP] $($patch.Name) (no diff hunks)"
                continue
            }

            Write-Host "  [CHECK] $($patch.Name)"
            $prevEap = $ErrorActionPreference
            $ErrorActionPreference = "Continue"
            $checkOutput = & git -C $UpstreamDir apply --check --verbose --whitespace=nowarn $patch.FullName 2>&1 | Out-String
            $checkExit = $LASTEXITCODE
            $ErrorActionPreference = $prevEap
            if ($checkExit -ne 0) {
                $ErrorActionPreference = "Continue"
                $statusOut = & git -C $UpstreamDir status --short 2>&1 | Out-String
                $ErrorActionPreference = $prevEap
                $diag = @"
Patch check failed for: $($patch.Name)
UpstreamDir: $UpstreamDir

--- git apply --check --verbose output ---
$checkOutput
--- git status --short ---
$statusOut
"@
                Write-ConflictLog -Message $diag
                exit 1
            }

            Write-Host "  [APPLY] $($patch.Name)"
            $ErrorActionPreference = "Continue"
            $applyOutput = & git -C $UpstreamDir apply --whitespace=nowarn $patch.FullName 2>&1 | Out-String
            $applyExit = $LASTEXITCODE
            $ErrorActionPreference = $prevEap
            if ($applyExit -ne 0) {
                Write-ConflictLog -Message "Failed to apply $($patch.Name):`n$applyOutput"
                exit 1
            }
        }
    }
    else {
        Write-Host "[patches] Directory not found, skipping: $patchesRoot"
    }
}

Write-Host "[done] Overlay and patches applied successfully."
