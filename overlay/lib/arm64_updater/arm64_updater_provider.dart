import 'dart:io';

import 'package:flutter/foundation.dart';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:package_info_plus/package_info_plus.dart';

import 'package:fladder/arm64_updater/arm64_manifest.dart';
import 'package:fladder/arm64_updater/arm64_updater_config.dart';
import 'package:fladder/arm64_updater/arm64_updater_service.dart';
import 'package:fladder/providers/shared_provider.dart';

final arm64PostUpdateProvider = Provider<bool>((ref) => false);

enum Arm64UpdateStatus {
  idle,
  checking,
  upToDate,
  updateAvailable,
  triggeringCloudBuild,
  waitingCloudBuild,
  downloading,
  verifying,
  launchingUpdater,
  error,
}

class Arm64UpdaterState {
  const Arm64UpdaterState({
    required this.config,
    this.status = Arm64UpdateStatus.idle,
    this.currentVersion = '',
    this.latestManifest,
    this.hasUpdate = false,
    this.downloadProgress = 0.0,
    this.receivedBytes = 0,
    this.totalBytes = 0,
    this.statusMessage = '',
    this.errorMessage = '',
    this.cloudRunUrl = '',
    this.startupBannerDismissed = false,
    this.postUpdateBannerDismissed = false,
    this.autoCheckEnabled = true,
  });

  final Arm64UpdaterConfig config;
  final Arm64UpdateStatus status;
  final String currentVersion;
  final Arm64ReleaseManifest? latestManifest;
  final bool hasUpdate;
  final double downloadProgress;
  final int receivedBytes;
  final int totalBytes;
  final String statusMessage;
  final String errorMessage;
  final String cloudRunUrl;
  final bool startupBannerDismissed;
  final bool postUpdateBannerDismissed;
  final bool autoCheckEnabled;

  bool get isBusy =>
      status == Arm64UpdateStatus.checking ||
      status == Arm64UpdateStatus.triggeringCloudBuild ||
      status == Arm64UpdateStatus.waitingCloudBuild ||
      status == Arm64UpdateStatus.downloading ||
      status == Arm64UpdateStatus.verifying ||
      status == Arm64UpdateStatus.launchingUpdater;

  Arm64UpdaterState copyWith({
    Arm64UpdaterConfig? config,
    Arm64UpdateStatus? status,
    String? currentVersion,
    Arm64ReleaseManifest? latestManifest,
    bool? hasUpdate,
    double? downloadProgress,
    int? receivedBytes,
    int? totalBytes,
    String? statusMessage,
    String? errorMessage,
    String? cloudRunUrl,
    bool? startupBannerDismissed,
    bool? postUpdateBannerDismissed,
    bool? autoCheckEnabled,
  }) {
    return Arm64UpdaterState(
      config: config ?? this.config,
      status: status ?? this.status,
      currentVersion: currentVersion ?? this.currentVersion,
      latestManifest: latestManifest ?? this.latestManifest,
      hasUpdate: hasUpdate ?? this.hasUpdate,
      downloadProgress: downloadProgress ?? this.downloadProgress,
      receivedBytes: receivedBytes ?? this.receivedBytes,
      totalBytes: totalBytes ?? this.totalBytes,
      statusMessage: statusMessage ?? this.statusMessage,
      errorMessage: errorMessage ?? this.errorMessage,
      cloudRunUrl: cloudRunUrl ?? this.cloudRunUrl,
      startupBannerDismissed: startupBannerDismissed ?? this.startupBannerDismissed,
      postUpdateBannerDismissed: postUpdateBannerDismissed ?? this.postUpdateBannerDismissed,
      autoCheckEnabled: autoCheckEnabled ?? this.autoCheckEnabled,
    );
  }
}

final arm64UpdaterProvider =
    NotifierProvider<Arm64UpdaterNotifier, Arm64UpdaterState>(
  Arm64UpdaterNotifier.new,
);

