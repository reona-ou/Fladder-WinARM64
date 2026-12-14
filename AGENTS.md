# AGENTS.md

> 本文件遵循通用开发项目模板，仅包含项目级规范与协作契约；全局插件（`agy-fast`、`rtk`、`modelscope-qwen`、`agy-sync-dashboard`）规则由 `~/.gemini/config/plugins/` 自动注入。

---

## 1. 项目概览

- **项目名称 / 用途**：`Fladder-WinARM64`（`fladder_woa`）— 基于 `DonutWare/Fladder` 的独立构建包装仓库（Wrapper Repo），用于通过 GitHub Actions `windows-11-arm` 原生编译 Windows ARM64 版 Fladder，并提供补丁/Overlay 自动同步、PE 架构门禁、原生 Rust 单文件更新器 `updater.exe` 与客户端内置更新闭环。
- **技术栈与运行时**：
  - CI/CD：GitHub Actions（`ubuntu-slim` 上游检测 + `windows-11-arm` 原生编译发布）
  - 客户端与适配：Flutter（跟随上游 `.fvmrc`，当前 `3.50.1`）/ Dart（Overlay + 极简 Patch）
  - 独立更新器：Rust（`updater/`，目标 `aarch64-pc-windows-msvc`）
  - 自动化脚本：PowerShell（`scripts/*.ps1`）
- **常用命令**：
  - 注入 Overlay 与 Patch：`pwsh -File scripts/apply-patches.ps1 -UpstreamDir <path>`
  - 修复/核验 ARM64 原生 DLL：`pwsh -File scripts/fix-arm64-dlls.ps1 -ReleaseDir <path>`
  - 全量 PE 架构门禁：`pwsh -File scripts/verify-arm64.ps1 -TargetDir <path>`
  - 构建独立更新器（ARM64）：`cargo build --manifest-path updater/Cargo.toml --release --target aarch64-pc-windows-msvc`
  - 更新器单元测试：`cargo test --manifest-path updater/Cargo.toml`
- **关键目录**：
  - `.github/workflows/`：上游定时检测与 Windows ARM64 编译发版工作流
  - `patches/`：极简非侵入补丁（CMake/依赖适配、入口 Hook）
  - `overlay/`：按上游相对路径注入的新增 Dart 模块（`lib/arm64_updater/` 等）
  - `updater/`：Rust 独立单文件更新器源码
  - `scripts/`：补丁应用、ARM64 DLL 校验替换、PE 头门禁脚本
  - `docs/`：设计方案与架构说明
  - `tmp/`：临时草稿、子代理输出（已加入 `.gitignore`）

---

## 2. 开发与协作硬性规则

1. **改前可回滚**：修改关键配置或跨文件大改前，保持 Git 工作区干净或做本地备份（`*.bak-YYYYMMDD-HHMMSS`）；交付时写清「改了什么 / 如何回滚 / 验证结果」。
2. **严禁明文密钥**：不在源码、文档、报告、日志或提交中写入真实 API Key、Token、密码或内网凭据；统一使用环境变量、GitHub Secrets 或被 `.gitignore` 忽略的本地配置。
3. **高风险操作先确认**：涉及删库/迁移、批量删文件、强推 Git、改系统/服务级配置时，先列出「待执行操作与影响范围」，获确认后再执行。
4. **实跑验证再汇报**：仅在最终编辑后亲眼运行并看到通过输出后，才报告测试/构建通过；引用的文件路径、符号名与行号须与当前文件实况一致。
5. **复杂排障报告结构（按需）**：`现象 → 根因（附 文件:行 证据）→ 已实施 → 待执行 → 验证`。

---

## 3. 插件 / MCP / Skill 工具协作契约

| 组件 | 提供的能力 | 使用要点 |
| :--- | :--- | :--- |
| **`agy-fast`** | MCP `fast`（`batch_search`、`apply_edits`、`read_slices`、`quick_outline`、`run_checks`）+ `SessionStart` 快照 | 多查询合并 `batch_search`，多处/跨文件编辑用 `apply_edits`，并发短命令用 `run_checks`；1–2 个已知范围小读直接用内置 `read_file` |
| **`rtk`** | `PreToolUse` (`run_command`) 终端输出压缩 | 自动生效省 Token；仅当输出被过度裁剪（空输出/乱码/与退出码矛盾）时改用 `rtk bypass <cmd>` |
| **`modelscope-qwen`** | MCP `modelscope-qwen-subagent`（`ask_qwen_subagent`、`reset_qwen_session`）+ Skill `qwen-subagent` + `PreToolUse` 自动放行 | 读 `>=2` 文件、单文件 `>150` 行、跨目录梳理、`>100` 行日志、看图（`image_paths`）或生成 `>40` 行草稿时委派；调用时务必传入当前项目根目录到 `workspace_root`，优先用 `preload_files` 减少 API 轮次，长草稿落 `tmp/` 后局部回读，遇 429 冷却立即停用 |
| **`agy-sync-dashboard`** | Sidecar 用量/配额面板 + `Stop` 同步 Hook | 自动记录与同步多设备统计，无需 agent 主动调用 |
| **Antigravity 内置** | `swarm` + 内置 Skills（`agy-customizations`、`plugin`、`run-workflow`、`generative_ui`、`antigravity-guide` 等） | 涉及复杂工作流、插件管理或交互式可视化时按需读取对应内置 `SKILL.md` |

### 项目级扩展位（按需）
- 项目专属 Skill：`.agents/skills/<skill-name>/SKILL.md`
- 项目专属 Rule：`.agents/rules/*.md`
- 项目专属 Plugin：`.agents/plugins/<plugin-name>/`
