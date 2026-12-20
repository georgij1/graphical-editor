import 'dart:async';
import 'dart:convert';
import 'dart:ui' show Locale, Size;

import 'package:flutter/foundation.dart';

import '../ai/ai_client.dart';
import '../ai/translation_languages.dart';
import '../auth/api_client.dart';
import '../auth/oauth_callback.dart';
import '../build/build_client.dart';
import 'package:url_launcher/url_launcher.dart';
import '../fxml/fxml_parser.dart';
import '../fxml/fxml_serializer.dart';
import '../io/file_service.dart';
import '../io/local_store.dart';
import '../model/fxml_node.dart';
import '../project/java_generator.dart';
import '../project/build_files.dart';
import '../project/invite_link.dart';
import '../project/project.dart';
import '../project/project_history.dart';
import '../project/project_exporter.dart';
import '../project/project_storage.dart';
import '../render/fx_renderer.dart';
import 'build_analyzer.dart';
import 'fx_catalog.dart';
import '../l10n/app_localizations.dart';
import '../l10n/custom_language.dart';

enum AuthStatus { loading, signedOut, signedIn }

/// Central application state: the edited document, selection, undo history and
/// view options. The UI listens to this object via [ChangeNotifier].
class EditorController extends ChangeNotifier {
  EditorController({
    FileService? fileService,
    ProjectStorage? storage,
    ApiClient? api,
    KeyValueStore? tokenStore,
    InviteLinks? inviteLinks,
    this.buildClient,
  }) : _fileService = fileService ?? const FileService(),
       _projectStorage = storage ?? createProjectStorage(),
       _api = api ?? HttpApiClient(),
       _tokenStore = tokenStore ?? createKeyValueStore(),
       _inviteLinks = inviteLinks ?? createInviteLinks() {
    _document = FxmlDocument.empty();
    Future.microtask(() async {
      try {
        await _loadLanguage();
      } catch (_) {}
      try {
        await _loadTheme();
      } catch (_) {}
      try {
        await _loadSplit();
      } catch (_) {}
      try {
        await _loadSaveMode();
      } catch (_) {}
      try {
        await _loadAiChats();
      } catch (_) {}
      try {
        await initAuth();
      } catch (_) {}
      try {
        await loadWorkspace();
      } catch (_) {}
      try {
        await refreshCustomLanguages();
      } catch (_) {}
    });
  }

  final FileService _fileService;
  final ProjectStorage _projectStorage;
  final ApiClient _api;
  final KeyValueStore _tokenStore;

  /// Reads the invitation links from the address of the page.
  final InviteLinks _inviteLinks;

  /// Optional override of the build service client (used in tests).
  final BuildClient? buildClient;
  static const ProjectExporter _exporter = ProjectExporter();
  static const FxmlParser _parser = FxmlParser();
  static const FxmlSerializer _serializer = FxmlSerializer();

  late FxmlDocument _document;

  // ------------------------------------------------------------------ workspace
  final List<Project> _projects = <Project>[];
  Project? _currentProject;
  SceneFile? _activeScene;
  bool _projectsLoaded = false;
  bool _standaloneOpen = false;
  String _languageCode = 'en';
  Future<void> _persistChain = Future.value();
  int _persistGeneration = 0;
  DateTime? _lastHistoryAt;
  final Map<String, String> _historyFileSnapshots = <String, String>{};
  int _idCounter = 0;

  // ------------------------------------------------------------------------ auth
  AuthStatus _authStatus = AuthStatus.loading;
  bool _authDecided = false;
  bool _authBusy = false;
  String? _authError;
  String? _token;
  String? _userEmail;
  String? _userId;
  String? _avatar;
  List<OAuthProviderInfo> _oauthProviders = const <OAuthProviderInfo>[];

  List<Project> get projects => List.unmodifiable(_projects);
  Project? get currentProject => _currentProject;
  SceneFile? get activeScene => _activeScene;
  bool get projectsLoaded => _projectsLoaded;

  /// Identifier of the signed-in account; null while nobody is signed in.
  String? get userId => _userId;

  /// Storage scope of the current workspace: the account id, or the guest
  /// scope for work done without a sign-in.
  String get storageScope => _userId ?? guestScope;

  /// True when there is something to edit in the main pane: either an open
  /// project or a loose document opened from disk. When false the editor shows
  /// the project picker instead of an empty canvas.
  bool get hasOpenDocument => _currentProject != null || _standaloneOpen;

  String? get activeControllerClass => _activeScene?.controllerClass;

  AuthStatus get authStatus => _authStatus;
  bool get authBusy => _authBusy;
  String? get authError => _authError;
  String? get userEmail => _userEmail;
  String? get authToken => _token;
  bool get signedIn => _authStatus == AuthStatus.signedIn;
  bool get editorVisible => _authStatus == AuthStatus.signedIn;
  List<OAuthProviderInfo> get oauthProviders => List.unmodifiable(_oauthProviders);

  final List<FxmlDocument> _undoStack = <FxmlDocument>[];
  final List<FxmlDocument> _redoStack = <FxmlDocument>[];
  String? _lastEditKey;

  FxmlNode? _selected;
  String? _fileName;
  String? _looseDocument;
  String? _looseDocumentName;
  String? _homeIcon;

  String? get homeIcon => _homeIcon;
  void setHomeIcon(String? icon) {
    final next = (icon == null || icon.trim().isEmpty) ? null : icon.trim();
    if (_homeIcon == next) return;
    _homeIcon = next;
    _persist();
    notifyListeners();
  }

  /// Handler registered by the active code editor view to run "Fix with AI"
  /// against the live (possibly unsaved) editor content.
  Future<void> Function()? _aiFixHandler;
  Future<void> Function()? get aiFixHandler => _aiFixHandler;
  set aiFixHandler(Future<void> Function()? value) {
    if (identical(_aiFixHandler, value)) return;
    _aiFixHandler = value;
    notifyListeners();
  }

  bool get canRestoreOriginalRunScript {
    final path = openSource?.path ?? '';
    final lower = path.toLowerCase();
    return path == 'run.sh' ||
        path.endsWith('/run.sh') ||
        lower == 'run.bat' ||
        lower.endsWith('/run.bat') ||
        lower == 'pom.xml' ||
        lower.endsWith('/pom.xml');
  }

  void restoreOriginalRunScript() {
    final source = openSource;
    if (source == null) return;
    final path = source.path;
    final lower = path.toLowerCase();
    final isRunSh = path == 'run.sh' || path.endsWith('/run.sh');
    final isRunBat = lower == 'run.bat' || lower.endsWith('/run.bat');
    final isPom = lower == 'pom.xml' || lower.endsWith('/pom.xml');
    if (!isRunSh && !isRunBat && !isPom) return;
    final project = _currentProject;
    if (project == null) return;
    final targetName = isPom ? 'pom.xml' : (isRunBat ? 'run.bat' : 'run.sh');
    const buildFiles = BuildFiles();
    String original = isPom
        ? '<?xml version="1.0" encoding="UTF-8"?>\n<project/>'
        : (isRunBat
            ? '@echo off\r\n'
            : '#!/usr/bin/env bash\nset -e\ncd "\$(dirname "\$0")"\njava -jar app.jar\n');
    try {
      final generated = buildFiles.generate(
        project,
        isPom ? BuildTool.maven : BuildTool.maven,
      );
      for (final f in generated) {
        final fp = f.path.toLowerCase();
        if (fp == targetName || fp.endsWith('/$targetName')) {
          original = f.content;
          break;
        }
      }
    } catch (_) {}
    project.sourceOverrides[path] = original;
    _openSource = GeneratedFile(
      path: path,
      content: original,
      isJava: source.isJava,
      isXml: source.isXml,
      isFxml: source.isFxml,
    );
    if (_activeTabIndex >= 0 && _activeTabIndex < _openTabs.length) {
      _openTabs[_activeTabIndex] = _openSource!;
    }
    _codeEpoch++;
    _persist(explicit: true);
    _scheduleSharedPublish();
    notifyListeners();
  }

  bool get canSwitchToGradle {
    final path = openSource?.path ?? '';
    final lower = path.toLowerCase();
    return lower == 'pom.xml' || lower.endsWith('/pom.xml');
  }

  bool get canSwitchToPom {
    final path = openSource?.path ?? '';
    final lower = path.toLowerCase();
    return lower == 'build.gradle' ||
        lower.endsWith('/build.gradle') ||
        lower == 'settings.gradle' ||
        lower.endsWith('/settings.gradle');
  }

  void _removeOpenTabsForPaths(Iterable<String> paths) {
    final toRemove = paths.toSet();
    if (toRemove.isEmpty || _openTabs.isEmpty) return;
    final activePath =
        (_activeTabIndex >= 0 && _activeTabIndex < _openTabs.length)
            ? _openTabs[_activeTabIndex].path
            : null;
    _openTabs.removeWhere((f) => toRemove.contains(f.path));
    if (_openTabs.isEmpty) {
      _activeTabIndex = -1;
      _openSource = null;
      return;
    }
    if (activePath != null && !toRemove.contains(activePath)) {
      final idx = _openTabs.indexWhere((f) => f.path == activePath);
      _activeTabIndex = idx >= 0 ? idx : 0;
    } else {
      if (_activeTabIndex >= _openTabs.length) {
        _activeTabIndex = _openTabs.length - 1;
      }
      if (_activeTabIndex < 0) _activeTabIndex = 0;
    }
    _openSource = _openTabs[_activeTabIndex];
  }

  void switchToGradle() {
    final project = _currentProject;
    if (project == null) return;
    const buildFiles = BuildFiles();
    try {
      // Remove Maven build file(s).
      project.sourceOverrides.remove('pom.xml');
      _removeOpenTabsForPaths(const ['pom.xml']);

      project.buildTool = 'gradle';

      final generated = buildFiles.generate(project, BuildTool.gradle);
      GeneratedFile? buildGradle;
      for (final f in generated) {
        final p = f.path;
        if (p == 'build.gradle' ||
            p == 'settings.gradle' ||
            p.endsWith('/build.gradle') ||
            p.endsWith('/settings.gradle')) {
          project.sourceOverrides[p] = f.content;
        }
        if (p == 'build.gradle' || p.endsWith('/build.gradle')) {
          buildGradle = f;
        }
      }
      final target = buildGradle ??
          GeneratedFile(
            path: 'build.gradle',
            content: "plugins {\n    id 'java'\n}\n",
          );
      showSource(
        GeneratedFile(
          path: target.path,
          content: project.sourceOverrides[target.path] ?? target.content,
          isJava: false,
          isXml: false,
          isFxml: false,
        ),
      );
      _persist(explicit: true);
      _scheduleSharedPublish();
      notifyListeners();
    } catch (_) {}
  }

  void switchToPom() {
    final project = _currentProject;
    if (project == null) return;
    const buildFiles = BuildFiles();
    try {
      // Remove Gradle build files.
      project.sourceOverrides.remove('build.gradle');
      project.sourceOverrides.remove('settings.gradle');
      _removeOpenTabsForPaths(const ['build.gradle', 'settings.gradle']);

      project.buildTool = 'maven';

      final generated = buildFiles.generate(project, BuildTool.maven);
      GeneratedFile? pom;
      for (final f in generated) {
        final p = f.path;
        if (p == 'pom.xml' || p.endsWith('/pom.xml')) {
          pom = f;
          project.sourceOverrides[p] = f.content;
          break;
        }
      }
      final target = pom ??
          GeneratedFile(
            path: 'pom.xml',
            content: '<?xml version="1.0" encoding="UTF-8"?>\n<project/>',
            isXml: true,
          );
      showSource(
        GeneratedFile(
          path: target.path,
          content: project.sourceOverrides[target.path] ?? target.content,
          isJava: false,
          isXml: true,
          isFxml: false,
        ),
      );
      _persist(explicit: true);
      _scheduleSharedPublish();
      notifyListeners();
    } catch (_) {}
  }

  // Embedded AI chat panel state (shown left of the project tree).
  bool get aiFixPanelOpen => _aiChatPanelOpen;
  bool get aiChatPanelOpen => _aiChatPanelOpen;
  bool _aiChatPanelOpen = false;
  bool _aiChatFullScreen = false;
  bool get aiChatFullScreen => _aiChatFullScreen;

  String? _aiChatContextPath;
  String? get aiChatContextPath => _aiChatContextPath;
  String? _aiChatContextSource;
  String? get aiChatContextSource => _aiChatContextSource;
  List<String> _aiChatContextErrors = const <String>[];
  List<String> get aiChatContextErrors =>
      List<String>.unmodifiable(_aiChatContextErrors);
  void Function(String fixed)? _aiChatApply;
  void Function(String fixed)? get aiChatApply => _aiChatApply;

  /// Applies AI code to the currently open editor, registered by the editor
  /// widget itself. Used when the chat was not opened from an "AI fix" action.
  void Function(String fixed)? _aiApplyHandler;
  void Function(String fixed)? get aiApplyHandler => _aiApplyHandler;
  set aiApplyHandler(void Function(String fixed)? value) {
    _aiApplyHandler = value;
  }

  /// Whether a reply with code can be applied to an open document.
  bool get canApplyAiCode => _aiChatApply != null || _aiApplyHandler != null;
  String? _aiChatPendingPrompt;
  String? takeAiChatPendingPrompt() {
    final p = _aiChatPendingPrompt;
    _aiChatPendingPrompt = null;
    return p;
  }

  /// Carries a draft typed in the small embedded chat over to the full chat
  /// when it is expanded.
  void setAiChatPendingPrompt(String prompt) {
    _aiChatPendingPrompt = prompt;
  }

  String? get aiProjectIndex => _currentProject?.aiProjectIndex;
  DateTime? get aiProjectIndexAt => _currentProject?.aiProjectIndexAt;

  /// Collects the text files of [p] the project index is built from.
  Map<String, String> _projectFilesForIndex(Project p) {
    final files = <String, String>{};
    try {
      for (final f in JavaGenerator.generate(p, applyOverrides: false)) {
        files[f.path] = f.content;
      }
    } catch (_) {}
    try {
      final buildTool = p.buildTool == 'gradle' ? BuildTool.gradle : BuildTool.maven;
      for (final f in const BuildFiles().generate(p, buildTool)) {
        files.putIfAbsent(f.path, () => f.content);
      }
    } catch (_) {}
    // Override / real content wins over generated defaults.
    for (final e in p.sourceOverrides.entries) {
      files[e.key] = e.value;
    }
    for (final scene in p.scenes) {
      final scenePath = scene.name.endsWith('.fxml') ? scene.name : '${scene.name}.fxml';
      final path = 'src/main/resources/${p.package.replaceAll('.', '/')}/$scenePath';
      files.putIfAbsent(path, () => scene.fxml);
    }
    return files;
  }

  /// Builds the index locally. Used when the AI service is unreachable.
  String _buildLocalProjectIndex(Project p, Map<String, String> files) {
    final buf = StringBuffer();
    buf.writeln('Project index');
    buf.writeln('Name: ${p.name}');
    buf.writeln('Package: ${p.package}');
    buf.writeln('Main class: ${p.mainClass}');
    buf.writeln('Build: ${p.buildTool}');
    if (p.description.trim().isNotEmpty) {
      buf.writeln('Description: ${p.description.trim()}');
    }

    final paths = files.keys.toSet().toList()..sort();
    buf.writeln('Files (${paths.length}):');
    for (final path in paths) {
      buf.writeln('- $path');
    }

    // Include contents of important text files, bounded.
    const maxTotal = 60000;
    const maxFile = 6000;
    var total = 0;
    final included = <String>{};
    bool includeContent(String path, String content) {
      if (included.contains(path)) return false;
      final lower = path.toLowerCase();
      final isText = lower.endsWith('.java') ||
          lower.endsWith('.fxml') ||
          lower.endsWith('.xml') ||
          lower.endsWith('.gradle') ||
          lower.endsWith('.kts') ||
          lower.endsWith('.css') ||
          lower.endsWith('.properties') ||
          lower.endsWith('.md') ||
          lower.endsWith('.txt') ||
          lower.endsWith('.yml') ||
          lower.endsWith('.yaml') ||
          lower.endsWith('.gitignore') ||
          lower.endsWith('.json') ||
          lower.endsWith('.dart');
      if (!isText) return false;
      if (content.trim().isEmpty) return false;
      if (total >= maxTotal) return false;
      var body = content;
      if (body.length > maxFile) {
        body = '${body.substring(0, maxFile)}\n... [truncated]';
      }
      if (total + body.length > maxTotal) {
        final left = maxTotal - total;
        if (left < 200) return false;
        body = '${body.substring(0, left)}\n... [truncated]';
      }
      buf.writeln();
      buf.writeln('--- $path ---');
      buf.writeln(body);
      total += body.length;
      included.add(path);
      return true;
    }

    // Priority: scenes, then main/java/fxml, then rest.
    for (final scene in p.scenes) {
      includeContent('scenes/${scene.name}.fxml', scene.fxml);
    }
    final preferred = paths.where((p0) {
      final l = p0.toLowerCase();
      return l.endsWith('.java') || l.endsWith('.fxml') || l.endsWith('pom.xml') || l.endsWith('build.gradle') || l.endsWith('settings.gradle') || l.endsWith('build.gradle.kts') || l.endsWith('settings.gradle.kts');
    }).toList();
    for (final path in preferred) {
      includeContent(path, files[path] ?? '');
    }
    for (final path in paths) {
      includeContent(path, files[path] ?? '');
    }
    return buf.toString();
  }

  /// Builds the project index for the AI chat.
  ///
  /// The index is built by the AI service; when it is unreachable the same
  /// compact index is built locally. It contains the file tree and the
  /// contents of key text files (bounded).
  Future<String> indexProjectForAi() async {
    final p = _currentProject;
    if (p == null) {
      notifyListeners();
      return '';
    }
    final files = _projectFilesForIndex(p);
    String out = '';
    try {
      final result = await AiClient().indexProject(
        payload: <String, dynamic>{
          'projectId': p.id,
          'name': p.name,
          'package': p.package,
          'mainClass': p.mainClass,
          'description': p.description,
          'buildTool': p.buildTool,
          'files': <Map<String, String>>[
            for (final entry in files.entries)
              <String, String>{'path': entry.key, 'content': entry.value},
          ],
        },
        authToken: _token,
      );
      out = (result['text'] ?? '').toString();
    } catch (_) {
      out = '';
    }
    if (out.trim().isEmpty) out = _buildLocalProjectIndex(p, files);
    final now = DateTime.now();
    final p2 = _currentProject;
    if (p2 != null) {
      p2.aiProjectIndex = out;
      p2.aiProjectIndexAt = now;
      unawaited(_persist(explicit: true));
      _scheduleSharedPublish();
    }
    notifyListeners();
    return out;
  }

  Future<void>? _autoIndexFuture;

  /// Rebuilds the AI project index in the background when it is missing or
  /// older than [maxAge]. Called automatically when a project or the AI chat
  /// is opened, so the index is kept up to date without a button.
  void ensureAiProjectIndexFresh({
    Duration maxAge = const Duration(minutes: 5),
  }) {
    final p = _currentProject;
    if (p == null || _autoIndexFuture != null) return;
    final at = p.aiProjectIndexAt;
    final fresh = (p.aiProjectIndex ?? '').trim().isNotEmpty &&
        at != null &&
        DateTime.now().difference(at) < maxAge;
    if (fresh) return;
    _autoIndexFuture = _runAutoProjectIndex();
    unawaited(_autoIndexFuture);
  }

  Future<void> _runAutoProjectIndex() async {
    try {
      await indexProjectForAi();
    } finally {
      _autoIndexFuture = null;
    }
  }

  /// Waits until the current project has a usable index, so an AI request
  /// never goes out without the project context.
  Future<void> awaitAiProjectIndex() async {
    final p = _currentProject;
    if (p == null) return;
    final running = _autoIndexFuture;
    if (running != null) {
      await running;
      return;
    }
    if ((p.aiProjectIndex ?? '').trim().isNotEmpty) return;
    ensureAiProjectIndexFresh(maxAge: Duration.zero);
    await _autoIndexFuture;
  }

  void clearAiProjectIndex() {
    // Index is stored on the project; switching projects naturally switches it.
    notifyListeners();
  }

  final Map<String, List<String>> _aiProjectSuggestions = <String, List<String>>{};

  /// Cached AI suggestions of what to add or improve in [projectId].
  List<String>? aiProjectSuggestions(String projectId) =>
      _aiProjectSuggestions[projectId];

  void setAiProjectSuggestions(String projectId, List<String> suggestions) {
    _aiProjectSuggestions[projectId] = List<String>.unmodifiable(suggestions);
  }

  final List<AiChatSession> _aiChats = <AiChatSession>[];
  List<AiChatSession> get aiChats => List<AiChatSession>.unmodifiable(_aiChats);
  String? _activeAiChatId;
  String? get activeAiChatId => _activeAiChatId;
  AiChatSession? get activeAiChat {
    final id = _activeAiChatId;
    if (id == null) return null;
    for (final chat in _aiChats) {
      if (chat.id == id) return chat;
    }
    return null;
  }

  void openAiFixPanel({
    String? path,
    String? source,
    List<String>? errors,
    void Function(String fixed)? onApply,
    bool newChat = false,
  }) {
    openAiChatPanel(
      contextPath: path,
      contextSource: source,
      contextErrors: errors,
      onApply: onApply,
      newChat: newChat,
    );
  }

  void openAiChatPanel({
    String? contextPath,
    String? contextSource,
    List<String>? contextErrors,
    void Function(String fixed)? onApply,
    bool newChat = false,
    bool fullScreen = false,
  }) {
    _aiChatContextPath = contextPath;
    _aiChatContextSource = contextSource;
    _aiChatContextErrors = contextErrors == null
        ? const <String>[]
        : List<String>.from(contextErrors);
    _aiChatApply = onApply;
    if (newChat || _aiChats.isEmpty) {
      createAiChat();
    }
    _aiChatFullScreen = fullScreen;
    _aiChatPanelOpen = true;
    ensureAiProjectIndexFresh();
    notifyListeners();
  }

  void closeAiFixPanel() => closeAiChatPanel();

  void closeAiChatPanel() {
    if (!_aiChatPanelOpen && !_aiChatFullScreen) return;
    _aiChatPanelOpen = false;
    _aiChatFullScreen = false;
    notifyListeners();
  }

  void toggleAiChatFullScreen() {
    _aiChatFullScreen = !_aiChatFullScreen;
    notifyListeners();
  }

  void applyAiFixResult(String fixed) {
    final apply = _aiChatApply ?? _aiApplyHandler;
    if (apply != null) apply(fixed);
  }

  /// Records [code] as an applied AI code block on the current project so
  /// the "Applied" state survives reloads.
  void recordAppliedAiCode(String code) {
    final project = _currentProject;
    if (project == null || code.isEmpty) return;
    if (project.appliedAiCodeBlocks.contains(code)) return;
    project.appliedAiCodeBlocks.add(code);
    _persist(explicit: true);
  }

  void requestGenerateTestsForCurrentFile() {
    final path = codePath;
    final source = codeContent;
    createAiChat();
    openAiChatPanel(
      contextPath: path.isEmpty ? null : path,
      contextSource: source.isEmpty ? null : source,
      contextErrors: const <String>[],
    );
    _aiChatPendingPrompt =
        'Сгенерируй unit-тесты для этого файла. Верни полный код тестового класса.';
    notifyListeners();
  }

  void requestFixTestErrors({
    required String path,
    required String source,
    required List<String> reasons,
    required String output,
  }) {
    createAiChat();
    openAiChatPanel(
      contextPath: path,
      contextSource: source,
      contextErrors: reasons,
    );
    final buf = StringBuffer()
      ..writeln('Исправь ошибки в тесте. Верни полный исправленный код файла.');
    if (reasons.isNotEmpty) {
      buf.writeln();
      buf.writeln('Ключевые причины:');
      for (final r in reasons.take(8)) {
        buf.writeln('- $r');
      }
    }
    if (output.trim().isNotEmpty) {
      buf.writeln();
      buf.writeln('Вывод консоли:');
      buf.writeln('```');
      buf.writeln(output.length > 6000 ? '${output.substring(0, 6000)}\n...[truncated]' : output);
      buf.writeln('```');
    }
    _aiChatPendingPrompt = buf.toString();
    notifyListeners();
  }

