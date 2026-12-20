class SceneFile {
  SceneFile({required this.name, required this.fxml, this.controllerClass});

  String name;
  String fxml;
  String? controllerClass;

  Map<String, dynamic> toJson() => {
        'name': name,
        'fxml': fxml,
        if (controllerClass != null && controllerClass!.isNotEmpty)
          'controller': controllerClass,
      };

  factory SceneFile.fromJson(Map<String, dynamic> json) => SceneFile(
        name: json['name'] as String,
        fxml: json['fxml'] as String,
        controllerClass: json['controller'] as String?,
      );

  SceneFile copy() => SceneFile(
        name: name,
        fxml: fxml,
        controllerClass: controllerClass,
      );
}

/// A person who takes part in a shared project.
class ProjectMember {
  ProjectMember({required this.email, this.role = 'editor', this.name = ''});

  /// Login of the participant.
  final String email;

  /// `editor` may change the project, `viewer` may only read it.
  String role;

  /// Display name/tag set by the project owner.
  String name;

  bool get canEdit => role == 'editor';

  Map<String, dynamic> toJson() => {
        'email': email,
        'role': role,
        if (name.trim().isNotEmpty) 'name': name.trim(),
      };

  factory ProjectMember.fromJson(Map<String, dynamic> json) => ProjectMember(
        email: json['email'] as String? ?? '',
        role: json['role'] as String? ?? 'editor',
        name: (json['name'] as String?)?.trim() ?? '',
      );
}

class Project {
  Project({
    required this.id,
    required this.name,
    required this.package,
    required this.mainClass,
    this.description = '',
    this.ownerId,
    this.ownerEmail,
    this.revision = 0,
    this.shared = false,
    this.buildTool = 'maven',
    this.icon,
    this.appIconBase64,
    this.aiModel,
    this.aiAccessMode,
    this.aiProjectIndex,
    this.aiProjectIndexAt,
    this.emptyStateIcon,
    this.emptyStateTitle,
    this.emptyStateBackground,
    this.emptyStateForeground,
    this.emptyStateAiChatOpen = false,
    List<String>? emptyStateCustomIcons,
    List<String>? appliedAiCodeBlocks,
    this.updatedAt,
    List<Map<String, dynamic>>? aiCustomModels,
    List<String>? aiHiddenModels,
    this.aiHiddenDefaultsSeeded = false,
    List<SceneFile>? scenes,
    Map<String, String>? sourceOverrides,
    List<ProjectMember>? members,
  })  : aiCustomModels = aiCustomModels ?? <Map<String, dynamic>>[],
        aiHiddenModels = aiHiddenModels ?? <String>[],
        emptyStateCustomIcons = emptyStateCustomIcons ?? <String>[],
        appliedAiCodeBlocks =
            appliedAiCodeBlocks ?? <String>[],
        scenes = scenes ?? [],
        sourceOverrides = sourceOverrides ?? <String, String>{},
        members = members ?? <ProjectMember>[];

  String id;
  String name;
  String package;
  String mainClass;
  String description;

  /// Identifier of the account the project belongs to. Null for projects that
  /// were created before the owner was known (guest work).
  String? ownerId;

  /// Login of the owner, shown in the project card and in its settings.
  String? ownerEmail;

  /// Revision of the shared copy; it grows with every save and tells the
  /// participants that somebody else has changed the project.
  int revision;

  /// True when the project is shared with other people.
  bool shared;

  /// Active build system for the project: 'maven' or 'gradle'.
  String buildTool;

  /// Icon key for the project card. Null/empty means default folder icon.
  String? icon;

  /// Optional application icon (PNG, base64). Used for exported/built app icon.
  String? appIconBase64;

  /// Selected AI model id for this project.
  String? aiModel;

  /// How the AI chat may change project documents: 'confirm' (apply only after
  /// the user confirms) or 'full' (apply without asking).
  String? aiAccessMode;

  /// Indexed project text for AI chat (file tree + key file contents).
  String? aiProjectIndex;

  /// When [aiProjectIndex] was last built.
  DateTime? aiProjectIndexAt;

  /// Custom icon key for the empty editor area (no file selected).
  String? emptyStateIcon;

  /// Custom hint text for the empty editor area. Null keeps the default text.
  String? emptyStateTitle;

  /// Background color (`#RRGGBB`) of the empty editor area.
  String? emptyStateBackground;

  /// Text and icon color (`#RRGGBB`) of the empty editor area.
  String? emptyStateForeground;

  /// When true the AI chat is shown right away in the empty editor area;
  /// otherwise only the button that opens it is shown.
  bool emptyStateAiChatOpen;

  /// Custom icons created in the icon studio for the empty editor area.
  /// Stored as data URLs and kept even when another icon is selected.
  final List<String> emptyStateCustomIcons;

  /// AI code blocks from chat messages that were applied to the project.
  /// Kept so the "Applied" state survives reloads.
  final List<String> appliedAiCodeBlocks;

  /// Last update timestamp (from server/local save).
  DateTime? updatedAt;

