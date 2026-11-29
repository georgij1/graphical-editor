/// The history of a project: the released versions and the builds.
///
/// A version is released when the project is built: the state of the project
/// is fixed and gets a number. A build is the result of the compilation of
/// one of the versions.
library;

/// A released version of the project: the state that was published and built.
class ProjectVersion {
  ProjectVersion({
    required this.revision,
    required this.date,
    required this.author,
    this.summary = '',
    this.scenesCount = 0,
    this.filesCount = 0,
    List<String>? sceneNames,
    List<FileChangeRecord>? changes,
  })  : sceneNames = sceneNames ?? <String>[],
        changes = changes ?? <FileChangeRecord>[];

  /// The revision of the project the version was made of.
  final int revision;
  final DateTime date;

  /// The account that released the version.
  final String author;

  /// What was changed in the release.
  final String summary;

  /// Number of the scenes in the release.
  final int scenesCount;

  /// Number of the generated files in the release.
  final int filesCount;

  /// Names of the scenes of the release, in the order of creation.
  final List<String> sceneNames;

  /// File-level changes captured for this version.
  final List<FileChangeRecord> changes;

  factory ProjectVersion.fromJson(Map<String, dynamic> json) => ProjectVersion(
        revision: (json['revision'] as num?)?.toInt() ?? 0,
        date: DateTime.tryParse(json['date'] as String? ?? '')?.toUtc() ??
            DateTime.now().toUtc(),
        author: json['author'] as String? ?? '',
        summary: json['summary'] as String? ?? '',
        scenesCount: (json['scenesCount'] as num?)?.toInt() ?? 0,
        filesCount: (json['filesCount'] as num?)?.toInt() ?? 0,
        sceneNames: [
          for (final name in (json['sceneNames'] as List? ?? <String>[]))
            name as String? ?? '',
        ],
        changes: [
          for (final c in (json['changes'] as List? ?? []))
            if (c is Map<String, dynamic>)
              FileChangeRecord.fromJson(c)
            else if (c is Map)
              FileChangeRecord.fromJson(Map<String, dynamic>.from(c)),
        ],
      );

  Map<String, dynamic> toJson() => <String, dynamic>{
        'revision': revision,
        'date': date.toIso8601String(),
        'author': author,
        'summary': summary,
        'scenesCount': scenesCount,
        'filesCount': filesCount,
        'sceneNames': sceneNames,
        if (changes.isNotEmpty)
          'changes': [for (final c in changes) c.toJson()],
      };
}

/// A file change captured in a project version.
class FileChangeRecord {
  const FileChangeRecord({
    required this.path,
    this.before = '',
    this.after = '',
  });

  final String path;
  final String before;
  final String after;

  factory FileChangeRecord.fromJson(Map<String, dynamic> json) => FileChangeRecord(
        path: (json['path'] as String?) ?? '',
        before: (json['before'] as String?) ?? '',
        after: (json['after'] as String?) ?? '',
      );

  Map<String, dynamic> toJson() => <String, dynamic>{
        'path': path,
        'before': before,
        'after': after,
      };
}

/// The result of a build of a version.
class BuildRecord {
  const BuildRecord({
    required this.id,
    required this.version,
    required this.date,
    required this.author,
    required this.status,
    this.log = '',
    this.artifact = '',
    this.durationMs = 0,
    this.sizeBytes = 0,
  });

  final String id;

  /// The version the build was made of.
  final int version;
  final DateTime date;
  final String author;

  /// `ok` or `failed`.
  final String status;

  /// The output of the build service.
  final String log;

  /// The name of the produced file.
  final String artifact;

  /// How long the build took.
  final int durationMs;

  /// The size of the produced file.
  final int sizeBytes;

  bool get succeeded => status == 'ok';

  Map<String, dynamic> toJson() => <String, dynamic>{
        'id': id,
        'version': version,
        'date': date.toIso8601String(),
        'author': author,
        'status': status,
        'log': log,
        'artifact': artifact,
        'durationMs': durationMs,
        'sizeBytes': sizeBytes,
      };

  factory BuildRecord.fromJson(Map<String, dynamic> json) => BuildRecord(
        id: json['id'] as String? ?? '',
        version: (json['version'] as num?)?.toInt() ?? 0,
        date: DateTime.tryParse(json['date'] as String? ?? '')?.toUtc() ??
            DateTime.now().toUtc(),
        author: json['author'] as String? ?? '',
        status: json['status'] as String? ?? 'failed',
        log: json['log'] as String? ?? '',
        artifact: json['artifact'] as String? ?? '',
        durationMs: (json['durationMs'] as num?)?.toInt() ?? 0,
        sizeBytes: (json['sizeBytes'] as num?)?.toInt() ?? 0,
      );
}

