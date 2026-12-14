import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:http/http.dart' as http;
import 'package:path/path.dart' as p;
import 'package:path_provider/path_provider.dart';

import 'package:fladder/arm64_updater/arm64_manifest.dart';
import 'package:fladder/arm64_updater/arm64_updater_config.dart';
import 'package:fladder/arm64_updater/sha256_util.dart';

class Arm64UpdateException implements Exception {
  const Arm64UpdateException(this.message);
  final String message;

  @override
  String toString() => message;
}

class Arm64UpdaterService {
  const Arm64UpdaterService();

  Directory get appInstallDir => File(Platform.resolvedExecutable).parent;

  bool get isProtectedInstallLocation {
    if (!Platform.isWindows) return false;
    final lower = appInstallDir.path.toLowerCase();
    final programFiles = (Platform.environment['ProgramFiles'] ?? r'C:\Program Files').toLowerCase();
    final programFilesX86 =
        (Platform.environment['ProgramFiles(x86)'] ?? r'C:\Program Files (x86)').toLowerCase();
    return lower.startsWith(programFiles) || lower.startsWith(programFilesX86);
  }

  bool get hasBundledUpdater {
    if (!Platform.isWindows) return false;
    return File(p.join(appInstallDir.path, 'updater.exe')).existsSync();
  }

  Future<Directory> getUpdateTempDir() async {
    final baseTemp = await getTemporaryDirectory();
    final dir = Directory(p.join(baseTemp.path, 'FladderUpdate'));
    if (!dir.existsSync()) {
      await dir.create(recursive: true);
    }
    return dir;
  }

  Future<void> cleanupTempDirectory() async {
    try {
      final baseTemp = await getTemporaryDirectory();
      final dir = Directory(p.join(baseTemp.path, 'FladderUpdate'));
      if (!dir.existsSync()) return;
      for (final entity in dir.listSync()) {
        try {
          if (entity is File && p.basename(entity.path) == 'updater.log') {
            continue;
          }
          await entity.delete(recursive: true);
        } catch (_) {
          // Best-effort cleanup; ignore locked files.
        }
      }
    } catch (_) {
      // Ignore temp directory errors on startup.
    }
  }

  Future<Arm64ReleaseManifest> fetchLatestManifest(Arm64UpdaterConfig config) async {
    if (!config.isConfigured) {
      throw const Arm64UpdateException('未配置 ARM64 更新仓库（owner / repo）。');
    }

    final response = await http
        .get(config.manifestUri, headers: const {'Accept': 'application/json'})
        .timeout(const Duration(seconds: 20));

    if (response.statusCode != 200) {
      throw Arm64UpdateException(
        '获取 manifest.json 失败（HTTP ${response.statusCode}）',
      );
    }

    final decoded = jsonDecode(response.body);
    if (decoded is! Map<String, dynamic>) {
      throw const Arm64UpdateException('manifest.json 格式无效。');
    }
    return Arm64ReleaseManifest.fromJson(decoded);
  }

  Future<File> downloadAndVerifyPackage({
    required Arm64ReleaseManifest manifest,
    required void Function(double progress, int receivedBytes, int totalBytes) onProgress,
  }) async {
    final tempDir = await getUpdateTempDir();
    final packageFile = File(p.join(tempDir.path, 'package.zip'));
    if (packageFile.existsSync()) {
      await packageFile.delete();
    }

    final client = http.Client();
    IOSink? sink;
    try {
      final request = http.Request('GET', Uri.parse(manifest.downloadUrl));
      final streamed = await client.send(request).timeout(const Duration(seconds: 30));
      if (streamed.statusCode != 200) {
        throw Arm64UpdateException('下载更新包失败（HTTP ${streamed.statusCode}）');
      }

      final totalBytes = streamed.contentLength ?? 0;
      var receivedBytes = 0;
      sink = packageFile.openWrite();

      await for (final chunk in streamed.stream) {
        sink.add(chunk);
        receivedBytes += chunk.length;
        final progress = totalBytes > 0 ? (receivedBytes / totalBytes).clamp(0.0, 1.0) : 0.0;
        onProgress(progress, receivedBytes, totalBytes);
      }
      await sink.flush();
      await sink.close();
      sink = null;

      final actualSha = (await computeFileSha256(packageFile)).toLowerCase();
      if (actualSha != manifest.sha256.toLowerCase()) {
        await packageFile.delete();
        throw Arm64UpdateException(
          'SHA256 校验失败！期望 ${manifest.sha256}，实际 $actualSha',
        );
      }

      return packageFile;
    } finally {
      await sink?.close();
      client.close();
    }
  }