  AiChatSession createAiChat({bool seedFromContext = false}) {
    final id = 'chat_${DateTime.now().microsecondsSinceEpoch}_${_aiChats.length}';
    final session = AiChatSession(id: id, title: 'New chat', messages: <AiChatMessage>[]);
    _aiChats.insert(0, session);
    _activeAiChatId = id;
    if (seedFromContext && (_aiChatContextSource ?? '').isNotEmpty) {
      final buf = StringBuffer()
        ..writeln('Help me with file: ${_aiChatContextPath ?? '(unknown)'}');
      if (_aiChatContextErrors.isNotEmpty) {
        buf.writeln('Issues:');
        for (final e in _aiChatContextErrors.take(10)) {
          buf.writeln('- $e');
        }
      }
      buf
        ..writeln()
        ..writeln('Current content:')
        ..writeln('```')
        ..writeln(_aiChatContextSource)
        ..writeln('```');
      session.messages.add(AiChatMessage(
        role: AiChatRole.user,
        content: buf.toString(),
        timestamp: DateTime.now(),
      ));
      final name = _aiChatContextPath?.split(RegExp(r'[\\/]')).last ?? 'file';
      session.title = 'Fix: $name';
    }
    _saveAiChats();
    notifyListeners();
    return session;
  }

  void selectAiChat(String id) {
    if (_activeAiChatId == id) return;
    _activeAiChatId = id;
    _saveAiChats();
    notifyListeners();
  }

  void deleteAiChat(String id) {
    _aiChats.removeWhere((c) => c.id == id);
    if (_activeAiChatId == id) {
      _activeAiChatId = _aiChats.isNotEmpty ? _aiChats.first.id : null;
    }
    _saveAiChats();
    notifyListeners();
  }

  void addAiChatMessage(String chatId, AiChatMessage message) {
    for (final chat in _aiChats) {
      if (chat.id == chatId) {
        chat.messages.add(message);
        if (chat.title == 'New chat' && message.role == AiChatRole.user) {
          final firstLine = message.content.trim().split('\n').first.trim();
          if (firstLine.isNotEmpty) {
            chat.title = firstLine.length > 42
                ? '${firstLine.substring(0, 39)}...'
                : firstLine;
          }
        }
        _saveAiChats();
        notifyListeners();
        return;
      }
    }
  }

  void notifyAiChatsChanged() => notifyListeners();

  void updateAiChatMessage(String chatId, AiChatMessage message, String content) {
    for (final chat in _aiChats) {
      if (chat.id == chatId) {
        final idx = chat.messages.indexWhere((m) => identical(m, message));
        if (idx < 0) return;
        chat.messages[idx].content = content;
        _saveAiChats();
        notifyListeners();
        return;
      }
    }
  }

  void setAiChatMessageVersion(String chatId, AiChatMessage message, int version) {
    for (final chat in _aiChats) {
      if (chat.id == chatId) {
        final idx = chat.messages.indexWhere((m) => identical(m, message));
        if (idx < 0) return;
        chat.messages[idx].selectVersion(version);
        _saveAiChats();
        notifyListeners();
        return;
      }
    }
  }

  void persistAiChats() => _saveAiChats();

  void _saveAiChats() {
    try {
      final data = <String, dynamic>{
        'activeId': _activeAiChatId,
        'chats': <Map<String, dynamic>>[
          for (final chat in _aiChats)
            <String, dynamic>{
              'id': chat.id,
              'title': chat.title,
              'messages': <Map<String, dynamic>>[
                for (final m in chat.messages)
                  <String, dynamic>{
                    'role': m.role == AiChatRole.user ? 'user' : 'assistant',
                    'content': m.content,
                    'ts': m.timestamp.millisecondsSinceEpoch,
                    if (m.images.isNotEmpty) 'images': m.images,
                    if (m.versions.length > 1) 'versions': m.versions,
                    if (m.versions.length > 1) 'activeVersion': m.activeVersion,
                  },
              ],
            },
        ],
      };
      _tokenStore.write(_aiChatsKey, jsonEncode(data));
    } catch (_) {}
  }

  Future<void> _loadAiChats() async {
    final raw = await _tokenStore.read(_aiChatsKey);
    if (raw == null || raw.isEmpty) return;
    try {
      final decoded = jsonDecode(raw);
      if (decoded is! Map) return;
      final map = Map<String, dynamic>.from(decoded);
      final chatsRaw = map['chats'];
      if (chatsRaw is! List) return;
      final loaded = <AiChatSession>[];
      for (final item in chatsRaw) {
        if (item is! Map) continue;
        final cm = Map<String, dynamic>.from(item);
        final id = cm['id']?.toString();
        if (id == null || id.isEmpty) continue;
        final title = (cm['title']?.toString().trim().isNotEmpty ?? false)
            ? cm['title'].toString()
            : 'New chat';
        final messages = <AiChatMessage>[];
        final msgsRaw = cm['messages'];
        if (msgsRaw is List) {
          for (final m in msgsRaw) {
            if (m is! Map) continue;
            final mm = Map<String, dynamic>.from(m);
            final roleStr = mm['role']?.toString();
            final content = mm['content']?.toString() ?? '';
            final tsVal = mm['ts'];
            int ts;
            if (tsVal is int) {
              ts = tsVal;
            } else if (tsVal is num) {
              ts = tsVal.toInt();
            } else {
              ts = int.tryParse(tsVal?.toString() ?? '') ??
                  DateTime.now().millisecondsSinceEpoch;
            }
            final images = <String>[];
            final imagesRaw = mm['images'];
            if (imagesRaw is List) {
              for (final img in imagesRaw) {
                final s = img?.toString() ?? '';
                if (s.isNotEmpty) images.add(s);
              }
            }
            final versions = <String>[];
            final versionsRaw = mm['versions'];
            if (versionsRaw is List) {
              for (final v in versionsRaw) {
                versions.add(v?.toString() ?? '');
              }
            }
            final activeVersionRaw = mm['activeVersion'];
            final activeVersion = activeVersionRaw is int
                ? activeVersionRaw
                : int.tryParse(activeVersionRaw?.toString() ?? '') ?? 0;
            messages.add(AiChatMessage(
              role: roleStr == 'assistant' ? AiChatRole.assistant : AiChatRole.user,
              content: content,
              timestamp: DateTime.fromMillisecondsSinceEpoch(ts),
              images: images,
              versions: versions.isEmpty ? null : versions,
              activeVersion: activeVersion,
            ));
          }
        }
        loaded.add(AiChatSession(id: id, title: title, messages: messages));
      }
      if (loaded.isEmpty) return;
      _aiChats
        ..clear()
        ..addAll(loaded);
      final active = map['activeId']?.toString();
      if (active != null && _aiChats.any((c) => c.id == active)) {
        _activeAiChatId = active;
      } else {
        _activeAiChatId = _aiChats.first.id;
      }
    } catch (_) {}
  }
  bool _dirty = false;
  GeneratedFile? _openSource;
  final List<GeneratedFile> _openTabs = <GeneratedFile>[];
  int _activeTabIndex = -1;
  bool _codeMode = false;
  int _codeEpoch = 0;
  double _zoom = 1.0;
  bool _showGrid = true;
  final double _gridSize = 10;

  /// Result of the last project validation. Recomputed on every save, so the
  /// editor shows build problems (missing imports, wrong controllers, invalid
  /// package…) as soon as they appear — not only when exporting.
  BuildReport? _validation;

  /// Participants currently in the open project (presence). Refreshed by the
  /// heartbeat timer; empty when no project is open or the user is offline.
  List<Map<String, dynamic>> _onlineParticipants =
      const <Map<String, dynamic>>[];

  /// Timer that announces our presence and refreshes the list of the others.
  Timer? _presenceTimer;
  // ------------------------------------------------------------------ getters

  FxmlDocument get document => _document;
  FxmlNode get root => _document.root;
  FxmlNode? get selected => _selected;
  String? get fileName => _fileName;
  bool get dirty => _dirty;
  GeneratedFile? get openSource => _openSource;

  /// Files currently open in tabs in the code editor.
  List<GeneratedFile> get openTabs => List<GeneratedFile>.unmodifiable(_openTabs);

  /// Index of the active tab, or -1 when editing a scene's FXML directly.
  int get activeTabIndex => _activeTabIndex;

  /// The up-to-date validation of the open project, or null when no project
  /// is open.
  BuildReport? get validation => _validation;

  /// Participants currently in the open project (presence), including the
  /// current user. Empty when no project is open or the user is offline.
  List<Map<String, dynamic>> get onlineParticipants => _onlineParticipants;

  /// Remote participants excluding the current user, with their cursor positions.
  List<Map<String, dynamic>> get remoteCursors =>
      _onlineParticipants.where((p) => p['id'] != _userId).toList();

  double? _cursorX;
  double? _cursorY;
  bool _cursorVisible = false;
  DateTime? _cursorLastMoved;

  void setCursorPosition(double x, double y) {
    _cursorX = x;
    _cursorY = y;
    _cursorVisible = true;
    _cursorLastMoved = DateTime.now();
  }

  void clearCursorPosition() {
    // Keep the last position visible for 5 minutes after the mouse leaves.
    _cursorLastMoved = DateTime.now();
  }

  /// True when the main pane shows the text editor instead of the canvas.
  bool get codeMode => _codeMode;

  /// Bumped whenever the code editor must reload its text (tab opened, another
  /// file selected); used as part of the editor widget key.
  int get codeEpoch => _codeEpoch;
  double get zoom => _zoom;
  bool get showGrid => _showGrid;
  double get gridSize => _gridSize;
  bool get canUndo => _undoStack.isNotEmpty;
  bool get canRedo => _redoStack.isNotEmpty;
  int get nodeCount => _document.allNodes.length;

  String get displayTitle {
    final project = _currentProject;
    if (_codeMode) {
      if (project != null) {
        return project.name;
      }
      if (_standaloneOpen) {
        return '${_fileName ?? "Untitled"}.fxml${_dirty ? " •" : ""}';
      }
      return codePath;
    }
    final scene = _activeScene;
    if (project != null && scene != null) {
      return '${project.name}${_dirty ? " •" : ""}';
    }
    if (project != null) return project.name;
    if (!_projectsLoaded) return 'Loading…';
    if (_standaloneOpen) {
      return '${_fileName ?? "Untitled"}.fxml${_dirty ? " •" : ""}';
    }
    return 'Projects';
  }

  /// Repository-style path of the file currently shown by the code editor.
  String get codePath {
    final source = _openSource;
    if (source != null) return source.path;
    final project = _currentProject;
    final scene = _activeScene;
    if (project != null && scene != null) {
      return 'src/main/resources/${JavaGenerator.packageDir(project)}/${scene.name}.fxml';
    }
    return '${_fileName ?? "untitled"}.fxml';
  }

  /// True when the editor shows a generated source (read from the tree) that
  /// has no visual canvas form (Java or build files). FXML scenes keep their
  /// Canvas/Code switch even in code mode.
  bool get codeIsJava => _openSource != null && !(_openSource!.isFxml);

  /// True when an FXML document is currently open (a scene or an FXML source
  /// file from the tree) and actually shown. Used to gate canvas-only controls.
  bool get hasOpenFxml {
    if (_openTabs.isEmpty) return false;
    if (_codeMode) {
      return _openSource != null && _openSource!.isFxml;
    }
    return _activeScene != null;
  }

  /// True when the opened source is a Java file (validated as Java).
  bool get codeIsJavaSource => _openSource?.isJava ?? false;

  /// True when the opened file looks like a Java test file.
  bool get isOpenJavaTestFile {
    final source = _openSource;
    if (source == null || !source.isJava) return false;
    final p = source.path.replaceAll('\\', '/').toLowerCase();
    final name = p.split('/').last;
    if (p.contains('/src/test/')) return true;
    return name.endsWith('test.java') ||
        name.endsWith('tests.java') ||
        name.endsWith('it.java');
  }

  /// True when the opened source is an XML file (validated as XML).
  bool get codeIsXmlSource => _openSource?.isXml ?? false;

  /// The current text of the file shown by the code editor. For FXML this is
  /// derived from the live document; for Java it is the (possibly overridden)
  /// generated source.
  String get codeContent => _openSource?.content ?? serialize();

  /// The default canvas size derived from the root node.
  double get canvasWidth =>
      _num(_document.root.attributes['prefWidth']) ??
      _num(_document.root.attributes['width']) ??
      800;

  double get canvasHeight =>
      _num(_document.root.attributes['prefHeight']) ??
      _num(_document.root.attributes['height']) ??
      600;

  FxRenderContext buildRenderContext({String Function(String)? tr}) =>
      FxRenderContext(
        selected: _selected,
        zoom: _zoom,
        showGrid: _showGrid,
        gridSize: _gridSize,
        canvasSize: Size(canvasWidth, canvasHeight),
        onSelect: select,
        onBeginEdit: onBeginEdit,
        onModelChanged: onModelChanged,
        tr: tr,
      );

  double? _num(String? value) => value == null ? null : double.tryParse(value);

  // ---------------------------------------------------------------- selection

  void select(FxmlNode? node) {
    if (identical(node, _selected)) return;
    _selected = node;
    _endEditChain();
    notifyListeners();
  }

  // ------------------------------------------------------------------ history

  void onBeginEdit() {
    _pushUndo();
    notifyListeners();
  }

  /// Coalesces repeated edits to the same property into a single undo entry.
  void beginEdit([String? key]) {
    if (key != null && key == _lastEditKey) return;
    _lastEditKey = key;
    _pushUndo();
  }

  void _endEditChain() => _lastEditKey = null;

  void _pushUndo() {
    _undoStack.add(_document.deepCopy());
    if (_undoStack.length > 100) _undoStack.removeAt(0);
    _redoStack.clear();
  }

  void onModelChanged() {
    _dirty = true;
    _flushToScene();
    _persist();
    notifyListeners();
  }

  void undo() {
    if (_undoStack.isEmpty) return;
    _redoStack.add(_document.deepCopy());
    _document = _undoStack.removeLast();
    _selected = null;
    _dirty = true;
    _flushToScene();
    _persist();
    _endEditChain();
    notifyListeners();
  }

  void redo() {
    if (_redoStack.isEmpty) return;
    _undoStack.add(_document.deepCopy());
    _document = _redoStack.removeLast();
    _selected = null;
    _dirty = true;
    _flushToScene();
    _persist();
    _endEditChain();
    notifyListeners();
  }

  // ------------------------------------------------------------------- files

  void newDocument() {
    _flushToScene();
    _pushUndo();
    _document = FxmlDocument.empty();
    _selected = null;
    _fileName = null;
    _currentProject = null;
    _activeScene = null;
    _standaloneOpen = true;
    _dirty = false;
    _validation = null;
    _onlineParticipants = const <Map<String, dynamic>>[];
    _stopPresence();
    _endEditChain();
    notifyListeners();
  }

  void loadExample() {
    _pushUndo();
    _document = _parser.parse(exampleFxml);
    _selected = null;
    _fileName = 'example';
    _standaloneOpen = true;
    _dirty = false;
    _flushToScene();
    _persist();
    _endEditChain();
    notifyListeners();
  }

  bool loadFromString(String source, {String? fileName}) {
    try {
      _pushUndo();
      _document = _parser.parse(source);
      _selected = null;
      _fileName = fileName;
      _openSource = null;
      _dirty = false;
      _flushToScene();
      _persist();
      _endEditChain();
      notifyListeners();
      return true;
    } catch (_) {
      _undoStack.removeLast();
      return false;
    }
  }

  Future<bool> openFile() async {
    final picked = await _fileService.open();
    if (picked == null) return false;
    final name = picked.fileName.replaceAll(
      RegExp(r'\.fxml$', caseSensitive: false),
      '',
    );
    final ok = loadFromString(picked.content, fileName: name);
    if (ok) {
      _standaloneOpen = true;
      notifyListeners();
    }
    return ok;
  }

  String serialize() => _serializer.serialize(_document);

  // ----------------------------------------------------------------- code tabs

  /// Switches the main pane between the visual canvas and the code editor.
  void setCodeMode(bool value) {
    if (_codeMode == value) return;
    _codeMode = value;
    if (value) {
      // Opening code mode for a scene creates a tab for its FXML, just like
      // opening a Java/build file from the tree.
      if (_openSource == null && _currentProject != null && _activeScene != null) {
        final path = codePath;
        final content = serialize();
        final file = GeneratedFile(path: path, content: content, isXml: true, isFxml: true);
        final idx = _openTabs.indexWhere((f) => f.path == path);
        if (idx >= 0) {
          _openTabs[idx] = file;
          _activeTabIndex = idx;
        } else {
          _openTabs.add(file);
          _activeTabIndex = _openTabs.length - 1;
        }
        _openSource = _openTabs[_activeTabIndex];
      }
      _codeEpoch++;
    }
    notifyListeners();
  }

  /// Opens a generated Java file for editing in the code editor.
  void showSource(GeneratedFile file) {
    final idx = _openTabs.indexWhere((f) => f.path == file.path);
    if (idx >= 0) {
      _openTabs[idx] = file;
      _activeTabIndex = idx;
    } else {
      _openTabs.add(file);
      _activeTabIndex = _openTabs.length - 1;
    }
    _openSource = _openTabs[_activeTabIndex];
    _codeMode = true;
    _codeEpoch++;
    notifyListeners();
  }

  /// Opens the active scene's FXML source for editing in the code editor.
  void editSceneSource() {
    final project = _currentProject;
    final scene = _activeScene;
    if (project != null && scene != null) {
      final path = 'src/main/resources/${JavaGenerator.packageDir(project)}/${scene.name}.fxml';
      final file = GeneratedFile(
        path: path,
        content: serialize(),
        isXml: true,
        isFxml: true,
      );
      final idx = _openTabs.indexWhere((f) => f.path == path);
      if (idx >= 0) {
        _openTabs[idx] = file;
        _activeTabIndex = idx;
      } else {
        _openTabs.add(file);
        _activeTabIndex = _openTabs.length - 1;
      }
      _openSource = _openTabs[_activeTabIndex];
      _codeMode = true;
      _codeEpoch++;
      notifyListeners();
      return;
    }
    setCodeMode(true);
  }

  /// Stops showing a generated Java file (the code editor falls back to the
  /// active scene's FXML).
  void closeSource() {
    if (_activeTabIndex >= 0 && _activeTabIndex < _openTabs.length) {
      closeTab(_activeTabIndex);
      return;
    }
    _openSource = null;
    _activeTabIndex = -1;
    _codeMode = false;
    _codeEpoch++;
    notifyListeners();
  }

  /// Closes the tab at [index].
  void closeTab(int index) {
    if (index < 0 || index >= _openTabs.length) return;
    _openTabs.removeAt(index);
    if (_openTabs.isEmpty) {
      _openSource = null;
      _activeTabIndex = -1;
      _codeMode = false;
    } else {
      if (_activeTabIndex >= _openTabs.length) {
        _activeTabIndex = _openTabs.length - 1;
      }
      if (_activeTabIndex < 0) _activeTabIndex = 0;
      _openSource = _openTabs[_activeTabIndex];
    }
    _codeEpoch++;
    notifyListeners();
  }

  /// Activates the tab at [index].
  void activateTab(int index) {
    if (index < 0 || index >= _openTabs.length) return;
    _activeTabIndex = index;
    final tab = _openTabs[index];
    if (tab.isFxml) {
      final project = _currentProject;
      SceneFile? scene;
      if (project != null) {
        final pkgDir = JavaGenerator.packageDir(project);
        for (final s in project.scenes) {
          final scenePath = 'src/main/resources/$pkgDir/${s.name}.fxml';
          if (scenePath == tab.path) {
            scene = s;
            break;
          }
        }
      }
      if (scene != null) {
        if (!identical(scene, _activeScene)) {
          _flushToScene();
          _undoStack.clear();
          _redoStack.clear();
          _document = _parser.parse(scene.fxml);
          _activeScene = scene;
          _fileName = scene.name;
          _selected = null;
          _dirty = false;
          _endEditChain();
        }
        var content = serialize();
        if (content.trim().isEmpty) {
          content = scene.fxml.trim().isNotEmpty ? scene.fxml : tab.content;
        }
        final refreshed = GeneratedFile(
          path: tab.path,
          content: content,
          isXml: true,
          isFxml: true,
        );
        _openTabs[index] = refreshed;
        _openSource = refreshed;
      } else {
        final refreshed = GeneratedFile(
          path: tab.path,
          content: tab.content,
          isXml: tab.isXml,
          isFxml: tab.isFxml,
          isJava: tab.isJava,
        );
        _openTabs[index] = refreshed;
        _openSource = refreshed;
      }
    } else {
      // Use the tab's own stored content; do not derive from current FXML scene.
      final refreshed = GeneratedFile(
        path: tab.path,
        content: tab.content,
        isJava: tab.isJava,
        isXml: tab.isXml,
        isFxml: tab.isFxml,
      );
      _openTabs[index] = refreshed;
      _openSource = refreshed;
    }
    _codeMode = true;
    _codeEpoch++;
    notifyListeners();
  }

  /// Commits the given text to whichever file the code editor is showing.
  /// Returns false when the FXML source could not be parsed.
  bool applyCode(String text) {
    final source = _openSource;
    if (source == null) return applyFxmlSource(text);
    if (source.isFxml) return applyFxmlSource(text);
    return applyJavaSource(source.path, text);
  }

  /// Applies [text] to [path] without changing the currently active/open source.
  /// Used when flushing edits for a file that is no longer the active one.
  bool applyCodeToPath(String path, String text) {
    final source = _openSource;
    if (source != null && source.path == path) {
      return applyCode(text);
    }
    final project = _currentProject;
    if (project == null) return false;

    // Update matching open tab content (keep its flags).
    final tabIndex = _openTabs.indexWhere((f) => f.path == path);
    GeneratedFile? tabFile;
    if (tabIndex >= 0) {
      final old = _openTabs[tabIndex];
      tabFile = GeneratedFile(
        path: old.path,
        content: text,
        isJava: old.isJava,
        isXml: old.isXml,
        isFxml: old.isFxml,
      );
      _openTabs[tabIndex] = tabFile;
    }

    final isFxml = tabFile?.isFxml ?? path.toLowerCase().endsWith('.fxml');
    if (isFxml) {
      // If this FXML belongs to a known scene, update that scene's stored FXML.
      // Only reparse live document if it is the active scene.
      final pkgDir = JavaGenerator.packageDir(project);
      for (var i = 0; i < project.scenes.length; i++) {
        final scene = project.scenes[i];
        final scenePath = 'src/main/resources/$pkgDir/${scene.name}.fxml';
        if (scenePath == path) {
          project.scenes[i] = SceneFile(
            name: scene.name,
            fxml: text,
            controllerClass: scene.controllerClass,
          );
          if (identical(scene, _activeScene) || _activeScene?.name == scene.name) {
            // Active scene: update document state.
            _activeScene = project.scenes[i];
            _document = _parser.parse(text);
            _fileName = project.scenes[i].name;
            _dirty = false;
          }
          _persist();
          _scheduleSharedPublish();
          return true;
        }
      }
      // Non-scene FXML file: store as override if applicable.
      project.sourceOverrides[path] = text;
      _persist();
      _scheduleSharedPublish();
      return true;
    }

    // Non-FXML: mirror applyJavaSource persistence logic without touching active source.
    String? fallback;
    for (final file in JavaGenerator.generate(project, applyOverrides: false)) {
      if (file.path == path) {
        fallback = file.content;
        break;
      }
    }
    if (fallback == null) {
      for (final file in const BuildFiles().generate(project, BuildTool.maven)) {
        if (file.path == path) {
          fallback = file.content;
          break;
        }
      }
    }
    if (fallback != null && fallback == text) {
      project.sourceOverrides.remove(path);
    } else {
      project.sourceOverrides[path] = text;
    }
    _persist();
    _scheduleSharedPublish();
    return true;
  }