class Arm64UpdaterNotifier extends Notifier<Arm64UpdaterState> {
  static const String _prefOwnerKey = 'arm64_updater_repo_owner';
  static const String _prefRepoKey = 'arm64_updater_repo_name';
  static const String _prefPatKey = 'arm64_updater_github_pat';
  static const String _prefAutoCheckKey = 'arm64_updater_auto_check';

  final Arm64UpdaterService _service = const Arm64UpdaterService();
  bool _startupCheckDone = false;

  @override
  Arm64UpdaterState build() {
    final prefs = ref.read(sharedPreferencesProvider);
    final savedOwner = prefs.getString(_prefOwnerKey) ?? '';
    final savedRepo = prefs.getString(_prefRepoKey) ?? '';
    final savedPat = prefs.getString(_prefPatKey) ?? '';
    final autoCheck = prefs.getBool(_prefAutoCheckKey) ?? true;

    final effectiveOwner =
        savedOwner.isNotEmpty ? savedOwner : Arm64UpdaterConfig.compileTimeOwner;
    final effectiveRepo =
        savedRepo.isNotEmpty ? savedRepo : Arm64UpdaterConfig.compileTimeRepo;

    return Arm64UpdaterState(
      config: Arm64UpdaterConfig(
        repoOwner: effectiveOwner,
        repoName: effectiveRepo,
        pat: savedPat,
      ),
      currentVersion: Arm64UpdaterConfig.compileTimeBuildVersion,
      autoCheckEnabled: autoCheck,
    );
  }

  Arm64UpdaterService get service => _service;

  Future<String> _resolveCurrentVersion() async {
    if (Arm64UpdaterConfig.compileTimeBuildVersion.isNotEmpty) {
      return Arm64UpdaterConfig.compileTimeBuildVersion;
    }
    final info = await PackageInfo.fromPlatform();
    return info.buildNumber.isNotEmpty ? '${info.version}+${info.buildNumber}' : info.version;
  }

  Future<void> checkOnStartup() async {
    if (_startupCheckDone) return;
    _startupCheckDone = true;

    if (kIsWeb || !Platform.isWindows) return;

    // Remove leftover installer artifacts from a prior update session.
    await _service.cleanupTempDirectory();

    final current = await _resolveCurrentVersion();
    state = state.copyWith(currentVersion: current);

    if (state.autoCheckEnabled && state.config.isConfigured) {
      await checkForUpdates(silent: true);
    }
  }

  Future<void> checkForUpdates({bool silent = false}) async {
    if (state.isBusy) return;
    final current = await _resolveCurrentVersion();
    state = state.copyWith(
      status: Arm64UpdateStatus.checking,
      currentVersion: current,
      statusMessage: '正在检查 ARM64 最新版本…',
      errorMessage: '',
    );

    try {
      final manifest = await _service.fetchLatestManifest(state.config);
      final isNewer = compareArm64Versions(manifest.version, current) > 0;
      state = state.copyWith(
        status: isNewer ? Arm64UpdateStatus.updateAvailable : Arm64UpdateStatus.upToDate,
        latestManifest: manifest,
        hasUpdate: isNewer,
        statusMessage: isNewer
            ? '发现新版本 ${manifest.version}（上游 ${manifest.upstreamTag}）'
            : '当前已是最新 ARM64 版本（$current）',
        errorMessage: '',
        startupBannerDismissed: isNewer ? false : state.startupBannerDismissed,
      );
    } catch (e) {
      if (silent) {
        state = state.copyWith(
          status: Arm64UpdateStatus.idle,
          statusMessage: '',
        );
      } else {
        state = state.copyWith(
          status: Arm64UpdateStatus.error,
          errorMessage: e.toString(),
          statusMessage: '',
        );
      }
    }
  }

