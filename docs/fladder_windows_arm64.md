# Fladder Windows ARM64 移植与内置更新实施方案（公开仓库 + GitHub Actions 版）

## 1. 项目背景与目标

**上游项目**：[DonutWare/Fladder](https://github.com/DonutWare/Fladder)（基于 Flutter 构建的跨平台 Jellyfin 客户端，采用 GPL-3.0 开源协议）。

**核心目标**：

1. **Windows ARM64 原生支持**：通过 GitHub Actions 公开仓库免费提供的 `windows-11-arm`（4 vCPU）托管运行器，原生编译 Fladder 及其所有桌面端原生依赖，产出纯 ARM64 可执行文件。
2. **补丁分离与自动同步**：采用“独立构建仓库（Wrapper Repo）+ 补丁/覆盖文件动态注入”模式，自动检测上游新版本、重新应用 ARM64 适配与更新器修改、重新编译并发布。
3. **客户端内置更新与无缝安装**：客户端内置检查更新、SHA256 校验与独立单文件更新器（`updater.exe`），支持免提权原子替换、失败自动回滚以及可选的“一键触发云端重编”。

---

## 2. 总体架构设计

采用**公开构建仓库（例如 `Fladder-WinARM64`）**，将上游源码与自定义改动彻底解耦，避免长期维护硬 Fork 带来的 Git 合并冲突。

```text
DonutWare/Fladder (上游仓库)
        │
        ▼ (定时检测 / 手动或客户端 API 触发)
[Job 1: ubuntu-slim] 比对上游最新 Tag 与本仓库 Release
        │ 发现新版本 / 强制触发
        ▼
[Job 2: windows-11-arm (4 vCPU 公开仓免费)]
  1. 拉取上游对应 Tag 源码 + 克隆对应版本 Flutter SDK（自动引导原生 ARM64 工具链）
  2. 执行 scripts/apply-patches.ps1 注入 overlay 文件与极简 patches
  3. 编译 Fladder (ARM64) + 独立轻量更新器 updater.exe (ARM64)
  4. 执行 scripts/verify-arm64.ps1 全量扫描 .exe/.dll 的 PE 架构头
  5. 打包便携版 ZIP + 生成 manifest.json 与 SHA256，直传 GitHub Releases
        │
        ▼
[Windows ARM64 客户端]
  读取 manifest.json 检查更新 → 下载 ZIP + 校验 SHA256
  → 拷贝并拉起 updater.exe → 主程序退出 → 原子替换 & 失败回滚 → 重启新版
```

---

## 3. 仓库目录结构规划

```text
Fladder-WinARM64/
├── .github/
│   └── workflows/
│       ├── check-upstream.yml       # 轻量定时检测上游新版本（ubuntu-slim）
│       └── build-win-arm64.yml      # Windows ARM64 原生编译与发版（windows-11-arm）
├── patches/
│   ├── 01-arm64-deps.patch          # 原生插件/CMake 的 ARM64 适配补丁
│   └── 02-updater-hook.patch        # 极简入口补丁（仅挂载设置页菜单与启动检查钩子）
├── overlay/                         # 以“新增文件覆盖”替代侵入式 diff，最大限度降低冲突
│   └── lib/
│       └── arm64_updater/           # 独立的版本检测、下载校验、云端触发与 UI 弹窗模块
├── updater/                         # 独立更新器源码（推荐 Rust 或 Go，编成原生 ARM64 单文件）
│   └── ...
├── scripts/
│   ├── apply-patches.ps1            # 注入 overlay 与 patches，冲突时输出完整上下文
│   ├── fix-arm64-dlls.ps1           # 校验并按需替换缺失/错配的 ARM64 原生 DLL
│   └── verify-arm64.ps1             # PE 头扫描门禁：强制拦截任何混入的 x64 二进制
└── README.md
```

> **抗冲突设计原则**：内置更新器的业务逻辑与 UI 全部放在 `overlay/lib/arm64_updater/` 中，通过文件拷贝注入；`02-updater-hook.patch` 仅改动上游 2–3 行入口代码。上游常规迭代几乎不会引发补丁冲突。

---

## 4. 核心模块详细设计

### 4.1 低消耗上游检测（`check-upstream.yml`）

* **运行环境**：`ubuntu-slim`（启动快、不占用 Windows 资源）。
* **触发方式**：定时任务（每 6–12 小时执行一次）+ `workflow_dispatch` 手动触发。
* **核心逻辑**：
  1. 请求 `https://api.github.com/repos/DonutWare/Fladder/releases/latest` 获取上游最新 `tag_name`。
  2. 对比本仓库最新 Release Tag；若上游有新版本，则通过 `gh workflow run build-win-arm64.yml -f upstream_ref=<tag>` 触发编译工作流。
* **防 60 天静默停用**：公开仓库若连续 60 天无 Git 提交，GitHub 会自动暂停 `schedule` 定时任务。可在发版时自动更新仓库内 `state.json` 并提交，或每月执行一次轻量心跳提交以保活。

### 4.2 Windows ARM64 云端原生编译（`build-win-arm64.yml`）

#### 1. Flutter SDK 安装（避坑要点）
由于官方 `releases_windows.json` 清单可能仍偏向提供 x64 压缩包，直接用常规 Action 在 `windows-11-arm` 上安装容易错拉 x64 SDK。建议直接按上游 `.fvmrc` / CI 配置中的版本号 `git clone` Flutter 源码，触发其原生引导下载 `dartsdk-windows-arm64` 与 `windows-arm64` Engine：

```powershell
$FlutterVer = "3.50.0" # 实际构建时从上游配置动态解析
git clone https://github.com/flutter/flutter.git --branch $FlutterVer --depth 1 C:\flutter
Add-Content $env:GITHUB_PATH "C:\flutter\bin"
flutter doctor -v
```

*使用 `actions/cache` 按 `$FlutterVer` 缓存 `C:\flutter` 和 `%LOCALAPPDATA%\Pub\Cache`，可将单次编译时间稳定控制在约 8–15 分钟。*

#### 2. Fladder 原生依赖 ARM64 专项排查清单

| 依赖类别 | 常见插件 | 适配与兜底策略 |
| :--- | :--- | :--- |
| **视频解码（FVP）** | `fvp` (`libmdk`) | 已具备 Windows ARM64 支持，通常可直接原生编译通过 |
| **视频解码（MediaKit）** | `media_kit` (`libmpv`) | 核验输出目录中的 `mpv-2.dll` 是否为 ARM64；若上游插件默认拉取了 x64 版，通过 `fix-arm64-dlls.ps1` 替换为社区编译的 ARM64 版 `mpv-2.dll`（或评估默认使用 `fvp`） |
| **系统媒体控制** | `smtc_windows` | 底层为 Rust，CI 中预装 `rustup target add aarch64-pc-windows-msvc` 原生编译；若遇上游兼容问题，可在 `01-arm64-deps.patch` 中条件禁用兜底 |
| **本地数据库** | `sqlite3` / `drift` | 确认打包进产物的 `sqlite3.dll` 为 ARM64 架构，否则由脚本替换 |
| **窗口与桌面插件** | `window_manager` 等 | 纯 C++/Win32 插件，在 `windows-11-arm` 下随 CMake/MSVC 自动编译为 ARM64 |

#### 3. 全量 PE 架构门禁（`scripts/verify-arm64.ps1`）
在打包前，强制扫描 `build\windows\arm64\runner\Release\` 下所有 `.exe` 和 `.dll`，解析 PE 文件头的 `Machine` 字段：
* **`0xAA64`**（`IMAGE_FILE_MACHINE_ARM64`）：校验通过。
* **`0x8664`**（AMD64）或 **`0x014C`**（x86）：立即报错终止发布，打印出架构错配的具体文件名，杜绝发布运行期崩溃的半成品包。

#### 4. 发布产物与 `manifest.json` 规范
编译通过后，在同 Job 内直接通过 `gh release create` 发布至 GitHub Releases（不长期占用 Actions Artifacts 配额）：
* `Fladder-<version>-windows-arm64-portable.zip`（包含 `fladder.exe`、全部 ARM64 DLL、`data/` 以及同级目录的 `updater.exe`）
* `manifest.json`（供客户端直链读取）：

```json
{
  "version": "0.12.1+arm64.1",
  "upstream_tag": "v0.12.1",
  "published_at": "2026-12-14T08:00:00Z",
  "asset_name": "Fladder-0.12.1-windows-arm64-portable.zip",
  "download_url": "https://github.com/<you>/Fladder-WinARM64/releases/download/v0.12.1-arm64.1/Fladder-0.12.1-windows-arm64-portable.zip",
  "sha256": "<64位十六进制哈希>",
  "changelog": "..."
}
```

### 4.3 客户端内置更新与安装机制

#### 1. 免提权部署路径
推荐将客户端部署在用户目录 `%LOCALAPPDATA%\Fladder\`（便携目录，可提供首次运行创建开始菜单/桌面快捷方式），而非 `C:\Program Files\`：
* 更新替换文件时无需触发 UAC 管理员弹窗。
* 用户配置与登录态保存在 `%APPDATA%` 独立目录中，覆盖程序目录不丢失任何数据。

#### 2. 客户端 Dart 端更新流程（`overlay/lib/arm64_updater/`）
1. **检查更新**：通过直链 `https://github.com/<you>/Fladder-WinARM64/releases/latest/download/manifest.json` 获取最新版本信息（走直链跳转可规避 GitHub API 未鉴权每小时 60 次的限流）。
2. **可选：客户端一键触发云端重编**：
   * 在设置页提供可选的 Fine-grained PAT 输入框（仅需授予该仓库 `Actions: Read and write` 权限，本地安全存储）。
   * 填写后解锁**“强制云端重编最新上游”**按钮：点击即调用 GitHub API 触发 `build-win-arm64.yml` 并轮询构建状态，构建完成后自动进入下载安装流程。不填 PAT 则默认跟随定时发版自动更新。
3. **下载与校验**：流式下载 ZIP 到 `%TEMP%\FladderUpdate\package.zip`，展示实时进度条，完成后严格比对 SHA256。
4. **交接与自更新**：先将当前目录的 `updater.exe` 拷贝一份到 `%TEMP%\FladderUpdate\updater_run.exe` 再以分离进程启动（传入应用目录、ZIP 路径、主程序 PID），随后主程序调用 `exit(0)` 退出。*通过拷贝到临时目录运行，连 `updater.exe` 自身也能在本次更新中被无缝替换。*

#### 3. 独立更新器（`updater.exe`，原生 ARM64 单文件）
推荐使用 **Rust** 或 **Go** 编写，在 CI 中编译为原生 Windows ARM64 单文件（体积约 1–3 MB，无外部依赖、无黑框闪烁）：
1. **等待进程释放**：等待传入的主程序 PID 完全退出（超时 15 秒），确保所有 `.exe` 和 `.dll` 文件句柄已释放。
2. **暂存区解压**：将 `package.zip` 解压到 `<AppDir>\.update_staging\`，校验核心文件（`fladder.exe`、`flutter_windows.dll`）完整性。
3. **原子切换与失败回滚**：
   * 将旧版文件移至 `<AppDir>\.update_backup\`；
   * 将 `.update_staging\` 内容移入 `<AppDir>\`；
   * 若任意步骤失败（如被杀软占用），立即将 `.update_backup\` 原样移回并弹窗报错，确保应用不会损坏。
4. **重启与清理**：启动新版 `fladder.exe --updated` 提示更新成功，随后清理临时目录与旧备份。

---

## 5. 额度保障与运维安全阀

* **免费额度保障**：公开仓库使用标准 `runs-on: windows-11-arm` 托管运行器，计算时长**免费且不限额**；切勿误选收费的 Larger Runners。
* **防卡死超时**：编译 Job 显式配置 `timeout-minutes: 45` 与 `concurrency`（防止重复触发多个并发编译任务）。
* **补丁冲突自动告警**：当 `apply-patches.ps1` 因上游大改发生冲突失败时，工作流自动调用 `gh issue create` 在仓库中创建带冲突日志的 Issue 通知维护者，不影响现有可用 Release。

---

## 6. 分阶段实施路线图

| 阶段 | 核心任务 | 验收标准 |
| :--- | :--- | :--- |
| **Phase 1：跑通裸编与真机验证** | 创建公开仓库，编写 `build-win-arm64.yml`、`fix-arm64-dlls.ps1`、`verify-arm64.ps1`，先不集成更新器 | CI 绿灯产出便携包；`verify-arm64.ps1` 确认全部 `.exe/.dll` 为 `0xAA64`；ARM64 设备可正常启动并播放 Jellyfin 视频 |
| **Phase 2：内置更新闭环** | 开发 `updater.exe`、`overlay/lib/arm64_updater/` 与极简 `02-updater-hook.patch` | 客户端可检测测试 Release、校验 SHA256、无缝替换并重启到新版（含中断回滚验证） |
| **Phase 3：全自动运维与增强** | 上线 `check-upstream.yml`、补丁冲突自动建 Issue，按需接入 PAT 触发云端重编 | 上游发版后全自动出包；支持零配置自动更新与 PAT 按需触发重编 |

---

## 7. 潜在风险与应对

1. **上游重构导致补丁冲突**：通过“Overlay 新增文件 + 极简 Hook 补丁”将侵入点压到最低，并依靠 CI 失败自动建 Issue 及时介入。
2. **Windows Defender 误报**：未签名的自编译 `.exe` 偶尔可能触发 SmartScreen 或 Defender 提醒；个人自用可将 `%LOCALAPPDATA%\Fladder\` 加入排除项，公开分发可后续接入开源代码签名服务（如 SignPath）。
3. **ARM64 硬件解码兼容性**：Phase 1 跑通后需在真机实测 `fvp` / `libmpv` 在骁龙（Snapdragon X 等）设备上的 D3D11 硬件解码表现，按实测结果决定默认播放后端。
