<#
.SYNOPSIS
    Applies Windows ARM64 compatibility fixes to ephemeral Flutter plugin symlinks after `flutter pub get`.
.DESCRIPTION
    1. Patches cargokit's `resolve_symlinks.ps1` to use `Get-Item -Force` so hidden directories (e.g., `AppData`) resolve.
    2. Patches `media_kit_libs_windows_video` to fix missing `POST_BUILD` in tar fallback and skip x64-only `ANGLE.7z` on non-x64 Windows.
    3. Patches `media_kit_video` to compile with `MEDIA_KIT_DISABLE_ANGLE=1` on non-x64 Windows (falling back cleanly to ARM64 libmpv software rendering while fvp/libmdk provides D3D11 hardware decode).
    4. Patches `fvp` (`lib/src/callbacks.cpp`) so `MdkSetKey` cannot be tail-call optimized by MSVC, ensuring `mdk.dll` recognizes `fvp.dll` as the caller module instead of showing the license QR watermark.
#>
[CmdletBinding()]
param(
    [Parameter(Mandatory = $true)]
    [string]$UpstreamDir
)

Set-StrictMode -Version Latest
$ErrorActionPreference = "Stop"

$symlinksRoot = Join-Path $UpstreamDir "windows\flutter\ephemeral\.plugin_symlinks"
if (-not (Test-Path -LiteralPath $symlinksRoot -PathType Container)) {
    throw "Plugin symlinks directory not found (run flutter pub get first): $symlinksRoot"
}

# 1. Fix cargokit resolve_symlinks.ps1 hidden directory issue (e.g. C:\Users\...\AppData)
# Note: Windows PowerShell 5.1 Get-ChildItem -Recurse does not traverse directory symlinks, so iterate top-level plugin folders explicitly.
$pluginDirs = @(Get-ChildItem -LiteralPath $symlinksRoot)
foreach ($pluginDir in $pluginDirs) {
    $resolveScript = Join-Path $pluginDir.FullName "cargokit\cmake\resolve_symlinks.ps1"
    if (Test-Path -LiteralPath $resolveScript -PathType Leaf) {
        $raw = Get-Content -LiteralPath $resolveScript -Raw -Encoding UTF8
        if ($raw -match 'Get-Item \$realPath\b' -and $raw -notmatch 'Get-Item -Force \$realPath\b') {
            $updated = $raw -replace 'Get-Item \$realPath\b', 'Get-Item -Force $realPath'
            Set-Content -LiteralPath $resolveScript -Value $updated -Encoding UTF8 -NoNewline
            Write-Host "[patch-pub-plugins] Patched Get-Item -Force in $resolveScript"
        }
    }
}

# 2. Patch media_kit_libs_windows_video CMakeLists.txt
$mkLibsCmake = Join-Path $symlinksRoot "media_kit_libs_windows_video\windows\CMakeLists.txt"
if (Test-Path -LiteralPath $mkLibsCmake -PathType Leaf) {
    $raw = Get-Content -LiteralPath $mkLibsCmake -Raw -Encoding UTF8
    if ($raw -notmatch 'FLADDER_ARM64_NO_X64_ANGLE') {
        # Fix missing POST_BUILD in tar fallback for ANGLE extraction
        $raw = $raw -replace '(add_custom_command\(\s*TARGET "\$\{PROJECT_NAME\}_ANGLE_EXTRACT"\s*)(COMMAND "\$\{CMAKE_COMMAND\}")', "`$1POST_BUILD`r`n      `$2"

        # Wrap ONLY ANGLE download/extract (lines 128-169) and bundled DLL list (lines 205-215) so ANGLE is skipped on non-x64 Windows.
        $angleAnchor = '# ANGLE archive containing the pre-built shared libraries & headers.'
        $pluginAnchor = 'set(PLUGIN_NAME "media_kit_libs_windows_video_plugin")'
        if ($raw -match [Regex]::Escape($angleAnchor) -and $raw -match [Regex]::Escape($pluginAnchor)) {
            $raw = $raw -replace [Regex]::Escape($angleAnchor), @"
# FLADDER_ARM64_NO_X64_ANGLE: ANGLE.7z upstream contains x64 binaries only.
if(`${FLUTTER_TARGET_PLATFORM} STREQUAL "windows-x64")
$angleAnchor
"@
            $raw = $raw -replace [Regex]::Escape($pluginAnchor), @"
endif()

$pluginAnchor
"@
            $raw = $raw -replace '(set\(\s*media_kit_libs_windows_video_bundled_libraries\s*"\$\{LIBMPV_SRC\}/libmpv-2\.dll"\s*"\$\{ANGLE_SRC\}/d3dcompiler_47\.dll"[\s\S]*?PARENT_SCOPE\s*\))', @"
if(`${FLUTTER_TARGET_PLATFORM} STREQUAL "windows-x64")
`$1
else()
  set(
    media_kit_libs_windows_video_bundled_libraries
    "`${LIBMPV_SRC}/libmpv-2.dll"
    PARENT_SCOPE
  )
endif()
"@
            Set-Content -LiteralPath $mkLibsCmake -Value $raw -Encoding UTF8 -NoNewline
            Write-Host "[patch-pub-plugins] Patched media_kit_libs_windows_video/windows/CMakeLists.txt for ARM64"
        }
    }
}

