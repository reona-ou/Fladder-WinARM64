/// Compile-time and runtime configuration for the Fladder Windows ARM64 updater.
class Arm64UpdaterConfig {
  const Arm64UpdaterConfig({
    required this.repoOwner,
    required this.repoName,
    this.pat = '',
  });

  static const String compileTimeOwner =
      String.fromEnvironment('ARM64_REPO_OWNER', defaultValue: '');
  static const String compileTimeRepo =
      String.fromEnvironment('ARM64_REPO_NAME', defaultValue: 'Fladder-WinARM64');
  static const String compileTimeBuildVersion =
      String.fromEnvironment('ARM64_BUILD_VERSION', defaultValue: '');
  static const String compileTimeUpstreamTag =
      String.fromEnvironment('ARM64_UPSTREAM_TAG', defaultValue: '');
  static const String workflowFile =
      String.fromEnvironment('ARM64_WORKFLOW_FILE', defaultValue: 'build-win-arm64.yml');

  final String repoOwner;
  final String repoName;
  final String pat;

  bool get isConfigured =>
      repoOwner.trim().isNotEmpty && repoName.trim().isNotEmpty;

  bool get hasPat => pat.trim().isNotEmpty;

  Uri get manifestUri => Uri.parse(
        'https://github.com/${repoOwner.trim()}/${repoName.trim()}/releases/latest/download/manifest.json',
      );

  Uri get releasesPageUri => Uri.parse(
        'https://github.com/${repoOwner.trim()}/${repoName.trim()}/releases',
      );

  Arm64UpdaterConfig copyWith({
    String? repoOwner,
    String? repoName,
    String? pat,
  }) {
    return Arm64UpdaterConfig(
      repoOwner: repoOwner ?? this.repoOwner,
      repoName: repoName ?? this.repoName,
      pat: pat ?? this.pat,
    );
  }
}

/// Compares semantic versions like `0.12.1+arm64.2` or `v0.12.1+1`.
/// Returns positive if [candidate] > [current], 0 if equal, negative otherwise.
int compareArm64Versions(String candidate, String current) {
  final a = _ParsedVersion.parse(candidate);
  final b = _ParsedVersion.parse(current);

  final maxCore = a.core.length > b.core.length ? a.core.length : b.core.length;
  for (var i = 0; i < maxCore; i++) {
    final av = i < a.core.length ? a.core.elementAt(i) : 0;
    final bv = i < b.core.length ? b.core.elementAt(i) : 0;
    if (av != bv) return av.compareTo(bv);
  }

  // Compare arm64 wrapper revision (e.g. +arm64.2 vs +arm64.1) when both have it,
  // or treat any +arm64.N as newer than a plain upstream build of the same semver.
  if (a.arm64Revision != b.arm64Revision) {
    return a.arm64Revision.compareTo(b.arm64Revision);
  }

  return a.buildNumber.compareTo(b.buildNumber);
}

class _ParsedVersion {
  const _ParsedVersion(this.core, this.arm64Revision, this.buildNumber);

  final List<int> core;
  final int arm64Revision;
  final int buildNumber;

  factory _ParsedVersion.parse(String raw) {
    final cleaned = raw.trim().replaceFirst(RegExp(r'^[vV]'), '');
    final parts = cleaned.split('+');
    final semverPart = parts.first.split('-').first;
    final core = semverPart
        .split('.')
        .map((seg) => int.tryParse(seg.replaceAll(RegExp(r'[^0-9]'), '')) ?? 0)
        .toList();

    var arm64Rev = 0;
    var buildNum = 0;
    if (parts.length > 1) {
      final meta = parts.sublist(1).join('+');
      final armMatch = RegExp(r'arm64\.(\d+)').firstMatch(meta);
      if (armMatch != null) {
        arm64Rev = int.tryParse(armMatch.group(1) ?? '') ?? 0;
      } else {
        buildNum = int.tryParse(meta.replaceAll(RegExp(r'[^0-9]'), '')) ?? 0;
      }
    }

    return _ParsedVersion(core, arm64Rev, buildNum);
  }
}