  /// Project-scoped custom AI models.
  final List<Map<String, dynamic>> aiCustomModels;

  /// Project-scoped hidden/ignored AI model ids.
  final List<String> aiHiddenModels;

  /// Whether default hidden AI models were seeded for this project.
  bool aiHiddenDefaultsSeeded;

  /// People who take part in the project.
  final List<ProjectMember> members;

  /// True when the project is worked on by more than one person.
  bool get collaborative => members.isNotEmpty;

  /// Participants besides the owner.
  List<ProjectMember> get participants =>
      members.where((m) => m.email != ownerEmail).toList();

  /// Replaces the list of participants.
  void replaceMembers(Iterable<ProjectMember> value) {
    members
      ..clear()
      ..addAll(value);
  }

  /// Keeps build-system files consistent with [buildTool] by removing build
  /// files that belong to the opposite tool from [sourceOverrides]. This
  /// prevents stale files (e.g. both `pom.xml` and `build.gradle`) from
  /// lingering across saves/reloads or remote sync.
  void sanitizeBuildSystem() {
    if (buildTool != 'maven' && buildTool != 'gradle') {
      buildTool = 'maven';
    }
    if (buildTool == 'gradle') {
      sourceOverrides.remove('pom.xml');
    } else {
      sourceOverrides.remove('build.gradle');
      sourceOverrides.remove('settings.gradle');
    }
  }

  final List<SceneFile> scenes;

  /// Hand-edited copies of generated Java sources, keyed by file path. When a
  /// path is present its content replaces the auto-generated source.
  final Map<String, String> sourceOverrides;

  /// True when the project belongs to the account [userId].
  bool belongsTo(String? userId) =>
      userId != null && ownerId != null && ownerId == userId;

  /// Assigns the owner of the project. Projects of a different account are
  /// never re-assigned, so nobody can take them over by accident.
  void assignOwner(String? userId, String? email) {
    if (userId == null || userId.isEmpty) return;
    if (ownerId != null && ownerId != userId) return;
    ownerId = userId;
    if (email != null && email.isNotEmpty) ownerEmail = email;
  }

  SceneFile? get mainScene {
    if (scenes.isEmpty) return null;
    for (final s in scenes) {
      if (s.name.toLowerCase() == 'main') return s;
    }
    return scenes.first;
  }

  Map<String, dynamic> toJson() => {
        'id': id,
        'name': name,
        'package': package,
        'mainClass': mainClass,
        'description': description,
        if (ownerId != null) 'ownerId': ownerId,
        if (ownerEmail != null) 'ownerEmail': ownerEmail,
        if (revision > 0) 'revision': revision,
        if (shared) 'shared': true,
        'buildTool': buildTool,
        if (icon != null && icon!.trim().isNotEmpty) 'icon': icon,
        if (appIconBase64 != null && appIconBase64!.trim().isNotEmpty)
          'appIconBase64': appIconBase64,
        if (aiModel != null && aiModel!.trim().isNotEmpty) 'aiModel': aiModel,
        if (aiAccessMode != null && aiAccessMode!.trim().isNotEmpty)
          'aiAccessMode': aiAccessMode,
        if (aiProjectIndex != null && aiProjectIndex!.trim().isNotEmpty)
          'aiProjectIndex': aiProjectIndex,
        if (aiProjectIndexAt != null)
          'aiProjectIndexAt': aiProjectIndexAt!.toIso8601String(),
        // Always sent so resetting the empty-state styling also clears the
        // values stored on the server.
        'emptyStateIcon': emptyStateIcon,
        'emptyStateTitle': emptyStateTitle,
        'emptyStateBackground': emptyStateBackground,
        'emptyStateForeground': emptyStateForeground,
        'emptyStateAiChatOpen': emptyStateAiChatOpen,
        'emptyStateCustomIcons': emptyStateCustomIcons,
        'appliedAiCodeBlocks': appliedAiCodeBlocks,
        if (updatedAt != null) 'updatedAt': updatedAt!.toIso8601String(),
        if (aiCustomModels.isNotEmpty) 'aiCustomModels': aiCustomModels,
        if (aiHiddenModels.isNotEmpty) 'aiHiddenModels': aiHiddenModels,
        if (aiHiddenDefaultsSeeded) 'aiHiddenDefaultsSeeded': true,
        if (members.isNotEmpty)
          'members': [for (final m in members) m.toJson()],
        'scenes': scenes.map((s) => s.toJson()).toList(),
        if (sourceOverrides.isNotEmpty) 'sources': sourceOverrides,
      };