  /// Stores a hand-edited Java source on the project. Editing it back to the
  /// generated content removes the override so the file tracks generation.
  bool applyJavaSource(String path, String content) {
    final project = _currentProject;
    if (project == null) return false;
    String? fallback;
    for (final file in JavaGenerator.generate(project, applyOverrides: false)) {
      if (file.path == path) {
        fallback = file.content;
        break;
      }
    }
    if (fallback == null) {
      for (final file in const BuildFiles().generate(
        project,
        BuildTool.maven,
      )) {
        if (file.path == path) {
          fallback = file.content;
          break;
        }
      }
    }
    if (fallback != null && fallback == content) {
      project.sourceOverrides.remove(path);
    } else {
      project.sourceOverrides[path] = content;
    }
    final old = _openSource;
    _openSource = GeneratedFile(
      path: path,
      content: content,
      isJava: old?.isJava ?? path.endsWith('.java'),
      isXml: old?.isXml ?? (path.endsWith('.xml') || path.endsWith('.fxml')),
      isFxml: old?.isFxml ?? path.endsWith('.fxml'),
    );
    if (_activeTabIndex >= 0 && _activeTabIndex < _openTabs.length) {
      _openTabs[_activeTabIndex] = _openSource!;
    }
    _persist();
    _scheduleSharedPublish();
    notifyListeners();
    return true;
  }

  /// Replaces the current document with the given FXML source.
  bool applyFxmlSource(String source) {
    final ok = loadFromString(source, fileName: _fileName);
    if (ok) {
      if (_openSource != null) {
        _openSource = GeneratedFile(
          path: _openSource!.path,
          content: source,
          isJava: _openSource!.isJava,
          isXml: _openSource!.isXml,
          isFxml: _openSource!.isFxml,
        );
        if (_activeTabIndex >= 0 && _activeTabIndex < _openTabs.length) {
          _openTabs[_activeTabIndex] = _openSource!;
        }
      }
      notifyListeners();
    }
    return ok;
  }

  // ------------------------------------------------------------------------ ui

  static const String _languageKey = 'app_lang';
  static const String _customLanguagesKey = 'custom_languages_v1';

  final List<CustomLanguage> _customLanguages = <CustomLanguage>[];
  List<CustomLanguage> get customLanguages => List.unmodifiable(_customLanguages);

  bool canManageCustomLanguage(CustomLanguage lang) {
    if (lang.ownerId.isEmpty && lang.ownerEmail.isEmpty) return true;
    if (_userId != null && _userId!.isNotEmpty && lang.ownerId == _userId) return true;
    if (_userEmail != null && _userEmail!.isNotEmpty && lang.ownerEmail == _userEmail) return true;
    return false;
  }

  /// BCP-47 locale used by the whole UI (`en`, `ru`, or custom id).
  String get languageCode => _languageCode;

  Locale get locale {
    if (_languageCode.startsWith('custom_')) return const Locale('en');
    return Locale(_languageCode);
  }

  bool get isRussian => _languageCode == 'ru';

  CustomLanguage? get activeCustomLanguage {
    for (final l in _customLanguages) {
      if (l.id == _languageCode) return l;
    }
    return null;
  }

  bool _isSupportedLanguageCode(String code) {
    if (code == 'en' || code == 'ru') return true;
    return _customLanguages.any((l) => l.id == code);
  }

  /// Languages the AI chat can translate to: the interface languages plus the
  /// custom languages configured for this account.
  List<TranslationLanguage> get translationLanguages => <TranslationLanguage>[
        kEnglishLanguage,
        kRussianLanguage,
        for (final language in _customLanguages)
          if (language.id.trim().isNotEmpty && language.name.trim().isNotEmpty)
            TranslationLanguage(
              language.id,
              language.name.trim(),
              language.name.trim(),
            ),
      ];

  /// Switches the interface language and persists the choice for later runs.
  Future<void> setLanguage(String code) async {
    if (!_isSupportedLanguageCode(code)) return;
    if (_languageCode == code) return;
    _languageCode = code;
    final custom = activeCustomLanguage;
    AppLocalizations.configureCustomLanguage(
      code: code.startsWith('custom_') ? code : '',
      mapping: custom?.mapping ?? const <String, String>{},
    );
    await _tokenStore.write(_languageKey, code);
    notifyListeners();
  }

  Future<void> _loadLanguage() async {
    await _loadCustomLanguages();
    final stored = await _tokenStore.read(_languageKey);
    if (stored == null || !_isSupportedLanguageCode(stored)) return;
    _languageCode = stored;
    final custom = activeCustomLanguage;
    AppLocalizations.configureCustomLanguage(
      code: stored.startsWith('custom_') ? stored : '',
      mapping: custom?.mapping ?? const <String, String>{},
    );
    notifyListeners();
  }

  Future<void> _loadCustomLanguages() async {
    final raw = await _tokenStore.read(_customLanguagesKey);
    _customLanguages.clear();
    if (raw != null && raw.isNotEmpty) {
      try {
        final decoded = jsonDecode(raw);
        if (decoded is List) {
          for (final item in decoded) {
            if (item is Map) {
              _customLanguages.add(CustomLanguage.fromJson(Map<String, dynamic>.from(item)));
            }
          }
        }
      } catch (_) {}
    }
  }

  Future<void> _persistCustomLanguages() async {
    await _tokenStore.write(
      _customLanguagesKey,
      jsonEncode([for (final l in _customLanguages) l.toJson()]),
    );
  }

  Future<void> refreshCustomLanguages() async {
    final token = _token;
    if (token == null) return;
    final result = await _api.listCustomLanguages(token);
    if (!result.isOk || result.value == null) return;
    // Keep local-only languages, but refresh/insert server-visible ones.
    final remote = result.value!;
    final remoteIds = remote.map((e) => e.id).toSet();
    _customLanguages.removeWhere((l) => l.isPublic && !remoteIds.contains(l.id) && l.ownerId != _userId);
    for (final item in remote) {
      final idx = _customLanguages.indexWhere((l) => l.id == item.id);
      if (idx >= 0) {
        _customLanguages[idx] = item;
      } else {
        _customLanguages.add(item);
      }
    }
    await _persistCustomLanguages();
  }

  Future<CustomLanguage?> saveCustomLanguage(CustomLanguage lang, {bool publish = false}) async {
    final token = _token;
    final toSave = CustomLanguage(
      id: lang.id.isEmpty ? 'custom_${DateTime.now().millisecondsSinceEpoch}' : lang.id,
      name: lang.name.trim().isEmpty ? 'Custom language' : lang.name.trim(),
      ownerEmail: _userEmail ?? lang.ownerEmail,
      ownerId: _userId ?? lang.ownerId,
      isPublic: publish,
      mapping: Map<String, String>.from(lang.mapping),
    );
    if (token != null) {
      final result = await _api.saveCustomLanguage(token, toSave);
      if (result.isOk && result.value != null) {
        final saved = result.value!;
        final idx = _customLanguages.indexWhere((l) => l.id == saved.id);
        if (idx >= 0) {
          _customLanguages[idx] = saved;
        } else {
          _customLanguages.add(saved);
        }
        await _persistCustomLanguages();
        notifyListeners();
        return saved;
      }
    }
    final idx = _customLanguages.indexWhere((l) => l.id == toSave.id);
    if (idx >= 0) {
      _customLanguages[idx] = toSave;
    } else {
      _customLanguages.add(toSave);
    }
    await _persistCustomLanguages();
    notifyListeners();
    return toSave;
  }

  Future<void> deleteCustomLanguage(String id) async {
    final token = _token;
    if (token != null) {
      await _api.deleteCustomLanguage(token, id);
    }
    _customLanguages.removeWhere((l) => l.id == id);
    if (_languageCode == id) {
      _languageCode = 'en';
      AppLocalizations.configureCustomLanguage();
      await _tokenStore.write(_languageKey, _languageCode);
    }
    await _persistCustomLanguages();
    notifyListeners();
  }

  static const String _themeKey = 'app_theme';
  static const String _saveModeKey = 'editor_save_mode';

  /// Theme preference: `system`, `light` or `dark`.
  String get themeSetting => _themeSetting;

  String _themeSetting = 'system';

  bool get isDarkTheme => _themeSetting == 'dark';
  bool get isLightTheme => _themeSetting == 'light';

  /// Switches the colour theme and persists the choice for later runs.
  Future<void> setTheme(String value) async {
    if (value != 'system' && value != 'light' && value != 'dark') return;
    if (_themeSetting == value) return;
    _themeSetting = value;
    await _tokenStore.write(_themeKey, value);
    notifyListeners();
  }

  Future<void> _loadTheme() async {
    final stored = await _tokenStore.read(_themeKey);
    if (stored == null ||
        (stored != 'system' && stored != 'light' && stored != 'dark')) {
      return;
    }
    _themeSetting = stored;
    notifyListeners();
  }

  // ---------------------------------------------------------------- save mode

  /// How document changes are persisted: `auto` or `shortcut` (Ctrl+S).
  String _saveMode = 'auto';
  String get saveMode => _saveMode;

  bool get isAutoSaveMode => _saveMode == 'auto';
  bool get isShortcutSaveMode => _saveMode == 'shortcut';

  Future<void> setSaveMode(String value) async {
    if (value != 'auto' && value != 'shortcut') return;
    if (_saveMode == value) return;
    _saveMode = value;
    await _tokenStore.write(_saveModeKey, value);
    notifyListeners();
  }

  Future<void> _loadSaveMode() async {
    final stored = await _tokenStore.read(_saveModeKey);
    if (stored == 'button') {
      _saveMode = 'shortcut';
      notifyListeners();
      return;
    }
    if (stored != 'auto' && stored != 'shortcut') {
      return;
    }
    _saveMode = stored!;
    notifyListeners();
  }

  static const String _splitKey = 'project_split_v2';
  static const String _rightPanelWidthKey = 'right_panel_width';
  static const String _leftPanelWidthKey = 'left_panel_width';
  static const String _projectSettingsSectionsKey = 'project_settings_sections_v1';
  static const String _aiChatsKey = 'ai_chats_v1';
  static const String _aiCustomModelsKey = 'ai_custom_models_v1';
  static const String _aiHiddenModelsKey = 'ai_hidden_models_v1';
  static const String _aiHiddenDefaultsSeededKey = 'ai_hidden_defaults_seeded_v1';

  /// Share of the right column given to the project tree, or null while the
  /// divider has not been dragged and the pane should fit its content.
  double? get treeFraction => _treeFraction;
  double? _treeFraction;

  double get rightPanelWidth => _rightPanelWidth;
  double _rightPanelWidth = 320;

  double get leftPanelWidth => _leftPanelWidth;
  double _leftPanelWidth = 264;

  static const List<String> projectSettingsSectionIds = <String>[
    'project_tree',
    'components',
    'outline',
    'inspector',
  ];

  Map<String, Map<String, bool>> _projectSettingsSectionsByProject = <String, Map<String, bool>>{};
  Map<String, List<String>> _projectSettingsSectionOrderByProject = <String, List<String>>{};
  Map<String, Map<String, String>> _projectSettingsSectionZoneByProject = <String, Map<String, String>>{};
  Map<String, bool> _projectSettingsHideWithoutFxmlByProject = <String, bool>{};
  Map<String, List<SectionHideRule>> _projectSectionHideRulesByProject = <String, List<SectionHideRule>>{};
  bool _projectSectionsDragMode = false;
  bool get projectSectionsDragMode => _projectSectionsDragMode;
  void setProjectSectionsDragMode(bool value) {
    if (_projectSectionsDragMode == value) return;
    _projectSectionsDragMode = value;
    notifyListeners();
  }

  Map<String, bool> _defaultProjectSections() => <String, bool>{
        for (final id in projectSettingsSectionIds) id: true,
      };

  List<String> _defaultProjectSectionOrder() => List<String>.from(projectSettingsSectionIds);

  List<String> _normalizeSectionOrder(List<dynamic>? raw) {
    final out = <String>[];
    if (raw != null) {
      for (final v in raw) {
        final id = v.toString();
        if (projectSettingsSectionIds.contains(id) && !out.contains(id)) out.add(id);
      }
    }
    for (final id in projectSettingsSectionIds) {
      if (!out.contains(id)) out.add(id);
    }
    return out;
  }

  bool isProjectSettingsSectionVisible(String id, {String? projectId}) {
    final pid = projectId ?? _currentProject?.id;
    if (pid == null) return true;
    final map = _projectSettingsSectionsByProject[pid] ?? _projectSettingsSectionsByProject['__global__'];
    return map?[id] ?? true;
  }

  Map<String, bool> projectSettingsSectionsFor(String projectId) {
    final map = _projectSettingsSectionsByProject[projectId] ?? _projectSettingsSectionsByProject['__global__'];
    return <String, bool>{..._defaultProjectSections(), ...?map};
  }

  List<String> projectSettingsSectionOrderFor(String projectId) {
    final order = _projectSettingsSectionOrderByProject[projectId] ?? _projectSettingsSectionOrderByProject['__global__'];
    return _normalizeSectionOrder(order);
  }

  static Map<String, String> defaultSectionZones() => <String, String>{
        'project_tree': 'right',
        'components': 'left',
        'outline': 'left',
        'inspector': 'right',
      };

  /// Whether the side panels with the FXML tools are hidden while only code is
  /// open. This used to be hardcoded in the editor; it is now a per-project
  /// setting whose default keeps the original behaviour.
  bool projectSettingsHideWithoutFxmlFor(String projectId) {
    return _projectSettingsHideWithoutFxmlByProject[projectId] ??
        _projectSettingsHideWithoutFxmlByProject['__global__'] ??
        true;
  }

  Future<void> setProjectSettingsHideWithoutFxml(String projectId, bool value) async {
    if (projectSettingsHideWithoutFxmlFor(projectId) == value) return;
    _projectSettingsHideWithoutFxmlByProject = <String, bool>{
      ..._projectSettingsHideWithoutFxmlByProject,
      projectId: value,
    };
    _projectSettingsSectionOrderByProject[projectId] = projectSettingsSectionOrderFor(projectId);
    _projectSettingsSectionsByProject[projectId] = projectSettingsSectionsFor(projectId);
    await _persistProjectSettingsSections();
    notifyListeners();
  }

  /// The automatic hide rules. They replaced the single hardcoded condition
  /// that used to hide the FXML side panels while only code was open.
  static const List<String> sectionHideConditions = <String>[
    'noFxml',
    'noDocument',
    'aiFullScreen',
    'always',
  ];

  static List<SectionHideRule> defaultSectionHideRules() => const <SectionHideRule>[
        SectionHideRule(
          id: 'default-components-no-fxml',
          section: 'components',
          when: 'noFxml',
        ),
        SectionHideRule(
          id: 'default-outline-no-fxml',
          section: 'outline',
          when: 'noFxml',
        ),
      ];

  List<SectionHideRule> _normalizeHideRules(Iterable<SectionHideRule> rules) {
    final out = <SectionHideRule>[];
    for (final rule in rules) {
      if (!projectSettingsSectionIds.contains(rule.section)) continue;
      if (!sectionHideConditions.contains(rule.when)) continue;
      out.add(rule);
    }
    return out;
  }

  List<SectionHideRule> projectSectionHideRulesFor(String projectId) {
    final stored = _projectSectionHideRulesByProject[projectId] ??
        _projectSectionHideRulesByProject['__global__'];
    if (stored != null) return List<SectionHideRule>.unmodifiable(stored);
    // Projects saved before the rule editor only have the single switch.
    return projectSettingsHideWithoutFxmlFor(projectId)
        ? defaultSectionHideRules()
        : const <SectionHideRule>[];
  }

  Future<void> setProjectSectionHideRules(
    String projectId,
    List<SectionHideRule> rules,
  ) async {
    _projectSectionHideRulesByProject = <String, List<SectionHideRule>>{
      ..._projectSectionHideRulesByProject,
      projectId: _normalizeHideRules(rules),
    };
    _projectSettingsSectionOrderByProject[projectId] =
        projectSettingsSectionOrderFor(projectId);
    _projectSettingsSectionsByProject[projectId] =
        projectSettingsSectionsFor(projectId);
    await _persistProjectSettingsSections();
    notifyListeners();
  }

  /// True when one of the enabled rules for [sectionId] matches the current
  /// editor state (for example, no FXML is open).
  bool isProjectSectionHiddenByRules(String projectId, String sectionId) {
    for (final rule in projectSectionHideRulesFor(projectId)) {
      if (!rule.enabled || rule.section != sectionId) continue;
      if (_matchesSectionHideCondition(rule.when)) return true;
    }
    return false;
  }

  bool _matchesSectionHideCondition(String when) {
    switch (when) {
      case 'noFxml':
        return !hasOpenFxml;
      case 'noDocument':
        return !hasOpenDocument;
      case 'aiFullScreen':
        return _aiChatFullScreen && _aiChatPanelOpen;
      case 'always':
        return true;
      case 'never':
        return false;
      default:
        return false;
    }
  }

  Map<String, String> projectSettingsSectionZonesFor(String projectId) {
    final stored = _projectSettingsSectionZoneByProject[projectId] ??
        _projectSettingsSectionZoneByProject['__global__'];
    final zones = <String, String>{...defaultSectionZones()};
    if (stored != null) {
      for (final e in stored.entries) {
        if (projectSettingsSectionIds.contains(e.key) &&
            (e.value == 'left' || e.value == 'right')) {
          zones[e.key] = e.value;
        }
      }
    }
    return zones;
  }

  Future<void> setProjectSettingsSectionZone(String projectId, String id, String zone) async {
    if (!projectSettingsSectionIds.contains(id)) return;
    if (zone != 'left' && zone != 'right') return;
    final zones = projectSettingsSectionZonesFor(projectId);
    if (zones[id] == zone) return;
    zones[id] = zone;
    _projectSettingsSectionZoneByProject = <String, Map<String, String>>{
      ..._projectSettingsSectionZoneByProject,
      projectId: zones,
    };
    _projectSettingsSectionOrderByProject[projectId] = projectSettingsSectionOrderFor(projectId);
    _projectSettingsSectionsByProject[projectId] = projectSettingsSectionsFor(projectId);
    await _persistProjectSettingsSections();
    notifyListeners();
  }

  Future<void> _persistProjectSettingsSections() async {
    final out = <String, dynamic>{};
    final keys = <String>{
      ..._projectSettingsSectionsByProject.keys,
      ..._projectSettingsSectionOrderByProject.keys,
      ..._projectSettingsSectionZoneByProject.keys,
      ..._projectSettingsHideWithoutFxmlByProject.keys,
      ..._projectSectionHideRulesByProject.keys,
    };
    for (final pid in keys) {
      out[pid] = <String, dynamic>{
        'visible': projectSettingsSectionsFor(pid),
        'order': projectSettingsSectionOrderFor(pid),
        'zone': projectSettingsSectionZonesFor(pid),
        'hideWithoutFxml': projectSettingsHideWithoutFxmlFor(pid),
        'hideRules': <Map<String, dynamic>>[
          for (final rule in projectSectionHideRulesFor(pid)) rule.toJson(),
        ],
      };
    }
    await _tokenStore.write(_projectSettingsSectionsKey, jsonEncode(out));
  }

  Future<void> setProjectSettingsSectionVisible(String projectId, String id, bool visible) async {
    if (!projectSettingsSectionIds.contains(id)) return;
    final current = projectSettingsSectionsFor(projectId);
    if (current[id] == visible) return;
    current[id] = visible;
    _projectSettingsSectionsByProject = <String, Map<String, bool>>{
      ..._projectSettingsSectionsByProject,
      projectId: current,
    };
    _projectSettingsSectionOrderByProject[projectId] = projectSettingsSectionOrderFor(projectId);
    await _persistProjectSettingsSections();
    notifyListeners();
  }

  Future<void> reorderProjectSettingsSections(String projectId, int oldIndex, int newIndex) async {
    final order = projectSettingsSectionOrderFor(projectId);
    if (oldIndex < 0 || oldIndex >= order.length) return;
    if (newIndex < 0 || newIndex > order.length) return;
    var target = newIndex;
    if (oldIndex < target) target -= 1;
    if (oldIndex == target) return;
    final item = order.removeAt(oldIndex);
    order.insert(target, item);
    _projectSettingsSectionOrderByProject = <String, List<String>>{
      ..._projectSettingsSectionOrderByProject,
      projectId: order,
    };
    _projectSettingsSectionsByProject[projectId] = projectSettingsSectionsFor(projectId);
    await _persistProjectSettingsSections();
    notifyListeners();
  }

  Future<void> moveProjectSettingsSection(String projectId, String draggedId, String targetId, {bool before = true}) async {
    final order = projectSettingsSectionOrderFor(projectId);
    if (!order.contains(draggedId) || !order.contains(targetId) || draggedId == targetId) return;
    final oldOrder = List<String>.from(order);
    order.remove(draggedId);
    var targetIndex = order.indexOf(targetId);
    if (!before) targetIndex += 1;
    final insertAt = targetIndex.clamp(0, order.length);
    order.insert(insertAt, draggedId);
    if (_listEqualsString(order, oldOrder)) return;
    _projectSettingsSectionOrderByProject = <String, List<String>>{
      ..._projectSettingsSectionOrderByProject,
      projectId: List<String>.from(order),
    };
    _projectSettingsSectionsByProject[projectId] = projectSettingsSectionsFor(projectId);
    await _persistProjectSettingsSections();
    notifyListeners();
  }

  bool _listEqualsString(List<String> a, List<String> b) {
    if (a.length != b.length) return false;
    for (var i = 0; i < a.length; i++) {
      if (a[i] != b[i]) return false;
    }
    return true;
  }

  Future<void> moveProjectSettingsSectionToEnd(String projectId, String draggedId) async {
    final order = projectSettingsSectionOrderFor(projectId);
    if (!order.contains(draggedId)) return;
    order.remove(draggedId);
    order.add(draggedId);
    _projectSettingsSectionOrderByProject = <String, List<String>>{
      ..._projectSettingsSectionOrderByProject,
      projectId: order,
    };
    _projectSettingsSectionsByProject[projectId] = projectSettingsSectionsFor(projectId);
    await _persistProjectSettingsSections();
    notifyListeners();
  }

  /// Applies a new order for a subset of the sections (e.g. only the ones shown
  /// in one editor panel) while keeping the rest of the layout untouched.
  Future<void> applyProjectSettingsSectionOrder(String projectId, List<String> subsetOrder) async {
    final full = projectSettingsSectionOrderFor(projectId);
    final wanted = <String>[];
    for (final id in subsetOrder) {
      if (projectSettingsSectionIds.contains(id) && full.contains(id) && !wanted.contains(id)) {
        wanted.add(id);
      }
    }
    if (wanted.isEmpty) return;
    final subset = wanted.toSet();
    final reordered = <String>[];
    var k = 0;
    for (final id in full) {
      if (subset.contains(id)) {
        reordered.add(k < wanted.length ? wanted[k++] : id);
      } else {
        reordered.add(id);
      }
    }
    if (_listEqualsString(reordered, full)) return;
    _projectSettingsSectionOrderByProject = <String, List<String>>{
      ..._projectSettingsSectionOrderByProject,
      projectId: reordered,
    };
    _projectSettingsSectionsByProject[projectId] = projectSettingsSectionsFor(projectId);
    await _persistProjectSettingsSections();
    notifyListeners();
  }

  /// Remembers how the project tree and the canvas properties are split.
  void setTreeFraction(double value) {
    final clamped = value.clamp(0.05, 0.95);
    if (_treeFraction != null && (clamped - _treeFraction!).abs() < 0.001) {
      return;
    }
    _treeFraction = clamped;
    _tokenStore.write(_splitKey, clamped.toString());
    notifyListeners();
  }

  /// Drops the stored height so the pane follows its content again.
  void clearTreeFraction() {
    if (_treeFraction == null) return;
    _treeFraction = null;
    _tokenStore.delete(_splitKey);
    notifyListeners();
  }

  void setRightPanelWidth(double value) {
    final clamped = value.clamp(240.0, 720.0);
    if ((clamped - _rightPanelWidth).abs() < 0.5) return;
    _rightPanelWidth = clamped;
    _tokenStore.write(_rightPanelWidthKey, clamped.toString());
    notifyListeners();
  }

  void setLeftPanelWidth(double value) {
    final clamped = value.clamp(180.0, 520.0);
    if ((clamped - _leftPanelWidth).abs() < 0.5) return;
    _leftPanelWidth = clamped;
    _tokenStore.write(_leftPanelWidthKey, clamped.toString());
    notifyListeners();
  }

