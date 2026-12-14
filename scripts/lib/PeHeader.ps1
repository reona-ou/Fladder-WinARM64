# Shared PE header inspection helpers for Windows PowerShell 5.1 and PowerShell 7+

Set-StrictMode -Version Latest

function Get-PeMachineInfo {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory = $true)]
        [string]$FilePath
    )

    $stream = $null
    $reader = $null
    try {
        $stream = [System.IO.File]::Open($FilePath, [System.IO.FileMode]::Open, [System.IO.FileAccess]::Read, [System.IO.FileShare]::ReadWrite)
        if ($stream.Length -lt 64) {
            return [PSCustomObject]@{
                Path        = $FilePath
                IsValidPe   = $false
                MachineCode = $null
                Arch        = "INVALID_TOO_SMALL"
                IsArm64     = $false
            }
        }

        $reader = New-Object System.IO.BinaryReader($stream)
        $dosMagic = $reader.ReadUInt16()
        if ($dosMagic -ne 0x5A4D) {
            return [PSCustomObject]@{
                Path        = $FilePath
                IsValidPe   = $false
                MachineCode = $null
                Arch        = "NOT_MZ"
                IsArm64     = $false
            }
        }

        $stream.Seek(0x3C, [System.IO.SeekOrigin]::Begin) | Out-Null
        $peOffset = $reader.ReadUInt32()
        if ($peOffset + 6 -gt $stream.Length) {
            return [PSCustomObject]@{
                Path        = $FilePath
                IsValidPe   = $false
                MachineCode = $null
                Arch        = "INVALID_PE_OFFSET"
                IsArm64     = $false
            }
        }

        $stream.Seek($peOffset, [System.IO.SeekOrigin]::Begin) | Out-Null
        $peSignature = $reader.ReadUInt32()
        if ($peSignature -ne 0x00004550) {
            return [PSCustomObject]@{
                Path        = $FilePath
                IsValidPe   = $false
                MachineCode = $null
                Arch        = "NOT_PE"
                IsArm64     = $false
            }
        }

        $machine = $reader.ReadUInt16()
        $archName = switch ($machine) {
            0xAA64 { "ARM64" }
            0x8664 { "x64 (AMD64)" }
            0x014C { "x86 (i386)" }
            0xA641 { "ARM64EC" }
            0x01C4 { "ARMv7 (Thumb-2)" }
            default { ("UNKNOWN (0x{0:X4})" -f $machine) }
        }

        return [PSCustomObject]@{
            Path        = $FilePath
            IsValidPe   = $true
            MachineCode = ("0x{0:X4}" -f $machine)
            Arch        = $archName
            IsArm64     = ($machine -eq 0xAA64)
        }
    }
    finally {
        if ($null -ne $reader) { $reader.Dispose() }
        elseif ($null -ne $stream) { $stream.Dispose() }
    }
}