  factory Project.fromJson(Map<String, dynamic> json) {
    final project = Project(
      id: json['id'] as String,
      name: json['name'] as String,
      package: (json['package'] as String?) ?? '',
      mainClass: (json['mainClass'] as String?) ?? 'MainApp',
      description: (json['description'] as String?) ?? '',
      ownerId: json['ownerId'] as String?,
      ownerEmail: json['ownerEmail'] as String?,
      revision: (json['revision'] as num?)?.toInt() ?? 0,
      shared: json['shared'] as bool? ?? false,
      buildTool: (json['buildTool'] as String?) ?? 'maven',
      icon: (json['icon'] as String?)?.trim(),
      appIconBase64: (json['appIconBase64'] as String?)?.trim(),
      aiModel: (json['aiModel'] as String?)?.trim(),
      aiAccessMode: (json['aiAccessMode'] as String?)?.trim(),
      aiProjectIndex: json['aiProjectIndex'] as String?,
      aiProjectIndexAt: json['aiProjectIndexAt'] != null
          ? DateTime.tryParse(json['aiProjectIndexAt'].toString())
          : null,
      emptyStateIcon: (json['emptyStateIcon'] as String?)?.trim(),
      emptyStateTitle: (json['emptyStateTitle'] as String?)?.trim(),
      emptyStateBackground: (json['emptyStateBackground'] as String?)?.trim(),
      emptyStateForeground: (json['emptyStateForeground'] as String?)?.trim(),
      emptyStateAiChatOpen: json['emptyStateAiChatOpen'] == true,
      emptyStateCustomIcons: [
        for (final icon in (json['emptyStateCustomIcons'] as List? ?? []))
          if (icon.toString().trim().isNotEmpty) icon.toString().trim(),
      ],
      appliedAiCodeBlocks: [
        for (final code in (json['appliedAiCodeBlocks'] as List? ?? []))
          if (code.toString().trim().isNotEmpty) code.toString().trim(),
      ],
      updatedAt: json['updatedAt'] != null
          ? DateTime.tryParse(json['updatedAt'].toString())
          : null,
      aiCustomModels: [
        for (final m in (json['aiCustomModels'] as List? ?? []))
          if (m is Map) Map<String, dynamic>.from(m),
      ],
      aiHiddenModels: [
        for (final m in (json['aiHiddenModels'] as List? ?? []))
          if (m.toString().trim().isNotEmpty) m.toString().trim(),
      ],
      aiHiddenDefaultsSeeded: json['aiHiddenDefaultsSeeded'] as bool? ?? false,
      members: [
        for (final m in (json['members'] as List? ?? []))
          ProjectMember.fromJson(m as Map<String, dynamic>),
      ],
      scenes: [
        for (final s in (json['scenes'] as List? ?? []))
          SceneFile.fromJson(s as Map<String, dynamic>),
      ],
      sourceOverrides: {
        for (final e in (json['sources'] as Map? ?? {}).entries)
          e.key as String: e.value as String,
      },
    );
    project.sanitizeBuildSystem();
    return project;
  }

  Project copy() => Project(
        id: id,
        name: name,
        package: package,
        mainClass: mainClass,
        description: description,
        ownerId: ownerId,
        ownerEmail: ownerEmail,
        revision: revision,
        shared: shared,
        buildTool: buildTool,
        icon: icon,
        aiModel: aiModel,
        aiAccessMode: aiAccessMode,
        aiProjectIndex: aiProjectIndex,
        aiProjectIndexAt: aiProjectIndexAt,
        emptyStateIcon: emptyStateIcon,
        emptyStateTitle: emptyStateTitle,
        emptyStateBackground: emptyStateBackground,
        emptyStateForeground: emptyStateForeground,
        emptyStateAiChatOpen: emptyStateAiChatOpen,
        emptyStateCustomIcons: List<String>.from(emptyStateCustomIcons),
        appliedAiCodeBlocks: List<String>.from(appliedAiCodeBlocks),
        updatedAt: updatedAt,
        aiCustomModels: [
          for (final m in aiCustomModels) Map<String, dynamic>.from(m),
        ],
        aiHiddenModels: List<String>.from(aiHiddenModels),
        aiHiddenDefaultsSeeded: aiHiddenDefaultsSeeded,
        members: [for (final m in members) ProjectMember(email: m.email, role: m.role)],
        scenes: [for (final s in scenes) s.copy()],
        sourceOverrides: Map<String, String>.from(sourceOverrides),
      );
}

class WorkspaceData {
  WorkspaceData({
    required this.projects,
    this.document,
    this.documentName,
    this.homeIcon,
  });

  final List<Project> projects;

  /// FXML of a document opened outside of any project, so it survives a
  /// reload. Saving writes here instead of downloading a file.
  final String? document;

  /// File name shown for [document], without the extension.
  final String? documentName;

  /// Custom icon for the project home/editor title. Null means default.
  final String? homeIcon;

  Map<String, dynamic> toJson() => {
        'version': 1,
        'projects': projects.map((p) => p.toJson()).toList(),
        if (document != null) 'document': document,
        if (documentName != null) 'documentName': documentName,
        if (homeIcon != null && homeIcon!.trim().isNotEmpty) 'homeIcon': homeIcon,
      };

  factory WorkspaceData.fromJson(Map<String, dynamic> json) => WorkspaceData(
        projects: [
          for (final p in (json['projects'] as List? ?? []))
            Project.fromJson(p as Map<String, dynamic>),
        ],
        document: json['document'] as String?,
        documentName: json['documentName'] as String?,
        homeIcon: (json['homeIcon'] as String?)?.trim(),
      );
}