  Future<void> _loadSplit() async {
    final stored = await _tokenStore.read(_splitKey);
    final value = double.tryParse(stored ?? '');
    if (value != null) {
      _treeFraction = value.clamp(0.05, 0.95);
    }
    final widthStored = await _tokenStore.read(_rightPanelWidthKey);
    final width = double.tryParse(widthStored ?? '');
    if (width != null) {
      _rightPanelWidth = width.clamp(240.0, 720.0);
    }
    final leftWidthStored = await _tokenStore.read(_leftPanelWidthKey);
    final leftWidth = double.tryParse(leftWidthStored ?? '');
    if (leftWidth != null) {
      _leftPanelWidth = leftWidth.clamp(180.0, 520.0);
    }
    final sectionsStored = await _tokenStore.read(_projectSettingsSectionsKey);
    if (sectionsStored != null && sectionsStored.trim().isNotEmpty) {
      try {
        final decoded = jsonDecode(sectionsStored);
        if (decoded is Map) {
          final loadedVisible = <String, Map<String, bool>>{};
          final loadedOrder = <String, List<String>>{};
          final loadedZones = <String, Map<String, String>>{};
          final loadedHide = <String, bool>{};
          final loadedRules = <String, List<SectionHideRule>>{};
          Map<String, String> readZones(dynamic raw) {
            final zones = defaultSectionZones();
            if (raw is Map) {
              for (final e in raw.entries) {
                final sid = e.key.toString();
                final zone = e.value?.toString();
                if (projectSettingsSectionIds.contains(sid) &&
                    (zone == 'left' || zone == 'right')) {
                  zones[sid] = zone!;
                }
              }
            }
            return zones;
          }

          List<SectionHideRule> readHideRules(
            dynamic raw, {
            required bool legacyHideWithoutFxml,
          }) {
            if (raw is List) {
              final parsed = <SectionHideRule>[];
              for (final item in raw) {
                final rule = SectionHideRule.fromJson(item);
                if (rule != null) parsed.add(rule);
              }
              return _normalizeHideRules(parsed);
            }
            return legacyHideWithoutFxml
                ? defaultSectionHideRules()
                : const <SectionHideRule>[];
          }

          final looksLikePerProject = decoded.values.any((v) => v is Map);
          if (looksLikePerProject) {
            for (final e in decoded.entries) {
              final pid = e.key.toString();
              final v = e.value;
              if (v is! Map) continue;
              // New format: {visible:{...}, order:[...], zone:{...}, hideWithoutFxml:bool}
              if (v.containsKey('visible') ||
                  v.containsKey('order') ||
                  v.containsKey('zone') ||
                  v.containsKey('hideWithoutFxml') ||
                  v.containsKey('hideRules')) {
                final visRaw = v['visible'];
                final map = _defaultProjectSections();
                if (visRaw is Map) {
                  for (final se in visRaw.entries) {
                    final sid = se.key.toString();
                    if (map.containsKey(sid)) map[sid] = se.value == true;
                  }
                }
                loadedVisible[pid] = map;
                final ordRaw = v['order'];
                loadedOrder[pid] = _normalizeSectionOrder(ordRaw is List ? ordRaw : null);
                loadedZones[pid] = readZones(v['zone']);
                loadedHide[pid] = v['hideWithoutFxml'] != false;
                loadedRules[pid] = readHideRules(
                  v['hideRules'],
                  legacyHideWithoutFxml: v['hideWithoutFxml'] != false,
                );
              } else {
                // Old per-project visibility format: {sectionId: bool}
                final map = _defaultProjectSections();
                for (final se in v.entries) {
                  final sid = se.key.toString();
                  if (map.containsKey(sid)) map[sid] = se.value == true;
                }
                loadedVisible[pid] = map;
                loadedOrder[pid] = _defaultProjectSectionOrder();
                loadedZones[pid] = defaultSectionZones();
                loadedHide[pid] = true;
                loadedRules[pid] = defaultSectionHideRules();
              }
            }
          } else {
            // legacy/global format: {sectionId: bool}
            final map = _defaultProjectSections();
            for (final e in decoded.entries) {
              final sid = e.key.toString();
              if (map.containsKey(sid)) map[sid] = e.value == true;
            }
            loadedVisible['__global__'] = map;
            loadedOrder['__global__'] = _defaultProjectSectionOrder();
            loadedZones['__global__'] = defaultSectionZones();
            loadedHide['__global__'] = true;
            loadedRules['__global__'] = defaultSectionHideRules();
          }
          _projectSettingsSectionsByProject = loadedVisible;
          _projectSettingsSectionOrderByProject = loadedOrder;
          _projectSettingsSectionZoneByProject = loadedZones;
          _projectSettingsHideWithoutFxmlByProject = loadedHide;
          _projectSectionHideRulesByProject = loadedRules;
        }
      } catch (_) {}
    }
  }

  // -------------------------------------------------------------------------- ai

  static const String _aiModelKey = 'ai_model';

  /// The Ollama model the user picked for AI fixes, if any.
  Future<String?> readAiModel() async {
    final p = _currentProject;
    if (p != null) {
      final m = p.aiModel?.trim();
      return (m == null || m.isEmpty) ? null : m;
    }
    return _tokenStore.read(_aiModelKey);
  }

  Future<void> writeAiModel(String model) async {
    final p = _currentProject;
    if (p != null) {
      p.aiModel = model.trim();
      await _saveProjectAiSettings();
      return;
    }
    await _tokenStore.write(_aiModelKey, model);
  }

  static const String _aiAccessModeKey = 'ai_access_mode_v1';

  /// Access modes of the AI chat: apply changes only after confirmation, or
  /// let the assistant edit open documents directly.
  static const String aiAccessConfirm = 'confirm';
  static const String aiAccessFull = 'full';

  /// The access mode for the current project (or the account default when no
  /// project is open). Defaults to confirmation, which is the safe choice.
  Future<String> readAiAccessMode() async {
    final p = _currentProject;
    final stored = p?.aiAccessMode?.trim();
    if (stored == aiAccessFull || stored == aiAccessConfirm) return stored!;
    final raw = (await _tokenStore.read(_aiAccessModeKey))?.trim();
    return raw == aiAccessFull ? aiAccessFull : aiAccessConfirm;
  }

  Future<void> writeAiAccessMode(String mode) async {
    final value = mode == aiAccessFull ? aiAccessFull : aiAccessConfirm;
    final p = _currentProject;
    if (p != null) {
      p.aiAccessMode = value;
      await _saveProjectAiSettings();
      return;
    }
    await _tokenStore.write(_aiAccessModeKey, value);
  }

  static const String _aiSendKeyKey = 'ai_send_key_v1';

  /// Which key sends a chat message: 'enter' or 'ctrlEnter'.
  static const String aiSendEnter = 'enter';
  static const String aiSendCtrlEnter = 'ctrlEnter';

  Future<String> readAiSendKeyMode() async {
    final raw = (await _tokenStore.read(_aiSendKeyKey))?.trim();
    return raw == aiSendEnter ? aiSendEnter : aiSendCtrlEnter;
  }

  Future<void> writeAiSendKeyMode(String mode) async {
    await _tokenStore.write(
      _aiSendKeyKey,
      mode == aiSendEnter ? aiSendEnter : aiSendCtrlEnter,
    );
  }

  static const String _aiSystemPromptKey = 'ai_system_prompt_v1';

  static const String defaultAiSystemPrompt =
      'You are a helpful coding assistant inside a graphical editor. '
      'Answer clearly. When providing corrected or example code, include it in fenced code blocks.';

  Future<String> readAiSystemPrompt() async {
    final raw = await _tokenStore.read(_aiSystemPromptKey);
    final v = (raw ?? '').trim();
    return v.isEmpty ? defaultAiSystemPrompt : v;
  }

  Future<void> writeAiSystemPrompt(String prompt) async {
    final v = prompt.trim();
    if (v.isEmpty || v == defaultAiSystemPrompt) {
      await _tokenStore.delete(_aiSystemPromptKey);
      return;
    }
    await _tokenStore.write(_aiSystemPromptKey, v);
  }

  static const String _aiAutoTranslateKey = 'ai_auto_translate_v1';
  static const String aiAutoTranslateOff = 'off';
  static const String aiAutoTranslateRu = 'ru';
  static const String aiAutoTranslateEn = 'en';

  Future<String> readAiAutoTranslateMode() async {
    final raw = (await _tokenStore.read(_aiAutoTranslateKey))?.trim() ?? '';
    if (raw == aiAutoTranslateOff || raw.isEmpty) return aiAutoTranslateOff;
    return _isSupportedLanguageCode(raw) ? raw : aiAutoTranslateOff;
  }

  Future<void> writeAiAutoTranslateMode(String mode) async {
    final v = mode == aiAutoTranslateOff || _isSupportedLanguageCode(mode)
        ? mode
        : aiAutoTranslateOff;
    await _tokenStore.write(_aiAutoTranslateKey, v);
  }

  Future<void> _saveProjectAiSettings() async {
    final p = _currentProject;
    if (p == null) return;
    await _persist(explicit: true);
    _scheduleSharedPublish();
    notifyListeners();
  }

  static String aiModelSelectionId({required String name, String? baseUrl}) {
    final n = name.trim();
    final b = (baseUrl ?? '').trim();
    if (b.isEmpty) return n;
    return 'url:$n@@$b';
  }

  static ({String name, String? baseUrl}) parseAiModelSelection(String? id) {
    final raw = (id ?? '').trim();
    if (raw.isEmpty) return (name: '', baseUrl: null);
    if (raw.startsWith('url:')) {
      final rest = raw.substring(4);
      final idx = rest.indexOf('@@');
      if (idx >= 0) {
        return (name: rest.substring(0, idx), baseUrl: rest.substring(idx + 2));
      }
    }
    return (name: raw, baseUrl: null);
  }

  List<AiModelConfig> _aiCustomModelsFromList(List<dynamic> decoded) {
    final out = <AiModelConfig>[];
    final seen = <String>{};
    for (final item in decoded) {
      String name = '';
      String? baseUrl;
      String? apiKey;
      if (item is String) {
        name = item.trim();
      } else if (item is Map) {
        final m = Map<String, dynamic>.from(item);
        name = (m['name'] ?? '').toString().trim();
        final b = (m['baseUrl'] ?? m['url'] ?? '').toString().trim();
        if (b.isNotEmpty) baseUrl = b;
        final k = (m['apiKey'] ?? m['key'] ?? '').toString().trim();
        if (k.isNotEmpty) apiKey = k;
      }
      if (name.isEmpty) continue;
      final id = aiModelSelectionId(name: name, baseUrl: baseUrl);
      if (!seen.add(id)) continue;
      out.add(AiModelConfig(name: name, baseUrl: baseUrl, apiKey: apiKey));
    }
    return out;
  }

  List<Map<String, dynamic>> _aiCustomModelsToJson(List<AiModelConfig> models) => <Map<String, dynamic>>[
        for (final m in models)
          <String, dynamic>{
            'name': m.name,
            if ((m.baseUrl ?? '').trim().isNotEmpty) 'baseUrl': m.baseUrl!.trim(),
            if ((m.apiKey ?? '').trim().isNotEmpty) 'apiKey': m.apiKey!.trim(),
          },
      ];

  Future<List<AiModelConfig>> readCustomAiModels() async {
    final p = _currentProject;
    if (p != null) return _aiCustomModelsFromList(p.aiCustomModels);
    final raw = await _tokenStore.read(_aiCustomModelsKey);
    if (raw == null || raw.isEmpty) return const <AiModelConfig>[];
    try {
      final decoded = jsonDecode(raw);
      if (decoded is! List) return const <AiModelConfig>[];
      return _aiCustomModelsFromList(decoded);
    } catch (_) {
      return const <AiModelConfig>[];
    }
  }

  Future<void> _writeCustomAiModels(List<AiModelConfig> models) async {
    final p = _currentProject;
    if (p != null) {
      p.aiCustomModels
        ..clear()
        ..addAll(_aiCustomModelsToJson(models));
      await _saveProjectAiSettings();
      return;
    }
    await _tokenStore.write(_aiCustomModelsKey, jsonEncode(_aiCustomModelsToJson(models)));
  }

  Future<void> addCustomAiModel({required String name, String? baseUrl, String? apiKey}) async {
    final n = name.trim();
    final b = (baseUrl ?? '').trim();
    final k = (apiKey ?? '').trim();
    if (n.isEmpty) return;
    final current = await readCustomAiModels();
    final id = aiModelSelectionId(name: n, baseUrl: b.isEmpty ? null : b);
    if (current.any((m) => aiModelSelectionId(name: m.name, baseUrl: m.baseUrl) == id)) {
      // update existing key if provided
      final next = <AiModelConfig>[
        for (final m in current)
          if (aiModelSelectionId(name: m.name, baseUrl: m.baseUrl) == id)
            AiModelConfig(name: m.name, baseUrl: m.baseUrl, apiKey: k.isEmpty ? m.apiKey : k)
          else
            m,
      ];
      await _writeCustomAiModels(next);
      return;
    }
    final next = <AiModelConfig>[
      AiModelConfig(name: n, baseUrl: b.isEmpty ? null : b, apiKey: k.isEmpty ? null : k),
      ...current,
    ];
    await _writeCustomAiModels(next);
  }

  Future<void> removeCustomAiModel({required String name, String? baseUrl}) async {
    final id = aiModelSelectionId(name: name, baseUrl: baseUrl);
    final current = await readCustomAiModels();
    final next = <AiModelConfig>[
      for (final m in current)
        if (aiModelSelectionId(name: m.name, baseUrl: m.baseUrl) != id) m,
    ];
    await _writeCustomAiModels(next);
  }

  Future<void> updateCustomAiModel({
    required String oldName,
    String? oldBaseUrl,
    required String newName,
    String? newBaseUrl,
    String? newApiKey,
  }) async {
    final oldId = aiModelSelectionId(name: oldName, baseUrl: oldBaseUrl);
    final nn = newName.trim();
    final nb = (newBaseUrl ?? '').trim();
    final nk = (newApiKey ?? '').trim();
    if (nn.isEmpty) return;
    final newId = aiModelSelectionId(name: nn, baseUrl: nb.isEmpty ? null : nb);
    final current = await readCustomAiModels();
    var replaced = false;
    final next = <AiModelConfig>[];
    for (final m in current) {
      final id = aiModelSelectionId(name: m.name, baseUrl: m.baseUrl);
      if (id == oldId) {
        if (!replaced) {
          next.add(AiModelConfig(name: nn, baseUrl: nb.isEmpty ? null : nb, apiKey: nk.isEmpty ? null : nk));
          replaced = true;
        }
      } else if (id == newId) {
        if (!next.any((x) => aiModelSelectionId(name: x.name, baseUrl: x.baseUrl) == newId)) {
          next.add(AiModelConfig(name: nn, baseUrl: nb.isEmpty ? null : nb, apiKey: nk.isEmpty ? null : nk));
        }
        replaced = true;
      } else {
        next.add(m);
      }
    }
    if (!replaced) {
      next.insert(0, AiModelConfig(name: nn, baseUrl: nb.isEmpty ? null : nb, apiKey: nk.isEmpty ? null : nk));
    }
    final deduped = <AiModelConfig>[];
    final seen = <String>{};
    for (final m in next) {
      final id = aiModelSelectionId(name: m.name, baseUrl: m.baseUrl);
      if (seen.add(id)) deduped.add(m);
    }
    await _writeCustomAiModels(deduped);
  }

  List<String> _normalizeHiddenIds(List<dynamic> ids) {
    final out = <String>[];
    final seen = <String>{};
    for (final item in ids) {
      final s = item.toString().trim();
      if (s.isEmpty || !seen.add(s)) continue;
      out.add(s);
    }
    return out;
  }

  Future<List<String>> readHiddenAiModels() async {
    final p = _currentProject;
    if (p != null) return _normalizeHiddenIds(p.aiHiddenModels);
    final raw = await _tokenStore.read(_aiHiddenModelsKey);
    if (raw == null || raw.isEmpty) return const <String>[];
    try {
      final decoded = jsonDecode(raw);
      if (decoded is! List) return const <String>[];
      return _normalizeHiddenIds(decoded);
    } catch (_) {
      return const <String>[];
    }
  }

  Future<void> writeHiddenAiModels(List<String> ids) async {
    final out = _normalizeHiddenIds(ids);
    final p = _currentProject;
    if (p != null) {
      p.aiHiddenModels
        ..clear()
        ..addAll(out);
      await _saveProjectAiSettings();
      return;
    }
    await _tokenStore.write(_aiHiddenModelsKey, jsonEncode(out));
  }

  Future<bool> readAiHiddenDefaultsSeeded() async {
    final p = _currentProject;
    if (p != null) return p.aiHiddenDefaultsSeeded;
    final raw = await _tokenStore.read(_aiHiddenDefaultsSeededKey);
    return raw == '1';
  }

  Future<void> writeAiHiddenDefaultsSeeded(bool value) async {
    final p = _currentProject;
    if (p != null) {
      p.aiHiddenDefaultsSeeded = value;
      await _saveProjectAiSettings();
      return;
    }
    await _tokenStore.write(_aiHiddenDefaultsSeededKey, value ? '1' : '0');
  }

  /// Persists the open document into the workspace: no file is downloaded.
  ///
  /// Inside a project the FXML is written back to the active scene; a document
  /// opened on its own is stored in the workspace so it comes back on reload.
  /// [trigger] enforces the selected save mode: returns `false` if the mode does
  /// not allow this trigger (`shortcut`/`auto`).
  Future<bool> saveDocument({String trigger = 'auto'}) async {
    if (trigger == 'shortcut' && !isAutoSaveMode && !isShortcutSaveMode) {
      return false;
    }
    final scene = _activeScene;
    final project = _currentProject;
    if (scene != null) {
      scene.fxml = serialize();
      _dirty = false;
      _flushToScene();
      await _persist(explicit: true);
      if (project != null && (project.collaborative || project.shared) && signedIn) {
        await publishSharedProject(project);
      }
      notifyListeners();
      return true;
    }
    _looseDocument = serialize();
    _looseDocumentName = _fileName ?? _looseDocumentName;
    _dirty = false;
    await _persist(explicit: true);
    if (project != null && (project.collaborative || project.shared) && signedIn) {
      await publishSharedProject(project);
    }
    notifyListeners();
    return true;
  }

  /// Writes the document to a file the user chooses. Separate from
  /// [saveDocument] on purpose: saving must never trigger a download.
  Future<bool> saveFile() async {
    final name = '${_fileName ?? "untitled"}.fxml';
    final ok = await _fileService.save(serialize(), name);
    if (ok) {
      _fileName = _fileName ?? 'untitled';
      _dirty = false;
      notifyListeners();
    }
    return ok;
  }

  // -------------------------------------------------------------- view options

  void setZoom(double value) {
    _zoom = value.clamp(0.25, 4.0);
    notifyListeners();
  }

  void zoomIn() => setZoom(_zoom + 0.1);

  void zoomOut() => setZoom(_zoom - 0.1);

  void resetZoom() => setZoom(1.0);

  void toggleGrid() {
    _showGrid = !_showGrid;
    notifyListeners();
  }

  // --------------------------------------------------------------- workspace

  /// Restores a previous session from the stored token, or shows the login
  /// screen. Called automatically on startup.
  Future<void> initAuth() async {
    if (_authDecided) return;
    _authDecided = true;

    final oauth = readOAuthCallback();
    if (oauth.hasError) {
      clearOAuthCallbackFromUrl();
      _authStatus = AuthStatus.signedOut;
      _authError = oauth.error;
      unawaited(loadOAuthProviders());
      notifyListeners();
      return;
    }
    if (oauth.hasCode) {
      _authStatus = AuthStatus.loading;
      _authBusy = true;
      notifyListeners();
      final result = await _api.exchangeOAuthCode(oauth.code!);
      clearOAuthCallbackFromUrl();
      if (result.isOk) {
        await _handleAuthResult(result);
        return;
      }
      _authBusy = false;
      _authStatus = AuthStatus.signedOut;
      _authError = result.message ?? 'OAuth sign-in failed.';
      unawaited(loadOAuthProviders());
      notifyListeners();
      return;
    }

    final token = await _tokenStore.read('auth_token');
    final email = await _tokenStore.read('auth_email');
    final userId = await _tokenStore.read('auth_user_id');
    if (token == null || token.isEmpty) {
      _authStatus = AuthStatus.signedOut;
      unawaited(loadOAuthProviders());
      notifyListeners();
      return;
    }
    _token = token;
    // Do not clobber a value that a concurrent profile update already set.
    _userEmail ??= email ?? '';
    _userId ??= userId;
    _avatar ??= await _tokenStore.read('auth_avatar');
    _authStatus = AuthStatus.loading;
    notifyListeners();
    // The workspace of this account is loaded from its own storage slot, so
    // the projects of another person are never shown.
    await loadWorkspace();
    final fetch = await _api.getWorkspace(_token!);
    if (fetch.status == ApiStatus.unauthorized) {
      _token = null;
      _userEmail = null;
      _userId = null;
      _avatar = null;
      await _tokenStore.delete('auth_token');
      await _tokenStore.delete('auth_email');
      await _tokenStore.delete('auth_user_id');
      await _tokenStore.delete('auth_avatar');
      _authStatus = AuthStatus.signedOut;
      await loadWorkspace();
      unawaited(loadOAuthProviders());
    } else {
      if (fetch.isOk) {
        final hasLocal = _projects.isNotEmpty || _looseDocument != null;
        final remoteHasProjects = fetch.value != null && fetch.value!.trim().isNotEmpty;
        if (!hasLocal && remoteHasProjects) {
          _adoptServerWorkspace(fetch.value);
        } else if (hasLocal) {
          // Prefer the device's local workspace on session restore so recent
          // local edits are not reverted by a stale server copy, then sync up.
          unawaited(_pushWorkingCopy());
        }
      }
      _authStatus = AuthStatus.signedIn;
      unawaited(refreshProfile());
      unawaited(loadSharedProjects());
    }
    notifyListeners();
  }

  Future<void> signIn(String email, String password) async {
    _authBusy = true;
    _authError = null;
    notifyListeners();
    await _handleAuthResult(await _api.login(email.trim(), password));
  }

  Future<void> register(String email, String password) async {
    _authBusy = true;
    _authError = null;
    notifyListeners();
    await _handleAuthResult(await _api.register(email.trim(), password));
  }

  Future<void> loadOAuthProviders() async {
    final result = await _api.listOAuthProviders();
    if (!result.isOk || result.value == null) return;
    _oauthProviders = result.value!;
    notifyListeners();
  }

  Future<void> signInWithOAuth(String provider) async {
    _authBusy = true;
    _authError = null;
    notifyListeners();
    final redirect = Uri.base.toString();
    final result = await _api.getOAuthStartUrl(provider, redirect: redirect);
    if (!result.isOk || result.value == null) {
      _authBusy = false;
      _authError = result.message ?? 'Could not start OAuth sign-in.';
      notifyListeners();
      return;
    }
    final uri = Uri.tryParse(result.value!);
    if (uri == null) {
      _authBusy = false;
      _authError = 'Invalid OAuth URL.';
      notifyListeners();
      return;
    }
    final ok = await launchUrl(uri, webOnlyWindowName: '_self');
    if (!ok) {
      _authBusy = false;
      _authError = 'Could not open OAuth provider.';
      notifyListeners();
    }
    // On success browser navigates away; keep busy state.
  }

  /// Returns to the login screen (e.g. from the account menu) while keeping
  /// the local projects intact for migration on the next sign-in.
  void requestLogin() {
    _authStatus = AuthStatus.signedOut;
    unawaited(loadOAuthProviders());
    notifyListeners();
  }

  Future<void> signOut() async {
    // The projects stay in the storage slot of the account that owns them, so
    // the next person to use this device does not see them.
    await _persist();
    _token = null;
    _userEmail = null;
    _userId = null;
    _avatar = null;
    await _tokenStore.delete('auth_token');
    await _tokenStore.delete('auth_email');
    await _tokenStore.delete('auth_user_id');
    await _tokenStore.delete('auth_avatar');
    _authStatus = AuthStatus.signedOut;
    await loadWorkspace(replace: true);
    unawaited(loadOAuthProviders());
    notifyListeners();
  }

  Future<bool> deleteAccount() async {
    final token = _token;
    if (token == null) return false;
    final result = await _api.deleteAccount(token);
    if (!result.isOk) {
      _setProfileMessage(result.message ?? 'Could not delete the account.', error: true);
      notifyListeners();
      return false;
    }
    _token = null;
    _userEmail = null;
    _userId = null;
    _avatar = null;
    await _tokenStore.delete('auth_token');
    await _tokenStore.delete('auth_email');
    await _tokenStore.delete('auth_user_id');
    await _tokenStore.delete('auth_avatar');
    _authStatus = AuthStatus.signedOut;
    await loadWorkspace(replace: true);
    unawaited(loadOAuthProviders());
    notifyListeners();
    return true;
  }

