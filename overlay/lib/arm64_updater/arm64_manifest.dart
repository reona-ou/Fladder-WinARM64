class Arm64ReleaseManifest {
  const Arm64ReleaseManifest({
    required this.version,
    required this.upstreamTag,
    required this.publishedAt,
    required this.assetName,
    required this.downloadUrl,
    required this.sha256,
    required this.changelog,
  });

  final String version;
  final String upstreamTag;
  final String publishedAt;
  final String assetName;
  final String downloadUrl;
  final String sha256;
  final String changelog;

  factory Arm64ReleaseManifest.fromJson(Map<String, dynamic> json) {
    final version = (json['version'] as String?)?.trim() ?? '';
    final downloadUrl = (json['download_url'] as String?)?.trim() ?? '';
    final sha256 = (json['sha256'] as String?)?.trim().toLowerCase() ?? '';
    if (version.isEmpty || downloadUrl.isEmpty || sha256.length != 64) {
      throw const FormatException('Invalid manifest.json fields: version/download_url/sha256');
    }

    return Arm64ReleaseManifest(
      version: version,
      upstreamTag: (json['upstream_tag'] as String?)?.trim() ?? '',
      publishedAt: (json['published_at'] as String?)?.trim() ?? '',
      assetName: (json['asset_name'] as String?)?.trim() ?? 'package.zip',
      downloadUrl: downloadUrl,
      sha256: sha256,
      changelog: (json['changelog'] as String?) ?? '',
    );
  }
}

class CloudWorkflowRun {
  const CloudWorkflowRun({
    required this.id,
    required this.status,
    required this.conclusion,
    required this.htmlUrl,
    required this.createdAt,
  });

  final int id;
  final String status;
  final String? conclusion;
  final String htmlUrl;
  final DateTime createdAt;

  bool get isCompleted => status == 'completed';
  bool get isSuccess => isCompleted && conclusion == 'success';

  factory CloudWorkflowRun.fromJson(Map<String, dynamic> json) {
    return CloudWorkflowRun(
      id: (json['id'] as num).toInt(),
      status: (json['status'] as String?) ?? 'unknown',
      conclusion: json['conclusion'] as String?,
      htmlUrl: (json['html_url'] as String?) ?? '',
      createdAt: DateTime.tryParse((json['created_at'] as String?) ?? '') ??
          DateTime.fromMillisecondsSinceEpoch(0, isUtc: true),
    );
  }
}