  Future<void> launchUpdaterAndExit({required File zipFile}) async {
    if (!Platform.isWindows) {
      throw const Arm64UpdateException('内置原生更新器仅支持 Windows 平台。');
    }

    final appDir = appInstallDir;
    final bundledUpdater = File(p.join(appDir.path, 'updater.exe'));
    if (!bundledUpdater.existsSync()) {
      throw Arm64UpdateException(
        '未找到独立更新器：${bundledUpdater.path}。请重新下载完整便携包。',
      );
    }

    final tempDir = await getUpdateTempDir();
    final runnerUpdater = File(p.join(tempDir.path, 'updater_run.exe'));
    await bundledUpdater.copy(runnerUpdater.path);

    await Process.start(
      runnerUpdater.path,
      <String>[
        '--app-dir',
        appDir.path,
        '--zip',
        zipFile.path,
        '--pid',
        pid.toString(),
      ],
      workingDirectory: tempDir.path,
      mode: ProcessStartMode.detached,
    );

    exit(0);
  }

  Map<String, String> _githubApiHeaders(String pat) => <String, String>{
        'Accept': 'application/vnd.github+json',
        'Authorization': 'Bearer ${pat.trim()}',
        'X-GitHub-Api-Version': '2022-11-28',
        'Content-Type': 'application/json',
      };

  Future<CloudWorkflowRun> triggerCloudRebuildAndWait({
    required Arm64UpdaterConfig config,
    String upstreamRef = '',
    required void Function(String statusText, CloudWorkflowRun? run) onStatus,
  }) async {
    if (!config.isConfigured || !config.hasPat) {
      throw const Arm64UpdateException('请先填写仓库信息与具有 Actions: Read and write 权限的 PAT。');
    }

    final owner = config.repoOwner.trim();
    final repo = config.repoName.trim();
    final headers = _githubApiHeaders(config.pat);

    // Resolve repository default branch dynamically
    final repoUri = Uri.parse('https://api.github.com/repos/$owner/$repo');
    final repoResp = await http.get(repoUri, headers: headers).timeout(const Duration(seconds: 20));
    if (repoResp.statusCode != 200) {
      throw Arm64UpdateException('读取仓库信息失败（HTTP ${repoResp.statusCode}），请检查仓库名与 PAT 权限。');
    }
    final defaultBranch = (jsonDecode(repoResp.body)['default_branch'] as String?) ?? 'main';

    final dispatchedAfter = DateTime.now().toUtc().subtract(const Duration(seconds: 10));
    final dispatchUri = Uri.parse(
      'https://api.github.com/repos/$owner/$repo/actions/workflows/${Arm64UpdaterConfig.workflowFile}/dispatches',
    );
    final inputs = <String, dynamic>{
      if (upstreamRef.trim().isNotEmpty) 'upstream_ref': upstreamRef.trim(),
    };
    final dispatchResp = await http
        .post(
          dispatchUri,
          headers: headers,
          body: jsonEncode(<String, dynamic>{
            'ref': defaultBranch,
            if (inputs.isNotEmpty) 'inputs': inputs,
          }),
        )
        .timeout(const Duration(seconds: 20));

    if (dispatchResp.statusCode != 204) {
      throw Arm64UpdateException(
        '触发云端编译失败（HTTP ${dispatchResp.statusCode}）：${dispatchResp.body}',
      );
    }

    onStatus('已提交云端 ARM64 编译任务，等待运行器分配…', null);

    final runsUri = Uri.parse(
      'https://api.github.com/repos/$owner/$repo/actions/workflows/${Arm64UpdaterConfig.workflowFile}/runs?event=workflow_dispatch&per_page=5',
    );

    CloudWorkflowRun? activeRun;
    final deadline = DateTime.now().add(const Duration(minutes: 45));

    while (DateTime.now().isBefore(deadline)) {
      await Future<void>.delayed(const Duration(seconds: 10));
      final runsResp = await http.get(runsUri, headers: headers).timeout(const Duration(seconds: 20));
      if (runsResp.statusCode != 200) {
        continue;
      }

      final payload = jsonDecode(runsResp.body) as Map<String, dynamic>;
      final rawRuns = (payload['workflow_runs'] as List<dynamic>? ?? <dynamic>[])
          .whereType<Map<String, dynamic>>()
          .map(CloudWorkflowRun.fromJson)
          .where((r) => !r.createdAt.isBefore(dispatchedAfter))
          .toList();

      if (rawRuns.isEmpty) {
        onStatus('等待 GitHub Actions 创建构建任务…', null);
        continue;
      }

      activeRun ??= rawRuns.first;
      activeRun = rawRuns.firstWhere(
        (r) => r.id == activeRun!.id,
        orElse: () => rawRuns.first,
      );

      if (activeRun.isCompleted) {
        if (activeRun.isSuccess) {
          onStatus('云端编译完成，准备拉取新版本…', activeRun);
          return activeRun;
        }
        throw Arm64UpdateException(
          '云端编译结束但未成功（conclusion: ${activeRun.conclusion ?? 'unknown'}）',
        );
      }

      final label = activeRun.status == 'in_progress'
          ? '云端 windows-11-arm 正在编译中…'
          : '云端任务排队中（${activeRun.status}）…';
      onStatus(label, activeRun);
    }

    throw const Arm64UpdateException('等待云端编译超时（45 分钟）。');
  }
}