  Future<void> _handleAuthResult(ApiResult<AuthUser> result) async {
    _authBusy = false;
    if (result.isOk) {
      final user = result.value!;
      _token = user.token;
      _userEmail = user.email;
      _userId = user.id ?? _userId;
      _avatar = user.avatar;
      await _tokenStore.write('auth_token', _token!);
      await _tokenStore.write('auth_email', _userEmail!);
      if (_userId != null) await _tokenStore.write('auth_user_id', _userId!);
      await _storeAvatar(_avatar);
      // The projects prepared on this device without a sign-in move into the
      // slot of the account, then its own workspace is loaded.
      await _migrateGuestScope();
      await loadWorkspace();
      await loadSharedProjects();
      await loadAccounts();
      await _synchronizeAfterLogin();
      await refreshProfile();
      _authStatus = AuthStatus.signedIn;
    } else {
      _authStatus = AuthStatus.signedOut;
      _authError = result.message ?? 'Authentication failed.';
    }
    notifyListeners();
  }

  // ------------------------------------------------------------------- profile

  /// Profile picture as a `data:` URL, or null when none was uploaded.
  String? get avatarDataUrl => _avatar;

  /// Result of the last profile operation, surfaced in the dialog.
  String? profileMessage;
  bool profileError = false;

  /// Largest avatar accepted by the backend, in bytes of raw image data.
  static const int maxAvatarBytes = 400 * 1024;

  Future<void> refreshProfile() async {
    final token = _token;
    if (token == null || _authStatus != AuthStatus.signedIn) return;
    final result = await _api.getProfile(token);
    // A profile update may have rotated the token while this request was in
    // flight; such an answer describes the previous login and must not
    // overwrite the newer values.
    if (token != _token) return;
    if (!result.isOk || result.value == null) return;
    _userEmail = result.value!.email;
    _userId = result.value!.id ?? _userId;
    _avatar = result.value!.avatar;
    await _tokenStore.write('auth_email', _userEmail!);
    if (_userId != null) await _tokenStore.write('auth_user_id', _userId!);
    await _storeAvatar(_avatar);
    notifyListeners();
  }

  /// Changes the login. Returns true when the server accepted it.
  Future<bool> updateEmail(String email) async {
    final token = _token;
    final normalized = email.trim();
    if (token == null) {
      _setProfileMessage('You are not signed in.', error: true);
      return false;
    }
    if (normalized.toLowerCase() == (_userEmail ?? '').toLowerCase()) {
      _setProfileMessage('The login is unchanged.', error: false);
      return false;
    }
    final result = await _api.updateEmail(token, normalized);
    if (result.isOk && result.value != null) {
      _userEmail = result.value!.email;
      // The old token carries the previous address, so take the fresh one.
      _token = result.value!.token;
      _avatar = result.value!.avatar ?? _avatar;
      await _tokenStore.write('auth_token', _token!);
      await _tokenStore.write('auth_email', _userEmail!);
      await _storeAvatar(_avatar);
      _setProfileMessage('Login updated.', error: false);
      notifyListeners();
      return true;
    }
    _setProfileMessage(
      result.message ?? 'Could not change the login.',
      error: true,
    );
    notifyListeners();
    return false;
  }

  /// Changes the password after verifying the current one.
  Future<bool> changePassword(String current, String next) async {
    final token = _token;
    if (token == null) {
      _setProfileMessage('You are not signed in.', error: true);
      return false;
    }
    final result = await _api.changePassword(token, current, next);
    if (result.isOk) {
      _setProfileMessage('Password changed.', error: false);
      notifyListeners();
      return true;
    }
    _setProfileMessage(
      result.message ?? 'Could not change the password.',
      error: true,
    );
    notifyListeners();
    return false;
  }

  /// Uploads raw image [bytes] as the profile picture.
  Future<bool> uploadAvatar(Uint8List bytes, {required String mimeType}) async {
    final token = _token;
    if (token == null) {
      _setProfileMessage('You are not signed in.', error: true);
      return false;
    }
    if (bytes.isEmpty) {
      _setProfileMessage('The picture could not be read.', error: true);
      return false;
    }
    if (bytes.length > maxAvatarBytes) {
      _setProfileMessage('The picture is too large.', error: true);
      return false;
    }
    final dataUrl = 'data:$mimeType;base64,${base64Encode(bytes)}';
    final result = await _api.updateAvatar(token, dataUrl);
    if (result.isOk) {
      _avatar = result.value ?? dataUrl;
      await _storeAvatar(_avatar);
      _setProfileMessage('Picture updated.', error: false);
      notifyListeners();
      return true;
    }
    _setProfileMessage(
      result.message ?? 'Could not upload the picture.',
      error: true,
    );
    notifyListeners();
    return false;
  }

  /// Removes the profile picture.
  Future<bool> removeAvatar() async {
    final token = _token;
    if (token == null) return false;
    final result = await _api.updateAvatar(token, null);
    if (result.isOk) {
      _avatar = null;
      await _storeAvatar(null);
      _setProfileMessage('Picture removed.', error: false);
      notifyListeners();
      return true;
    }
    _setProfileMessage(
      result.message ?? 'Could not remove the picture.',
      error: true,
    );
    notifyListeners();
    return false;
  }

  void _setProfileMessage(String message, {required bool error}) {
    profileMessage = message;
    profileError = error;
  }

  Future<void> _storeAvatar(String? avatar) async {
    if (avatar == null) {
      await _tokenStore.delete('auth_avatar');
    } else {
      await _tokenStore.write('auth_avatar', avatar);
    }
  }

  /// After login: adopt the cloud workspace, or migrate local projects up if
  /// the account is empty (first sign-in).
  Future<void> _synchronizeAfterLogin() async {
    final fetch = await _api.getWorkspace(_token!);
    if (!fetch.isOk) return;
    final remoteHasProjects = _adoptServerWorkspace(fetch.value);
    if (!remoteHasProjects) {
      // The account has nothing yet, so the projects prepared on this device
      // become its property and are uploaded with the owner's name.
      _claimGuestProjects();
      await _pushWorkingCopy();
    } else {
      // The cloud copy wins; its projects already carry their owner.
      await _persist();
    }
  }

  /// Assigns the freshly signed-in account as the owner of the projects that
  /// were created without a sign-in. Projects of another account are left
  /// alone, so nobody adopts somebody else's work.
  void _claimGuestProjects() {
    final userId = _userId;
    if (userId == null || userId.isEmpty) return;
    for (final project in _projects) {
      if (project.ownerId == null) {
        project.assignOwner(userId, _userEmail);
      }
    }
  }

  /// Projects that do not belong to anybody yet: they were created before the
  /// account was known. They are not shown in the picker.
  List<Project> get unownedProjects =>
      _projects.where((p) => p.ownerId == null).toList();

  /// Replaces the local workspace with the server's copy. Returns true only if
  /// the server actually had projects to adopt; an empty or missing remote
  /// leaves the local workspace untouched.
  bool _adoptServerWorkspace(String? raw) {
    if (raw == null || raw.trim().isEmpty) return false;
    try {
      final data = WorkspaceData.fromJson(jsonDecode(raw));
      if (data.projects.isEmpty) return false;
      _projects.clear();
      final seen = <String>{};
      for (final p in data.projects) {
        if (seen.add(p.id)) _projects.add(p);
      }
      _currentProject = null;
      _activeScene = null;
      return true;
    } catch (_) {
      return false;
    }
  }

  /// Uploads the current local workspace to the server.
  Future<void> _pushWorkingCopy() async {
    if (_token == null) return;
    try {
      await _api.putWorkspace(_token!, _workspaceJson());
    } catch (_) {}
  }

  Future<void> _pushWorkingCopyIfSignedIn() async {
    if (!signedIn || _token == null) return;
    try {
      await _api.putWorkspace(_token!, _workspaceJson());
    } catch (_) {}
  }

  String _workspaceJson() => jsonEncode(
    WorkspaceData(
      projects: _projects,
      document: _looseDocument,
      documentName: _looseDocumentName,
      homeIcon: _homeIcon,
    ).toJson(),
  );

  /// Loads the persisted projects of the current owner (from device storage /
  /// browser localStorage). Every account has its own storage slot.
  ///
  /// With [replace] the current workspace is dropped even when nothing is
  /// stored for the scope; this is what signing out needs.
  Future<void> loadWorkspace({bool replace = false}) async {
    final raw = await _projectStorage.load(storageScope);
    if (raw == null || raw.isEmpty) {
      if (replace) {
        _projects.clear();
        _looseDocument = null;
        _looseDocumentName = null;
        _homeIcon = null;
        _currentProject = null;
        _activeScene = null;
      }
      _projectsLoaded = true;
      notifyListeners();
      return;
    }
    try {
      final data = WorkspaceData.fromJson(jsonDecode(raw));
      // The list of projects is replaced, not merged: the projects of the
      // previous owner must not stay on screen.
      _projects.clear();
      // Drop duplicates that may have crept in (same id) so the picker
      // never shows the same project twice.
      final seen = <String>{};
      for (final p in data.projects) {
        if (seen.add(p.id)) _projects.add(p);
      }
      _looseDocument = data.document;
      _looseDocumentName = data.documentName;
      _homeIcon = data.homeIcon;
      // A saved document outside of any project reopens straight away, so
      // the work is where the user left it.
      if (!_standaloneOpen && data.document != null) {
        if (loadFromString(data.document!, fileName: data.documentName)) {
          _standaloneOpen = true;
        }
      }
    } catch (_) {}
    _projectsLoaded = true;
    notifyListeners();
  }

  /// Copies the projects prepared without a sign-in into the slot of the
  /// account that has just signed in, so the work is not lost.
  Future<void> _migrateGuestScope() async {
    final guest = await _projectStorage.load(guestScope);
    if (guest == null || guest.isEmpty) return;
    final own = await _projectStorage.load(storageScope);
    if (own == null || own.isEmpty) {
      await _projectStorage.save(storageScope, guest);
    }
  }

  /// Writes the current document back into the active scene, if any.
  void _flushToScene() {
    if (_activeScene != null) {
      _activeScene!.fxml = _serializer.serialize(_document);
    }
  }

  void _ensureDefaultStylesheet(Project project) {
    final hasCss = project.sourceOverrides.keys.any(
      (k) => k.toLowerCase().endsWith('.css') && !k.endsWith('/'),
    );
    if (hasCss) return;
    project.sourceOverrides['src/main/resources/styles.css'] =
        '/* Application styles */\n.root {\n}\n';
  }

  /// Returns all CSS stylesheet paths available in the current project.
  List<String> get projectStylesheetPaths {
    final project = _currentProject;
    if (project == null) return const <String>[];
    final paths = project.sourceOverrides.keys
        .where((k) => k.toLowerCase().endsWith('.css') && !k.endsWith('/'))
        .toList()
      ..sort();
    return paths;
  }

  String? get _activeFxmlResourcePath {
    final project = _currentProject;
    final scene = _activeScene;
    if (project == null || scene == null) return null;
    return 'src/main/resources/${JavaGenerator.packageDir(project)}/${scene.name}.fxml';
  }

  String _relativeStylesheetRef(String cssPath) {
    final fxmlPath = _activeFxmlResourcePath;
    if (fxmlPath == null) {
      final name = cssPath.split('/').last;
      return '@$name';
    }
    final fromParts = fxmlPath.split('/')..removeLast();
    final toParts = cssPath.split('/');
    var i = 0;
    while (i < fromParts.length && i < toParts.length && fromParts[i] == toParts[i]) {
      i++;
    }
    final up = List<String>.filled(fromParts.length - i, '..');
    final down = toParts.sublist(i);
    final rel = [...up, ...down].join('/');
    return '@$rel';
  }

  /// Attaches a stylesheet file to the current scene's root FXML element.
  Future<bool> attachStylesheetToScene(String cssPath) async {
    if (!hasOpenFxml) return false;
    final ref = _relativeStylesheetRef(cssPath);
    final root = _document.root;
    beginEdit('stylesheets:${identityHashCode(root)}');
    final current = root.attributes['stylesheets']?.trim() ?? '';
    final refs = current.isEmpty
        ? <String>[]
        : current.split(RegExp(r'[,\s]+')).where((s) => s.isNotEmpty).toList();
    if (!refs.contains(ref)) {
      refs.add(ref);
      root.attributes['stylesheets'] = refs.join(', ');
    }
    onModelChanged();
    _endEditChain();
    // Persist immediately so the attachment survives reload in any save mode.
    final serialized = serialize();
    final project = _currentProject;
    if (_activeScene != null) {
      _activeScene!.fxml = serialized;
      _dirty = false;
      // Ensure the scene inside the project model is updated too.
      if (project != null) {
        for (final s in project.scenes) {
          if (identical(s, _activeScene) || s.name == _activeScene!.name) {
            s.fxml = serialized;
          }
        }
      }
    }
    _flushToScene();
    await _persist(explicit: true);
    await flushAutosave;
    // In shared/collaborative projects, also publish so other participants and
    // the server-side shared copy keep the stylesheet attachment.
    if (project != null && (project.collaborative || project.shared) && signedIn) {
      await publishSharedProject(project);
    }
    notifyListeners();
    return true;
  }

  /// Returns true if [cssPath] is attached to the currently active FXML scene.
  bool isStylesheetAttachedToActiveScene(String cssPath) {
    if (!hasOpenFxml) return false;
    final ref = _relativeStylesheetRef(cssPath);
    final current = _document.root.attributes['stylesheets']?.trim() ?? '';
    if (current.isEmpty) return false;
    final refs = current
        .split(RegExp(r'[,\s]+'))
        .where((s) => s.isNotEmpty)
        .toSet();
    if (refs.contains(ref)) return true;
    // Also accept a match by file name as a fallback.
    final name = cssPath.split('/').last;
    return refs.any((r) => r.endsWith('/$name') || r == '@$name' || r == name);
  }

  String _resolveStylesheetRef(String ref) {
    final fxmlPath = _activeFxmlResourcePath;
    var path = ref.trim();
    if (path.startsWith('@')) path = path.substring(1);
    if (fxmlPath == null) return path;
    final base = fxmlPath.split('/')..removeLast();
    final parts = path.split('/');
    final out = <String>[...base];
    for (final part in parts) {
      if (part.isEmpty || part == '.') continue;
      if (part == '..') {
        if (out.isNotEmpty) out.removeLast();
      } else {
        out.add(part);
      }
    }
    return out.join('/');
  }

  /// CSS content of stylesheets attached to the active FXML scene, for preview.
  String get activeSceneStylesheetCss {
    final project = _currentProject;
    if (project == null || !hasOpenFxml) return '';
    final current = _document.root.attributes['stylesheets']?.trim() ?? '';
    if (current.isEmpty) return '';
    final refs = current
        .split(RegExp(r'[,\s]+'))
        .where((s) => s.isNotEmpty)
        .toList();
    final chunks = <String>[];
    for (final ref in refs) {
      final path = _resolveStylesheetRef(ref);
      final content = project.sourceOverrides[path];
      if (content != null && content.trim().isNotEmpty) {
        chunks.add(content);
        continue;
      }
      // Fallback: match by file name in project stylesheets.
      final name = path.split('/').last;
      for (final e in project.sourceOverrides.entries) {
        if (e.key.split('/').last == name &&
            e.key.toLowerCase().endsWith('.css')) {
          chunks.add(e.value);
          break;
        }
      }
    }
    return chunks.join('\n');
  }

  /// Persists the whole workspace. Concurrent calls are coalesced so only the
  /// latest state is written locally (and pushed to the server when signed in).
  ///
  /// Every save also refreshes [validation], so the editor always shows the
  /// up-to-date state of the project. In manual save modes, implicit
  /// (auto-triggered) persists are skipped; only [explicit] saves write.
  Future<void> _persist({bool explicit = false}) {
    revalidate();
    if (!isAutoSaveMode && !explicit) {
      return Future<void>.value();
    }
    _currentProject?.updatedAt = DateTime.now();
    final generation = ++_persistGeneration;
    final project = _currentProject;
    _persistChain = _persistChain.then((_) async {
      if (generation != _persistGeneration) return;
      try {
        await _projectStorage.save(storageScope, _workspaceJson());
        await _pushWorkingCopyIfSignedIn();
        if (isAutoSaveMode && _dirty) {
          _dirty = false;
          notifyListeners();
        }
        if (project != null) {
          await _recordFileChangeHistory(project, force: explicit);
        }
      } catch (_) {}
    });
    return _persistChain;
  }

  /// Runs the mini neural network validation of the open project right away
  /// and rebuilds the UI only when the visible result changed. Called after
  /// every save; null when no project is open.
  void revalidate() {
    final project = _currentProject;
    final next = project == null ? null : BuildAnalyzer.validate(project);
    final prev = _validation;
    _validation = next;
    if ((next == null) != (prev == null)) {
      notifyListeners();
      return;
    }
    if (next == null) return;
    // Only rebuild when something the user can see has changed.
    if (next.score != prev!.score ||
        next.issues.length != prev.issues.length ||
        next.criticalIssueCount != prev.criticalIssueCount) {
      notifyListeners();
    }
  }

  /// Completes when all scheduled autosaves have been written.
  Future<void> get flushAutosave => _persistChain;

  String _newId() {
    _idCounter++;
    return '${DateTime.now().microsecondsSinceEpoch}_$_idCounter';
  }

  String _fqnController(String simple) {
    final pkg = _currentProject?.package ?? '';
    if (pkg.isEmpty) return simple;
    return '$pkg.$simple';
  }

  String _toClassName(String name) {
    final parts = name
        .split(RegExp(r'[^a-zA-Z0-9]'))
        .where((p) => p.isNotEmpty)
        .map((p) => p[0].toUpperCase() + p.substring(1))
        .join();
    return parts.isEmpty ? 'Controller' : parts;
  }

  String _uniqueSceneName(Project project, String base) {
    var candidate = base;
    var i = 2;
    while (project.scenes.any((s) => s.name == candidate)) {
      candidate = '$base$i';
      i++;
    }
    return candidate;
  }

  /// Builds an FXML document with the project's `fx:controller` wired to the
  /// root and the `fx` namespace declared.
  FxmlDocument _projectSceneFxml(String controllerFqn, {required bool sample}) {
    final doc = _parser.parse(sample ? exampleFxml : _emptySceneFxml);
    doc.root.attributes['fx:controller'] = controllerFqn;
    doc.root.attributes.putIfAbsent(
      'xmlns:fx',
      () => 'http://javafx.com/fxml/1',
    );
    return doc;
  }

  bool _projectNameTaken(String name, {String? ownerId, String? excludeProjectId}) {
    final n = name.trim().toLowerCase();
    if (n.isEmpty) return false;
    final oid = (ownerId ?? _userId ?? '').trim();
    bool sameOwner(Project p) {
      final poid = (p.ownerId ?? '').trim();
      if (oid.isNotEmpty && poid.isNotEmpty) return poid == oid;
      if (oid.isNotEmpty && poid.isEmpty) return false;
      return true;
    }
    for (final p in allProjects) {
      if (excludeProjectId != null && p.id == excludeProjectId) continue;
      if (!sameOwner(p)) continue;
      if (p.name.trim().toLowerCase() == n) return true;
    }
    return false;
  }

  bool createProject({
    String? name,
    String package = 'com.example',
    String? mainClass,
    String description = '',
  }) {
    final safeName = (name ?? '').trim().isEmpty ? 'Untitled' : name!.trim();
    if (_projectNameTaken(safeName, ownerId: _userId)) {
      collaborationNotice = 'A project with this name already exists.';
      notifyListeners();
      return false;
    }
    final safeMain = (mainClass ?? '').trim().isEmpty
        ? 'MainApp'
        : mainClass!.trim();
    final project = Project(
      id: _newId(),
      name: safeName,
      package: package.trim().isEmpty ? 'com.example' : package.trim(),
      mainClass: safeMain,
      description: description.trim(),
      // A new project belongs to the account that is signed in.
      ownerId: _userId,
      ownerEmail: _userEmail,
      updatedAt: DateTime.now(),
    );
    final controllerSimple = '${safeMain}Controller';
    final controllerFqn = project.package.isEmpty
        ? controllerSimple
        : '${project.package}.$controllerSimple';
    final doc = _projectSceneFxml(controllerFqn, sample: true);
    _flushToScene();
    project.scenes.add(
      SceneFile(
        name: 'main',
        fxml: _serializer.serialize(doc),
        controllerClass: controllerFqn,
      ),
    );
    _ensureDefaultStylesheet(project);
    _projects.add(project);
    _currentProject = project;
    _openTabs.clear();
    _activeTabIndex = -1;
    _activeScene = project.scenes.first;
    _standaloneOpen = false;
    _document = _parser.parse(project.scenes.first.fxml);
    _fileName = 'main';
    // Register an FXML tab for the initial scene.
    final initialPath = 'src/main/resources/${JavaGenerator.packageDir(project)}/main.fxml';
    final initialFile = GeneratedFile(
      path: initialPath,
      content: project.scenes.first.fxml,
      isXml: true,
      isFxml: true,
    );
    _openTabs.add(initialFile);
    _openSource = null;
    _selected = null;
    _dirty = false;
    _undoStack.clear();
    _redoStack.clear();
    _endEditChain();
    _persist();
    notifyListeners();
    return true;
  }

  void openProject(Project project) {
    _flushToScene();
    _ensureDefaultStylesheet(project);
    _currentProject = project;
    _standaloneOpen = false;
    _openTabs.clear();
    _activeTabIndex = -1;
    // Collaborative (shared) projects do not auto-open a scene: the user
    // picks the file to work on from the project tree, so two people do not
    // silently overwrite each other's view of "the" main scene.
    if (project.shared || project.collaborative) {
      _activeScene = null;
      _openSource = null;
      _document = FxmlDocument.empty();
      _fileName = null;
      _selected = null;
      _dirty = false;
      _undoStack.clear();
      _redoStack.clear();
      _endEditChain();
      revalidate();
      notifyListeners();
      _startCollaboration(project);
      _startPresence(project);
      ensureAiProjectIndexFresh();
      return;
    }
    final scene = project.mainScene;
    if (scene != null) {
      openScene(scene);
    } else {
      _activeScene = null;
      _openSource = null;
      revalidate();
      notifyListeners();
    }
    // A shared project keeps checking the server for the changes of the
    // other participants.
    _startCollaboration(project);
    _startPresence(project);
    ensureAiProjectIndexFresh();
  }

  void openScene(SceneFile scene) {
    _flushToScene();
    _undoStack.clear();
    _redoStack.clear();
    _document = _parser.parse(scene.fxml);
    _activeScene = scene;
    _fileName = scene.name;
    // Register an FXML tab for this scene so it is visible from the start,
    // even before switching to code mode.
    final project = _currentProject;
    final path = project != null
        ? 'src/main/resources/${JavaGenerator.packageDir(project)}/${scene.name}.fxml'
        : '${scene.name}.fxml';
    final content = scene.fxml;
    final file = GeneratedFile(path: path, content: content, isXml: true, isFxml: true);
    final idx = _openTabs.indexWhere((f) => f.path == path);
    if (idx >= 0) {
      _openTabs[idx] = file;
    } else {
      _openTabs.add(file);
    }
    final i = _openTabs.indexWhere((f) => f.path == path);
    _activeTabIndex = i >= 0 ? i : _openTabs.length - 1;
    // Keep the scene's FXML tab selected as the active source so switching to
    // code view (or opening FXML while a Java tab is open) shows this scene.
    _openSource = _openTabs[_activeTabIndex];
    _selected = null;
    _dirty = false;
    _endEditChain();
    revalidate();
    notifyListeners();
  }

  // ------------------------------------------------------------- collaboration

  Timer? _collabTimer;
  Timer? _sharedPublishTimer;

  /// Revision of the shared copy that the editor knows about.
  int _collabRevision = 0;

  /// True when the open project is shared with other people.
  bool get collaborativeMode => _currentProject?.collaborative ?? false;

  /// Message shown when somebody else has changed the project.
  String? collaborationNotice;

  /// Participants of the open project.
  List<ProjectMember> get collaborators =>
      _currentProject?.participants ?? <ProjectMember>[];

  /// Projects of other people the account takes part in.
  final List<Project> _sharedProjects = <Project>[];

  /// The shared projects the account may open.
  List<Project> get sharedProjects => List.unmodifiable(_sharedProjects);

