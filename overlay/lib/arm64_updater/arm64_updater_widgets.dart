import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:material_ui/material_ui.dart';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:iconsax_plus/iconsax_plus.dart';
import 'package:url_launcher/url_launcher.dart' as launcher;

import 'package:fladder/arm64_updater/arm64_updater_config.dart';
import 'package:fladder/arm64_updater/arm64_updater_provider.dart';
import 'package:fladder/screens/settings/settings_list_tile.dart';

String _formatBytes(int bytes) {
  if (bytes <= 0) return '0 B';
  const mb = 1024 * 1024;
  if (bytes >= mb) {
    return '${(bytes / mb).toStringAsFixed(1)} MB';
  }
  return '${(bytes / 1024).toStringAsFixed(0)} KB';
}

/// Wraps the root application widget in `main.dart` to:
/// 1. Run startup cleanup and background update check on Windows.
/// 2. Display a non-blocking toast banner when launched with `--updated` or when a new ARM64 build is ready.
class Arm64UpdaterBootstrapOverlay extends ConsumerStatefulWidget {
  const Arm64UpdaterBootstrapOverlay({
    required this.child,
    super.key,
  });

  final Widget child;

  @override
  ConsumerState<Arm64UpdaterBootstrapOverlay> createState() =>
      _Arm64UpdaterBootstrapOverlayState();
}

class _Arm64UpdaterBootstrapOverlayState
    extends ConsumerState<Arm64UpdaterBootstrapOverlay> {
  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted) return;
      ref.read(arm64UpdaterProvider.notifier).checkOnStartup();
    });
  }

  @override
  Widget build(BuildContext context) {
    if (kIsWeb || !Platform.isWindows) {
      return widget.child;
    }

    final postUpdate = ref.watch(arm64PostUpdateProvider);
    final updaterState = ref.watch(arm64UpdaterProvider);
    final notifier = ref.read(arm64UpdaterProvider.notifier);

    final showPostUpdate = postUpdate && !updaterState.postUpdateBannerDismissed;
    final showNewUpdate = !showPostUpdate &&
        updaterState.hasUpdate &&
        updaterState.latestManifest != null &&
        !updaterState.startupBannerDismissed;

    if (!showPostUpdate && !showNewUpdate) {
      return widget.child;
    }

    return Stack(
      children: [
        widget.child,
        Positioned(
          right: 16,
          bottom: 16,
          child: ConstrainedBox(
            constraints: const BoxConstraints(maxWidth: 400),
            child: Material(
              elevation: 8,
              borderRadius: BorderRadius.circular(14),
              color: Theme.of(context).colorScheme.surfaceContainerHigh,
              child: Padding(
                padding: const EdgeInsets.all(14),
                child: showPostUpdate
                    ? _PostUpdateBannerContent(
                        version: updaterState.currentVersion,
                        onDismiss: notifier.dismissPostUpdateBanner,
                      )
                    : _AvailableUpdateBannerContent(
                        state: updaterState,
                        onInstall: notifier.downloadAndInstall,
                        onDismiss: notifier.dismissStartupBanner,
                      ),
              ),
            ),
          ),
        ),
      ],
    );
  }
}

class _PostUpdateBannerContent extends StatelessWidget {
  const _PostUpdateBannerContent({
    required this.version,
    required this.onDismiss,
  });

  final String version;
  final VoidCallback onDismiss;

  @override
  Widget build(BuildContext context) {
    return Row(
      children: [
        Icon(
          IconsaxPlusLinear.tick_circle,
          color: Theme.of(context).colorScheme.primary,
        ),
        const SizedBox(width: 12),
        Expanded(
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text(
                'Fladder ARM64 更新成功',
                style: Theme.of(context).textTheme.titleSmall,
              ),
              if (version.isNotEmpty)
                Text(
                  '当前运行版本：$version',
                  style: Theme.of(context).textTheme.bodySmall,
                ),
            ],
          ),
        ),
        TextButton(
          onPressed: onDismiss,
          child: const Text('知道了'),
        ),
      ],
    );
  }
}

class _AvailableUpdateBannerContent extends StatelessWidget {
  const _AvailableUpdateBannerContent({
    required this.state,
    required this.onInstall,
    required this.onDismiss,
  });

  final Arm64UpdaterState state;
  final VoidCallback onInstall;
  final VoidCallback onDismiss;