/// A record of project publication.
class PublicationRecord {
  const PublicationRecord({
    required this.date,
    required this.author,
    this.revision = 0,
    this.summary = '',
  });

  final DateTime date;
  final String author;
  final int revision;
  final String summary;

  factory PublicationRecord.fromJson(Map<String, dynamic> json) => PublicationRecord(
        date: DateTime.tryParse(json['date'] as String? ?? '')?.toUtc() ??
            DateTime.now().toUtc(),
        author: json['author'] as String? ?? '',
        revision: (json['revision'] as num?)?.toInt() ?? 0,
        summary: json['summary'] as String? ?? '',
      );

  Map<String, dynamic> toJson() => <String, dynamic>{
        'date': date.toIso8601String(),
        'author': author,
        'revision': revision,
        'summary': summary,
      };
}

/// The whole history of a project.
class ProjectHistory {
  ProjectHistory({
    this.projectId = '',
    List<ProjectVersion>? versions,
    List<BuildRecord>? builds,
    List<PublicationRecord>? publications,
  })  : versions = versions ?? <ProjectVersion>[],
        builds = builds ?? <BuildRecord>[],
        publications = publications ?? <PublicationRecord>[];

  final String projectId;

  /// The released versions, newest first.
  final List<ProjectVersion> versions;

  /// The builds, newest first.
  final List<BuildRecord> builds;

  /// Publication events, newest first.
  final List<PublicationRecord> publications;

  /// The version that is being built now.
  ProjectVersion? get latestVersion =>
      versions.isEmpty ? null : versions.first;

  /// True when the project was changed since the last release.
  bool isDirty(int currentRevision) =>
      currentRevision > (latestVersion?.revision ?? 0);

  factory ProjectHistory.fromJson(Map<String, dynamic> json) => ProjectHistory(
        projectId: json['projectId'] as String? ?? '',
        versions: [
          for (final v in (json['versions'] as List? ?? []))
            ProjectVersion.fromJson(v as Map<String, dynamic>),
        ],
        builds: [
          for (final b in (json['builds'] as List? ?? []))
            BuildRecord.fromJson(b as Map<String, dynamic>),
        ],
        publications: [
          for (final p in (json['publications'] as List? ?? []))
            if (p is Map<String, dynamic>)
              PublicationRecord.fromJson(p)
            else if (p is Map)
              PublicationRecord.fromJson(Map<String, dynamic>.from(p)),
        ],
      );
}

/// A recorded live source-check/compilation run for a specific file.
class FileCheckDiagnostic {
  const FileCheckDiagnostic({
    required this.file,
    required this.line,
    required this.column,
    required this.kind,
    required this.message,
  });

  final String file;
  final int line;
  final int column;
  final String kind; // "error" | "warning"
  final String message;

  bool get isError => kind == 'error';

  Map<String, dynamic> toJson() => <String, dynamic>{
        'file': file,
        'line': line,
        'column': column,
        'kind': kind,
        'message': message,
      };

  factory FileCheckDiagnostic.fromJson(Map<String, dynamic> json) =>
      FileCheckDiagnostic(
        file: (json['file'] as String?) ?? '',
        line: (json['line'] as num?)?.toInt() ?? 1,
        column: (json['column'] as num?)?.toInt() ?? 1,
        kind: (json['kind'] as String?) ?? 'error',
        message: (json['message'] as String?) ?? '',
      );
}

class FileCheckRecord {
  const FileCheckRecord({
    required this.id,
    required this.file,
    required this.date,
    required this.author,
    required this.diagnostics,
    this.contentHash = '',
    this.content = '',
  });

  final String id;
  final String file;
  final DateTime date;
  final String author;
  final List<FileCheckDiagnostic> diagnostics;
  final String contentHash;
  final String content;

  factory FileCheckRecord.fromJson(Map<String, dynamic> json) => FileCheckRecord(
        id: (json['id'] as String?) ?? '',
        file: (json['file'] as String?) ?? '',
        date: DateTime.tryParse(json['date'] as String? ?? '')?.toUtc() ??
            DateTime.now().toUtc(),
        author: (json['author'] as String?) ?? '',
        contentHash: (json['contentHash'] as String?) ?? '',
        content: (json['content'] as String?) ?? '',
        diagnostics: [
          for (final d in (json['diagnostics'] as List? ?? []))
            if (d is Map<String, dynamic>)
              FileCheckDiagnostic.fromJson(d)
            else if (d is Map)
              FileCheckDiagnostic.fromJson(Map<String, dynamic>.from(d)),
        ],
      );
}