  /// Every project the picker knows: the own ones and the shared ones.
  List<Project> get allProjects {
    final seenIds = <String>{};
    final result = <Project>[];
    final nameIndex = <String, int>{};

    int score(Project p) {
      var s = 0;
      if ((p.ownerId ?? '').isNotEmpty) s += 4;
      if ((p.ownerEmail ?? '').isNotEmpty) s += 2;
      if (p.shared) s += 1;
      return s;
    }

    void mergeIcon(Project target, Project source) {
      if ((target.icon == null || target.icon!.trim().isEmpty) &&
          (source.icon != null && source.icon!.trim().isNotEmpty)) {
        target.icon = source.icon;
      }
    }

    void add(Project project) {
      final nameKey = project.name.trim().toLowerCase();
      if (!seenIds.add(project.id)) {
        final existing = result.where((p) => p.id == project.id).firstOrNull;
        if (existing != null) mergeIcon(existing, project);
        return;
      }
      final existingIdx = nameIndex[nameKey];
      if (existingIdx != null) {
        final existing = result[existingIdx];
        // Same-name duplicate: prefer the richer/server-backed project.
        if (score(project) > score(existing)) {
          mergeIcon(project, existing);
          seenIds.remove(existing.id);
          result[existingIdx] = project;
          seenIds.add(project.id);
        } else {
          mergeIcon(existing, project);
        }
        return;
      }
      if (nameKey.isNotEmpty) nameIndex[nameKey] = result.length;
      result.add(project);
    }

    for (final project in _sharedProjects) {
      add(project);
    }
    for (final project in _projects) {
      add(project);
    }
    return result;
  }

  /// The projects the account may work on: the ones it owns and the ones it
  /// takes part in. Projects of somebody else are not shown at all.
  List<Project> get myProjects {
    final userId = _userId;
    final email = _userEmail?.toLowerCase();
    return allProjects.where((project) {
      // Projects without an owner are shown apart.
      if (project.ownerId == null) return false;
      if (userId != null && project.ownerId == userId) return true;
      if (email != null && project.ownerEmail?.toLowerCase() == email) {
        return true;
      }
      if (email == null) return false;
      return project.members.any((m) => m.email.toLowerCase() == email);
    }).toList();
  }

  /// True when the account owns the project or takes part in it.
  bool isMine(Project project) => myProjects.any((p) => p.id == project.id);

  /// Reads the projects the account takes part in from the server.
  Future<void> loadSharedProjects() async {
    final token = _token;
    if (token == null) return;
    final result = await _api.listSharedProjects(token);
    if (!result.isOk || result.value == null) return;
    final seenShared = <String>{};
    final shared = result.value!.where((p) => seenShared.add(p.id)).toList();
    _sharedProjects
      ..clear()
      ..addAll(shared);
    final sharedById = <String, Project>{for (final p in shared) p.id: p};
    final sharedByOwnerName = <String, Project>{
      for (final p in shared)
        if ((p.ownerId ?? '').isNotEmpty)
          '${p.ownerId}::${p.name.trim().toLowerCase()}': p,
    };
    final seenLocal = <String>{};
    final nextLocal = <Project>[];
    void preserveLocal(Project server, Project local) {
      if ((server.icon == null || server.icon!.trim().isEmpty) &&
          (local.icon != null && local.icon!.trim().isNotEmpty)) {
        server.icon = local.icon;
      }
      if ((server.appIconBase64 == null || server.appIconBase64!.trim().isEmpty) &&
          (local.appIconBase64 != null && local.appIconBase64!.trim().isNotEmpty)) {
        server.appIconBase64 = local.appIconBase64;
      }
      if ((server.emptyStateIcon == null || server.emptyStateIcon!.trim().isEmpty) &&
          (local.emptyStateIcon != null && local.emptyStateIcon!.trim().isNotEmpty)) {
        server.emptyStateIcon = local.emptyStateIcon;
      }
      if ((server.emptyStateTitle == null || server.emptyStateTitle!.trim().isEmpty) &&
          (local.emptyStateTitle != null && local.emptyStateTitle!.trim().isNotEmpty)) {
        server.emptyStateTitle = local.emptyStateTitle;
      }
      if ((server.emptyStateBackground == null || server.emptyStateBackground!.trim().isEmpty) &&
          (local.emptyStateBackground != null && local.emptyStateBackground!.trim().isNotEmpty)) {
        server.emptyStateBackground = local.emptyStateBackground;
      }
      if ((server.emptyStateForeground == null || server.emptyStateForeground!.trim().isEmpty) &&
          (local.emptyStateForeground != null && local.emptyStateForeground!.trim().isNotEmpty)) {
        server.emptyStateForeground = local.emptyStateForeground;
      }
      if (server.emptyStateCustomIcons.isEmpty &&
          local.emptyStateCustomIcons.isNotEmpty) {
        server.emptyStateCustomIcons.addAll(local.emptyStateCustomIcons);
      }
      if (!server.emptyStateAiChatOpen && local.emptyStateAiChatOpen) {
        server.emptyStateAiChatOpen = true;
      }
    }

    for (final p in _projects) {
      if (!seenLocal.add(p.id)) continue;
      final byId = sharedById[p.id];
      if (byId != null) {
        preserveLocal(byId, p);
        nextLocal.add(byId);
        continue;
      }
      final ownerKey = (p.ownerId ?? '').isNotEmpty
          ? '${p.ownerId}::${p.name.trim().toLowerCase()}'
          : null;
      final byOwnerName = ownerKey == null ? null : sharedByOwnerName[ownerKey];
      if (byOwnerName != null) {
        // Local ghost duplicate with different id; prefer server project.
        preserveLocal(byOwnerName, p);
        if (seenLocal.add(byOwnerName.id)) nextLocal.add(byOwnerName);
        continue;
      }
      nextLocal.add(p);
    }
    _projects
      ..clear()
      ..addAll(nextLocal);
    notifyListeners();
  }

  /// The accounts registered in the system, used to pick the participants of
  /// a project from the list.
  final List<Account> _accounts = <Account>[];

  /// The known accounts.
  List<Account> get accounts => List.unmodifiable(_accounts);

  /// The accounts that are not participants of the project yet.
  List<Account> availableAccounts(Project project) {
    final members = project.members.map((m) => m.email.toLowerCase()).toSet();
    return _accounts
        .where(
          (a) =>
              !members.contains(a.email.toLowerCase()) &&
              a.email.toLowerCase() != _userEmail?.toLowerCase(),
        )
        .toList();
  }

  /// Reads the list of the accounts from the server.
  Future<void> loadAccounts() async {
    final token = _token;
    if (token == null) return;
    final result = await _api.listAccounts(token);
    if (!result.isOk || result.value == null) return;
    _accounts
      ..clear()
      ..addAll(result.value!);
    notifyListeners();
  }

  /// Starts watching the shared project for the changes of the other people.
  void _startCollaboration(Project project) {
    _stopCollaboration();
    if (!project.collaborative || _token == null) return;
    _collabRevision = project.revision;
    _collabTimer = Timer.periodic(const Duration(seconds: 5), (_) async {
      await _checkSharedProject();
    });
  }

  void _stopCollaboration() {
    _collabTimer?.cancel();
    _collabTimer = null;
    _sharedPublishTimer?.cancel();
    _sharedPublishTimer = null;
    _collabRevision = 0;
  }

  /// Announces our presence in the open project and refreshes the list of the
  /// other participants. Only meaningful when signed in; silently no-ops
  /// otherwise.
  void _startPresence(Project project) {
    _stopPresence();
    final token = _token;
    if (token == null || project.id.isEmpty || !project.shared) return;
    // Heartbeat + refresh immediately, then repeat.
    _presenceTick(project.id, token);
    _presenceTimer = Timer.periodic(const Duration(seconds: 2), (_) {
      _presenceTick(project.id, token);
    });
  }

  Future<void> _presenceTick(String projectId, String token) async {
    try {
      final now = DateTime.now();
      final withinGrace =
          _cursorLastMoved != null &&
          now.difference(_cursorLastMoved!).inMinutes < 5;
      final sendCursor =
          _cursorVisible && _cursorX != null && _cursorY != null && withinGrace;
      await _api.heartbeatPresence(
        token,
        projectId,
        cursorX: sendCursor ? _cursorX : null,
        cursorY: sendCursor ? _cursorY : null,
        selectedNodeId: _selected?.attributes['fx:id'],
        sendCursor: true,
      );
      final result = await _api.listPresence(token, projectId);
      if (result.isOk && result.value != null) {
        _onlineParticipants = result.value!;
        notifyListeners();
      }
    } catch (_) {}
  }

  void _stopPresence() {
    _presenceTimer?.cancel();
    _presenceTimer = null;
    _onlineParticipants = const <Map<String, dynamic>>[];
    _cursorX = null;
    _cursorY = null;
    _cursorVisible = false;
    _cursorLastMoved = null;
  }

  @override
  void dispose() {
    _presenceTimer?.cancel();
    _collabTimer?.cancel();
    _sharedPublishTimer?.cancel();
    super.dispose();
  }

  /// Reads the shared project from the server and applies the changes of the
  /// other participants.
  Future<void> _checkSharedProject() async {
    final token = _token;
    final project = _currentProject;
    if (token == null || project == null || !project.collaborative) return;
    final result = await _api.getSharedProject(token, project.id);
    if (!result.isOk || result.value == null) return;
    final remote = result.value!;
    if (remote.revision <= _collabRevision) return;

    _collabRevision = remote.revision;
    // The open document is left alone while the user is editing it; the
    // changes are taken over when the document is not being edited.
    if (_dirty) {
      collaborationNotice =
          'The project has been changed by another participant.';
      notifyListeners();
      return;
    }
    _applySharedProject(remote);
  }

  /// Replaces the open project with the copy of the server.
  void _applySharedProject(Project remote) {
    final project = _currentProject;
    if (project == null) return;
    project
      ..name = remote.name
      ..package = remote.package
      ..mainClass = remote.mainClass
      ..description = remote.description
      ..ownerId = remote.ownerId
      ..ownerEmail = remote.ownerEmail
      ..revision = remote.revision
      ..shared = remote.shared
      ..buildTool = remote.buildTool
      ..icon = remote.icon
      ..appIconBase64 = remote.appIconBase64
      ..aiModel = remote.aiModel
      ..aiAccessMode = remote.aiAccessMode
      ..aiProjectIndex = remote.aiProjectIndex
      ..aiProjectIndexAt = remote.aiProjectIndexAt
      ..emptyStateIcon = remote.emptyStateIcon
      ..emptyStateTitle = remote.emptyStateTitle
      ..emptyStateBackground = remote.emptyStateBackground
      ..emptyStateForeground = remote.emptyStateForeground
      ..emptyStateAiChatOpen = remote.emptyStateAiChatOpen
      ..aiHiddenDefaultsSeeded = remote.aiHiddenDefaultsSeeded
      ..updatedAt = remote.updatedAt;
    project.aiCustomModels
      ..clear()
      ..addAll(remote.aiCustomModels.map((e) => Map<String, dynamic>.from(e)));
    project.aiHiddenModels
      ..clear()
      ..addAll(remote.aiHiddenModels);
    project.emptyStateCustomIcons
      ..clear()
      ..addAll(remote.emptyStateCustomIcons);
    project.replaceMembers(remote.members);
    project.scenes
      ..clear()
      ..addAll(remote.scenes.map((s) => s.copy()));
    project.sourceOverrides
      ..clear()
      ..addAll(remote.sourceOverrides);
    project.sanitizeBuildSystem();

    final active = _activeScene;
    if (active != null) {
      final updated = project.scenes.where((s) => s.name == active.name);
      if (updated.isNotEmpty) {
        _activeScene = updated.first;
        _document = _parser.parse(updated.first.fxml);
        _dirty = false;
        _undoStack.clear();
        _redoStack.clear();
        _endEditChain();
      }
    }
    collaborationNotice =
        'The project has been updated by another participant.';
    notifyListeners();
  }

  void _scheduleSharedPublish() {
    final project = _currentProject;
    if (project == null || !(project.collaborative || project.shared) || !signedIn) {
      return;
    }
    _sharedPublishTimer?.cancel();
    _sharedPublishTimer = Timer(const Duration(seconds: 2), () async {
      _sharedPublishTimer = null;
      final p = _currentProject;
      if (p == null || !(p.collaborative || p.shared) || !signedIn) return;
      await publishSharedProject(p);
    });
  }

  /// Uploads the project to the server, so the other participants see the
  /// changes. Without an argument the open project is published.
  Future<bool> publishSharedProject([Project? target]) async {
    final token = _token;
    final project = target ?? _currentProject;
    if (token == null || project == null) return false;
    if (!project.collaborative) {
      // The project is shared for the first time: it is created on the server.
      project.shared = true;
    }
    if (identical(project, _currentProject)) _flushToScene();
    final result = await _api.saveSharedProject(token, project);
    if (!result.isOk || result.value == null) {
      collaborationNotice = result.message ?? 'Could not save the project.';
      notifyListeners();
      return false;
    }
    final saved = result.value!;
    project
      ..revision = saved.revision
      ..shared = true;
    project.replaceMembers(saved.members);
    _collabRevision = saved.revision;
    _persist();
    try {
      final pub = await _api.recordProjectPublication(token, project.id, revision: project.revision, summary: 'Published project');
      if (pub.isOk && pub.value != null && history.projectId == project.id) {
        history = pub.value!;
      }
    } catch (_) {}
    collaborationNotice =
        'The project has been published for the participants.';
    notifyListeners();
    return true;
  }

  /// Invites a person to the open project.
  Future<bool> inviteCollaborator(
    String email,
    String role, [
    Project? target,
  ]) async {
    final token = _token;
    final project = target ?? _currentProject;
    if (token == null) {
      collaborationNotice = 'Sign in to invite participants.';
      notifyListeners();
      return false;
    }
    if (project == null) return false;
    // The project must exist on the server before a participant can be added.
    if (!project.shared) {
      final published = await publishSharedProject(project);
      if (!published) return false;
    }
    _startPresence(project);
    final result = await _api.addProjectMember(
      token,
      project.id,
      email.trim(),
      role,
    );
    if (!result.isOk || result.value == null) {
      collaborationNotice = result.message ?? 'Could not add the participant.';
      notifyListeners();
      return false;
    }
    project.shared = true;
    project.replaceMembers(result.value!.members);
    _startCollaboration(project);
    _persist();
    collaborationNotice = 'The participant has been added.';
    notifyListeners();
    return true;
  }

  /// Changes the rights of a participant: editor or viewer.
  Future<bool> changeCollaboratorRole(
    String email,
    String role, [
    Project? target,
  ]) async {
    final token = _token;
    final project = target ?? _currentProject;
    if (token == null || project == null) return false;
    final result = await _api.addProjectMember(token, project.id, email, role);
    if (!result.isOk || result.value == null) {
      collaborationNotice = result.message ?? 'Could not change the rights.';
      notifyListeners();
      return false;
    }
    project.replaceMembers(result.value!.members);
    _persist();
    notifyListeners();
    return true;
  }

  /// Changes the display name tag of a participant.
  Future<bool> changeCollaboratorName(
    String email,
    String name, [
    Project? target,
  ]) async {
    final token = _token;
    final project = target ?? _currentProject;
    if (token == null || project == null) return false;
    final member = project.members
        .cast<ProjectMember?>()
        .firstWhere((m) => m!.email.toLowerCase() == email.toLowerCase(), orElse: () => null);
    final role = member?.role ?? 'editor';
    final result = await _api.addProjectMember(token, project.id, email, role, name: name);
    if (!result.isOk || result.value == null) {
      collaborationNotice = result.message ?? 'Could not update the participant name.';
      notifyListeners();
      return false;
    }
    project.replaceMembers(result.value!.members);
    _persist();
    notifyListeners();
    return true;
  }

  // ---------------------------------------------------------- invitation links

  /// The invitation found in the address of the page.
  Invite? pendingInvite;

  /// The invitation from the address of the page, if the page was opened
  /// with a link.
  Invite? get pendingInviteLink => _inviteLinks.pending;

  /// The invitation link of the open project, ready to be copied.
  String? inviteLink;

  /// Issues an invitation link for the open project and returns it.
  Future<String?> createInviteLink(String role) async {
    final token = _token;
    final project = _currentProject;
    if (token == null || project == null) return null;
    // The project must be on the server, otherwise the link leads to nothing.
    if (!project.shared) {
      final published = await publishSharedProject();
      if (!published) return null;
    }
    final result = await _api.createProjectInvite(token, project.id, role);
    if (!result.isOk || result.value == null) {
      collaborationNotice = result.message ?? 'Could not create the link.';
      notifyListeners();
      return null;
    }
    final link = _inviteLinks.build(project.id, result.value!.token);
    inviteLink = link;
    collaborationNotice = 'The invitation link is ready.';
    notifyListeners();
    return link;
  }

  /// Reads the invitation from the address of the page and asks the server
  /// about the project it points to.
  Future<ProjectInvite?> readPendingInvite() async {
    final invite = _inviteLinks.pending;
    final token = _token;
    if (invite == null || token == null) return null;
    final result = await _api.getProjectInvite(token, invite.token);
    if (!result.isOk || result.value == null) return null;
    return result.value;
  }

  /// Joins the project of the invitation link.
  Future<bool> acceptInvite(Invite invite) async {
    final token = _token;
    if (token == null) return false;
    final result = await _api.joinProject(
      token,
      invite.projectId,
      invite.token,
    );
    if (!result.isOk || result.value == null) {
      collaborationNotice = result.message ?? 'Could not join the project.';
      notifyListeners();
      return false;
    }
    final project = result.value!;
    if (!project.members.any((m) => m.email == _userEmail) &&
        project.ownerEmail != _userEmail) {
      project.members.add(
        ProjectMember(email: _userEmail ?? '', role: 'editor'),
      );
    }
    if (!_projects.any((p) => p.id == project.id)) {
      _projects.add(project);
    }
    await loadSharedProjects();
    notifyListeners();
    return true;
  }

  /// Removes a participant from the open project.
  Future<bool> removeCollaborator(String email, [Project? target]) async {
    final token = _token;
    final project = target ?? _currentProject;
    if (token == null || project == null) return false;
    final result = await _api.removeProjectMember(token, project.id, email);
    if (!result.isOk || result.value == null) {
      collaborationNotice =
          result.message ?? 'Could not remove the participant.';
      notifyListeners();
      return false;
    }
    project.replaceMembers(result.value!.members);
    _persist();
    notifyListeners();
    return true;
  }

  /// Closes the current project and returns to the project picker.
  void backToProjects() {
    _flushToScene();
    _stopCollaboration();
    _currentProject = null;
    _activeScene = null;
    _openSource = null;
    _standaloneOpen = false;
    // The list of the shared projects may have changed meanwhile.
    unawaited(loadSharedProjects());
    notifyListeners();
  }

  void newScene(String baseName) {
    final project = _currentProject;
    if (project == null) return;
    final safe = _uniqueSceneName(
      project,
      baseName.trim().isEmpty ? 'scene' : baseName.trim(),
    );
    final controllerSimple = '${_toClassName(safe)}Controller';
    final doc = _projectSceneFxml(
      _fqnController(controllerSimple),
      sample: false,
    );
    final scene = SceneFile(
      name: safe,
      fxml: _serializer.serialize(doc),
      controllerClass: _fqnController(controllerSimple),
    );
    project.scenes.add(scene);
    openScene(scene);
    _persist();
  }

  /// Creates a new file in the project with the given name and type.
  /// [folderPath] is the tree path of the folder to place the file into
  /// (e.g. "MyApp/src/main/resources" or just "MyApp" for the project root).
  /// When null, Java sources go to `src/main/java/{package}/`.
  void newFile(String fileName, String fileType, {String? folderPath}) {
    final project = _currentProject;
    if (project == null) return;

    // Remove project name prefix from folderPath if present
    String? cleanFolderPath = folderPath;
    if (folderPath != null && folderPath.startsWith('${project.name}/')) {
      cleanFolderPath = folderPath.substring(project.name.length + 1);
    } else if (folderPath == project.name) {
      cleanFolderPath = '';
    }

    final String path;
    if (cleanFolderPath != null) {
      path = cleanFolderPath.isEmpty ? fileName : '$cleanFolderPath/$fileName';
    } else {
      path = 'src/main/java/${JavaGenerator.packageDir(project)}/$fileName';
    }

    String content;
    switch (fileType) {
      case 'Java':
        final className = fileName.replaceAll('.java', '');
        content = 'package ${project.package};\n\npublic class $className {\n    // TODO: implement class\n}\n';
        break;
      case 'FXML':
        content = '<?xml version="1.0" encoding="UTF-8"?>\n\n<?import javafx.scene.layout.VBox?>\n\n<VBox xmlns="http://javafx.com/javafx/17.0.2"\n      xmlns:fx="http://javafx.com/fxml/1">\n    <!-- TODO: add UI elements -->\n</VBox>\n';
        break;
      case 'XML':
        content = '<?xml version="1.0" encoding="UTF-8"?>\n<root>\n    <!-- TODO: add content -->\n</root>\n';
        break;
      case 'Markdown':
        content = '# $fileName\n\n<!-- TODO: add content -->\n';
        break;
      case 'Custom':
        content = '';
        break;
      default:
        content = '';
    }

    project.sourceOverrides[path] = content;
    showSource(GeneratedFile(
      path: path,
      content: content,
      isJava: fileName.endsWith('.java'),
      isXml: fileName.endsWith('.xml') || fileName.endsWith('.fxml'),
    ));
    _persist();
    notifyListeners();
  }

  /// Creates a new folder in the project.
  /// [folderPath] is the tree path of the parent folder (e.g. "MyApp/src/main/resources").
  /// Empty folders are stored as special keys ending with '/' in sourceOverrides.
  void newFolder(String folderName, {String? folderPath}) {
    final project = _currentProject;
    if (project == null) return;

    String? cleanFolderPath = folderPath;
    if (folderPath != null && folderPath.startsWith('${project.name}/')) {
      cleanFolderPath = folderPath.substring(project.name.length + 1);
    } else if (folderPath == project.name) {
      cleanFolderPath = '';
    }

    final String path;
    if (cleanFolderPath != null) {
      path = cleanFolderPath.isEmpty ? '$folderName/' : '$cleanFolderPath/$folderName/';
    } else {
      path = 'src/main/java/${JavaGenerator.packageDir(project)}/$folderName/';
    }

    // Store as empty string with trailing slash to mark it as an empty folder
    project.sourceOverrides[path] = '';
    _persist();
    notifyListeners();
  }


  /// Deletes a file from the project. Returns an error message if the file
  /// cannot be deleted, or null on success.
  String? deleteFile(String path) {
    final project = _currentProject;
    if (project == null) return 'No project is open.';
    if (path == 'project.json') return 'Cannot delete project.json.';
    final generated = JavaGenerator.generate(project, applyOverrides: false)
        .map((f) => f.path)
        .toSet();
    if (generated.contains(path)) {
      return 'Generated files cannot be deleted.';
    }
    if (path.startsWith('src/main/resources/')) {
      final pkgDir = JavaGenerator.packageDir(project);
      final sceneFxmls = project.scenes
          .map((s) => 'src/main/resources/' + pkgDir + '/' + s.name + '.fxml')
          .toSet();
      if (sceneFxmls.contains(path)) {
        return 'Scene files cannot be deleted from the tree.';
      }
    }
    project.sourceOverrides.remove(path);
    final tabIndex = _openTabs.indexWhere((f) => f.path == path);
    if (tabIndex >= 0) {
      closeTab(tabIndex);
    }
    _persist();
    notifyListeners();
    return null;
  }

  /// Renames a user-created file. Returns an error message if the file
  /// cannot be renamed, or null on success.
  String? renameFile(String oldPath, String newName) {
    final project = _currentProject;
    if (project == null) return 'No project is open.';
    final content = project.sourceOverrides.remove(oldPath);
    if (content == null) return 'File not found.';
    
    final parts = oldPath.split('/');
    parts[parts.length - 1] = newName;
    final newPath = parts.join('/');
    
    project.sourceOverrides[newPath] = content;
    _persist();
    notifyListeners();
    return null;
  }