# 3. Patch media_kit_video to compile cleanly without x64 ANGLE on Windows ARM64
$mkVideoDir = Join-Path $symlinksRoot "media_kit_video\windows"
if (Test-Path -LiteralPath $mkVideoDir -PathType Container) {
    $mkVideoCmake = Join-Path $mkVideoDir "CMakeLists.txt"
    $rawCmake = Get-Content -LiteralPath $mkVideoCmake -Raw -Encoding UTF8
    if ($rawCmake -notmatch 'MEDIA_KIT_DISABLE_ANGLE') {
        $rawCmake = $rawCmake -replace 'include_directories\(\s*"\$\{LIBMPV_SRC\}/include"\s*"\$\{ANGLE_SRC\}/include"\s*\)', @'
if(${FLUTTER_TARGET_PLATFORM} STREQUAL "windows-x64")
    include_directories(
      "${LIBMPV_SRC}/include"
      "${ANGLE_SRC}/include"
    )
  else()
    include_directories(
      "${LIBMPV_SRC}/include"
    )
    add_compile_definitions(MEDIA_KIT_DISABLE_ANGLE=1)
  endif()
'@
        $rawCmake = $rawCmake -replace 'target_link_libraries\(\s*\$\{PLUGIN_NAME\} PRIVATE\s*flutter\s*flutter_wrapper_plugin\s*# Link to libmpv & ANGLE\.\s*"\$\{LIBMPV_SRC\}/libmpv\.dll\.a"\s*"\$\{ANGLE_SRC\}/lib/libEGL\.dll\.lib"\s*"\$\{ANGLE_SRC\}/lib/libGLESv2\.dll\.lib"\s*\)', @'
if(${FLUTTER_TARGET_PLATFORM} STREQUAL "windows-x64")
    target_link_libraries(
      ${PLUGIN_NAME} PRIVATE
      flutter
      flutter_wrapper_plugin
      "${LIBMPV_SRC}/libmpv.dll.a"
      "${ANGLE_SRC}/lib/libEGL.dll.lib"
      "${ANGLE_SRC}/lib/libGLESv2.dll.lib"
    )
  else()
    target_link_libraries(
      ${PLUGIN_NAME} PRIVATE
      flutter
      flutter_wrapper_plugin
      "${LIBMPV_SRC}/libmpv.dll.a"
    )
  endif()
'@
        Set-Content -LiteralPath $mkVideoCmake -Value $rawCmake -Encoding UTF8 -NoNewline
        Write-Host "[patch-pub-plugins] Patched media_kit_video/windows/CMakeLists.txt for ARM64"
    }

    $angleHeader = Join-Path $mkVideoDir "angle_surface_manager.h"
    $rawH = Get-Content -LiteralPath $angleHeader -Raw -Encoding UTF8
    if ($rawH -notmatch 'MEDIA_KIT_DISABLE_ANGLE') {
        $stubHeader = @'
#ifndef ANGLE_SURFACE_MANAGER_H_
#define ANGLE_SURFACE_MANAGER_H_

#ifdef MEDIA_KIT_DISABLE_ANGLE

#include <Windows.h>
#include <cstdint>
#include <functional>

class ANGLESurfaceManager {
 public:
  const int32_t width() const { return width_; }
  const int32_t height() const { return height_; }
  const HANDLE handle() const { return handle_; }

  ANGLESurfaceManager(int32_t width, int32_t height);
  ~ANGLESurfaceManager();

  void SetSize(int32_t width, int32_t height);
  void Draw(std::function<void()> callback);
  void Read();
  void MakeCurrent(bool value);

 private:
  int32_t width_ = 1;
  int32_t height_ = 1;
  HANDLE handle_ = nullptr;
};

#else

'@
        $rawH = $rawH -replace '#ifndef ANGLE_SURFACE_MANAGER_H_\s*#define ANGLE_SURFACE_MANAGER_H_', $stubHeader
        $rawH = $rawH -replace '#endif\s*// ANGLE_SURFACE_MANAGER_H_\s*$', "#endif`r`n`r`n#endif  // ANGLE_SURFACE_MANAGER_H_`r`n"
        Set-Content -LiteralPath $angleHeader -Value $rawH -Encoding UTF8 -NoNewline
        Write-Host "[patch-pub-plugins] Patched angle_surface_manager.h"
    }

    $angleCc = Join-Path $mkVideoDir "angle_surface_manager.cc"
    $rawCc = Get-Content -LiteralPath $angleCc -Raw -Encoding UTF8
    if ($rawCc -notmatch 'MEDIA_KIT_DISABLE_ANGLE') {
        $stubCc = @'
#include "angle_surface_manager.h"

#ifdef MEDIA_KIT_DISABLE_ANGLE

ANGLESurfaceManager::ANGLESurfaceManager(int32_t width, int32_t height)
    : width_(width), height_(height) {}
ANGLESurfaceManager::~ANGLESurfaceManager() = default;
void ANGLESurfaceManager::SetSize(int32_t width, int32_t height) {
  width_ = width;
  height_ = height;
}
void ANGLESurfaceManager::Draw(std::function<void()> callback) {}
void ANGLESurfaceManager::Read() {}
void ANGLESurfaceManager::MakeCurrent(bool value) {}

#else

'@
        $rawCc = $rawCc -replace '#include "angle_surface_manager\.h"', $stubCc
        $rawCc = $rawCc + "`r`n#endif  // MEDIA_KIT_DISABLE_ANGLE`r`n"
        Set-Content -LiteralPath $angleCc -Value $rawCc -Encoding UTF8 -NoNewline
        Write-Host "[patch-pub-plugins] Patched angle_surface_manager.cc"
    }

    $videoOutputCc = Join-Path $mkVideoDir "video_output.cc"
    $rawVo = Get-Content -LiteralPath $videoOutputCc -Raw -Encoding UTF8
    if ($rawVo -notmatch 'MEDIA_KIT_DISABLE_ANGLE') {
        $rawVo = $rawVo -replace '(\s*// Attempt to use H/W rendering\.\s*if \(configuration\.enable_hardware_acceleration\) \{)', "`r`n#ifndef MEDIA_KIT_DISABLE_ANGLE`$1"
        $rawVo = $rawVo -replace '(\s*if \(!is_hardware_acceleration_enabled\) \{)', "`r`n#endif  // MEDIA_KIT_DISABLE_ANGLE`$1"
        Set-Content -LiteralPath $videoOutputCc -Value $rawVo -Encoding UTF8 -NoNewline
        Write-Host "[patch-pub-plugins] Patched video_output.cc"
    }
}

