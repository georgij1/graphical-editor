import 'dart:convert';
import 'dart:convert';
import 'dart:typed_data';

import 'package:archive/archive.dart';

import 'build_files.dart';
import 'java_generator.dart';
import 'project.dart';
import 'default_app_icon.dart';

/// Container format used when a project is exported.
enum ExportArchiveFormat {
  zip('zip'),
  tarGz('tar.gz');

  const ExportArchiveFormat(this.extension);

  final String extension;

  String get mimeType =>
      this == ExportArchiveFormat.zip ? 'application/zip' : 'application/gzip';
}

enum ExportTargetPlatform { windows, linux }

/// Everything the export dialog collects.
class ExportOptions {
  const ExportOptions({
    this.format = ExportArchiveFormat.zip,
    this.includeJavaSources = true,
    this.buildTool = BuildTool.maven,
    this.kioskMode = false,
    this.targetPlatform,
  });

  final ExportArchiveFormat format;
  final bool includeJavaSources;

  /// Build configuration written next to the sources (Maven/Gradle/none).
  final BuildTool buildTool;

  /// When true the generated launcher starts the stage in full-screen
  /// undecorated kiosk mode (no title bar, no taskbar, ESC disabled).
  final bool kioskMode;

  /// Target OS for kiosk/platform-specific export.
  final ExportTargetPlatform? targetPlatform;
}

/// Packs a project into a downloadable archive laid out like the real
/// application sources:
///
/// ```text
/// <Project>/
///   pom.xml                     (or build.gradle + settings.gradle)
///   README.md
///   .gitignore
///   project.json
///   src/main/java/...          generated + edited Java sources
///   src/main/resources/...     FXML scenes
/// ```
class ProjectExporter {
  const ProjectExporter();

  static const BuildFiles _buildFiles = BuildFiles();

  /// Suggested file name, e.g. `Demo.zip` or `Demo.tar.gz`.
  String fileName(Project project, ExportArchiveFormat format) =>
      '${project.name}.${format.extension}';

  /// Builds the archive bytes. Synchronous on purpose: the payloads are small
  /// and the result is handed straight to the file saver.
  Uint8List build(Project project, ExportOptions options) {
    final archive = Archive();
    final root = project.name;
    final added = <String>{};

    void add(String relPath, String content) {
      final path = '$root/$relPath';
      if (!added.add(path)) return;
      final bytes = utf8.encode(content);
      archive.addFile(ArchiveFile(path, bytes.length, bytes));
    }

    void addBytes(String relPath, List<int> bytes) {
      final path = '$root/$relPath';
      if (!added.add(path)) return;
      archive.addFile(ArchiveFile(path, bytes.length, bytes));
    }

    void addOverrideable(String relPath, String content) {
      add(relPath, project.sourceOverrides[relPath] ?? content);
    }

    for (final file in _buildFiles.generate(project, options.buildTool)) {
      addOverrideable(file.path, file.content);
    }

    add('project.json',
        const JsonEncoder.withIndent('  ').convert(project.toJson()));

    if (options.includeJavaSources) {
      for (final source in JavaGenerator.generate(project,
          kioskMode: options.kioskMode)) {
        addOverrideable(source.path, source.content);
      }
    }

    final packageDir = JavaGenerator.packageDir(project);
    for (final scene in project.scenes) {
      addOverrideable(
          'src/main/resources/$packageDir/${scene.name}.fxml', scene.fxml);
    }

    final appIconBytes = _decodeDataUrlBytes(project.appIconBase64) ?? _decodeDataUrlBytes(kDefaultAppIconDataUrl);
    if (appIconBytes != null) {
      addBytes('src/main/resources/app-icon.png', appIconBytes);
      final ico = _pngToIco(appIconBytes);
      if (ico != null) {
        addBytes('src/main/resources/app-icon.ico', ico);
      }
    }

    // Extra files stored in sourceOverrides (e.g. CSS, custom files) and any
    // overrides that were not emitted by the generators above.
    for (final entry in project.sourceOverrides.entries) {
      if (entry.key.endsWith('/')) continue;
      add(entry.key, entry.value);
    }

    final encoded = switch (options.format) {
      ExportArchiveFormat.zip => ZipEncoder().encode(archive),
      ExportArchiveFormat.tarGz =>
        GZipEncoder().encode(TarEncoder().encode(archive)),
    };
    if (encoded == null) {
      throw StateError('Failed to encode ${options.format.extension} archive');
    }
    return Uint8List.fromList(encoded);
  }

  static Uint8List? _decodeDataUrlBytes(String? dataUrl) {
    if (dataUrl == null) return null;
    final raw = dataUrl.trim();
    if (raw.isEmpty) return null;
    if (!raw.startsWith('data:image')) return null;
    final comma = raw.indexOf(',');
    if (comma < 0 || comma == raw.length - 1) return null;
    final payload = raw.substring(comma + 1);
    try {
      final bytes = base64Decode(payload);
      if (bytes.isEmpty) return null;
      // basic PNG signature check
      final isPng = bytes.length > 8 && bytes[0] == 0x89 && bytes[1] == 0x50 && bytes[2] == 0x4E && bytes[3] == 0x47;
      return isPng ? Uint8List.fromList(bytes) : null;
    } catch (_) {
      return null;
    }
  }

  /// Wraps PNG bytes into a minimal ICO container (PNG-compressed icon entry).
  /// Many Windows tools accept PNG-encoded ICO entries.
  static Uint8List? _pngToIco(Uint8List pngBytes) {
    // Validate PNG signature.
    if (pngBytes.length < 24 ||
        pngBytes[0] != 0x89 ||
        pngBytes[1] != 0x50 ||
        pngBytes[2] != 0x4E ||
        pngBytes[3] != 0x47) {
      return null;
    }
    int width = 0;
    int height = 0;
    try {
      // PNG IHDR: width/height at bytes 16..23 big-endian.
      width = (pngBytes[16] << 24) | (pngBytes[17] << 16) | (pngBytes[18] << 8) | pngBytes[19];
      height = (pngBytes[20] << 24) | (pngBytes[21] << 16) | (pngBytes[22] << 8) | pngBytes[23];
    } catch (_) {
      return null;
    }
    final w = width >= 256 ? 0 : width;
    final h = height >= 256 ? 0 : height;
    final header = BytesBuilder();
    // ICONDIR
    header.add([0, 0, 1, 0, 1, 0]);
    // ICONDIRENTRY
    header.add([w & 0xFF, h & 0xFF, 0, 0, 1, 0, 32, 0]);
    final size = pngBytes.length;
    header.add([size & 0xFF, (size >> 8) & 0xFF, (size >> 16) & 0xFF, (size >> 24) & 0xFF]);
    // offset = 6 (dir) + 16 (entry) = 22
    header.add([22, 0, 0, 0]);
    header.add(pngBytes);
    return header.toBytes();
  }
}