  @override
  Widget build(BuildContext context) {
    final version = state.latestManifest?.version ?? '';
    final colors = Theme.of(context).colorScheme;
    final showProgress = state.status == Arm64UpdateStatus.downloading ||
        state.status == Arm64UpdateStatus.verifying ||
        state.status == Arm64UpdateStatus.launchingUpdater;
    final hasError =
        state.status == Arm64UpdateStatus.error && state.errorMessage.isNotEmpty;

    return Column(
      mainAxisSize: MainAxisSize.min,
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Row(
          children: [
            Icon(
              hasError
                  ? IconsaxPlusLinear.warning_2
                  : IconsaxPlusLinear.arrow_circle_down,
              color: hasError ? colors.error : colors.primary,
            ),
            const SizedBox(width: 8),
            Expanded(
              child: Text(
                showProgress
                    ? (state.statusMessage.isNotEmpty
                        ? state.statusMessage
                        : '正在准备更新：$version')
                    : '发现 Windows ARM64 新版本：$version',
                style: Theme.of(context).textTheme.titleSmall,
              ),
            ),
          ],
        ),
        if (showProgress) ...[
          const SizedBox(height: 10),
          LinearProgressIndicator(
            value: state.status == Arm64UpdateStatus.downloading &&
                    state.totalBytes > 0
                ? state.downloadProgress
                : null,
          ),
          if (state.status == Arm64UpdateStatus.downloading &&
              state.totalBytes > 0) ...[
            const SizedBox(height: 6),
            Text(
              '${_formatBytes(state.receivedBytes)} / ${_formatBytes(state.totalBytes)} (${(state.downloadProgress * 100).toStringAsFixed(0)}%)',
              style: Theme.of(context).textTheme.bodySmall,
            ),
          ],
        ],
        if (hasError) ...[
          const SizedBox(height: 8),
          Text(
            state.errorMessage,
            style: Theme.of(context)
                .textTheme
                .bodySmall
                ?.copyWith(color: colors.error),
            maxLines: 3,
            overflow: TextOverflow.ellipsis,
          ),
        ],
        if (!showProgress) ...[
          const SizedBox(height: 10),
          Row(
            mainAxisAlignment: MainAxisAlignment.end,
            children: [
              TextButton(
                onPressed: onDismiss,
                child: Text(hasError ? '关闭' : '稍后'),
              ),
              const SizedBox(width: 8),
              FilledButton(
                onPressed: onInstall,
                child: Text(hasError ? '重试' : '立即更新'),
              ),
            ],
          ),
        ],
      ],
    );
  }
}

/// Compact banner shown inside `SettingsScreen` when an ARM64 update is available.
class Arm64UpdateSettingsBanner extends ConsumerWidget {
  const Arm64UpdateSettingsBanner({
    required this.onOpenDetails,
    super.key,
  });

  final VoidCallback onOpenDetails;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    if (kIsWeb || !Platform.isWindows) {
      return const SizedBox.shrink();
    }

    final state = ref.watch(arm64UpdaterProvider);
    if (!state.hasUpdate || state.latestManifest == null) {
      return const SizedBox.shrink();
    }

    return Padding(
      padding: const EdgeInsets.only(bottom: 8),
      child: Card(
        color: Theme.of(context).colorScheme.primaryContainer,
        child: SettingsListTile(
          label: Text('ARM64 新版本可用：${state.latestManifest!.version}'),
          subLabel: const Text('点击前往关于页面校验并一键更新'),
          icon: IconsaxPlusLinear.arrow_circle_down,
          onTap: onOpenDetails,
        ),
      ),
    );
  }
}

/// Full ARM64 updater & optional PAT cloud rebuild panel embedded inside `AboutSettingsPage`.
class Arm64UpdaterSection extends ConsumerStatefulWidget {
  const Arm64UpdaterSection({super.key});

  @override
  ConsumerState<Arm64UpdaterSection> createState() => _Arm64UpdaterSectionState();
}

class _Arm64UpdaterSectionState extends ConsumerState<Arm64UpdaterSection> {
  late final TextEditingController _ownerController;
  late final TextEditingController _repoController;
  late final TextEditingController _patController;
  late final TextEditingController _refController;
  bool _obscurePat = true;
  bool _configSavedNotice = false;

  @override
  void initState() {
    super.initState();
    final cfg = ref.read(arm64UpdaterProvider).config;
    _ownerController = TextEditingController(text: cfg.repoOwner);
    _repoController = TextEditingController(text: cfg.repoName);
    _patController = TextEditingController(text: cfg.pat);
    _refController = TextEditingController();
  }

