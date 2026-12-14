# Fladder-WinARM64

基于 [DonutWare/Fladder](https://github.com/DonutWare/Fladder)（GPL-3.0）的 **Windows ARM64 原生构建包装仓库（Wrapper Repo）**，通过 GitHub Actions `windows-11-arm` 免费托管运行器自动追踪上游发布、注入极简补丁与内置更新器，并产出经过全量 PE 头门禁（`0xAA64`）校验的便携包与自动更新清单。

---

## 目录结构

```text
.
├── .github/workflows/
│   ├── check-upstream.yml         # ubuntu-slim 每 6 小时检测上游新版本并保活调度
│   └── build-win-arm64.yml        # windows-11-arm 原生编译、PE 门禁、打包与发版
├── overlay/
│   └── lib/arm64_updater/         # 独立 Dart 内置更新、SHA256 校验、云端 PAT 触发与 UI
├── patches/
│   ├── 01-arm64-deps.patch        # ARM64 编译与插件适配补丁（MSVC 2026 宏与默认 libMDK）
│   └── 02-updater-hook.patch      # 极简入口 Hook（--updated 提示、设置页与关于页入口）
├── scripts/
│   ├── lib/PeHeader.ps1           # PE Machine 头解析共享模块
│   ├── apply-patches.ps1          # 注入 overlay 与 patches（冲突输出完整上下文）
│   ├── patch-pub-plugins.ps1      # flutter pub get 后修复插件 ARM64/CMake/cargokit 兼容性
│   ├── fix-arm64-dlls.ps1         # 审计并替换错配的非 ARM64 原生 DLL
│   └── verify-arm64.ps1           # 强制门禁：拦截非 0xAA64 的 .exe / .dll
├── updater/                       # Rust 单文件原生 ARM64 原子更新器（带失败自动回滚）
├── docs/fladder_windows_arm64.md  # 详细实施方案
└── state.json                     # 最近一次构建状态与定时任务保活记录
```

---

## 快速使用

### 1. 在 GitHub 上启用自动构建与发版

1. 将本仓库推送到你的公开 GitHub 仓库（确保仓库为 **Public**，以免费使用 `windows-11-arm` 运行器）。
2. 在 GitHub 仓库 **Actions** 页面启用 Workflows，并确保 **Settings → Actions → General → Workflow permissions** 勾选 **Read and write permissions**。
3. 如需首次立即编译，在 **Actions → Build Fladder Windows ARM64 → Run workflow** 手动触发（留空 `upstream_ref` 即构建最新上游 Release）。
4. 若第三方原生依赖（如 `mpv-2.dll` / `sqlite3.dll`）在构建时被检测到为 x64，可通过仓库 Variables 配置 `ARM64_MPV_DLL_URL` / `ARM64_SQLITE_DLL_URL`，或将 ARM64 DLL 放入 `third_party/arm64-dlls/`。

### 2. 客户端免提权部署与内置更新

- 将发布的 `Fladder-<version>-windows-arm64-portable.zip` 解压至用户可写目录（推荐 `%LOCALAPPDATA%\Fladder\`，无需管理员 UAC 提权即可自更新）。
- 客户端**设置 → 关于**中提供 **Windows ARM64 原生内置更新**：
  - 自动/手动通过 `releases/latest/download/manifest.json` 直链检测新版本（规避 GitHub API 未鉴权限流）；
  - 下载更新包后严格校验 SHA256，拷贝并拉起 `updater.exe` 等待主进程退出后原子替换，失败自动回滚；
  - 可选填写仅含本仓库 `Actions: Read and write` 权限的 Fine-grained PAT，解锁**一键触发云端重编最新上游**。

---

## 本地校验命令

```powershell
# 注入 overlay 与补丁（可指向本地检出的 DonutWare/Fladder）
powershell -File scripts/apply-patches.ps1 -UpstreamDir .\upstream

# 修复/审计并校验目标目录全部 .exe / .dll 为 ARM64 (0xAA64)
powershell -File scripts/fix-arm64-dlls.ps1 -ReleaseDir <ReleaseDir>
powershell -File scripts/verify-arm64.ps1 -TargetDir <ReleaseDir> -VerboseList

# 运行 Rust 更新器单元测试与 ARM64 编译
cargo test --manifest-path updater/Cargo.toml
cargo build --manifest-path updater/Cargo.toml --release --target aarch64-pc-windows-msvc
```