# 4. Patch fvp MdkSetKey to disable MSVC tail-call optimization so mdk.dll detects fvp.dll as caller module
$fvpCallbacks = Join-Path $symlinksRoot "fvp\lib\src\callbacks.cpp"
if (Test-Path -LiteralPath $fvpCallbacks -PathType Leaf) {
    $rawFvp = Get-Content -LiteralPath $fvpCallbacks -Raw -Encoding UTF8
    if ($rawFvp -notmatch 'FLADDER_NO_TAIL_CALL') {
        $pattern = '(void\s+MdkSetKey\s*\(\s*const\s+char\*\s+key\s*\)\s*\{\s*if\s*\(\s*!key\s*\)\s*return;\s*mdk::SetGlobalOption\("MDK_KEY",\s*key\);\s*\})'
        $replacement = @'
void MdkSetKey(const char* key)
{
    if (!key)
        return;
    // FLADDER_NO_TAIL_CALL: prevent MSVC Release tail-call (br) so _ReturnAddress() stays inside fvp.dll
    static volatile int noTailCall = 0;
    mdk::SetGlobalOption("MDK_KEY", key);
    noTailCall = 1;
    (void)noTailCall;
}
'@
        if ($rawFvp -match $pattern) {
            $rawFvp = $rawFvp -replace $pattern, $replacement
            Set-Content -LiteralPath $fvpCallbacks -Value $rawFvp -Encoding UTF8 -NoNewline
            Write-Host "[patch-pub-plugins] Patched fvp/lib/src/callbacks.cpp (MdkSetKey no-tail-call)"
        }
        else {
            Write-Warning "[patch-pub-plugins] Could not find MdkSetKey pattern in $fvpCallbacks"
        }
    }
}