  Future<void> downloadAndInstall() async {
    final manifest = state.latestManifest;
    if (manifest == null || state.isBusy) return;

    if (!Platform.isWindows) {
      state = state.copyWith(
        status: Arm64UpdateStatus.error,
        errorMessage: '内置原生更新器仅支持 Windows 平台。',
        statusMessage: '',
      );
      return;
    }

    if (!_service.hasBundledUpdater) {
      state = state.copyWith(
        status: Arm64UpdateStatus.error,
        errorMessage: '未检测到同级目录 updater.exe，无法执行自更新。请重新下载完整便携包。',
        statusMessage: '',
      );
      return;
    }

    state = state.copyWith(
      status: Arm64UpdateStatus.downloading,
      downloadProgress: 0.0,
      receivedBytes: 0,
      totalBytes: 0,
      statusMessage: '正在下载 ${manifest.assetName}…',
      errorMessage: '',
    );

    try {
      final zipFile = await _service.downloadAndVerifyPackage(
        manifest: manifest,
        onProgress: (progress, received, total) {
          state = state.copyWith(
            status: progress >= 1.0 ? Arm64UpdateStatus.verifying : Arm64UpdateStatus.downloading,
            downloadProgress: progress,
            receivedBytes: received,
            totalBytes: total,
            statusMessage: progress >= 1.0 ? '正在校验 SHA256 哈希…' : '正在下载 ${manifest.assetName}…',
          );
        },
      );

      state = state.copyWith(
        status: Arm64UpdateStatus.launchingUpdater,
        downloadProgress: 1.0,
        statusMessage: '校验通过，正在启动原生更新器并重启应用…',
      );

      await _service.launchUpdaterAndExit(zipFile: zipFile);
    } catch (e) {
      state = state.copyWith(
        status: Arm64UpdateStatus.error,
        errorMessage: e.toString(),
        statusMessage: '',
      );
    }
  }

  Future<void> triggerCloudRebuildAndInstall({String upstreamRef = ''}) async {
    if (state.isBusy) return;

    state = state.copyWith(
      status: Arm64UpdateStatus.triggeringCloudBuild,
      statusMessage: '正在通过 GitHub API 触发云端 ARM64 编译…',
      errorMessage: '',
      cloudRunUrl: '',
    );

    try {
      await _service.triggerCloudRebuildAndWait(
        config: state.config,
        upstreamRef: upstreamRef,
        onStatus: (text, run) {
          state = state.copyWith(
            status: Arm64UpdateStatus.waitingCloudBuild,
            statusMessage: text,
            cloudRunUrl: run?.htmlUrl ?? state.cloudRunUrl,
          );
        },
      );

      await checkForUpdates();
      if (state.latestManifest != null) {
        await downloadAndInstall();
      }
    } catch (e) {
      state = state.copyWith(
        status: Arm64UpdateStatus.error,
        errorMessage: e.toString(),
        statusMessage: '',
      );
    }
  }

  Future<void> saveSettings({
    required String repoOwner,
    required String repoName,
    required String pat,
    bool? autoCheckEnabled,
  }) async {
    final prefs = ref.read(sharedPreferencesProvider);
    await prefs.setString(_prefOwnerKey, repoOwner.trim());
    await prefs.setString(_prefRepoKey, repoName.trim());
    await prefs.setString(_prefPatKey, pat.trim());
    if (autoCheckEnabled != null) {
      await prefs.setBool(_prefAutoCheckKey, autoCheckEnabled);
    }

    state = state.copyWith(
      config: state.config.copyWith(
        repoOwner: repoOwner.trim().isNotEmpty
            ? repoOwner.trim()
            : Arm64UpdaterConfig.compileTimeOwner,
        repoName: repoName.trim().isNotEmpty
            ? repoName.trim()
            : Arm64UpdaterConfig.compileTimeRepo,
        pat: pat.trim(),
      ),
      autoCheckEnabled: autoCheckEnabled ?? state.autoCheckEnabled,
      errorMessage: '',
    );
  }

  Future<void> setAutoCheckEnabled(bool enabled) async {
    final prefs = ref.read(sharedPreferencesProvider);
    await prefs.setBool(_prefAutoCheckKey, enabled);
    state = state.copyWith(autoCheckEnabled: enabled);
  }

  void dismissStartupBanner() {
    state = state.copyWith(startupBannerDismissed: true);
  }

  void dismissPostUpdateBanner() {
    state = state.copyWith(postUpdateBannerDismissed: true);
  }
}