  /// Renames a folder. Returns an error message if the folder cannot be
  /// renamed, or null on success.
  String? renameFolder(String oldPath, String newName) {
    final project = _currentProject;
    if (project == null) return 'No project is open.';
    
    // Remove trailing slash if present
    final cleanOldPath = oldPath.endsWith('/') ? oldPath.substring(0, oldPath.length - 1) : oldPath;
    final cleanNewPath = '$newName/';
    
    // Find all entries that start with this path and rename them
    final entriesToRename = project.sourceOverrides.entries
        .where((e) => e.key.startsWith('$cleanOldPath/') || e.key == '$cleanOldPath/')
        .toList();
    
    for (final entry in entriesToRename) {
      project.sourceOverrides.remove(entry.key);
      final newKey = entry.key.replaceFirst('$cleanOldPath/', '$cleanOldPath/$cleanNewPath');
      project.sourceOverrides[newKey] = entry.value;
    }
    
    // If this is an empty folder marker, rename it directly
    if (project.sourceOverrides.containsKey('$cleanOldPath/')) {
      project.sourceOverrides.remove('$cleanOldPath/');
      project.sourceOverrides['$cleanOldPath/$cleanNewPath'] = '';
    }
    
    _persist();
    notifyListeners();
    return null;
  }

  /// Deletes a folder and all its contents from the project.
  String? deleteFolder(String folderPath) {
    final project = _currentProject;
    if (project == null) return 'No project is open.';
    
    // Remove trailing slash if present
    final cleanPath = folderPath.endsWith('/') ? folderPath : '$folderPath/';
    
    // Remove all entries that start with this path
    final keysToRemove = project.sourceOverrides.keys
        .where((k) => k.startsWith(cleanPath) || k == cleanPath)
        .toList();
    
    for (final key in keysToRemove) {
      project.sourceOverrides.remove(key);
      // Close tab if open
      final tabIndex = _openTabs.indexWhere((f) => f.path == key);
      if (tabIndex >= 0) {
        closeTab(tabIndex);
      }
    }
    
    _persist();
    notifyListeners();
    return null;
  }

  void renameScene(SceneFile scene, String newName) {
    final project = _currentProject;
    final safe = newName.trim().replaceAll(RegExp(r'\s+'), '_');
    if (project == null || safe.isEmpty) return;
    if (project.scenes.any((s) => s.name == safe && !identical(s, scene))) {
      return;
    }
    scene.name = safe;
    if (identical(_activeScene, scene)) _fileName = safe;
    _persist();
    notifyListeners();
  }

  void deleteScene(SceneFile scene) {
    final project = _currentProject;
    if (project == null) return;
    _flushToScene();
    project.scenes.remove(scene);
    if (identical(_activeScene, scene)) {
      if (project.scenes.isEmpty) {
        _currentProject = null;
        _activeScene = null;
      } else {
        openScene(project.scenes.first);
      }
    }
    _persist();
    notifyListeners();
  }

  bool renameProject(Project project, String newName) {
    final safe = newName.trim();
    if (safe.isEmpty) return false;
    if (_projectNameTaken(safe, ownerId: project.ownerId, excludeProjectId: project.id)) {
      collaborationNotice = 'A project with this name already exists.';
      notifyListeners();
      return false;
    }
    project.name = safe;
    _persist();
    notifyListeners();
    return true;
  }

  /// Stores the free-form project description shown in the settings window and
  /// in the generated README.
  void setProjectDescription(Project project, String description) {
    project.description = description.trim();
    _persist(explicit: true);
    notifyListeners();
  }

  /// Sets the icon key shown on the project card.
  void setProjectIcon(Project project, String? icon) {
    final value = icon?.trim() ?? '';
    final normalized = value.isEmpty ? null : value;
    for (final p in <Project>[..._projects, ..._sharedProjects]) {
      if (p.id == project.id) p.icon = normalized;
    }
    project.icon = normalized;
    _persist(explicit: true);
    notifyListeners();
    unawaited(_pushWorkingCopyIfSignedIn());
    _saveSharedProjectSilently(project);
    unawaited(_recordProjectMetaHistory(project, normalized == null ? 'Removed project icon' : 'Updated project icon'));
  }

  /// Sets the application icon (data URL PNG) used for exported/built app.
  void setProjectAppIcon(Project project, String? iconDataUrl) {
    final value = iconDataUrl?.trim() ?? '';
    final normalized = value.isEmpty ? null : value;
    for (final p in <Project>[..._projects, ..._sharedProjects]) {
      if (p.id == project.id) p.appIconBase64 = normalized;
    }
    project.appIconBase64 = normalized;
    _persist(explicit: true);
    notifyListeners();
    unawaited(_pushWorkingCopyIfSignedIn());
    _saveSharedProjectSilently(project);
    unawaited(_recordProjectMetaHistory(project, normalized == null ? 'Removed app icon' : 'Updated app icon'));
  }

  static String? _normalizeEmptyStateColor(String? value) {
    final raw = value?.trim() ?? '';
    if (raw.isEmpty) return null;
    var hex = raw.startsWith('#') ? raw.substring(1) : raw;
    if (hex.length == 3) {
      hex = hex.split('').map((c) => '$c$c').join();
    }
    if (hex.length == 6 && int.tryParse(hex, radix: 16) != null) {
      return '#${hex.toUpperCase()}';
    }
    return null;
  }

  List<String> _normalizeEmptyStateCustomIcons(List<String>? values) {
    final out = <String>[];
    for (final raw in values ?? const <String>[]) {
      final value = raw.trim();
      if (value.isNotEmpty && !out.contains(value)) out.add(value);
    }
    return out;
  }

  /// Updates how the "no file selected" editor area looks for [project]:
  /// a custom icon, hint text and background/foreground colors. Passing null
  /// (or an empty string) for a value restores its default.
  void setProjectEmptyStateAppearance(
    Project project, {
    String? icon,
    String? title,
    String? background,
    String? foreground,
    List<String>? customIcons,
    bool? aiChatOpen,
  }) {
    final normalizedIcon = (icon?.trim() ?? '').isEmpty ? null : icon!.trim();
    final normalizedTitle = (title?.trim() ?? '').isEmpty ? null : title!.trim();
    final normalizedBackground = _normalizeEmptyStateColor(background);
    final normalizedForeground = _normalizeEmptyStateColor(foreground);
    final normalizedCustomIcons = customIcons == null
        ? null
        : _normalizeEmptyStateCustomIcons(customIcons);
    for (final p in <Project>[..._projects, ..._sharedProjects]) {
      if (p.id != project.id) continue;
      p.emptyStateIcon = normalizedIcon;
      p.emptyStateTitle = normalizedTitle;
      p.emptyStateBackground = normalizedBackground;
      p.emptyStateForeground = normalizedForeground;
      if (aiChatOpen != null) p.emptyStateAiChatOpen = aiChatOpen;
      if (normalizedCustomIcons != null) {
        p.emptyStateCustomIcons
          ..clear()
          ..addAll(normalizedCustomIcons);
      }
    }
    project
      ..emptyStateIcon = normalizedIcon
      ..emptyStateTitle = normalizedTitle
      ..emptyStateBackground = normalizedBackground
      ..emptyStateForeground = normalizedForeground;
    if (aiChatOpen != null) project.emptyStateAiChatOpen = aiChatOpen;
    if (normalizedCustomIcons != null) {
      project.emptyStateCustomIcons
        ..clear()
        ..addAll(normalizedCustomIcons);
    }
    _persist(explicit: true);
    notifyListeners();
    unawaited(_pushWorkingCopyIfSignedIn());
    _saveSharedProjectSilently(project);
  }

  /// Saves an icon drawn in the icon studio into the project's list of custom
  /// icons so it stays available even when another icon is selected.
  void addProjectEmptyStateCustomIcon(Project project, String iconDataUrl) {
    final normalized = iconDataUrl.trim();
    if (normalized.isEmpty) return;
    for (final p in <Project>[..._projects, ..._sharedProjects]) {
      if (p.id != project.id) continue;
      if (!p.emptyStateCustomIcons.contains(normalized)) {
        p.emptyStateCustomIcons.add(normalized);
      }
    }
    if (!project.emptyStateCustomIcons.contains(normalized)) {
      project.emptyStateCustomIcons.add(normalized);
    }
    _persist(explicit: true);
    notifyListeners();
    unawaited(_pushWorkingCopyIfSignedIn());
    _saveSharedProjectSilently(project);
  }

  void _saveSharedProjectSilently(Project project) {
    final token = _token;
    if (token == null || !project.shared) return;
    unawaited(() async {
      try {
        final result = await _api.saveSharedProject(token, project);
        if (result.isOk && result.value != null) {
          project
            ..revision = result.value!.revision
            ..shared = true;
          project.replaceMembers(result.value!.members);
        }
      } catch (_) {}
    }());
  }

  Future<void> _recordProjectMetaHistory(Project project, String summary) async {
    final token = _token;
    if (token == null || project.id.isEmpty) return;
    try {
      final result = await _api.createProjectVersion(
        token,
        project.id,
        summary,
        project.revision,
        scenesCount: project.scenes.length,
        filesCount: project.scenes.length + project.sourceOverrides.length,
        sceneNames: project.scenes.map((scene) => scene.name).toList(),
      );
      if (result.isOk && result.value != null && history.projectId == project.id) {
        history = result.value!;
        notifyListeners();
      }
    } catch (_) {}
  }

  /// Changes the Java package used for the generated sources.
  /// Changes the Java package of the project and moves the controllers of all
  /// scenes into the new package, so the exported FXML keeps matching the
  /// generated classes.
  void setProjectPackage(Project project, String package) {
    final newPkg = package.trim();
    final oldPkg = project.package.trim();
    if (oldPkg == newPkg) return;
    project.package = newPkg;
    _renameProjectPackageInOverrides(project, oldPkg, newPkg);
    fixSceneControllers(project, persist: false);
    _persist();
    notifyListeners();
  }

  void _renameProjectPackageInOverrides(Project project, String oldPkg, String newPkg) {
    if (oldPkg.isEmpty || newPkg.isEmpty) return;
    final oldDir = oldPkg.replaceAll('.', '/');
    final newDir = newPkg.replaceAll('.', '/');
    final oldPrefix = 'src/main/java/$oldDir/';
    final newPrefix = 'src/main/java/$newDir/';
    final oldTestPrefix = 'src/test/java/$oldDir/';
    final newTestPrefix = 'src/test/java/$newDir/';

    String rewriteContent(String content) {
      var out = content;
      out = out.replaceAllMapped(
        RegExp(r'^package\s+' + RegExp.escape(oldPkg) + r'\s*;', multiLine: true),
        (_) => 'package $newPkg;',
      );
      out = out.replaceAllMapped(
        RegExp(r'^import\s+' + RegExp.escape(oldPkg) + r'(\.[A-Za-z_][A-Za-z0-9_.*]*\s*;)', multiLine: true),
        (m) => 'import $newPkg${m.group(1)}',
      );
      out = out.replaceAllMapped(
        RegExp(r'^import\s+static\s+' + RegExp.escape(oldPkg) + r'(\.[A-Za-z_][A-Za-z0-9_.*]*\s*;)', multiLine: true),
        (m) => 'import static $newPkg${m.group(1)}',
      );
      return out;
    }

    final updates = <String, String>{};
    final removals = <String>[];
    for (final entry in project.sourceOverrides.entries) {
      final path = entry.key;
      var content = entry.value;
      var newPath = path;
      if (path.startsWith(oldPrefix)) {
        newPath = '$newPrefix${path.substring(oldPrefix.length)}';
      } else if (path.startsWith(oldTestPrefix)) {
        newPath = '$newTestPrefix${path.substring(oldTestPrefix.length)}';
      }
      if (newPath.endsWith('.java') || newPath.endsWith('.kt')) {
        content = rewriteContent(content);
      } else if (newPath.endsWith('.fxml')) {
        content = content.replaceAll('fx:controller="$oldPkg.', 'fx:controller="$newPkg.');
      }
      if (newPath != path || content != entry.value) {
        removals.add(path);
        updates[newPath] = content;
      }
    }
    for (final p in removals) {
      project.sourceOverrides.remove(p);
    }
    project.sourceOverrides.addAll(updates);
  }

  /// Rewrites the controller of every scene into the current project package:
  /// both the declared `controllerClass` and the `fx:controller` attribute of
  /// the scene's FXML. Repairs the `ClassNotFoundException` that appears at
  /// launch when the project package was changed after the scenes were
  /// created.
  ///
  /// Also inserts the `<?import?>` statements missing from every scene's
  /// FXML (e.g. `javafx.scene.text.Font` for a `<Font>` property element),
  /// which otherwise make JavaFX fail with "… is not a valid type".
  /// Returns true when something was changed.
  bool fixSceneControllers(Project project, {bool persist = true}) {
    // Bring the active scene's FXML up to date from the editor buffer first,
    // so the fix is not overwritten by the next flush.
    _flushToScene();
    final pkg = project.package;
    var changed = false;
    for (final scene in project.scenes) {
      var fxml = scene.fxml;
      final declared = (scene.controllerClass ?? '').trim();
      final fxmlMatch = RegExp(r'fx:controller\s*=\s*"([^"]+)"')
          .firstMatch(fxml);
      final fxmlFqn = fxmlMatch?.group(1);
      final source = declared.isNotEmpty ? declared : (fxmlFqn ?? '');
      if (source.isNotEmpty) {
        final simple = source.contains('.')
            ? source.substring(source.lastIndexOf('.') + 1)
            : source;
        final fqn = pkg.isEmpty ? simple : '$pkg.$simple';

        if (scene.controllerClass != fqn) {
          scene.controllerClass = fqn;
          changed = true;
        }
        if (fxmlFqn != null && fxmlFqn != fqn) {
          fxml = fxml.replaceFirst(
            RegExp(r'fx:controller\s*=\s*"[^"]*"'),
            'fx:controller="$fqn"',
          );
          changed = true;
        }
        // Keep the in-memory editor document consistent with the active
        // scene.
        if (identical(_activeScene, scene) && fxmlFqn != fqn) {
          _document.root.attributes['fx:controller'] = fqn;
        }
      }

      // Insert the <?import?> statements the scene relies on but does not
      // declare.
      final missingImports = BuildAnalyzer.missingImportStatements(fxml);
      if (missingImports.isNotEmpty) {
        fxml = _insertImports(fxml, missingImports);
        changed = true;
        if (identical(_activeScene, scene)) {
          for (final statement in missingImports) {
            _ensureImport(statement);
          }
        }
      }

      if (!identical(scene.fxml, fxml)) {
        scene.fxml = fxml;
      }
    }
    if (changed && persist) {
      _persist();
      notifyListeners();
    }
    return changed;
  }

  /// Repairs everything the live validation reported (controllers and
  /// `<?import?>` statements) and re-runs the check. Returns true when
  /// something was changed.
  bool fixValidationIssues() {
    final project = _currentProject;
    if (project == null) return false;
    final changed = fixSceneControllers(project);
    // fixSceneControllers persists (and revalidates) only when it changed
    // something; refresh the report either way so the UI matches the model.
    if (!changed) revalidate();
    return changed;
  }

  /// Inserts `<?import?>` lines into [fxml] right after the last existing
  /// import (or after the XML declaration when there are none).
  static String _insertImports(String fxml, List<String> imports) {
    final lines = fxml.split('\n');
    var index = lines.indexWhere((line) => line.trimLeft().startsWith('<?xml'));
    final lastImport = lines.lastIndexWhere(
      (line) => line.trimLeft().startsWith('<?import'),
    );
    if (lastImport >= 0) {
      index = lastImport + 1;
    } else if (index >= 0) {
      // Insert right after the XML declaration line.
      index += 1;
    } else {
      index = 0;
    }
    lines.insertAll(index, imports.map((statement) => '<?import $statement?>'));
    return lines.join('\n');
  }

  /// Changes the entry point class of the generated Java application.
  void setProjectMainClass(Project project, String mainClass) {
    project.mainClass = mainClass.trim().isEmpty ? 'MainApp' : mainClass.trim();
    _persist();
    notifyListeners();
  }

  /// Renames a generated Java source: the launcher (`project.mainClass`) or
  /// a scene controller (`scene.controllerClass` plus the `fx:controller`
  /// attribute of the scene's FXML).
  ///
  /// Returns null on success, otherwise a localization key describing the
  /// problem (invalid name, collision, unknown file).
  String? renameJavaFile(String path, String newName) {
    final project = _currentProject;
    if (project == null) return 'Java file not found.';

    final name = newName.trim();
    if (!JavaGenerator.isValidClassName(name)) {
      return 'Invalid Java class name.';
    }

    final simple = path.endsWith('.java')
        ? path.substring(path.lastIndexOf('/') + 1, path.length - 5)
        : '';
    if (simple.isEmpty) return 'Java file not found.';

    // Collect the simple names already taken by other generated classes.
    final controllers = <SceneFile, String>{};
    for (final scene in project.scenes) {
      final c = (scene.controllerClass ?? '').trim();
      if (c.isEmpty) continue;
      controllers[scene] = c.contains('.')
          ? c.substring(c.lastIndexOf('.') + 1)
          : c;
    }

    final isLauncher =
        simple == project.mainClass &&
        path.endsWith('/${project.mainClass}.java');

    SceneFile? scene;
    if (!isLauncher) {
      for (final entry in controllers.entries) {
        if (entry.value == simple && path.endsWith('/$simple.java')) {
          scene = entry.key;
          break;
        }
      }
      if (scene == null) return 'Java file not found.';
    }

    if (name == simple) return null; // nothing to do

    // Collision with any other generated class.
    final taken = controllers.values.toSet()..add(project.mainClass);
    if (name == project.mainClass && !isLauncher) {
      return 'Class name already in use.';
    }
    if (name != project.mainClass && taken.contains(name)) {
      return 'Class name already in use.';
    }
    final simpleNames = controllers.entries
        .where((e) => !identical(e.key, scene))
        .map((e) => e.value)
        .toSet();
    if (simpleNames.contains(name)) return 'Class name already in use.';

    final pkg = project.package;
    final newFqn = pkg.isEmpty ? name : '$pkg.$name';
    final oldPath = path;
    final newPath = '${path.substring(0, path.lastIndexOf('/') + 1)}$name.java';

    if (isLauncher) {
      project.mainClass = name;
      // Carry over a hand-edited source, fixing the class name inside it.
      final override = project.sourceOverrides.remove(oldPath);
      if (override != null) {
        project.sourceOverrides[newPath] = override.replaceAll(
          RegExp(r'\b' + RegExp.escape(simple) + r'\b'),
          name,
        );
      }
    } else {
      final target = scene!;
      final oldFqn = (target.controllerClass ?? '').trim();
      target.controllerClass = newFqn;
      if (target.fxml.contains('fx:controller')) {
        target.fxml = target.fxml.replaceFirst(
          RegExp(r'fx:controller\s*=\s*"[^"]*"'),
          'fx:controller="$newFqn"',
        );
      }
      // Keep the in-memory document of the active scene in sync.
      if (identical(_activeScene, target)) {
        _document.root.attributes['fx:controller'] = newFqn;
      }
      // Carry over a hand-edited source, fixing the class name inside it.
      final override = project.sourceOverrides.remove(oldPath);
      if (override != null) {
        project.sourceOverrides[newPath] = oldFqn.isEmpty
            ? override
            : override.replaceAll(
                RegExp(r'\b' + RegExp.escape(oldFqn.split('.').last) + r'\b'),
                name,
              );
      }
    }

    // Keep the open code editor pointed at the renamed file.
    final open = _openSource;
    if (open != null && open.path == oldPath) {
      _openSource = GeneratedFile(
        path: newPath,
        content: project.sourceOverrides[newPath] ?? open.content,
      );
      _codeEpoch++;
    }

    _persist();
    notifyListeners();
    return null;
  }

  void _applyProjectUpdate(Project target, Project source) {
    target
      ..name = source.name
      ..package = source.package
      ..mainClass = source.mainClass
      ..description = source.description
      ..ownerId = source.ownerId
      ..ownerEmail = source.ownerEmail
      ..revision = source.revision
      ..shared = source.shared
      ..buildTool = source.buildTool
      ..icon = source.icon
      ..appIconBase64 = source.appIconBase64
      ..aiModel = source.aiModel
      ..aiAccessMode = source.aiAccessMode
      ..aiProjectIndex = source.aiProjectIndex
      ..aiProjectIndexAt = source.aiProjectIndexAt
      ..emptyStateIcon = source.emptyStateIcon
      ..emptyStateTitle = source.emptyStateTitle
      ..emptyStateBackground = source.emptyStateBackground
      ..emptyStateForeground = source.emptyStateForeground
      ..emptyStateAiChatOpen = source.emptyStateAiChatOpen
      ..aiHiddenDefaultsSeeded = source.aiHiddenDefaultsSeeded
      ..updatedAt = source.updatedAt;
    target.aiCustomModels
      ..clear()
      ..addAll(source.aiCustomModels);
    target.aiHiddenModels
      ..clear()
      ..addAll(source.aiHiddenModels);
    target.emptyStateCustomIcons
      ..clear()
      ..addAll(source.emptyStateCustomIcons);
    target.replaceMembers(source.members);
    target.scenes
      ..clear()
      ..addAll(source.scenes);
    target.sourceOverrides
      ..clear()
      ..addAll(source.sourceOverrides);
  }

  /// Transfers project ownership to another participant. Only the current
  /// owner may do this, and the new owner must already take part in the
  /// project.
  Future<bool> transferProjectOwnership(
    Project project,
    String newOwnerEmail,
  ) async {
    final currentUser = _userEmail;
    if (currentUser == null || project.ownerEmail?.toLowerCase() != currentUser.toLowerCase()) {
      return false;
    }

    final newOwner = newOwnerEmail.trim();
    if (newOwner.isEmpty || newOwner.toLowerCase() == currentUser.toLowerCase()) {
      return false;
    }

    final token = _token;
    final newOwnerAccount = _accounts.cast<Account?>().firstWhere(
      (a) => a!.email.toLowerCase() == newOwner.toLowerCase(),
      orElse: () => null,
    );

    if (token != null) {
      final result = await _api.transferProjectOwnership(
        token,
        project.id,
        newOwner,
        userId: newOwnerAccount?.id,
      );
      if (result.isOk && result.value != null) {
        final updated = result.value!;
        _applyProjectUpdate(project, updated);
        _persist();
        notifyListeners();
        return true;
      }
      // If project is not on server (local-only/ghost), fall back to local transfer.
      final msg = (result.message ?? '').toLowerCase();
      final notOnServer = msg.contains('project not found');
      if (!notOnServer) {
        collaborationNotice = result.message ?? 'Failed to transfer ownership.';
        notifyListeners();
        return false;
      }
      // fall through to local fallback
    }

    // Local-only fallback.
    project.ownerId = (newOwnerAccount?.id.isNotEmpty ?? false) ? newOwnerAccount!.id : project.ownerId;
    project.ownerEmail = newOwner;
    project.members.removeWhere((m) => m.email.toLowerCase() == newOwner.toLowerCase());
    if (!project.members.any((m) => m.email.toLowerCase() == currentUser.toLowerCase())) {
      project.members.add(ProjectMember(email: currentUser, role: 'editor'));
    }
    _persist();
    notifyListeners();
    return true;
  }

  bool duplicateProject(Project project) {
    final base = '${project.name} copy';
    var name = base;
    var i = 2;
    while (_projectNameTaken(name, ownerId: project.ownerId)) {
      name = '$base $i';
      i++;
    }
    final copy = project.copy()
      ..id = _newId()
      ..name = name
      ..updatedAt = DateTime.now();
    final idx = _projects.indexOf(project);
    if (idx >= 0) {
      _projects.insert(idx + 1, copy);
    } else {
      _projects.add(copy);
    }
    _persist();
    notifyListeners();
    return true;
  }

  Future<void> deleteProject(Project project) async {
    _flushToScene();
    _projects.remove(project);
    if (identical(_currentProject, project)) {
      _currentProject = null;
      _activeScene = null;
      _onlineParticipants = const <Map<String, dynamic>>[];
      _stopPresence();
    }
    notifyListeners();
    // A published project also lives on the server; remove it there too,
    // otherwise loadSharedProjects brings it back after the next sync.
    final token = _token;
    if (token != null && project.shared && project.id.isNotEmpty) {
      try {
        await _api.deleteSharedProject(token, project.id);
      } catch (_) {}
    }
    await _persist();
  }