  @override
  void dispose() {
    _ownerController.dispose();
    _repoController.dispose();
    _patController.dispose();
    _refController.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    if (kIsWeb || !Platform.isWindows) {
      return const SizedBox.shrink();
    }

    final state = ref.watch(arm64UpdaterProvider);
    final notifier = ref.read(arm64UpdaterProvider.notifier);
    final service = notifier.service;
    final colors = Theme.of(context).colorScheme;

    return Padding(
      padding: const EdgeInsets.symmetric(horizontal: 12),
      child: Card(
        child: Padding(
          padding: const EdgeInsets.all(16),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Row(
                children: [
                  Icon(IconsaxPlusLinear.cpu, color: colors.primary),
                  const SizedBox(width: 10),
                  Expanded(
                    child: Text(
                      'Windows ARM64 原生内置更新',
                      style: Theme.of(context).textTheme.titleMedium,
                    ),
                  ),
                  if (state.currentVersion.isNotEmpty)
                    Chip(
                      label: Text(state.currentVersion),
                      visualDensity: VisualDensity.compact,
                    ),
                ],
              ),
              if (Arm64UpdaterConfig.compileTimeUpstreamTag.isNotEmpty) ...[
                const SizedBox(height: 4),
                Text(
                  '上游基线：${Arm64UpdaterConfig.compileTimeUpstreamTag} · 安装目录：${service.appInstallDir.path}',
                  style: Theme.of(context).textTheme.bodySmall,
                ),
              ],
              if (service.isProtectedInstallLocation) ...[
                const SizedBox(height: 10),
                Container(
                  padding: const EdgeInsets.all(10),
                  decoration: BoxDecoration(
                    color: colors.errorContainer,
                    borderRadius: BorderRadius.circular(10),
                  ),
                  child: Text(
                    '提示：当前位于受保护的系统目录，免提权自更新可能被 UAC 拦截。建议部署至 %LOCALAPPDATA%\\Fladder\\。',
                    style: Theme.of(context)
                        .textTheme
                        .bodySmall
                        ?.copyWith(color: colors.onErrorContainer),
                  ),
                ),
              ],
              if (!service.hasBundledUpdater) ...[
                const SizedBox(height: 8),
                Text(
                  '未检测到同级目录 updater.exe（开发调试模式或非便携包部署）。',
                  style: Theme.of(context)
                      .textTheme
                      .bodySmall
                      ?.copyWith(color: colors.error),
                ),
              ],
              const SizedBox(height: 12),
              SettingsListTile(
                label: const Text('启动时自动检查 ARM64 更新'),
                subLabel: const Text('通过 GitHub Releases 直链读取 manifest.json（免 API 限流）'),
                onTap: () => notifier.setAutoCheckEnabled(!state.autoCheckEnabled),
                trailing: Switch(
                  value: state.autoCheckEnabled,
                  onChanged: notifier.setAutoCheckEnabled,
                ),
              ),
              const SizedBox(height: 8),
              Wrap(
                spacing: 8,
                runSpacing: 8,
                children: [
                  FilledButton.tonalIcon(
                    onPressed: state.isBusy || !state.config.isConfigured
                        ? null
                        : () => notifier.checkForUpdates(),
                    icon: const Icon(IconsaxPlusLinear.refresh),
                    label: const Text('检查更新'),
                  ),
                  if (state.hasUpdate && state.latestManifest != null)
                    FilledButton.icon(
                      onPressed: state.isBusy ? null : notifier.downloadAndInstall,
                      icon: const Icon(IconsaxPlusLinear.arrow_circle_down),
                      label: Text('下载并安装 ${state.latestManifest!.version}'),
                    ),
                  if (state.config.hasPat && state.config.isConfigured)
                    OutlinedButton.icon(
                      onPressed: state.isBusy
                          ? null
                          : () => notifier.triggerCloudRebuildAndInstall(
                                upstreamRef: _refController.text,
                              ),
                      icon: const Icon(IconsaxPlusLinear.cloud_add),
                      label: const Text('强制云端重编最新上游'),
                    ),
                ],
              ),
              if (state.statusMessage.isNotEmpty) ...[
                const SizedBox(height: 12),
                Text(state.statusMessage, style: Theme.of(context).textTheme.bodyMedium),
              ],
              if (state.status == Arm64UpdateStatus.downloading ||
                  state.status == Arm64UpdateStatus.verifying ||
                  state.status == Arm64UpdateStatus.waitingCloudBuild) ...[
                const SizedBox(height: 8),
                LinearProgressIndicator(
                  value: state.status == Arm64UpdateStatus.downloading && state.totalBytes > 0
                      ? state.downloadProgress
                      : null,
                ),
                if (state.status == Arm64UpdateStatus.downloading && state.totalBytes > 0) ...[
                  const SizedBox(height: 4),
                  Text(
                    '${_formatBytes(state.receivedBytes)} / ${_formatBytes(state.totalBytes)} (${(state.downloadProgress * 100).toStringAsFixed(0)}%)',
                    style: Theme.of(context).textTheme.bodySmall,
                  ),
                ],
              ],
              if (state.cloudRunUrl.isNotEmpty) ...[
                const SizedBox(height: 6),
                TextButton(
                  onPressed: () => launcher.launchUrl(Uri.parse(state.cloudRunUrl)),
                  child: const Text('在浏览器中查看 GitHub Actions 构建日志'),
                ),
              ],
              if (state.errorMessage.isNotEmpty) ...[
                const SizedBox(height: 10),
                Text(
                  state.errorMessage,
                  style: Theme.of(context).textTheme.bodySmall?.copyWith(color: colors.error),
                ),
              ],
              if (state.latestManifest != null && state.latestManifest!.changelog.isNotEmpty) ...[
                const SizedBox(height: 8),
                ExpansionTile(
                  tilePadding: EdgeInsets.zero,
                  title: Text('更新说明 (${state.latestManifest!.version})'),
                  children: [
                    Align(
                      alignment: Alignment.centerLeft,
                      child: SelectableText(state.latestManifest!.changelog),
                    ),
                  ],
                ),
              ],
              const Divider(height: 24),
              ExpansionTile(
                tilePadding: EdgeInsets.zero,
                title: const Text('仓库源与云端重编 PAT 配置（可选）'),
                subtitle: Text(
                  state.config.isConfigured
                      ? '当前源：${state.config.repoOwner}/${state.config.repoName}${state.config.hasPat ? "（已配置 PAT）" : ""}'
                      : '请配置托管构建仓库的 Owner / Repo',
                ),
                children: [
                  const SizedBox(height: 8),
                  Row(
                    children: [
                      Expanded(
                        child: TextField(
                          controller: _ownerController,
                          decoration: const InputDecoration(
                            labelText: 'GitHub Owner',
                            hintText: '例如 your-username',
                            border: OutlineInputBorder(),
                          ),
                        ),
                      ),
                      const SizedBox(width: 8),
                      Expanded(
                        child: TextField(
                          controller: _repoController,
                          decoration: const InputDecoration(
                            labelText: 'Repository Name',
                            hintText: 'Fladder-WinARM64',
                            border: OutlineInputBorder(),
                          ),
                        ),
                      ),
                    ],
                  ),
                  const SizedBox(height: 10),
                  TextField(
                    controller: _patController,
                    obscureText: _obscurePat,
                    decoration: InputDecoration(
                      labelText: 'Fine-grained PAT（可选，仅需 Actions: Read and write）',
                      hintText: 'github_pat_...',
                      border: const OutlineInputBorder(),
                      helperText: '仅保存在本机应用配置中；不填也可通过定时发布自动更新',
                      suffixIcon: IconButton(
                        icon: Icon(
                          _obscurePat ? IconsaxPlusLinear.eye : IconsaxPlusLinear.eye_slash,
                        ),
                        onPressed: () => setState(() => _obscurePat = !_obscurePat),
                      ),
                    ),
                  ),
                  const SizedBox(height: 10),
                  TextField(
                    controller: _refController,
                    decoration: const InputDecoration(
                      labelText: '指定上游 Tag（可选，留空默认拉取最新上游 Release）',
                      hintText: '例如 v0.12.1',
                      border: OutlineInputBorder(),
                    ),
                  ),
                  const SizedBox(height: 10),
                  Row(
                    children: [
                      FilledButton.tonal(
                        onPressed: () async {
                          await notifier.saveSettings(
                            repoOwner: _ownerController.text,
                            repoName: _repoController.text,
                            pat: _patController.text,
                          );
                          if (!mounted) return;
                          setState(() => _configSavedNotice = true);
                        },
                        child: const Text('保存配置'),
                      ),
                      if (_configSavedNotice) ...[
                        const SizedBox(width: 12),
                        Text(
                          '已保存',
                          style: Theme.of(context)
                              .textTheme
                              .bodySmall
                              ?.copyWith(color: colors.primary),
                        ),
                      ],
                    ],
                  ),
                ],
              ),
            ],
          ),
        ),
      ),
    );
  }
}