  /// Builds an archive for backend compilation/check, optionally applying an
  /// in-memory edit [path]->[content] (e.g. the current unsaved buffer).
  Uint8List buildCheckArchive(Project project, {String? path, String? content}) {
    final copy = project.copy();
    if (path != null && content != null) {
      final pkgDir = JavaGenerator.packageDir(copy);
      final prefix = 'src/main/resources/$pkgDir/';
      if (path.startsWith(prefix) && path.endsWith('.fxml')) {
        final name = path.substring(prefix.length, path.length - 5);
        final idx = copy.scenes.indexWhere((s) => s.name == name);
        if (idx >= 0) {
          final s = copy.scenes[idx];
          copy.scenes[idx] = SceneFile(
            name: s.name,
            fxml: content,
            controllerClass: s.controllerClass,
          );
        } else {
          copy.sourceOverrides[path] = content;
        }
      } else {
        copy.sourceOverrides[path] = content;
      }
    }
    return _exporter.build(
      copy,
      const ExportOptions(
        format: ExportArchiveFormat.zip,
        includeJavaSources: true,
        buildTool: BuildTool.maven,
      ),
    );
  }

  Future<List<BuildDiagnostic>> runBackendCheck({String? path, String? content}) async {
    final project = _currentProject;
    if (project == null) return const <BuildDiagnostic>[];
    final archive = buildCheckArchive(project, path: path, content: content);
    final client = buildClient ?? BuildClient();
    return await client.check(archive);
  }

  Future<BuildTestResult> runBackendTest({String? path, String? content}) async {
    final project = _currentProject;
    if (project == null) {
      throw BuildException('No project open');
    }
    final archive = buildCheckArchive(project, path: path, content: content);
    final client = buildClient ?? BuildClient();
    return await client.runTest(archive, file: path ?? codePath);
  }

  Future<List<FileCheckRecord>> getFileCheckHistory(String file) async {
    final project = _currentProject;
    final token = _token;
    if (project == null || token == null || project.id.isEmpty || file.isEmpty) {
      return const <FileCheckRecord>[];
    }
    try {
      final result = await _api.getFileCheckHistory(token, project.id, file: file);
      if (!result.isOk || result.value == null) return const <FileCheckRecord>[];
      return result.value!;
    } catch (_) {
      return const <FileCheckRecord>[];
    }
  }

  Future<void> recordFileCheck({
    required String file,
    required List<BuildDiagnostic> diagnostics,
    String? contentHash,
    String? content,
  }) async {
    final project = _currentProject;
    final token = _token;
    if (project == null || token == null || project.id.isEmpty || file.isEmpty) {
      return;
    }
    bool matchesPath(String diagFile, String currentPath) {
      String norm(String s) => s.replaceAll('\\', '/');
      final df = norm(diagFile);
      final cp = norm(currentPath);
      if (df == cp) return true;
      if (df.endsWith('/$cp') || cp.endsWith('/$df')) return true;
      if (df.endsWith(cp) && (df.length == cp.length || df[df.length - cp.length - 1] == '/')) return true;
      if (cp.endsWith(df) && (cp.length == df.length || cp[cp.length - df.length - 1] == '/')) return true;
      final dfBase = df.split('/').last;
      final cpBase = cp.split('/').last;
      if (dfBase == cpBase && (df == cpBase || cp == dfBase)) return true;
      return false;
    }
    final fileDiagnostics = diagnostics
        .where((d) => matchesPath(d.file, file))
        .map((d) => FileCheckDiagnostic(
              file: d.file,
              line: d.line,
              column: d.column,
              kind: d.kind,
              message: d.message,
            ))
        .toList();
    try {
      await _api.recordFileCheck(
        token,
        project.id,
        file: file,
        diagnostics: fileDiagnostics,
        contentHash: contentHash,
        content: content,
      );
    } catch (_) {
      // Best effort: keep local in-session history even if persistence fails.
    }
  }

  /// Packs the project into an archive and saves it. Returns false when the save
  /// was cancelled or failed.
  Future<bool> exportProject(Project project, ExportOptions options) {
    final bytes = _exporter.build(project, options);
    return _fileService.saveBytes(
      bytes,
      _exporter.fileName(project, options.format),
      dialogTitle: 'Export project',
      allowedExtensions: <String>[options.format.extension],
      mimeType: options.format.mimeType,
    );
  }

  /// Downloads a full IDE-ready project source archive.
  Future<bool> downloadProjectSources(Project project) async {
    final buildTool = project.buildTool == 'gradle' ? BuildTool.gradle : BuildTool.maven;
    final options = ExportOptions(
      format: ExportArchiveFormat.zip,
      includeJavaSources: true,
      buildTool: buildTool,
    );
    final bytes = _exporter.build(project, options);
    return _fileService.saveBytes(
      bytes,
      _exporter.fileName(project, options.format),
      dialogTitle: 'Download project sources',
      allowedExtensions: const <String>['zip'],
      mimeType: 'application/zip',
    );
  }

  /// Compiles the project on the build service and stores the artifact locally.
  /// [bundle] returns the self-contained archive instead of a bare JAR.
  ///
  /// A build is a release: the state of the project is fixed as a version and
  /// the result of the compilation is written into the history.
  Future<bool> buildProject(
    Project project, {
    required bool bundle,
    ExportOptions options = const ExportOptions(),
    String releaseNotes = '',
    ExportTargetPlatform? targetPlatform,
    bool release = true,
  }) async {
    // The history of the releases lives on the server, so the project is
    // published before the build. When that is not possible (nobody is signed
    // in, the server is down) the build still runs, only without the history.
    final published = release ? await publishSharedProject(project) : false;
    final version = release && published
        ? await _releaseVersion(project, releaseNotes)
        : null;
    final archive = _exporter.build(project, options);
    final started = DateTime.now();
    try {
      final artifact = await (buildClient ?? BuildClient()).build(
        archive,
        bundle: bundle,
        targetPlatform: targetPlatform?.name,
      );
      final ext = artifact.fileName.contains('.') && bundle ? 'zip' : 'jar';
      final outName = targetPlatform == null
          ? '${project.name}.$ext'
          : '${project.name}-${targetPlatform.name}-kiosk.$ext';
      await _recordBuild(
        project,
        version: version ?? project.revision,
        status: 'ok',
        artifact: artifact.fileName,
        sizeBytes: artifact.bytes.length,
        durationMs: DateTime.now().difference(started).inMilliseconds,
      );
      return await _fileService.saveBytes(
        artifact.bytes,
        outName,
        dialogTitle: 'Build project',
        allowedExtensions: <String>[ext],
        mimeType: bundle ? 'application/zip' : 'application/java-archive',
      );
    } catch (error) {
      await _recordBuild(
        project,
        version: version ?? project.revision,
        status: 'failed',
        log: error.toString(),
        durationMs: DateTime.now().difference(started).inMilliseconds,
      );
      rethrow;
    }
  }

  /// The history of the project: the released versions and the builds.
  ProjectHistory history = ProjectHistory();

  /// Reads the history of the project from the server.
  Future<ProjectHistory> loadHistory(Project project) async {
    final token = _token;
    // The history of another project must not be shown here.
    if (history.projectId != project.id) {
      history = ProjectHistory(projectId: project.id);
    }
    if (token == null) return history;
    final result = await _api.getProjectHistory(token, project.id);
    if (!result.isOk || result.value == null) return history;
    history = result.value!;
    notifyListeners();
    return history;
  }

  Future<bool> deleteProjectPublication(Project project, PublicationRecord publication) async {
    final token = _token;
    if (token == null) return false;
    final result = await _api.deleteProjectPublication(
      token,
      project.id,
      date: publication.date.toUtc().toIso8601String(),
      revision: publication.revision,
    );
    if (!result.isOk || result.value == null) return false;
    if (history.projectId == project.id) {
      history = result.value!;
      notifyListeners();
    }
    return true;
  }

  String? _historyContentForPath(Project project, String path) {
    if (path.isEmpty) return null;
    final open = _openSource;
    if (open != null && open.path == path) return open.content;
    final override = project.sourceOverrides[path];
    if (override != null) return override;
    for (final scene in project.scenes) {
      final fxmlPath = 'src/main/resources/${scene.name}.fxml';
      if (fxmlPath == path || scene.name == path) return scene.fxml;
    }
    return null;
  }

  Future<void> _recordFileChangeHistory(Project project, {bool force = false}) async {
    final token = _token;
    if (token == null || project.id.isEmpty) return;
    final now = DateTime.now();
    if (!force && _lastHistoryAt != null && now.difference(_lastHistoryAt!) < const Duration(seconds: 60)) {
      return;
    }
    final open = _openSource?.path;
    final summary = open != null && open.isNotEmpty
        ? 'Updated file: $open'
        : 'Updated project files';

    final changes = <Map<String, dynamic>>[];
    if (open != null && open.isNotEmpty) {
      final after = _historyContentForPath(project, open) ?? '';
      final before = _historyFileSnapshots[open] ?? '';
      const maxChars = 120000;
      final beforeCapped = before.length > maxChars ? before.substring(before.length - maxChars) : before;
      final afterCapped = after.length > maxChars ? after.substring(after.length - maxChars) : after;
      if (force || beforeCapped != afterCapped) {
        changes.add(<String, dynamic>{
          'path': open,
          'before': beforeCapped,
          'after': afterCapped,
        });
      }
      _historyFileSnapshots[open] = after;
    }

    if (!force && changes.isEmpty && open != null && open.isNotEmpty) {
      _lastHistoryAt = now;
      return;
    }

    final result = await _api.createProjectVersion(
      token,
      project.id,
      summary,
      project.revision,
      scenesCount: project.scenes.length,
      filesCount: project.scenes.length + project.sourceOverrides.length,
      sceneNames: project.scenes.map((scene) => scene.name).toList(),
      changes: changes.isEmpty ? null : changes,
    );
    if (result.isOk && result.value != null) {
      _lastHistoryAt = now;
      if (history.projectId == project.id) {
        history = result.value!;
      }
    }
  }

  /// Fixes the current state of the project as a released version.
  Future<int?> _releaseVersion(Project project, String summary) async {
    final token = _token;
    if (token == null) return null;
    final result = await _api.createProjectVersion(
      token,
      project.id,
      summary,
      project.revision,
      scenesCount: project.scenes.length,
      filesCount: project.scenes.length,
      sceneNames: project.scenes.map((scene) => scene.name).toList(),
    );
    if (!result.isOk || result.value == null) {
      collaborationNotice = result.message ?? 'Could not release the version.';
      notifyListeners();
      return null;
    }
    history = result.value!;
    notifyListeners();
    return project.revision;
  }

  /// Writes the result of a build into the history of the project.
  Future<void> _recordBuild(
    Project project, {
    required int version,
    required String status,
    String log = '',
    String artifact = '',
    int durationMs = 0,
    int sizeBytes = 0,
  }) async {
    final token = _token;
    if (token == null) return;
    final result = await _api.recordProjectBuild(
      token,
      project.id,
      BuildRecord(
        id: 'b${DateTime.now().microsecondsSinceEpoch}',
        version: version,
        date: DateTime.now().toUtc(),
        author: _userEmail ?? '',
        status: status,
        log: log,
        artifact: artifact,
        durationMs: durationMs,
        sizeBytes: sizeBytes,
      ),
    );
    if (result.isOk && result.value != null) {
      history = result.value!;
      notifyListeners();
    }
  }

  /// True when the build service can be reached.
  Future<bool> isBuilderAvailable() async =>
      await (buildClient ?? BuildClient()).isAvailable();

  Future<bool> importProject() async {
    final picked = await _fileService.open();
    if (picked == null) return false;
    try {
      final json = jsonDecode(picked.content) as Map<String, dynamic>;
      final project = Project.fromJson(json);
      if (project.name.isEmpty || project.scenes.isEmpty) return false;
      project.id = _newId();
      project.ownerId = _userId;
      project.ownerEmail = _userEmail;
      var name = project.name;
      var i = 2;
      while (_projectNameTaken(name, ownerId: project.ownerId, excludeProjectId: project.id)) {
        name = '${project.name} $i';
        i++;
      }
      project.name = name;
      _projects.add(project);
      _persist();
      notifyListeners();
      return true;
    } catch (_) {
      return false;
    }
  }

  // ------------------------------------------------------------- node editing

  void setAttribute(FxmlNode node, String name, String? value) {
    beginEdit('attr:${identityHashCode(node)}:$name');
    if (value == null || value.isEmpty) {
      node.attributes.remove(name);
    } else {
      node.attributes[name] = value;
    }
    onModelChanged();
  }

  void removeAttribute(FxmlNode node, String name) {
    beginEdit('attr:${identityHashCode(node)}:$name');
    node.attributes.remove(name);
    onModelChanged();
  }

  /// Ensures `owner.properties[propertyTag]` contains a child of type
  /// [valueTag] and returns it, then sets one of its attributes.
  FxmlNode ensurePropertyChild(
    FxmlNode owner,
    String propertyTag,
    String valueTag,
  ) {
    final property = owner.properties.putIfAbsent(
      propertyTag,
      () => FxmlNode(propertyTag, isProperty: true),
    );
    if (property.children.isEmpty) {
      property.addChild(FxmlNode(valueTag));
    }
    return property.children.first;
  }

  void setPropertyAttribute(
    FxmlNode owner,
    String propertyTag,
    String valueTag,
    String attribute,
    String? value,
  ) {
    beginEdit('prop:${identityHashCode(owner)}:$propertyTag:$attribute');
    final child = ensurePropertyChild(owner, propertyTag, valueTag);
    // Property values such as `<Font>` or `<Cursor>` are real JavaFX classes
    // and need their own `<?import?>` — without it the exported scene fails
    // to load with "… is not a valid type".
    final valueImport = FxCatalog.importFor(valueTag);
    if (valueImport != null) {
      _ensureImport(valueImport);
    }
    if (value == null || value.isEmpty) {
      child.attributes.remove(attribute);
    } else {
      child.attributes[attribute] = value;
    }
    if (child.attributes.isEmpty) {
      owner.properties.remove(propertyTag);
    }
    onModelChanged();
  }

  void addComponent(FxComponent component, {FxmlNode? parent}) {
    _pushUndo();
    final target = parent ?? _resolveTarget();
    _ensureImport(component.importStatement);
    final node = FxmlNode(component.name)
      ..attributes.addAll(component.defaults);
    _insertChild(target, node);
    _placeNode(target, node);
    _selected = node;
    _endEditChain();
    onModelChanged();
  }

  FxmlNode _resolveTarget() {
    final current = _selected;
    if (current == null) return _document.root;
    if (FxCatalog.isChildrenContainer(current.tag)) return current;
    return current.parent ?? _document.root;
  }

  void _insertChild(FxmlNode parent, FxmlNode child) {
    switch (parent.tag) {
      case 'ScrollPane':
      case 'TitledPane':
        parent.properties['content'] = FxmlNode('content', isProperty: true)
          ..addChild(child);
        break;
      case 'BorderPane':
        parent.properties['center'] = FxmlNode('center', isProperty: true)
          ..addChild(child);
        break;
      case 'TabPane':
        final tab = FxmlNode('Tab')..attributes['text'] = 'Tab';
        tab.addChild(child);
        final tabs = parent.properties.putIfAbsent(
          'tabs',
          () => FxmlNode('tabs', isProperty: true),
        );
        tabs.addChild(tab);
        break;
      default:
        parent.addChild(child);
    }
  }

  void _placeNode(FxmlNode parent, FxmlNode node) {
    const offset = 24.0;
    final index = parent.children.length;
    final cascade = offset + (index % 6) * offset * 0.4;
    if (parent.tag == 'AnchorPane') {
      node.attributes['AnchorPane.leftAnchor'] = cascade.toStringAsFixed(1);
      node.attributes['AnchorPane.topAnchor'] = cascade.toStringAsFixed(1);
    } else if (const {'Pane', 'Region', 'Group'}.contains(parent.tag)) {
      node.attributes['layoutX'] = cascade.toStringAsFixed(1);
      node.attributes['layoutY'] = cascade.toStringAsFixed(1);
    }
  }

  void _ensureImport(String importStatement) {
    if (!_document.imports.contains(importStatement)) {
      _document.imports.add(importStatement);
    }
  }

  void deleteSelected() {
    final node = _selected;
    if (node == null) return;
    _pushUndo();
    if (!_removeFromTree(node)) {
      _undoStack.removeLast();
      return;
    }
    _cleanupEmptyProperties();
    _selected = node.parent;
    _endEditChain();
    onModelChanged();
  }

  /// Removes property elements (e.g. `content`, `center`) that no longer hold
  /// any value, so the serialized FXML stays clean.
  void _cleanupEmptyProperties() {
    for (final node in _document.allNodes.toList()) {
      node.properties.removeWhere(
        (_, property) =>
            property.children.isEmpty &&
            property.attributes.isEmpty &&
            property.text == null,
      );
    }
  }

  bool _removeFromTree(FxmlNode node) {
    final parent = node.parent;
    if (parent != null && parent.removeChild(node)) return true;
    for (final entry in _document.allNodes.toList()) {
      for (final property in entry.properties.entries) {
        if (property.value.children.contains(node)) {
          property.value.removeChild(node);
          return true;
        }
        if (identical(property.value, node)) {
          entry.properties.remove(property.key);
          return true;
        }
      }
    }
    if (identical(_document.root, node)) return false;
    return false;
  }

  void duplicateSelected() {
    final node = _selected;
    if (node == null || node.parent == null) return;
    _pushUndo();
    final copy = node.deepCopy();
    final parent = node.parent!;
    final index = parent.children.indexOf(node);
    parent.addChild(copy, at: index + 1);
    final geometry = NodeGeometryOffset(copy);
    geometry.offsetBy(16);
    _selected = copy;
    _endEditChain();
    onModelChanged();
  }

  void reorderSelected(int delta) {
    final node = _selected;
    final parent = node?.parent;
    if (node == null || parent == null) return;
    final index = parent.children.indexOf(node);
    final target = index + delta;
    if (index < 0 || target < 0 || target >= parent.children.length) return;
    _pushUndo();
    parent.children.removeAt(index);
    parent.children.insert(target, node);
    onModelChanged();
  }

  void moveSelected(int direction, double step) {
    final node = _selected;
    if (node == null) return;
    _pushUndo();
    NodeGeometryOffset(node).move(direction, step);
    onModelChanged();
  }
}

/// Small helper to nudge nodes (used by duplicate and arrow-key movement).
class NodeGeometryOffset {
  NodeGeometryOffset(this.node);
  final FxmlNode node;

  double _attr(String name) =>
      double.tryParse(node.attributes[name] ?? '') ?? 0;

  void move(int direction, double step) {
    // direction: 0=up, 1=down, 2=left, 3=right
    _applyOffset(
      dx: direction == 2 ? -step : (direction == 3 ? step : 0),
      dy: direction == 0 ? -step : (direction == 1 ? step : 0),
    );
  }

  void offsetBy(double delta) => _applyOffset(dx: delta, dy: delta);

  void _applyOffset({required double dx, required double dy}) {
    if (node.parent?.tag == 'AnchorPane') {
      node.attributes['AnchorPane.leftAnchor'] =
          (_attr('AnchorPane.leftAnchor') + dx).toStringAsFixed(1);
      node.attributes['AnchorPane.topAnchor'] =
          (_attr('AnchorPane.topAnchor') + dy).toStringAsFixed(1);
      return;
    }
    node.attributes['layoutX'] = (_attr('layoutX') + dx).toStringAsFixed(1);
    node.attributes['layoutY'] = (_attr('layoutY') + dy).toStringAsFixed(1);
  }
}

/// A ready-to-use demonstration document.
const String exampleFxml = '''<?xml version="1.0" encoding="UTF-8"?>
<?import javafx.scene.control.*?>
<?import javafx.scene.layout.*?>
<?import javafx.scene.text.Font?>
<?import javafx.scene.Cursor?>
<AnchorPane xmlns="http://javafx.com/javafx/17.0.2" xmlns:fx="http://javafx.com/fxml/1" prefWidth="800.0" prefHeight="600.0">
    <Label text="Login" AnchorPane.leftAnchor="60.0" AnchorPane.topAnchor="50.0">
        <font>
            <Font size="24.0"/>
        </font>
    </Label>
    <Label text="Username" AnchorPane.leftAnchor="60.0" AnchorPane.topAnchor="120.0"/>
    <TextField promptText="Enter username" prefWidth="240.0" AnchorPane.leftAnchor="60.0" AnchorPane.topAnchor="150.0"/>
    <Label text="Password" AnchorPane.leftAnchor="60.0" AnchorPane.topAnchor="200.0"/>
    <PasswordField promptText="Enter password" prefWidth="240.0" AnchorPane.leftAnchor="60.0" AnchorPane.topAnchor="230.0"/>
    <CheckBox text="Remember me" AnchorPane.leftAnchor="60.0" AnchorPane.topAnchor="280.0"/>
    <Button text="Sign in" AnchorPane.leftAnchor="60.0" AnchorPane.topAnchor="320.0">
        <cursor>
            <Cursor fx:constant="HAND"/>
        </cursor>
    </Button>
    <Button text="Cancel" AnchorPane.leftAnchor="160.0" AnchorPane.topAnchor="320.0"/>
</AnchorPane>
''';

/// An empty AnchorPane used as the starting point for new project scenes.
const String _emptySceneFxml = '''<?xml version="1.0" encoding="UTF-8"?>
<?import javafx.scene.control.*?>
<?import javafx.scene.layout.*?>
<AnchorPane xmlns="http://javafx.com/javafx/17.0.2" xmlns:fx="http://javafx.com/fxml/1" prefWidth="800.0" prefHeight="600.0">
</AnchorPane>
''';


enum AiChatRole { user, assistant }

class AiChatMessage {
  AiChatMessage({
    required this.role,
    required String content,
    required this.timestamp,
    this.images = const <String>[],
    List<String>? versions,
    this.activeVersion = 0,
  }) : versions = List<String>.from(versions ?? <String>[content]) {
    if (this.versions.isEmpty) {
      this.versions = <String>[content];
    }
    if (this.activeVersion < 0 || this.activeVersion >= this.versions.length) {
      this.activeVersion = this.versions.length - 1;
    }
    _content = this.versions[this.activeVersion];
  }

  final AiChatRole role;
  String _content = '';
  String get content => _content;
  set content(String value) {
    _content = value;
    if (versions.isEmpty) {
      versions = <String>[value];
      activeVersion = 0;
      return;
    }
    if (activeVersion < 0 || activeVersion >= versions.length) {
      activeVersion = versions.length - 1;
    }
    versions[activeVersion] = value;
  }

  final DateTime timestamp;
  final List<String> images; // base64-encoded image payloads (no data: prefix)

  /// Alternative versions of this message (edited prompts / regenerated answers).
  List<String> versions;
  int activeVersion;

  bool get hasVersions => versions.length > 1;

  void selectVersion(int index) {
    if (index < 0 || index >= versions.length) return;
    activeVersion = index;
    _content = versions[index];
  }

  void addVersion(String value, {bool select = true}) {
    versions.add(value);
    if (select) {
      activeVersion = versions.length - 1;
      _content = value;
    }
  }
}

class AiChatSession {
  AiChatSession({required this.id, required this.title, required this.messages});
  final String id;
  String title;
  final List<AiChatMessage> messages;
}


class AiModelConfig {
  const AiModelConfig({required this.name, this.baseUrl, this.apiKey});
  final String name;
  final String? baseUrl;
  final String? apiKey;
}


/// One rule that hides an editor section automatically.
///
/// [section] is one of [EditorController.projectSettingsSectionIds] and [when]
/// is one of [EditorController.sectionHideConditions].
class SectionHideRule {
  const SectionHideRule({
    required this.id,
    required this.section,
    required this.when,
    this.enabled = true,
  });

  final String id;
  final String section;
  final String when;
  final bool enabled;

  SectionHideRule copyWith({String? section, String? when, bool? enabled}) {
    return SectionHideRule(
      id: id,
      section: section ?? this.section,
      when: when ?? this.when,
      enabled: enabled ?? this.enabled,
    );
  }

  Map<String, dynamic> toJson() => <String, dynamic>{
        'id': id,
        'section': section,
        'when': when,
        'enabled': enabled,
      };

  static SectionHideRule? fromJson(Object? raw) {
    if (raw is! Map) return null;
    final id = raw['id']?.toString();
    final section = raw['section']?.toString();
    final when = raw['when']?.toString();
    if (id == null || id.isEmpty || section == null || when == null) {
      return null;
    }
    return SectionHideRule(
      id: id,
      section: section,
      when: when,
      enabled: raw['enabled'] != false,
    );
  }
}
