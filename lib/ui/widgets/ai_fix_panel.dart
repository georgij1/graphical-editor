import 'dart:async';
import 'dart:convert';
import 'dart:typed_data';

import 'package:file_picker/file_picker.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../../ai/ollama_client.dart';
import '../../ai/translation_languages.dart';
import '../../editor/editor_controller.dart';
import '../../l10n/app_localizations.dart';
import '../../project/java_generator.dart';

/// Quick slash commands shown in the chat input when it starts with '/'.
const List<(String, String)> _slashCommandDefs = <(String, String)>[
  ('/help', 'Show help'),
  ('/new', 'Create new chat'),
  ('/clear', 'Clear current chat'),
];

class AiChatPanel extends StatefulWidget {
  AiChatPanel({
    super.key,
    required this.controller,
    required this.onClose,
    this.showHeader = true,
    this.compact = false,
    this.onExpand,
    AiClient? client,
  }) : client = client ?? AiClient();

  final EditorController controller;
  final VoidCallback onClose;

  /// The full-screen host already draws an app bar, so it hides this header to
  /// avoid two stacked title bars.
  final bool showHeader;

  /// Compact mode embeds the chat in a small window: the chat list and the
  /// extra toolbar chips are hidden so the conversation and input fit.
  final bool compact;

  /// Opens the chat in its full-size view. Shown as a button in compact mode.
  final VoidCallback? onExpand;

  final AiClient client;

  @override
  State<AiChatPanel> createState() => _AiChatPanelState();
}

class _AiChatPanelState extends State<AiChatPanel> {
  final TextEditingController _input = TextEditingController();
  final ScrollController _scroll = ScrollController();

  List<String> _remoteModels = const <String>[];
  List<AiModelConfig> _customModels = const <AiModelConfig>[];
  List<String> _hiddenModelIds = const <String>[];
  String? _selectedModelId;
  bool _loadingModels = true;
  bool _busy = false;
  bool _cancelRequested = false;
  String? _error;
  Timer? _timer;
  int _elapsedSeconds = 0;
  final Map<AiChatMessage, Map<String, String>> _translations =
      <AiChatMessage, Map<String, String>>{};
  final Map<AiChatMessage, String> _shownTranslation = <AiChatMessage, String>{};
  final Set<AiChatMessage> _translating = <AiChatMessage>{};
  final Map<AiChatMessage, String> _translationTargets = <AiChatMessage, String>{};
  final Map<AiChatMessage, DateTime> _translationStarted = <AiChatMessage, DateTime>{};
  final Set<AiChatMessage> _translationCancelled = <AiChatMessage>{};
  final Set<String> _appliedCode = <String>{};
  final Set<String> _skippedCode = <String>{};
  final Set<String> _continuedCode = <String>{};
  List<String> _slashSuggestions = const <String>[];
  Timer? _translationTicker;
  List<String> _suggestions = const <String>[];
  bool _suggestionsLoading = false;
  String? _suggestionsProjectId;
  int _suggestionsSeconds = 0;
  Timer? _suggestionTicker;
  bool _suggestionCheckScheduled = false;
  bool _showSuggestions = false;
  String? _lastProjectId;
  int _lastLanguageCount = 0;
  final List<String> _pendingImages = <String>[]; // base64 (no data: prefix)
  final Map<String, Uint8List> _imageBytesCache = <String, Uint8List>{};
  double _chatListWidth = 170;
  String _accessMode = EditorController.aiAccessConfirm;
  String _sendKeyMode = EditorController.aiSendCtrlEnter;
  String _systemPrompt = EditorController.defaultAiSystemPrompt;
  String _autoTranslateMode = EditorController.aiAutoTranslateOff;

  Uint8List _decodeImage(String b64) {
    return _imageBytesCache.putIfAbsent(b64, () => base64Decode(b64));
  }

  void _showImageDialog(Uint8List bytes, BuildContext context) {
    showDialog<void>(
      context: context,
      builder: (ctx) => Dialog(
        clipBehavior: Clip.antiAlias,
        child: Stack(
          children: <Widget>[
            InteractiveViewer(
              minScale: 0.5,
              maxScale: 4,
              child: Image.memory(bytes, fit: BoxFit.contain),
            ),
            Positioned(
              top: 8,
              right: 8,
              child: IconButton.filledTonal(
                onPressed: () => Navigator.of(ctx).pop(),
                icon: const Icon(Icons.close),
                tooltip: context.tr('Close'),
              ),
            ),
          ],
        ),
      ),
    );
  }

  @override
  void initState() {
    super.initState();
    _lastProjectId = widget.controller.currentProject?.id;
    _lastLanguageCount = widget.controller.translationLanguages.length;
    _syncAppliedCodes();
    _input.addListener(_onInputChanged);
    widget.controller.addListener(_onControllerChanged);
    _loadModels();
    _loadAccessMode();
    WidgetsBinding.instance.addPostFrameCallback((_) => _consumePendingPrompt());
    if (widget.compact) {
      // A small embedded chat is useless without a conversation, so make sure
      // one is selected the first time it appears.
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (!mounted) return;
        if (widget.controller.activeAiChat == null) {
          setState(() => widget.controller.createAiChat());
        }
      });
    }
  }

  Future<void> _loadAccessMode() async {
    final mode = await widget.controller.readAiAccessMode();
    final sendMode = await widget.controller.readAiSendKeyMode();
    final systemPrompt = await widget.controller.readAiSystemPrompt();
    final autoTranslate = await widget.controller.readAiAutoTranslateMode();
    if (!mounted) return;
    setState(() {
      _accessMode = mode;
      _sendKeyMode = sendMode;
      _systemPrompt = systemPrompt;
      _autoTranslateMode = autoTranslate;
    });
  }

  void _onControllerChanged() {
    if (!mounted) return;
    _consumePendingPrompt();
    _syncAppliedCodes();
    final pid = widget.controller.currentProject?.id;
    if (pid != _lastProjectId) {
      _lastProjectId = pid;
      _suggestions = const <String>[];
      _suggestionsProjectId = null;
      widget.controller.clearAiProjectIndex();
      _loadModels();
      _loadAccessMode();
    }
    final languageCount = widget.controller.translationLanguages.length;
    if (languageCount != _lastLanguageCount) {
      _lastLanguageCount = languageCount;
      setState(() {});
    }
    final projectMode = widget.controller.currentProject?.aiAccessMode;
    if ((projectMode == EditorController.aiAccessFull ||
            projectMode == EditorController.aiAccessConfirm) &&
        projectMode != _accessMode) {
      setState(() => _accessMode = projectMode!);
    }
    _scheduleSuggestionCheck();
  }

  void _scheduleSuggestionCheck() {
    if (_suggestionCheckScheduled) return;
    _suggestionCheckScheduled = true;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      _suggestionCheckScheduled = false;
      if (mounted) _maybeLoadSuggestions();
    });
  }

  void _consumePendingPrompt() {
    // Prompts are meant for the full chat; the small embedded window must not
    // steal them (it may be listening at the same time as the full panel).
    if (widget.compact) return;
    final prompt = widget.controller.takeAiChatPendingPrompt();
    if (prompt == null || !mounted) return;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted) return;
      _input.text = prompt;
      _input.selection = TextSelection.collapsed(offset: prompt.length);
    });
  }

  @override
  void dispose() {
    widget.controller.removeListener(_onControllerChanged);
    _input.removeListener(_onInputChanged);
    _timer?.cancel();
    _translationTicker?.cancel();
    _suggestionTicker?.cancel();
    _input.dispose();
    _scroll.dispose();
    super.dispose();
  }

  Future<void> _loadModels() async {
    List<String> remote = const <String>[];
    String? loadError;
    try {
      remote = await widget.client.listModels(authToken: widget.controller.authToken);
    } on AiException catch (error) {
      loadError = error.message;
    } catch (error) {
      loadError = error.toString();
    }
    final custom = await widget.controller.readCustomAiModels();
    var hidden = await widget.controller.readHiddenAiModels();
    final seeded = await widget.controller.readAiHiddenDefaultsSeeded();
    if (!seeded) {
      const defaultHidden = <String>['codellama:latest'];
      final merged = <String>{...hidden, ...defaultHidden}.toList();
      hidden = merged;
      await widget.controller.writeHiddenAiModels(hidden);
      await widget.controller.writeAiHiddenDefaultsSeeded(true);
    }
    final saved = await widget.controller.readAiModel();
    if (!mounted) return;
    final allIds = _allModelIds(remote: remote, custom: custom, hidden: hidden, savedId: saved);
    String? selected = saved;
    if (selected == null || (allIds.isNotEmpty && !allIds.contains(selected))) {
      selected = allIds.isNotEmpty ? allIds.first : saved;
    }
    setState(() {
      _remoteModels = remote;
      _customModels = custom;
      _hiddenModelIds = hidden;
      _loadingModels = false;
      _error = loadError != null && allIds.isEmpty ? loadError : _error;
      _selectedModelId = selected;
    });
    if (_selectedModelId != null) {
      await widget.controller.writeAiModel(_selectedModelId!);
    }
    _maybeLoadSuggestions();
  }

  String _modelId({required String name, String? baseUrl}) =>
      EditorController.aiModelSelectionId(name: name, baseUrl: baseUrl);

  List<String> _allModelIds({
    required List<String> remote,
    required List<AiModelConfig> custom,
    List<String> hidden = const <String>[],
    String? savedId,
  }) {
    final hiddenSet = hidden.map((e) => e.trim()).where((e) => e.isNotEmpty).toSet();
    final out = <String>[];
    final seen = <String>{};
    void addId(String? id) {
      final s = (id ?? '').trim();
      if (s.isEmpty || !seen.add(s)) return;
      if (hiddenSet.contains(s)) return;
      out.add(s);
    }
    for (final m in custom) {
      addId(_modelId(name: m.name, baseUrl: m.baseUrl));
    }
    for (final name in remote) {
      addId(_modelId(name: name));
    }
    addId(savedId);
    return out;
  }

  List<String> get _allModelIdsCurrent =>
      _allModelIds(remote: _remoteModels, custom: _customModels, hidden: _hiddenModelIds, savedId: _selectedModelId);

  String _modelLabel(String id) {
    final parsed = EditorController.parseAiModelSelection(id);
    final base = (parsed.baseUrl ?? '').trim();
    if (base.isEmpty) return parsed.name.isEmpty ? id : parsed.name;
    final short = base.replaceFirst(RegExp(r'^https?://'), '');
    return '${parsed.name} ($short)';
  }

  String? _modelBaseUrl(String? id) {
    final parsed = EditorController.parseAiModelSelection(id);
    final b = (parsed.baseUrl ?? '').trim();
    return b.isEmpty ? null : b;
  }

  String? _modelApiKey(String? id) {
    if (id == null) return null;
    for (final m in _customModels) {
      if (_modelId(name: m.name, baseUrl: m.baseUrl) == id) {
        final k = (m.apiKey ?? '').trim();
        return k.isEmpty ? null : k;
      }
    }
    return null;
  }

  String _modelName(String? id) {
    final parsed = EditorController.parseAiModelSelection(id);
    return parsed.name.isEmpty ? (id ?? '') : parsed.name;
  }

  bool _modelSupportsImageAttachments(String? id) {
    final name = _modelName(id).toLowerCase();
    const hints = <String>[
      'llava',
      'vision',
      'moondream',
      'minicpm-v',
      'bakllava',
      'llama3.2-vision',
      'pixtral',
      'qwen2-vl',
      'qwen2.5-vl',
      'qwen-vl',
      'gemma3',
      'cogvlm',
      'internvl',
      'phi-3-vision',
      'phi3-vision',
    ];
    return hints.any(name.contains);
  }

  bool _isCustomModelId(String? id) {
    if (id == null) return false;
    for (final m in _customModels) {
      if (_modelId(name: m.name, baseUrl: m.baseUrl) == id) return true;
    }
    return false;
  }

  Future<void> _removeSelectedCustomModel() async {
    final id = _selectedModelId;
    if (!_isCustomModelId(id)) return;
    final parsed = EditorController.parseAiModelSelection(id);
    await widget.controller.removeCustomAiModel(name: parsed.name, baseUrl: parsed.baseUrl);
    final custom = await widget.controller.readCustomAiModels();
    if (!mounted) return;
    final allIds = _allModelIds(remote: _remoteModels, custom: custom, hidden: _hiddenModelIds, savedId: null);
    String? next;
    if (allIds.isNotEmpty) {
      next = allIds.first;
    }
    setState(() {
      _customModels = custom;
      _selectedModelId = next;
    });
    if (next != null) {
      await widget.controller.writeAiModel(next);
    }
  }

  Future<void> _editSelectedCustomModel() async {
    final id = _selectedModelId;
    if (!_isCustomModelId(id)) return;
    final parsed = EditorController.parseAiModelSelection(id);
    final existing = _customModels.where((m) => _modelId(name: m.name, baseUrl: m.baseUrl) == id).toList();
    final existingKey = existing.isNotEmpty ? (existing.first.apiKey ?? '') : '';
    final nameController = TextEditingController(text: parsed.name);
    final urlController = TextEditingController(text: parsed.baseUrl ?? '');
    final keyController = TextEditingController(text: existingKey);
    final result = await showDialog<({String name, String url, String key})>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: Text(ctx.tr('Edit model')),
        content: SizedBox(
          width: 420,
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: <Widget>[
              TextField(
                controller: nameController,
                autofocus: true,
                decoration: InputDecoration(
                  labelText: ctx.tr('Model name'),
                  border: const OutlineInputBorder(),
                  isDense: true,
                ),
              ),
              const SizedBox(height: 10),
              TextField(
                controller: urlController,
                decoration: InputDecoration(
                  labelText: ctx.tr('Server URL (optional)'),
                  hintText: 'e.g. http://localhost:11434',
                  border: const OutlineInputBorder(),
                  isDense: true,
                ),
              ),
              const SizedBox(height: 8),
              Align(
                alignment: Alignment.centerLeft,
                child: ActionChip(
                  visualDensity: VisualDensity.compact,
                  label: Text(ctx.tr('OpenRouter')),
                  onPressed: () {
                    urlController.text = 'https://openrouter.ai/api/v1';
                    if (nameController.text.trim().isEmpty) {
                      nameController.text = 'openai/gpt-4o-mini';
                    }
                  },
                ),
              ),
              const SizedBox(height: 10),
              TextField(
                controller: keyController,
                obscureText: true,
                decoration: InputDecoration(
                  labelText: ctx.tr('API key (optional)'),
                  hintText: ctx.tr('Leave empty if not required'),
                  border: const OutlineInputBorder(),
                  isDense: true,
                ),
              ),
            ],
          ),
        ),
        actions: <Widget>[
          TextButton(
            onPressed: () => Navigator.of(ctx).pop(),
            child: Text(ctx.tr('Cancel')),
          ),
          FilledButton(
            onPressed: () => Navigator.of(ctx).pop((
              name: nameController.text.trim(),
              url: urlController.text.trim(),
              key: keyController.text.trim(),
            )),
            child: Text(ctx.tr('Save')),
          ),
        ],
      ),
    );
    nameController.dispose();
    urlController.dispose();
    keyController.dispose();
    if (result == null || result.name.trim().isEmpty) return;
    final newBaseUrl = result.url.trim().isEmpty ? null : result.url.trim();
    final newApiKey = result.key.trim().isEmpty ? null : result.key.trim();
    await widget.controller.updateCustomAiModel(
      oldName: parsed.name,
      oldBaseUrl: parsed.baseUrl,
      newName: result.name.trim(),
      newBaseUrl: newBaseUrl,
      newApiKey: newApiKey,
    );
    final custom = await widget.controller.readCustomAiModels();
    if (!mounted) return;
    final newId = _modelId(name: result.name.trim(), baseUrl: newBaseUrl);
    setState(() {
      _customModels = custom;
      _selectedModelId = newId;
    });
    await widget.controller.writeAiModel(newId);
  }

  Future<void> _showManageModelsDialog() async {
    final hidden = Set<String>.from(_hiddenModelIds);
    final custom = List<AiModelConfig>.from(_customModels);
    final remote = List<String>.from(_remoteModels);

    await showDialog<void>(
      context: context,
      builder: (ctx) {
        return StatefulBuilder(
          builder: (ctx, setDialogState) {
            Future<void> saveHidden() async {
              await widget.controller.writeHiddenAiModels(hidden.toList());
            }

            Widget sectionTitle(String text) => Padding(
                  padding: const EdgeInsets.only(top: 8, bottom: 4),
                  child: Text(
                    text,
                    style: TextStyle(
                      fontSize: 12,
                      fontWeight: FontWeight.w600,
                      color: Theme.of(ctx).colorScheme.primary,
                    ),
                  ),
                );

            final remoteIds = <String>[
              for (final name in remote) _modelId(name: name),
            ];
            final customIds = <String>[
              for (final m in custom) _modelId(name: m.name, baseUrl: m.baseUrl),
            ];

            return AlertDialog(
              title: Text(context.tr('Manage models')),
              content: SizedBox(
                width: 520,
                child: ConstrainedBox(
                  constraints: const BoxConstraints(maxHeight: 420),
                  child: SingleChildScrollView(
                    child: Column(
                      mainAxisSize: MainAxisSize.min,
                      crossAxisAlignment: CrossAxisAlignment.stretch,
                      children: <Widget>[
                        if (remoteIds.isNotEmpty) sectionTitle(context.tr('Ollama models')),
                        for (final id in remoteIds)
                          CheckboxListTile(
                            dense: true,
                            contentPadding: EdgeInsets.zero,
                            value: !hidden.contains(id),
                            onChanged: (v) async {
                              setDialogState(() {
                                if (v == true) {
                                  hidden.remove(id);
                                } else {
                                  hidden.add(id);
                                }
                              });
                              await saveHidden();
                            },
                            title: Text(
                              _modelLabel(id),
                              overflow: TextOverflow.ellipsis,
                            ),
                          ),
                        sectionTitle(context.tr('Custom models')),
                        if (customIds.isEmpty)
                          Padding(
                            padding: const EdgeInsets.symmetric(vertical: 4),
                            child: Text(
                              context.tr('No custom models'),
                              style: TextStyle(fontSize: 12, color: Theme.of(ctx).colorScheme.onSurfaceVariant),
                            ),
                          ),
                        for (var i = 0; i < custom.length; i++)
                          ListTile(
                            dense: true,
                            contentPadding: EdgeInsets.zero,
                            title: Text(_modelLabel(customIds[i]), overflow: TextOverflow.ellipsis),
                            trailing: Row(
                              mainAxisSize: MainAxisSize.min,
                              children: <Widget>[
                                IconButton(
                                  tooltip: context.tr('Edit model'),
                                  icon: const Icon(Icons.edit_outlined, size: 18),
                                  onPressed: () async {
                                    final m = custom[i];
                                    final nameController = TextEditingController(text: m.name);
                                    final urlController = TextEditingController(text: m.baseUrl ?? '');
                                    final result = await showDialog<({String name, String url})>(
                                      context: ctx,
                                      builder: (ctx2) => AlertDialog(
                                        title: Text(context.tr('Edit model')),
                                        content: Column(
                                          mainAxisSize: MainAxisSize.min,
                                          children: <Widget>[
                                            TextField(
                                              controller: nameController,
                                              decoration: InputDecoration(labelText: context.tr('Model name')),
                                            ),
                                            const SizedBox(height: 8),
                                            TextField(
                                              controller: urlController,
                                              decoration: InputDecoration(labelText: context.tr('Base URL (optional)')),
                                            ),
                                          ],
                                        ),
                                        actions: <Widget>[
                                          TextButton(onPressed: () => Navigator.of(ctx2).pop(), child: Text(context.tr('Cancel'))),
                                          FilledButton(
                                            onPressed: () => Navigator.of(ctx2).pop((name: nameController.text.trim(), url: urlController.text.trim())),
                                            child: Text(context.tr('Save')),
                                          ),
                                        ],
                                      ),
                                    );
                                    if (result == null || result.name.isEmpty) return;
                                    await widget.controller.updateCustomAiModel(
                                      oldName: m.name,
                                      oldBaseUrl: m.baseUrl,
                                      newName: result.name,
                                      newBaseUrl: result.url.isEmpty ? null : result.url,
                                    );
                                    final updated = await widget.controller.readCustomAiModels();
                                    setDialogState(() {
                                      custom
                                        ..clear()
                                        ..addAll(updated);
                                    });
                                  },
                                ),
                                IconButton(
                                  tooltip: context.tr('Delete model'),
                                  icon: const Icon(Icons.delete_outline, size: 18),
                                  onPressed: () async {
                                    final m = custom[i];
                                    await widget.controller.removeCustomAiModel(name: m.name, baseUrl: m.baseUrl);
                                    final updated = await widget.controller.readCustomAiModels();
                                    setDialogState(() {
                                      custom
                                        ..clear()
                                        ..addAll(updated);
                                    });
                                  },
                                ),
                              ],
                            ),
                          ),
                        const SizedBox(height: 8),
                        Align(
                          alignment: Alignment.centerLeft,
                          child: OutlinedButton.icon(
                            onPressed: () async {
                              final nameController = TextEditingController();
                              final urlController = TextEditingController();
                              final result = await showDialog<({String name, String url})>(
                                context: ctx,
                                builder: (ctx2) => AlertDialog(
                                  title: Text(context.tr('Add model')),
                                  content: Column(
                                    mainAxisSize: MainAxisSize.min,
                                    children: <Widget>[
                                      TextField(
                                        controller: nameController,
                                        decoration: InputDecoration(labelText: context.tr('Model name')),
                                      ),
                                      const SizedBox(height: 8),
                                      TextField(
                                        controller: urlController,
                                        decoration: InputDecoration(labelText: context.tr('Base URL (optional)')),
                                      ),
                                    ],
                                  ),
                                  actions: <Widget>[
                                    TextButton(onPressed: () => Navigator.of(ctx2).pop(), child: Text(context.tr('Cancel'))),
                                    FilledButton(
                                      onPressed: () => Navigator.of(ctx2).pop((name: nameController.text.trim(), url: urlController.text.trim())),
                                      child: Text(context.tr('Add')),
                                    ),
                                  ],
                                ),
                              );
                              if (result == null || result.name.isEmpty) return;
                              await widget.controller.addCustomAiModel(name: result.name, baseUrl: result.url.isEmpty ? null : result.url);
                              final updated = await widget.controller.readCustomAiModels();
                              setDialogState(() {
                                custom
                                  ..clear()
                                  ..addAll(updated);
                              });
                            },
                            icon: const Icon(Icons.add, size: 18),
                            label: Text(context.tr('Add model')),
                          ),
                        ),
                        sectionTitle(context.tr('Ignored models')),
                        if (hidden.isEmpty)
                          Padding(
                            padding: const EdgeInsets.symmetric(vertical: 4),
                            child: Text(
                              context.tr('No ignored models'),
                              style: TextStyle(fontSize: 12, color: Theme.of(ctx).colorScheme.onSurfaceVariant),
                            ),
                          ),
                        for (final id in hidden.toList()..sort())
                          ListTile(
                            dense: true,
                            contentPadding: EdgeInsets.zero,
                            title: Text(_modelLabel(id), overflow: TextOverflow.ellipsis),
                            trailing: IconButton(
                              tooltip: context.tr('Restore'),
                              icon: const Icon(Icons.visibility_outlined, size: 18),
                              onPressed: () async {
                                setDialogState(() {
                                  hidden.remove(id);
                                });
                                await saveHidden();
                              },
                            ),
                          ),
                      ],
                    ),
                  ),
                ),
              ),
              actions: <Widget>[
                FilledButton(
                  onPressed: () => Navigator.of(ctx).pop(),
                  child: Text(context.tr('Done')),
                ),
              ],
            );
          },
        );
      },
    );

    if (!mounted) return;
    await _loadModels();
  }

  Future<void> _addCustomModel() async {
    final nameController = TextEditingController();
    final urlController = TextEditingController();
    final keyController = TextEditingController();
    final result = await showDialog<({String name, String url, String key})>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: Text(ctx.tr('Add model')),
        content: SizedBox(
          width: 420,
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: <Widget>[
              TextField(
                controller: nameController,
                autofocus: true,
                decoration: InputDecoration(
                  labelText: ctx.tr('Model name'),
                  hintText: 'e.g. llama3.1:8b',
                  border: const OutlineInputBorder(),
                  isDense: true,
                ),
              ),
              const SizedBox(height: 10),
              TextField(
                controller: urlController,
                decoration: InputDecoration(
                  labelText: ctx.tr('Server URL (optional)'),
                  hintText: 'e.g. http://localhost:11434',
                  border: const OutlineInputBorder(),
                  isDense: true,
                ),
              ),
              const SizedBox(height: 8),
              Align(
                alignment: Alignment.centerLeft,
                child: ActionChip(
                  visualDensity: VisualDensity.compact,
                  label: Text(ctx.tr('OpenRouter')),
                  onPressed: () {
                    urlController.text = 'https://openrouter.ai/api/v1';
                    if (nameController.text.trim().isEmpty) {
                      nameController.text = 'openai/gpt-4o-mini';
                    }
                  },
                ),
              ),
              const SizedBox(height: 10),
              TextField(
                controller: keyController,
                obscureText: true,
                decoration: InputDecoration(
                  labelText: ctx.tr('API key (optional)'),
                  hintText: ctx.tr('Leave empty if not required'),
                  border: const OutlineInputBorder(),
                  isDense: true,
                ),
              ),
            ],
          ),
        ),
        actions: <Widget>[
          TextButton(
            onPressed: () => Navigator.of(ctx).pop(),
            child: Text(ctx.tr('Cancel')),
          ),
          FilledButton(
            onPressed: () => Navigator.of(ctx).pop((
              name: nameController.text.trim(),
              url: urlController.text.trim(),
              key: keyController.text.trim(),
            )),
            child: Text(ctx.tr('Add')),
          ),
        ],
      ),
    );
    nameController.dispose();
    urlController.dispose();
    keyController.dispose();
    if (result == null || result.name.trim().isEmpty) return;
    final baseUrl = result.url.trim().isEmpty ? null : result.url.trim();
    final apiKey = result.key.trim().isEmpty ? null : result.key.trim();
    await widget.controller.addCustomAiModel(name: result.name.trim(), baseUrl: baseUrl, apiKey: apiKey);
    final custom = await widget.controller.readCustomAiModels();
    if (!mounted) return;
    final id = _modelId(name: result.name.trim(), baseUrl: baseUrl);
    setState(() {
      _customModels = custom;
      _selectedModelId = id;
      _error = null;
    });
    await widget.controller.writeAiModel(id);
  }

  void _scrollToBottom() {
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!_scroll.hasClients) return;
      _scroll.animateTo(
        _scroll.position.maxScrollExtent,
        duration: const Duration(milliseconds: 150),
        curve: Curves.easeOut,
      );
    });
  }

  Future<List<Map<String, dynamic>>> _searchProjectIndex(String query) async {
    final project = widget.controller.currentProject;
    if (project == null || query.trim().isEmpty) return const [];
    if ((widget.controller.aiProjectIndex ?? '').trim().isEmpty) return const [];
    try {
      return await widget.client.searchProjectIndex(
        projectId: project.id,
        query: query,
        limit: 6,
        authToken: widget.controller.authToken,
      );
    } catch (_) {
      return const [];
    }
  }

  String _buildPrompt(
    AiChatSession chat,
    String userText, {
    List<AiChatMessage>? history,
    List<Map<String, dynamic>> indexHits = const <Map<String, dynamic>>[],
  }) {
    final buf = StringBuffer();
    final ctxPath = widget.controller.aiChatContextPath;
    final ctxSource = widget.controller.aiChatContextSource;
    final ctxErrors = widget.controller.aiChatContextErrors;
    if (ctxSource != null && ctxSource.isNotEmpty) {
      buf.writeln('Current file context: ${ctxPath ?? '(unknown)'}');
      if (ctxErrors.isNotEmpty) {
        buf.writeln('Known issues:');
        for (final e in ctxErrors.take(10)) {
          buf.writeln('- $e');
        }
      }
      buf.writeln('```');
      buf.writeln(ctxSource);
      buf.writeln('```');
      buf.writeln();
    }
    buf.writeln('Conversation:');
    for (final m in (history ?? chat.messages)) {
      final role = m.role == AiChatRole.user ? 'User' : 'Assistant';
      buf.writeln('$role:');
      buf.writeln(m.content);
      buf.writeln();
    }
    // The project context goes right before the request: small models lose
    // long context placed at the very beginning of the prompt.
    _writeProjectContext(buf, indexHits);
    buf.writeln('User:');
    buf.writeln(userText);
    buf.writeln();
    buf.writeln('Assistant:');
    return buf.toString();
  }

  void _writeProjectContext(
    StringBuffer buf,
    List<Map<String, dynamic>> indexHits,
  ) {
    if (indexHits.isNotEmpty) {
      buf.writeln('Relevant fragments of the indexed project (use them when answering):');
      for (final hit in indexHits) {
        final path = (hit['path'] ?? '').toString();
        final from = hit['startLine'];
        final to = hit['endLine'];
        buf.writeln('--- $path${from != null ? ' (lines $from-$to)' : ''} ---');
        var text = (hit['text'] ?? '').toString();
        if (text.length > 4000) text = '${text.substring(0, 4000)}\n...';
        buf.writeln(text);
      }
      buf.writeln();
    } else {
      final index = widget.controller.aiProjectIndex;
      if (index != null && index.trim().isNotEmpty) {
        buf.writeln('Indexed project context (use it when answering):');
        buf.writeln(index);
        buf.writeln();
      } else if (_accessMode == EditorController.aiAccessFull) {
        buf.write(_projectOutline());
      }
    }
    final project = widget.controller.currentProject;
    if (project != null) {
      buf.writeln(
        'Project hint: this is a JavaFX project (Java + FXML + CSS), '
        'build tool: ${project.buildTool}. Do not ask which programming '
        'language or framework the project uses.',
      );
      buf.writeln();
    }
  }

  /// File tree and scene sources sent to the assistant when full access is
  /// enabled. Bounded so a huge project cannot blow up the request.
  String _projectOutline() {
    final p = widget.controller.currentProject;
    if (p == null) return '';
    final buf = StringBuffer();
    buf.writeln('Full project access is enabled.');
    buf.writeln('Project: ${p.name} (${p.package}), main class ${p.mainClass}.');
    final paths = <String>{
      for (final f in JavaGenerator.generate(p, applyOverrides: false)) f.path,
      ...p.sourceOverrides.keys,
    }.toList()
      ..sort();
    buf.writeln('Project files:');
    for (final path in paths.take(80)) {
      buf.writeln('- $path');
    }
    for (final scene in p.scenes.take(8)) {
      buf.writeln('Scene "${scene.name}" (${scene.controllerClass ?? ''}):');
      final fxml = scene.fxml;
      buf.writeln('```xml');
      buf.writeln(fxml.length > 4000 ? '${fxml.substring(0, 4000)}\n...' : fxml);
      buf.writeln('```');
    }
    buf.writeln();
    return buf.toString();
  }

  void _newChat() {
    widget.controller.createAiChat();
    setState(() => _showSuggestions = false);
  }

  void _maybeLoadSuggestions() {
    final project = widget.controller.currentProject;
    final chat = widget.controller.activeAiChat;
    if (project == null || chat == null || chat.messages.isNotEmpty) return;
    _loadProjectSuggestions(project.id);
  }

  void _openSuggestions() {
    final project = widget.controller.currentProject;
    if (project == null) return;
    setState(() => _showSuggestions = true);
    _loadProjectSuggestions(project.id, force: _suggestions.isEmpty && !_suggestionsLoading);
  }

  Future<void> _loadProjectSuggestions(String projectId, {bool force = false}) async {
    if (_suggestionsLoading) return;
    if (_suggestionsProjectId == projectId && _suggestions.isNotEmpty && !force) {
      return;
    }
    final cached = widget.controller.aiProjectSuggestions(projectId);
    if (cached != null && cached.isNotEmpty && !force) {
      setState(() {
        _suggestionsProjectId = projectId;
        _suggestions = cached;
      });
      return;
    }
    await _generateSuggestions(projectId, force: force);
  }

  Future<void> _generateSuggestions(String projectId, {bool force = false}) async {
    if (_suggestionsLoading) return;
    if (!force) {
      final cached = widget.controller.aiProjectSuggestions(projectId);
      if (cached != null && cached.isNotEmpty) return;
    }
    final modelId = _selectedModelId;
    if (modelId == null) return;
    setState(() {
      _suggestionsLoading = true;
      _suggestionsProjectId = projectId;
      _suggestions = const <String>[];
      _suggestionsSeconds = 0;
    });
    _suggestionTicker?.cancel();
    _suggestionTicker = Timer.periodic(const Duration(seconds: 1), (_) {
      if (mounted) setState(() => _suggestionsSeconds++);
    });
    try {
      await widget.controller.awaitAiProjectIndex();
      // The AI service keeps indexes in memory, so after its restart the
      // project has to be indexed again before it can suggest anything.
      if (!await widget.client.hasProjectIndex(
        projectId: projectId,
        authToken: widget.controller.authToken,
      )) {
        await widget.controller.indexProjectForAi();
      }
      final language = widget.controller.isRussian ? 'Russian' : 'English';
      final modelName = _modelName(modelId);
      List<String> items = const <String>[];
      try {
        // The AI service builds the suggestions from the stored project index.
        items = await widget.client.generateProjectSuggestions(
          projectId: projectId,
          model: modelName,
          language: language,
          authToken: widget.controller.authToken,
        );
      } catch (_) {
        items = const <String>[];
      }
      if (items.isEmpty) {
        // Fallback for custom model servers: ask the selected model directly.
        final index = widget.controller.aiProjectIndex ?? '';
        final bounded =
            index.length > 12000 ? '${index.substring(0, 12000)}\n...' : index;
        final prompt = 'You help inside a JavaFX project editor. Read the project '
            'index and suggest what should be added or improved in this project next.\n'
            'Reply in $language. Give exactly 4 short suggestions, one per line, '
            'without numbering, bullets or explanations. Each suggestion must be an '
            'actionable request the user can send to the assistant '
            '(max 70 characters).\n\n'
            'Project index:\n$bounded';
        final raw = await widget.client.generate(
          model: modelName,
          prompt: prompt,
          baseUrl: _modelBaseUrl(modelId),
          authToken: widget.controller.authToken,
          modelApiKey: _modelApiKey(modelId),
        );
        items = _parseSuggestions(raw);
      }
      if (items.isEmpty) return;
      widget.controller.setAiProjectSuggestions(projectId, items);
      if (!mounted) return;
      setState(() {
        if (widget.controller.currentProject?.id == projectId) {
          _suggestions = items;
        }
      });
    } catch (_) {
      // Suggestions are best-effort.
    } finally {
      _suggestionTicker?.cancel();
      _suggestionTicker = null;
      if (mounted) setState(() => _suggestionsLoading = false);
    }
  }

  List<String> _parseSuggestions(String raw) {
    final out = <String>[];
    for (final line in raw.split('\n')) {
      var value = line.trim();
      if (value.isEmpty) continue;
      value = value.replaceFirst(RegExp(r'^[-*•\d]+[.)]?\s*'), '').trim();
      if (value.length < 3) continue;
      if (value.length > 90) value = '${value.substring(0, 90)}...';
      if (out.contains(value)) continue;
      out.add(value);
      if (out.length >= 4) break;
    }
    return out;
  }

  void _useSuggestion(String suggestion) {
    _input.text = suggestion;
    _input.selection =
        TextSelection.collapsed(offset: suggestion.length);
    setState(() => _showSuggestions = false);
  }

  Widget _compactChatPicker() {
    final active = widget.controller.activeAiChat;
    const newChatId = '__new_chat__';
    return ConstrainedBox(
      constraints: const BoxConstraints(maxWidth: 180),
      child: PopupMenuButton<String>(
        tooltip: context.tr('AI chats'),
        padding: EdgeInsets.zero,
        constraints: const BoxConstraints(minWidth: 140, maxWidth: 260),
        onSelected: (id) {
          if (id == newChatId) {
            setState(() {
              widget.controller.createAiChat();
              _showSuggestions = false;
            });
            return;
          }
          setState(() {
            widget.controller.selectAiChat(id);
            _showSuggestions = false;
          });
        },
        itemBuilder: (context) => <PopupMenuEntry<String>>[
          for (final chat in widget.controller.aiChats)
            PopupMenuItem<String>(
              value: chat.id,
              child: Row(
                children: <Widget>[
                  Icon(
                    chat.id == active?.id
                        ? Icons.radio_button_checked
                        : Icons.radio_button_unchecked,
                    size: 16,
                  ),
                  const SizedBox(width: 8),
                  Expanded(
                    child: Text(
                      chat.title,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                    ),
                  ),
                ],
              ),
            ),
          const PopupMenuDivider(),
          PopupMenuItem<String>(
            value: newChatId,
            child: Row(
              children: <Widget>[
                const Icon(Icons.add_comment_outlined, size: 16),
                const SizedBox(width: 8),
                Text(context.tr('New chat')),
              ],
            ),
          ),
        ],
        child: Container(
          padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 6),
          decoration: BoxDecoration(
            border: Border.all(color: Theme.of(context).dividerColor),
            borderRadius: BorderRadius.circular(8),
          ),
          child: Row(
            mainAxisSize: MainAxisSize.min,
            children: <Widget>[
              const Icon(Icons.chat_bubble_outline, size: 14),
              const SizedBox(width: 6),
              Flexible(
                child: Text(
                  active?.title ?? context.tr('No chat selected'),
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: Theme.of(context).textTheme.bodySmall,
                ),
              ),
              const Icon(Icons.arrow_drop_down, size: 14),
            ],
          ),
        ),
      ),
    );
  }

  Widget _suggestionsOverlay() => _suggestionsView(overlay: true);

  Widget _suggestionsView({bool overlay = false}) {
    final theme = Theme.of(context);
    final project = widget.controller.currentProject;
    return Center(
      child: SingleChildScrollView(
        padding: const EdgeInsets.all(16),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: <Widget>[
            Row(
              children: <Widget>[
                Icon(
                  Icons.auto_awesome,
                  size: 18,
                  color: theme.colorScheme.primary,
                ),
                const SizedBox(width: 8),
                Expanded(
                  child: Text(
                    context.tr('Project suggestions'),
                    style: theme.textTheme.titleSmall,
                  ),
                ),
                if (project != null)
                  IconButton(
                    tooltip: context.tr('Refresh suggestions'),
                    onPressed: _suggestionsLoading
                        ? null
                        : () => _generateSuggestions(project.id, force: true),
                    icon: const Icon(Icons.refresh, size: 16),
                    visualDensity: VisualDensity.compact,
                  ),
                if (overlay)
                  IconButton(
                    tooltip: context.tr('Close'),
                    onPressed: () => setState(() => _showSuggestions = false),
                    icon: const Icon(Icons.close, size: 16),
                    visualDensity: VisualDensity.compact,
                  ),
              ],
            ),
            const SizedBox(height: 8),
            if (_suggestionsLoading)
              Row(
                children: <Widget>[
                  const SizedBox(
                    width: 16,
                    height: 16,
                    child: CircularProgressIndicator(strokeWidth: 2),
                  ),
                  const SizedBox(width: 8),
                  Text(
                    '${context.tr('Analyzing the project...')} '
                    '$_suggestionsSeconds ${context.tr('sec')}',
                  ),
                ],
              )
            else if (_suggestions.isEmpty)
              Text(
                context.tr('No suggestions yet.'),
                style: theme.textTheme.bodySmall,
              )
            else ...<Widget>[
              Wrap(
                spacing: 8,
                runSpacing: 8,
                children: <Widget>[
                  for (final suggestion in _suggestions)
                    ActionChip(
                      avatar: const Icon(Icons.auto_awesome, size: 14),
                      label: Text(suggestion),
                      onPressed: () => _useSuggestion(suggestion),
                    ),
                ],
              ),
              const SizedBox(height: 8),
              Text(
                context.tr('Tap a suggestion to insert it into the input.'),
                style: theme.textTheme.bodySmall?.copyWith(
                  color: theme.colorScheme.onSurfaceVariant,
                ),
              ),
            ],
          ],
        ),
      ),
    );
  }

  Future<void> _pickImage() async {
    try {
      final result = await FilePicker.platform.pickFiles(
        type: FileType.image,
        allowMultiple: true,
        withData: true,
      );
      if (result == null) return;
      final picked = <String>[];
      for (final f in result.files) {
        final bytes = f.bytes;
        if (bytes == null || bytes.isEmpty) continue;
        if (bytes.length > 6 * 1024 * 1024) {
          if (mounted) {
            setState(() => _error = context.tr('Image is too large (max 6 MB).'));
          }
          continue;
        }
        picked.add(base64Encode(bytes));
        if (_pendingImages.length + picked.length >= 4) break;
      }
      if (picked.isEmpty || !mounted) return;
      setState(() {
        _pendingImages.addAll(picked.take(4 - _pendingImages.length));
        _error = null;
      });
    } catch (e) {
      if (!mounted) return;
      setState(() => _error = e.toString());
    }
  }

  void _removePendingImage(int index) {
    if (index < 0 || index >= _pendingImages.length) return;
    setState(() => _pendingImages.removeAt(index));
  }

  Future<void> _send([String? textOverride]) async {
    final modelId = _selectedModelId;
    final text = (textOverride ?? _input.text).trim();
    if (modelId == null || _busy) return;
    if (text.isEmpty && _pendingImages.isEmpty) return;
    final chat = widget.controller.activeAiChat;
    if (chat == null) return;
    final images = List<String>.from(_pendingImages);
    final promptText = text.isEmpty
        ? (Localizations.localeOf(context).languageCode == 'ru'
            ? 'Опиши прикреплённое изображение.'
            : 'Describe the attached image.')
        : text;
    setState(() {
      _error = null;
      _pendingImages.clear();
    });
    if (textOverride == null) _input.clear();
    widget.controller.addAiChatMessage(
      chat.id,
      AiChatMessage(
        role: AiChatRole.user,
        content: text,
        timestamp: DateTime.now(),
        images: images,
      ),
    );
    final assistant = AiChatMessage(
      role: AiChatRole.assistant,
      content: '',
      timestamp: DateTime.now(),
    );
    widget.controller.addAiChatMessage(chat.id, assistant);
    final indexHits = await _searchProjectIndex(promptText);
    await _runGeneration(
      chat: chat,
      assistant: assistant,
      promptText: promptText,
      images: images,
      indexHits: indexHits,
    );
  }

  void _cancelGeneration() {
    if (!_busy) return;
    _cancelRequested = true;
    widget.client.cancelActive();
    _timer?.cancel();
    if (mounted) {
      setState(() {
        _busy = false;
        _error = null;
      });
    }
  }

  Future<void> _runGeneration({
    required AiChatSession chat,
    required AiChatMessage assistant,
    required String promptText,
    required List<String> images,
    List<AiChatMessage>? history,
    List<Map<String, dynamic>> indexHits = const <Map<String, dynamic>>[],
  }) async {
    final modelId = _selectedModelId;
    if (modelId == null || _busy) return;
    final model = _modelName(modelId);
    final baseUrl = _modelBaseUrl(modelId);
    setState(() {
      _error = null;
      _busy = true;
      _cancelRequested = false;
      _elapsedSeconds = 0;
    });
    _scrollToBottom();
    _timer?.cancel();
    _timer = Timer.periodic(const Duration(seconds: 1), (_) {
      if (mounted) setState(() => _elapsedSeconds++);
    });
    var received = false;
    try {
      await widget.controller.awaitAiProjectIndex();
      if (_cancelRequested || !mounted) return;
      final prompt = _buildPrompt(
        chat,
        promptText,
        history: history,
        indexHits: indexHits,
      );
      await for (final chunk in widget.client.generateStream(
        model: model,
        prompt: prompt,
        baseUrl: baseUrl,
        authToken: widget.controller.authToken,
        modelApiKey: _modelApiKey(modelId),
        images: images.isEmpty ? null : images,
        system:
            '${_systemPrompt.trim().isEmpty ? EditorController.defaultAiSystemPrompt : _systemPrompt.trim()} '
            '${_accessMode == EditorController.aiAccessFull ? 'You have full access to the project: use the project outline in the prompt to stay consistent with its files.' : 'The user reviews and confirms every change before it is applied to a document.'} '
            'The project context is included in the prompt: rely on it and never ask the user for details (programming language, framework, build tool, file structure) that it already contains.',
      )) {
        if (!mounted) return;
        if (_cancelRequested) break;
        received = true;
        assistant.content += chunk;
        widget.controller.notifyAiChatsChanged();
        setState(() {});
        _scrollToBottom();
      }
      if (_cancelRequested) {
        // Keep partial response; no error.
      } else if (!received && assistant.content.trim().isEmpty) {
        assistant.content = context.tr('(empty response)');
        widget.controller.notifyAiChatsChanged();
      } else if (assistant.role == AiChatRole.assistant &&
          assistant.content.trim().isNotEmpty) {
        await _maybeAutoTranslate(assistant);
      }
    } catch (e) {
      if (_cancelRequested) {
        // User canceled; ignore transport errors from a closed client.
      } else if (mounted) {
        setState(() => _error = e.toString());
      }
    } finally {
      _timer?.cancel();
      if (_cancelRequested && assistant.content.trim().isEmpty && mounted) {
        assistant.content = context.tr('Request cancelled');
        widget.controller.notifyAiChatsChanged();
      }
      if (mounted) {
        setState(() {
          _busy = false;
          _cancelRequested = false;
        });
      }
      widget.controller.persistAiChats();
    }
  }

  /// Seeds the applied-code set from the current project's stored
  /// applied AI code blocks (survives reloads).
  void _syncAppliedCodes() {
    final project = widget.controller.currentProject;
    if (project == null) return;
    for (final code in project.appliedAiCodeBlocks) {
      if (code.isNotEmpty && !_appliedCode.contains(code)) {
        _appliedCode.add(code);
      }
    }
  }

  /// Shows the quick slash commands while the input starts with '/'.
  void _onInputChanged() {
    final text = _input.text;
    if (!text.startsWith('/')) {
      if (_slashSuggestions.isNotEmpty) {
        setState(() => _slashSuggestions = const <String>[]);
      }
      return;
    }
    final rest = text.substring(1);
    final matches = <String>[];
    for (final def in _slashCommandDefs) {
      if (def.$1.startsWith('/$rest')) {
        matches.add(def.$1);
      }
    }
    if (!identical(matches, _slashSuggestions)) {
      setState(() => _slashSuggestions = matches);
    }
  }

  void _executeSlashCommand(String name) {
    switch (name) {
      case '/help':
        _showSlashHelp();
      case '/new':
        widget.controller.createAiChat();
        _showSuggestions = false;
      case '/clear':
        final id = widget.controller.activeAiChat?.id;
        if (id != null) widget.controller.deleteAiChat(id);
    }
    _input.clear();
    setState(() => _slashSuggestions = const <String>[]);
  }

  void _showSlashHelp() {
    showDialog<void>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: Text(ctx.tr('Quick commands')),
        content: Column(
          mainAxisSize: MainAxisSize.min,
          children: <Widget>[
            for (final def in _slashCommandDefs)
              ListTile(
                title: Text(def.$1),
                subtitle: Text(ctx.tr(def.$2)),
              ),
          ],
        ),
        actions: <Widget>[
          TextButton(
            onPressed: () => Navigator.of(ctx).pop(),
            child: Text(ctx.tr('Close')),
          ),
        ],
      ),
    );
  }

  List<String> _extractCodeBlocks(String text) {
    final blocks = <String>[];
    final re = RegExp(r'```[^\n]*\n([\s\S]*?)```', multiLine: true);
    for (final m in re.allMatches(text)) {
      final b = (m.group(1) ?? '').trim();
      if (b.isNotEmpty) blocks.add(b);
    }
    if (blocks.isEmpty && text.trim().isNotEmpty) {
      // fallback: if looks like code, allow apply of whole message
      final t = text.trim();
      if (t.contains('\n') && (t.contains('{') || t.contains(';') || t.contains('<'))) {
        blocks.add(t);
      }
    }
    return blocks;
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final isDark = theme.brightness == Brightness.dark;
    final controller = widget.controller;
    final chats = controller.aiChats;
    final active = controller.activeAiChat;
    return Container(
      decoration: BoxDecoration(
        color: theme.colorScheme.surface,
        border: widget.compact
            ? null
            : Border(right: BorderSide(color: theme.dividerColor)),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: <Widget>[
          if (widget.showHeader)
            Container(
              padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 6),
              decoration: BoxDecoration(
                border: Border(bottom: BorderSide(color: theme.dividerColor)),
                color: isDark
                    ? theme.colorScheme.surfaceContainerHighest.withValues(alpha: 0.25)
                    : theme.colorScheme.surfaceContainerHighest.withValues(alpha: 0.45),
              ),
              child: Row(
                children: <Widget>[
                  const Icon(Icons.chat_bubble_outline, size: 18),
                  const SizedBox(width: 8),
                  Expanded(
                    child: Text(
                      context.tr(widget.compact ? 'AI chat' : 'AI chats'),
                      style: const TextStyle(fontWeight: FontWeight.w600),
                      overflow: TextOverflow.ellipsis,
                    ),
                  ),
                  if (widget.compact)
                    IconButton(
                      tooltip: context.tr('New chat'),
                      icon: const Icon(Icons.add_comment_outlined, size: 18),
                      visualDensity: VisualDensity.compact,
                      onPressed: () => setState(() {
                        controller.createAiChat();
                        _showSuggestions = false;
                      }),
                    ),
                  if (widget.compact && widget.onExpand != null)
                    IconButton(
                      tooltip: context.tr('Expand'),
                      icon: const Icon(Icons.open_in_full, size: 18),
                      visualDensity: VisualDensity.compact,
                      onPressed: _expandChat,
                    )
                  else
                    IconButton(
                      tooltip: context.tr('Close'),
                      icon: const Icon(Icons.close, size: 18),
                      visualDensity: VisualDensity.compact,
                      onPressed: widget.onClose,
                    ),
                ],
              ),
            ),
          Expanded(
            child: Row(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: <Widget>[
                if (!widget.compact)
                SizedBox(
                  width: _chatListWidth,
                  child: DecoratedBox(
                    decoration: BoxDecoration(
                      border: Border(right: BorderSide(color: theme.dividerColor)),
                    ),
                    child: Column(
                    crossAxisAlignment: CrossAxisAlignment.stretch,
                    children: <Widget>[
                      Padding(
                        padding: const EdgeInsets.all(6),
                        child: OutlinedButton.icon(
                          onPressed: _newChat,
                          icon: const Icon(Icons.add, size: 16),
                          label: Text(
                            context.tr('New chat'),
                            overflow: TextOverflow.ellipsis,
                          ),
                          style: OutlinedButton.styleFrom(
                            visualDensity: VisualDensity.compact,
                            padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 8),
                          ),
                        ),
                      ),
                      const Divider(height: 1),
                      Expanded(
                        child: chats.isEmpty
                            ? Center(
                                child: Padding(
                                  padding: const EdgeInsets.all(8),
                                  child: Text(
                                    context.tr('No chat selected'),
                                    style: const TextStyle(fontSize: 12),
                                    textAlign: TextAlign.center,
                                  ),
                                ),
                              )
                            : ListView.builder(
                                itemCount: chats.length,
                                itemBuilder: (context, i) {
                                  final chat = chats[i];
                                  final selected = chat.id == active?.id;
                                  return Material(
                                    color: selected
                                        ? theme.colorScheme.primaryContainer.withValues(alpha: 0.45)
                                        : Colors.transparent,
                                    child: InkWell(
                                      onTap: () => setState(() {
                                        controller.selectAiChat(chat.id);
                                        _showSuggestions = false;
                                      }),
                                      child: Padding(
                                        padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 6),
                                        child: Row(
                                          children: <Widget>[
                                            Expanded(
                                              child: Text(
                                                chat.title,
                                                maxLines: 2,
                                                overflow: TextOverflow.ellipsis,
                                                style: TextStyle(
                                                  fontSize: 12,
                                                  fontWeight: selected ? FontWeight.w600 : FontWeight.normal,
                                                ),
                                              ),
                                            ),
                                            IconButton(
                                              tooltip: context.tr('Close'),
                                              icon: const Icon(Icons.close, size: 14),
                                              visualDensity: VisualDensity.compact,
                                              padding: EdgeInsets.zero,
                                              constraints: const BoxConstraints(minWidth: 24, minHeight: 24),
                                              onPressed: () => setState(() => controller.deleteAiChat(chat.id)),
                                            ),
                                          ],
                                        ),
                                      ),
                                    ),
                                  );
                                },
                              ),
                      ),
                    ],
                  ),
                  ),
                ),
                if (!widget.compact)
                MouseRegion(
                  cursor: SystemMouseCursors.resizeColumn,
                  child: GestureDetector(
                    behavior: HitTestBehavior.translucent,
                    onHorizontalDragUpdate: (d) {
                      setState(() {
                        _chatListWidth = (_chatListWidth + d.delta.dx).clamp(120.0, 360.0);
                      });
                    },
                    child: SizedBox(
                      width: 8,
                      child: Center(
                        child: Container(
                          width: 1,
                          height: double.infinity,
                          color: Theme.of(context).dividerColor,
                        ),
                      ),
                    ),
                  ),
                ),
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.stretch,
                    children: <Widget>[
                      Padding(
                        padding: const EdgeInsets.fromLTRB(8, 6, 8, 0),
                        child: Wrap(
                          spacing: 8,
                          runSpacing: 6,
                          crossAxisAlignment: WrapCrossAlignment.center,
                          children: <Widget>[
                            if (widget.compact) _compactChatPicker(),
                            _modelPicker(),
                            if (!widget.compact) _modelAttachmentBadge(),
                            _accessModeChip(),
                            if (active != null &&
                                active.messages.isNotEmpty &&
                                widget.controller.currentProject != null)
                              TextButton.icon(
                                onPressed: _openSuggestions,
                                icon: const Icon(Icons.auto_awesome, size: 16),
                                label: Text(context.tr('Project suggestions')),
                                style: TextButton.styleFrom(
                                  visualDensity: VisualDensity.compact,
                                ),
                              ),
                          ],
                        ),
                      ),
                      if (_error != null)
                        Padding(
                          padding: const EdgeInsets.fromLTRB(8, 6, 8, 0),
                          child: Text(
                            _error!,
                            style: TextStyle(color: theme.colorScheme.error, fontSize: 12),
                          ),
                        ),
                      Expanded(
                        child: active == null
                            ? Center(child: Text(context.tr('No chat selected')))
                            : _showSuggestions && active.messages.isNotEmpty
                                ? _suggestionsOverlay()
                                : active.messages.isEmpty
                                    ? _suggestionsView()
                                    : ListView.builder(
                                        controller: _scroll,
                                        padding: const EdgeInsets.all(8),
                                        itemCount: active.messages.length +
                                            (_busy &&
                                                    (active.messages.isEmpty ||
                                                        active.messages.last.role == AiChatRole.user)
                                                ? 1
                                                : 0),
                                        itemBuilder: (context, index) {
                                          final showPending = _busy &&
                                              (active.messages.isEmpty ||
                                                  active.messages.last.role == AiChatRole.user);
                                          if (showPending && index == active.messages.length) {
                                            return Padding(
                                              padding: const EdgeInsets.symmetric(vertical: 8),
                                              child: Row(
                                                children: <Widget>[
                                                  const SizedBox(
                                                    width: 16,
                                                    height: 16,
                                                    child: CircularProgressIndicator(strokeWidth: 2),
                                                  ),
                                                  const SizedBox(width: 8),
                                          Text('${context.tr('Thinking...')} ${_elapsedSeconds}s',
                                              style: const TextStyle(fontSize: 12)),
                                          const SizedBox(width: 8),
                                          TextButton.icon(
                                            onPressed: _cancelGeneration,
                                            icon: const Icon(Icons.stop_circle_outlined, size: 14),
                                            label: Text(context.tr('Cancel')),
                                            style: TextButton.styleFrom(
                                              visualDensity: VisualDensity.compact,
                                              padding: const EdgeInsets.symmetric(horizontal: 6),
                                            ),
                                          ),
                                        ],
                                      ),
                                    );
                                  }
                                  final msg = active.messages[index];
                                  return _buildMessage(context, msg);
                                },
                              ),
                      ),
                      Container(
                        padding: const EdgeInsets.all(8),
                        decoration: BoxDecoration(
                          border: Border(top: BorderSide(color: theme.dividerColor)),
                        ),
                        child: Column(
                          mainAxisSize: MainAxisSize.min,
                          children: <Widget>[
                            if (_pendingImages.isNotEmpty)
                              Padding(
                                padding: const EdgeInsets.only(bottom: 8),
                                child: SizedBox(
                                  height: 64,
                                  child: ListView.separated(
                                    scrollDirection: Axis.horizontal,
                                    itemCount: _pendingImages.length,
                                    separatorBuilder: (_, __) => const SizedBox(width: 8),
                                    itemBuilder: (context, i) {
                                      final bytes = _decodeImage(_pendingImages[i]);
                                      return Stack(
                                        clipBehavior: Clip.none,
                                        children: <Widget>[
                                          InkWell(
                                            borderRadius: BorderRadius.circular(8),
                                            onTap: () {
                                              showDialog<void>(
                                                context: context,
                                                builder: (ctx) => Dialog(
                                                  clipBehavior: Clip.antiAlias,
                                                  child: Stack(
                                                    children: <Widget>[
                                                      InteractiveViewer(
                                                        minScale: 0.5,
                                                        maxScale: 4,
                                                        child: Image.memory(bytes, fit: BoxFit.contain),
                                                      ),
                                                      Positioned(
                                                        top: 8,
                                                        right: 8,
                                                        child: IconButton.filledTonal(
                                                          onPressed: () => Navigator.of(ctx).pop(),
                                                          icon: const Icon(Icons.close),
                                                          tooltip: context.tr('Close'),
                                                        ),
                                                      ),
                                                    ],
                                                  ),
                                                ),
                                              );
                                            },
                                            child: ClipRRect(
                                              borderRadius: BorderRadius.circular(8),
                                              child: Image.memory(
                                                bytes,
                                                width: 64,
                                                height: 64,
                                                fit: BoxFit.cover,
                                                gaplessPlayback: true,
                                              ),
                                            ),
                                          ),
                                          Positioned(
                                            top: -6,
                                            right: -6,
                                            child: Material(
                                              color: theme.colorScheme.surface,
                                              shape: const CircleBorder(),
                                              elevation: 1,
                                              child: InkWell(
                                                customBorder: const CircleBorder(),
                                                onTap: () => _removePendingImage(i),
                                                child: const Padding(
                                                  padding: EdgeInsets.all(2),
                                                  child: Icon(Icons.close, size: 14),
                                                ),
                                              ),
                                            ),
                                          ),
                                        ],
                                      );
                                    },
                                  ),
                                ),
                              ),
                            Row(
                              crossAxisAlignment: CrossAxisAlignment.end,
                              children: <Widget>[
                                IconButton.outlined(
                                  onPressed: _busy ? null : _pickImage,
                                  icon: const Icon(Icons.add_photo_alternate_outlined, size: 20),
                                  tooltip: context.tr('Attach image'),
                                  visualDensity: VisualDensity.compact,
                                ),
                                const SizedBox(width: 8),
                                Expanded(
                                  child: Focus(
                                    onKeyEvent: (node, event) {
                                      if (event is! KeyDownEvent) {
                                        return KeyEventResult.ignored;
                                      }
                                      final key = event.logicalKey;
                                      if (_slashSuggestions.isNotEmpty &&
                                          (key == LogicalKeyboardKey.enter ||
                                              key == LogicalKeyboardKey.numpadEnter)) {
                                        _executeSlashCommand(_slashSuggestions.first);
                                        return KeyEventResult.handled;
                                      }
                                      if (key != LogicalKeyboardKey.enter &&
                                          key != LogicalKeyboardKey.numpadEnter) {
                                        return KeyEventResult.ignored;
                                      }
                                      final pressed = HardwareKeyboard.instance;
                                      final ctrl = pressed.isControlPressed ||
                                          pressed.isMetaPressed;
                                      final shift = pressed.isShiftPressed;
                                      if (_sendKeyMode == EditorController.aiSendCtrlEnter) {
                                        if (ctrl) {
                                          _send();
                                          return KeyEventResult.handled;
                                        }
                                        // Plain Enter inserts a new line.
                                        return KeyEventResult.ignored;
                                      }
                                      // Enter mode: Shift+Enter inserts a new line.
                                      if (shift) return KeyEventResult.ignored;
                                      _send();
                                      return KeyEventResult.handled;
                                    },
                                    child: TextField(
                                      controller: _input,
                                      minLines: 1,
                                      maxLines: 5,
                                      textInputAction: _sendKeyMode == EditorController.aiSendEnter
                                          ? TextInputAction.send
                                          : TextInputAction.newline,
                                      decoration: InputDecoration(
                                        hintText: _sendKeyMode == EditorController.aiSendEnter
                                            ? context.tr('Message AI... (Enter to send)')
                                            : context.tr('Message AI... (Ctrl+Enter to send)'),
                                        border: const OutlineInputBorder(),
                                        isDense: true,
                                        contentPadding: const EdgeInsets.symmetric(
                                            horizontal: 10, vertical: 10),
                                      ),
                                    ),
                                  ),
                                ),
                                const SizedBox(width: 8),
                                IconButton.filled(
                                  onPressed: _busy
                                      ? _cancelGeneration
                                      : (_selectedModelId == null ? null : _send),
                                  icon: Icon(
                                    _busy ? Icons.stop_rounded : Icons.send,
                                    size: 18,
                                  ),
                                  tooltip: context.tr(_busy ? 'Cancel' : 'Send'),
                                ),
                              ],
                            ),
                            if (_slashSuggestions.isNotEmpty)
                              Padding(
                                padding: const EdgeInsets.only(top: 6),
                                child: Align(
                                  alignment: Alignment.centerLeft,
                                  child: Wrap(
                                    spacing: 6,
                                    runSpacing: 6,
                                    children: <Widget>[
                                      for (final def in _slashCommandDefs
                                          .where((d) => _slashSuggestions.contains(d.$1)))
                                        ActionChip(
                                          label: Text(def.$1),
                                          tooltip: context.tr(def.$2),
                                          onPressed: () =>
                                              _executeSlashCommand(def.$1),
                                          visualDensity: VisualDensity.compact,
                                        ),
                                    ],
                                  ),
                                ),
                              ),
                            if (controller.aiChatApply != null)
                              Padding(
                                padding: const EdgeInsets.only(top: 6),
                                child: Align(
                                  alignment: Alignment.centerLeft,
                                  child: Text(
                                    context.tr('Tip: you can apply code blocks from replies to the editor.'),
                                    style: const TextStyle(fontSize: 11),
                                  ),
                                ),
                              ),
                          ],
                        ),
                      ),
                    ],
                  ),
                ),
              ],
            ),
          ),
        ],
      ),
    );
  }

  bool _isMostlyRussian(String text) {
    int cyr = 0;
    int lat = 0;
    for (final r in text.runes) {
      if ((r >= 0x0400 && r <= 0x04FF) || (r >= 0x0500 && r <= 0x052F)) cyr++;
      if ((r >= 0x0041 && r <= 0x005A) || (r >= 0x0061 && r <= 0x007A)) lat++;
    }
    return cyr > 0 && cyr >= lat;
  }

  Future<void> _maybeAutoTranslate(AiChatMessage msg) async {
    final mode = _autoTranslateMode;
    if (mode == EditorController.aiAutoTranslateOff) return;
    if (_translating.contains(msg)) return;
    if (_translations[msg]?.containsKey(mode) ?? false) {
      if (mounted) setState(() => _shownTranslation[msg] = mode);
      return;
    }
    if (mode == EditorController.aiAutoTranslateRu &&
        _isMostlyRussian(msg.content)) {
      return;
    }
    if (mode == EditorController.aiAutoTranslateEn &&
        !_isMostlyRussian(msg.content)) {
      return;
    }
    await _translateMessage(msg, mode, silent: true);
  }

  void _ensureTranslationTicker() {
    if (_translationTicker != null) return;
    _translationTicker = Timer.periodic(const Duration(seconds: 1), (_) {
      if (!mounted || _translating.isEmpty) {
        _translationTicker?.cancel();
        _translationTicker = null;
        return;
      }
      setState(() {});
    });
  }

  int _translationSeconds(AiChatMessage msg) {
    final started = _translationStarted[msg];
    return started == null ? 0 : DateTime.now().difference(started).inSeconds;
  }

  void _cancelTranslation(AiChatMessage msg) {
    _translationCancelled.add(msg);
    setState(() {});
  }

  Future<void> _translateMessage(
    AiChatMessage msg,
    String lang, {
    bool silent = false,
  }) async {
    if (_translating.contains(msg)) return;
    final cached = _translations[msg]?[lang];
    if (cached != null) {
      setState(() {
        if (_shownTranslation[msg] == lang) {
          _shownTranslation.remove(msg);
        } else {
          _shownTranslation[msg] = lang;
        }
      });
      return;
    }
    final modelId = _selectedModelId;
    if (modelId == null) return;
    final model = _modelName(modelId);
    final baseUrl = _modelBaseUrl(modelId);
    final target = translationLanguageFor(
          lang,
          widget.controller.translationLanguages,
        )?.englishName ??
        lang;
    final prompt =
        'Translate the following text to $target ($lang). Preserve formatting, code, lists, and names. Return only the translation.\n\n${msg.content}';
    _translationCancelled.remove(msg);
    setState(() {
      _translating.add(msg);
      _translationTargets[msg] = lang;
      _translationStarted[msg] = DateTime.now();
      (_translations[msg] ??= <String, String>{})[lang] = '';
      _shownTranslation[msg] = lang;
    });
    _ensureTranslationTicker();
    final buffer = StringBuffer();
    try {
      await for (final chunk in widget.client.generateStream(
        model: model,
        prompt: prompt,
        baseUrl: baseUrl,
        authToken: widget.controller.authToken,
        modelApiKey: _modelApiKey(modelId),
      )) {
        if (!mounted || _translationCancelled.contains(msg)) break;
        buffer.write(chunk);
        setState(() => _translations[msg]![lang] = buffer.toString());
      }
      if (!mounted) return;
      final cancelled = _translationCancelled.contains(msg);
      final text = buffer.toString().trim();
      setState(() {
        if (cancelled || text.isEmpty) {
          _translations[msg]?.remove(lang);
          if (_shownTranslation[msg] == lang) _shownTranslation.remove(msg);
        } else {
          _translations[msg]![lang] = text;
        }
      });
    } catch (e) {
      if (!mounted) return;
      setState(() {
        _translations[msg]?.remove(lang);
        if (_shownTranslation[msg] == lang) _shownTranslation.remove(msg);
      });
      if (!silent) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(
            content: Text(e.toString()),
            behavior: SnackBarBehavior.floating,
          ),
        );
      }
    } finally {
      _translationCancelled.remove(msg);
      if (mounted) {
        setState(() {
          _translating.remove(msg);
          _translationTargets.remove(msg);
          _translationStarted.remove(msg);
        });
      }
    }
  }
  static const String _showOriginalValue = '__original__';

  /// Moves the conversation (and the typed draft) into the full-size chat.
  void _expandChat() {
    if (_input.text.trim().isNotEmpty) {
      widget.controller.setAiChatPendingPrompt(_input.text);
    }
    if (widget.onExpand != null) {
      widget.onExpand!();
    } else {
      widget.controller.openAiChatPanel(fullScreen: true);
    }
  }

  String _translationLanguageLabel(TranslationLanguage language) =>
      language.localizeName
          ? context.tr(language.englishName)
          : language.nativeName;

  Widget _translateButton(AiChatMessage msg) {
    if (_translating.contains(msg)) {
      final code = _translationTargets[msg];
      final language = code == null
          ? null
          : translationLanguageFor(
              code,
              widget.controller.translationLanguages,
            );
      final target = language == null ? '' : _translationLanguageLabel(language);
      final seconds = _translationSeconds(msg);
      final label = target.isEmpty
          ? context.tr('Translating...')
          : '${context.tr('Translating to')} $target';
      return Row(
        mainAxisSize: MainAxisSize.min,
        children: <Widget>[
          TextButton.icon(
            onPressed: null,
            icon: const SizedBox(
              width: 14,
              height: 14,
              child: CircularProgressIndicator(strokeWidth: 2),
            ),
            label: Text('$label · $seconds ${context.tr('sec')}'),
            style: TextButton.styleFrom(
              visualDensity: VisualDensity.compact,
              padding: const EdgeInsets.symmetric(horizontal: 8),
            ),
          ),
          IconButton(
            tooltip: context.tr('Cancel'),
            onPressed: () => _cancelTranslation(msg),
            icon: const Icon(Icons.stop_circle_outlined, size: 16),
            visualDensity: VisualDensity.compact,
            padding: EdgeInsets.zero,
            constraints: const BoxConstraints(minWidth: 28, minHeight: 28),
          ),
        ],
      );
    }
    final shown = _shownTranslation[msg];
    return PopupMenuButton<String>(
      tooltip: context.tr('Translate'),
      onSelected: (value) {
        if (value == _showOriginalValue) {
          setState(() => _shownTranslation.remove(msg));
        } else {
          _translateMessage(msg, value);
        }
      },
      itemBuilder: (context) => <PopupMenuEntry<String>>[
        if (shown != null)
          PopupMenuItem<String>(
            value: _showOriginalValue,
            child: Row(
              children: <Widget>[
                const Icon(Icons.visibility_off_outlined, size: 16),
                const SizedBox(width: 8),
                Text(context.tr('Show original')),
              ],
            ),
          ),
        for (final language in widget.controller.translationLanguages)
          PopupMenuItem<String>(
            value: language.code,
            child: Row(
              children: <Widget>[
                Icon(
                  (_translations[msg]?.containsKey(language.code) ?? false)
                      ? Icons.check
                      : Icons.translate,
                  size: 16,
                  color: shown == language.code
                      ? Theme.of(context).colorScheme.primary
                      : null,
                ),
                const SizedBox(width: 8),
                Text(_translationLanguageLabel(language)),
              ],
            ),
          ),
      ],
      child: Padding(
        padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 8),
        child: Row(
          mainAxisSize: MainAxisSize.min,
          children: <Widget>[
            Icon(
              shown != null ? Icons.visibility_off_outlined : Icons.translate,
              size: 14,
            ),
            const SizedBox(width: 4),
            Text(
              shown != null
                  ? context.tr('Show original')
                  : context.tr('Translate'),
              style: Theme.of(context).textTheme.labelLarge,
            ),
            const Icon(Icons.arrow_drop_down, size: 16),
          ],
        ),
      ),
    );
  }

  Future<bool> _applyCodeBlock(String code) async {
    if (!widget.controller.canApplyAiCode) {
      final target = _defaultApplyTarget(code);
      if (target == null) {
        if (mounted) {
          ScaffoldMessenger.of(context).showSnackBar(
            SnackBar(
              content: Text(context.tr(
                  'Open a file in the editor to apply the code.')),
              behavior: SnackBarBehavior.floating,
            ),
          );
        }
        return false;
      }
      final ok = await _confirmApplyTo(target.label);
      if (!ok || !mounted) return false;
      final applied = widget.controller.applyCodeToPath(target.path, code);
      if (!mounted || !applied) return false;
      setState(() => _appliedCode.add(code));
      widget.controller.recordAppliedAiCode(code);
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(
            content: Text('${context.tr('Applied to')} ${target.label}'),
            behavior: SnackBarBehavior.floating,
          ),
        );
      }
      return true;
    }
    // Read the mode again right before applying: the panel may have been
    // opened before the setting changed.
    final mode = await widget.controller.readAiAccessMode();
    if (!mounted) return false;
    // Ask whenever either the stored setting or the mode shown in this
    // panel is "with confirmation".
    final needsConfirm = mode == EditorController.aiAccessConfirm ||
        _accessMode == EditorController.aiAccessConfirm;
    setState(() => _accessMode = mode);
    if (needsConfirm) {
      final ok = await _confirmAiApply();
      if (!ok || !mounted) return false;
    }
    widget.controller.applyAiFixResult(code);
    if (mounted) setState(() => _appliedCode.add(code));
    widget.controller.recordAppliedAiCode(code);
    return true;
  }

  Future<void> _requestNextPart(String code) async {
    if (_busy || _continuedCode.contains(code) || !mounted) return;
    setState(() => _continuedCode.add(code));
    final prompt = Localizations.localeOf(context).languageCode == 'ru'
        ? 'Продолжи и покажи следующую часть кода. Ответь только кодом в одном блоке.'
        : 'Continue and show the next part of the code. Reply with one code block only.';
    await _send(prompt);
  }

  Widget _applyButton(String code) {
    if (_appliedCode.contains(code)) {
      return FilledButton.icon(
        onPressed: null,
        icon: const Icon(Icons.check_circle_outline, size: 14),
        label: Text(context.tr('Applied')),
        style: FilledButton.styleFrom(
          visualDensity: VisualDensity.compact,
          padding: const EdgeInsets.symmetric(horizontal: 10),
        ),
      );
    }
    return FilledButton.icon(
      onPressed: () => _applyCodeBlock(code),
      icon: const Icon(Icons.check, size: 14),
      label: Text(context.tr('Apply to editor')),
      style: FilledButton.styleFrom(
        visualDensity: VisualDensity.compact,
        padding: const EdgeInsets.symmetric(horizontal: 10),
      ),
    );
  }

  Future<void> _applyAndContinue(String code) async {
    final ok = await _applyCodeBlock(code);
    if (ok && mounted) await _requestNextPart(code);
  }

  void _skipAndContinue(String code) {
    setState(() => _skippedCode.add(code));
    _requestNextPart(code);
  }

  Widget _buildMessage(BuildContext context, AiChatMessage msg) {
    final theme = Theme.of(context);
    final isUser = msg.role == AiChatRole.user;
    final bg = isUser
        ? theme.colorScheme.primaryContainer.withValues(alpha: 0.45)
        : theme.colorScheme.surfaceContainerHighest.withValues(alpha: 0.45);
    final align = isUser ? CrossAxisAlignment.end : CrossAxisAlignment.start;
    final blocks = !isUser ? _extractCodeBlocks(msg.content) : const <String>[];
    final shownTranslation = _shownTranslation[msg];
    final displayedContent = shownTranslation != null
        ? (_translations[msg]?[shownTranslation] ?? msg.content)
        : msg.content;
    final activeChat = widget.controller.activeAiChat;
    final isStreaming = _busy &&
        !isUser &&
        activeChat != null &&
        activeChat.messages.isNotEmpty &&
        identical(activeChat.messages.last, msg);
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 4),
      child: Column(
        crossAxisAlignment: align,
        children: <Widget>[
          Container(
            constraints: const BoxConstraints(maxWidth: 320),
            padding: const EdgeInsets.all(10),
            decoration: BoxDecoration(
              color: bg,
              borderRadius: BorderRadius.circular(8),
            ),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              mainAxisSize: MainAxisSize.min,
              children: <Widget>[
                if (msg.images.isNotEmpty)
                  Padding(
                    padding: EdgeInsets.only(bottom: msg.content.trim().isEmpty ? 0 : 8),
                    child: Wrap(
                      spacing: 6,
                      runSpacing: 6,
                      children: <Widget>[
                        for (final img in msg.images)
                          Builder(builder: (context) {
                            final bytes = _decodeImage(img);
                            return IconButton.filledTonal(
                              onPressed: () => _showImageDialog(bytes, context),
                              icon: const Icon(Icons.image_outlined),
                              tooltip: context.tr('Show image'),
                            );
                          }),
                      ],
                    ),
                  ),
                if (!isUser && msg.content.trim().isEmpty && _busy)
                  _ThinkingIndicator(
                    elapsedSeconds: _elapsedSeconds,
                    onCancel: _cancelGeneration,
                  )
                else if (msg.content.trim().isNotEmpty && !(isUser && msg.content == '[image]' && msg.images.isNotEmpty))
                  _AssistantMessageContent(
                    text: displayedContent,
                    showActions: !isUser &&
                        !isStreaming &&
                        (widget.compact ||
                            widget.controller.canApplyAiCode ||
                            widget.controller.currentProject != null),
                    busy: _busy,
                    compact: widget.compact,
                    appliedCodes: _appliedCode,
                    skippedCodes: _skippedCode,
                    continuedCodes: _continuedCode,
                    onApply: _applyAndContinue,
                    onSkip: _skipAndContinue,
                    onContinue: _requestNextPart,
                    onExpand: widget.compact ? _expandChat : null,
                  ),
              ],
            ),
          ),
          if (msg.hasVersions)
            Padding(
              padding: const EdgeInsets.only(top: 2),
              child: Row(
                mainAxisSize: MainAxisSize.min,
                children: <Widget>[
                  IconButton(
                    icon: const Icon(Icons.chevron_left, size: 16),
                    visualDensity: VisualDensity.compact,
                    padding: EdgeInsets.zero,
                    constraints: const BoxConstraints(minWidth: 24, minHeight: 24),
                    tooltip: context.tr('Previous version'),
                    onPressed: !_busy && msg.activeVersion > 0
                        ? () => _switchMessageVersion(msg, msg.activeVersion - 1)
                        : null,
                  ),
                  Text(
                    '${msg.activeVersion + 1}/${msg.versions.length}',
                    style: TextStyle(fontSize: 11, color: theme.colorScheme.onSurfaceVariant),
                  ),
                  IconButton(
                    icon: const Icon(Icons.chevron_right, size: 16),
                    visualDensity: VisualDensity.compact,
                    padding: EdgeInsets.zero,
                    constraints: const BoxConstraints(minWidth: 24, minHeight: 24),
                    tooltip: context.tr('Next version'),
                    onPressed: !_busy && msg.activeVersion < msg.versions.length - 1
                        ? () => _switchMessageVersion(msg, msg.activeVersion + 1)
                        : null,
                  ),
                ],
              ),
            ),
          if (!isUser && msg.content.trim().isNotEmpty && !isStreaming)
            Padding(
              padding: const EdgeInsets.only(top: 4),
              child: Wrap(
                spacing: 6,
                runSpacing: 4,
                children: <Widget>[
                  TextButton.icon(
                    onPressed: () {
                      Clipboard.setData(ClipboardData(text: displayedContent));
                      ScaffoldMessenger.of(context).showSnackBar(
                        SnackBar(
                          content: Text(context.tr('AI result copied to clipboard.')),
                          behavior: SnackBarBehavior.floating,
                          duration: const Duration(seconds: 2),
                        ),
                      );
                    },
                    icon: const Icon(Icons.copy, size: 14),
                    label: Text(context.tr('Copy')),
                    style: TextButton.styleFrom(
                      visualDensity: VisualDensity.compact,
                      padding: const EdgeInsets.symmetric(horizontal: 8),
                    ),
                  ),
                  _translateButton(msg),
                  if (blocks.isNotEmpty &&
                      !msg.content.contains('```') &&
                      (widget.compact ||
                          widget.controller.canApplyAiCode ||
                          widget.controller.currentProject != null))
                    _applyButton(blocks.last),
                ],
              ),
            ),
          if (isUser && msg.content.trim().isNotEmpty)
            Padding(
              padding: const EdgeInsets.only(top: 4),
              child: Wrap(
                spacing: 6,
                runSpacing: 4,
                children: <Widget>[
                  TextButton.icon(
                    onPressed: _busy ? null : () => _editUserMessage(msg),
                    icon: const Icon(Icons.edit_outlined, size: 14),
                    label: Text(context.tr('Edit')),
                    style: TextButton.styleFrom(
                      visualDensity: VisualDensity.compact,
                      padding: const EdgeInsets.symmetric(horizontal: 8),
                    ),
                  ),
                  TextButton.icon(
                    onPressed: _busy
                        ? null
                        : () {
                            _input.text = msg.content;
                            _input.selection = TextSelection.collapsed(offset: _input.text.length);
                          },
                    icon: const Icon(Icons.refresh, size: 14),
                    label: Text(context.tr('Reuse')),
                    style: TextButton.styleFrom(
                      visualDensity: VisualDensity.compact,
                      padding: const EdgeInsets.symmetric(horizontal: 8),
                    ),
                  ),
                ],
              ),
            ),
        ],
      ),
    );
  }

  Widget _accessModeChip() {
    final full = _accessMode == EditorController.aiAccessFull;
    final theme = Theme.of(context);
    final color = full ? theme.colorScheme.primary : theme.colorScheme.outline;
    final label = full
        ? context.tr('Full access')
        : context.tr('With confirmation');
    return Tooltip(
      message: context.tr('AI chat settings'),
      child: InkWell(
        borderRadius: BorderRadius.circular(999),
        onTap: _showAccessModeDialog,
        child: Container(
          padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 4),
          decoration: BoxDecoration(
            borderRadius: BorderRadius.circular(999),
            border: Border.all(color: color.withValues(alpha: 0.4)),
            color: full
                ? theme.colorScheme.primaryContainer.withValues(alpha: 0.35)
                : theme.colorScheme.surfaceContainerHighest.withValues(alpha: 0.35),
          ),
          child: Row(
            mainAxisSize: MainAxisSize.min,
            children: <Widget>[
              Icon(
                full ? Icons.verified_user_outlined : Icons.fact_check_outlined,
                size: 13,
                color: full ? theme.colorScheme.primary : theme.colorScheme.onSurfaceVariant,
              ),
              const SizedBox(width: 4),
              Text(
                label,
                style: TextStyle(
                  fontSize: 11,
                  color: full ? theme.colorScheme.primary : theme.colorScheme.onSurfaceVariant,
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }

  Future<void> _showAccessModeDialog() async {
    var selection = _accessMode;
    var sendKey = _sendKeyMode;
    var autoTranslate = _autoTranslateMode;
    final promptController = TextEditingController(text: _systemPrompt);
    final result = await showDialog<({String access, String sendKey, String prompt, String autoTranslate})>(
      context: context,
      builder: (ctx) {
        return StatefulBuilder(
          builder: (ctx, setLocal) {
            Widget option({
              required bool selected,
              required IconData icon,
              required String title,
              required String subtitle,
              required VoidCallback onTap,
            }) {
              return ListTile(
                contentPadding: const EdgeInsets.symmetric(horizontal: 4),
                leading: Icon(
                  selected ? Icons.radio_button_checked : Icons.radio_button_off,
                  color: selected ? Theme.of(ctx).colorScheme.primary : null,
                ),
                title: Row(
                  children: <Widget>[
                    Icon(icon, size: 16),
                    const SizedBox(width: 6),
                    Flexible(child: Text(title)),
                  ],
                ),
                subtitle: Text(subtitle),
                selected: selected,
                onTap: onTap,
              );
            }

            return AlertDialog(
              title: Text(ctx.tr('AI chat settings')),
              content: SizedBox(
                width: 500,
                child: SingleChildScrollView(
                  child: Column(
                    mainAxisSize: MainAxisSize.min,
                    crossAxisAlignment: CrossAxisAlignment.stretch,
                    children: <Widget>[
                      Text(
                        ctx.tr('Choose how the assistant may change project documents.'),
                        style: Theme.of(ctx).textTheme.bodySmall,
                      ),
                      const SizedBox(height: 8),
                      option(
                        selected: selection == EditorController.aiAccessConfirm,
                        icon: Icons.fact_check_outlined,
                        title: ctx.tr('Edits with confirmation'),
                        subtitle: ctx.tr('Every change is applied only after you confirm it. Safer default.'),
                        onTap: () => setLocal(() => selection = EditorController.aiAccessConfirm),
                      ),
                      option(
                        selected: selection == EditorController.aiAccessFull,
                        icon: Icons.verified_user_outlined,
                        title: ctx.tr('Full project access'),
                        subtitle: ctx.tr('The assistant sees the project structure and applies changes without asking.'),
                        onTap: () => setLocal(() => selection = EditorController.aiAccessFull),
                      ),
                      const Divider(height: 20),
                      Text(
                        ctx.tr('Send message with'),
                        style: Theme.of(ctx).textTheme.bodySmall,
                      ),
                      const SizedBox(height: 8),
                      option(
                        selected: sendKey == EditorController.aiSendCtrlEnter,
                        icon: Icons.keyboard_outlined,
                        title: ctx.tr('Ctrl+Enter'),
                        subtitle: ctx.tr('Enter inserts a new line. Ctrl+Enter sends the message.'),
                        onTap: () => setLocal(() => sendKey = EditorController.aiSendCtrlEnter),
                      ),
                      option(
                        selected: sendKey == EditorController.aiSendEnter,
                        icon: Icons.keyboard_return_outlined,
                        title: ctx.tr('Enter'),
                        subtitle: ctx.tr('Enter sends the message. Shift+Enter inserts a new line.'),
                        onTap: () => setLocal(() => sendKey = EditorController.aiSendEnter),
                      ),
                      const Divider(height: 20),
                      Text(
                        ctx.tr('Auto-translate replies'),
                        style: Theme.of(ctx).textTheme.bodySmall,
                      ),
                      const SizedBox(height: 8),
                      DropdownButtonFormField<String>(
                        value: autoTranslate == EditorController.aiAutoTranslateOff ||
                                widget.controller.translationLanguages
                                    .any((l) => l.code == autoTranslate)
                            ? autoTranslate
                            : EditorController.aiAutoTranslateOff,
                        isDense: true,
                        decoration: const InputDecoration(border: OutlineInputBorder()),
                        items: <DropdownMenuItem<String>>[
                          DropdownMenuItem<String>(
                            value: EditorController.aiAutoTranslateOff,
                            child: Text(ctx.tr('Off')),
                          ),
                          for (final language in widget.controller.translationLanguages)
                            DropdownMenuItem<String>(
                              value: language.code,
                              child: Text(
                                language.localizeName
                                    ? ctx.tr(language.englishName)
                                    : language.nativeName,
                              ),
                            ),
                        ],
                        onChanged: (v) => setLocal(() => autoTranslate = v ?? EditorController.aiAutoTranslateOff),
                      ),
                      const Divider(height: 20),
                      Row(
                        children: <Widget>[
                          Expanded(
                            child: Text(
                              ctx.tr('System prompt'),
                              style: Theme.of(ctx).textTheme.bodySmall,
                            ),
                          ),
                          TextButton(
                            onPressed: () {
                              promptController.text = EditorController.defaultAiSystemPrompt;
                              setLocal(() {});
                            },
                            child: Text(ctx.tr('Reset to default')),
                          ),
                        ],
                      ),
                      const SizedBox(height: 8),
                      TextField(
                        controller: promptController,
                        minLines: 4,
                        maxLines: 10,
                        decoration: InputDecoration(
                          border: const OutlineInputBorder(),
                          hintText: ctx.tr('System prompt for the assistant...'),
                          isDense: true,
                        ),
                      ),
                    ],
                  ),
                ),
              ),
              actions: <Widget>[
                TextButton(
                  onPressed: () => Navigator.of(ctx).pop(),
                  child: Text(ctx.tr('Cancel')),
                ),
                FilledButton(
                  onPressed: () => Navigator.of(ctx).pop((
                    access: selection,
                    sendKey: sendKey,
                    prompt: promptController.text,
                    autoTranslate: autoTranslate,
                  )),
                  child: Text(ctx.tr('Save')),
                ),
              ],
            );
          },
        );
      },
    );
    if (result == null) {
      promptController.dispose();
      return;
    }
    await widget.controller.writeAiAccessMode(result.access);
    await widget.controller.writeAiSendKeyMode(result.sendKey);
    await widget.controller.writeAiSystemPrompt(result.prompt);
    await widget.controller.writeAiAutoTranslateMode(result.autoTranslate);
    final savedPrompt = await widget.controller.readAiSystemPrompt();
    promptController.dispose();
    if (!mounted) return;
    setState(() {
      _accessMode = result.access;
      _sendKeyMode = result.sendKey;
      _systemPrompt = savedPrompt;
      _autoTranslateMode = result.autoTranslate;
    });
  }

  void _switchMessageVersion(AiChatMessage msg, int version) {
    final chat = widget.controller.activeAiChat;
    if (chat == null) return;
    widget.controller.setAiChatMessageVersion(chat.id, msg, version);
    final idx = chat.messages.indexWhere((m) => identical(m, msg));
    if (idx < 0) return;
    // Keep user prompt and its answer on the same version when possible.
    if (msg.role == AiChatRole.user) {
      for (var i = idx + 1; i < chat.messages.length; i++) {
        final m = chat.messages[i];
        if (m.role == AiChatRole.assistant) {
          if (version >= 0 && version < m.versions.length) {
            widget.controller.setAiChatMessageVersion(chat.id, m, version);
          }
          break;
        }
        if (m.role == AiChatRole.user) break;
      }
    } else {
      for (var i = idx - 1; i >= 0; i--) {
        final m = chat.messages[i];
        if (m.role == AiChatRole.user) {
          if (version >= 0 && version < m.versions.length) {
            widget.controller.setAiChatMessageVersion(chat.id, m, version);
          }
          break;
        }
        if (m.role == AiChatRole.assistant) break;
      }
    }
  }

  Future<void> _editUserMessage(AiChatMessage msg) async {
    final chat = widget.controller.activeAiChat;
    if (chat == null) return;
    final textController = TextEditingController(text: msg.content);
    final result = await showDialog<String>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: Text(ctx.tr('Edit message')),
        content: SizedBox(
          width: 520,
          child: TextField(
            controller: textController,
            minLines: 3,
            maxLines: 10,
            autofocus: true,
            decoration: InputDecoration(
              border: const OutlineInputBorder(),
              hintText: ctx.tr('Message...'),
            ),
          ),
        ),
        actions: <Widget>[
          TextButton(
            onPressed: () => Navigator.of(ctx).pop(),
            child: Text(ctx.tr('Cancel')),
          ),
          FilledButton(
            onPressed: () => Navigator.of(ctx).pop(textController.text),
            child: Text(ctx.tr('Save')),
          ),
        ],
      ),
    );
    textController.dispose();
    if (result == null) return;
    final next = result.trim();
    if (next.isEmpty || next == msg.content) return;
    if (_busy) return;

    // Keep the old prompt as a version, add edited prompt as a new version.
    msg.addVersion(next, select: true);

    // Find paired assistant response (next assistant message after this one).
    final msgIndex = chat.messages.indexWhere((m) => identical(m, msg));
    AiChatMessage? assistant;
    if (msgIndex >= 0) {
      for (var i = msgIndex + 1; i < chat.messages.length; i++) {
        if (chat.messages[i].role == AiChatRole.assistant) {
          assistant = chat.messages[i];
          break;
        }
        if (chat.messages[i].role == AiChatRole.user) break;
      }
    }
    if (assistant == null) {
      assistant = AiChatMessage(
        role: AiChatRole.assistant,
        content: '',
        timestamp: DateTime.now(),
      );
      widget.controller.addAiChatMessage(chat.id, assistant);
    } else {
      assistant.addVersion('', select: true);
      widget.controller.notifyAiChatsChanged();
    }

    final history = msgIndex >= 0
        ? chat.messages.take(msgIndex).toList(growable: false)
        : <AiChatMessage>[];

    widget.controller.persistAiChats();
    final indexHits = await _searchProjectIndex(next);
    await _runGeneration(
      chat: chat,
      assistant: assistant,
      promptText: next,
      images: msg.images,
      history: history,
      indexHits: indexHits,
    );
  }

  Future<bool> _confirmAiApply() async {
    final result = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: Text(ctx.tr('Apply changes?')),
        content: Text(ctx.tr(
            'The assistant code will replace the content of the current document. Continue?')),
        actions: <Widget>[
          TextButton(
            onPressed: () => Navigator.of(ctx).pop(false),
            child: Text(ctx.tr('Cancel')),
          ),
          FilledButton(
            onPressed: () => Navigator.of(ctx).pop(true),
            child: Text(ctx.tr('Apply')),
          ),
        ],
      ),
    );
    return result == true;
  }

  /// Picks the project file an AI code block should go to when no editor is
  /// open to apply it directly.
  ({String path, String label})? _defaultApplyTarget(String code) {
    final project = widget.controller.currentProject;
    if (project == null) return null;
    final trimmed = code.trim();
    final lower = trimmed.toLowerCase();
    final looksFxml = trimmed.startsWith('<') ||
        (lower.contains('fx:id=') && !lower.contains('class '));
    final pkgDir = JavaGenerator.packageDir(project);
    if (looksFxml) {
      final scene =
          project.mainScene ?? (project.scenes.isEmpty ? null : project.scenes.first);
      if (scene != null) {
        return (
          path: 'src/main/resources/$pkgDir/${scene.name}.fxml',
          label: '${scene.name}.fxml',
        );
      }
    }
    final known = <String>{
      for (final f in JavaGenerator.generate(project, applyOverrides: false))
        f.path,
      ...project.sourceOverrides.keys,
    };
    final controllerPath =
        'src/main/java/$pkgDir/${project.mainClass}Controller.java';
    final mainPath = 'src/main/java/$pkgDir/${project.mainClass}.java';
    if (known.contains(controllerPath)) {
      return (
        path: controllerPath,
        label: '${project.mainClass}Controller.java',
      );
    }
    return (path: mainPath, label: '${project.mainClass}.java');
  }

  Future<bool> _confirmApplyTo(String label) async {
    final result = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: Text(ctx.tr('Apply changes?')),
        content: Text(
          '${ctx.tr('The assistant code will be written to')} $label. '
          '${ctx.tr('Continue?')}',
        ),
        actions: <Widget>[
          TextButton(
            onPressed: () => Navigator.of(ctx).pop(false),
            child: Text(ctx.tr('Cancel')),
          ),
          FilledButton(
            onPressed: () => Navigator.of(ctx).pop(true),
            child: Text(ctx.tr('Apply')),
          ),
        ],
      ),
    );
    return result == true;
  }

  Widget _modelAttachmentBadge() {
    final supported = _modelSupportsImageAttachments(_selectedModelId);
    final theme = Theme.of(context);
    final color = supported ? theme.colorScheme.primary : theme.colorScheme.outline;
    final text = supported
        ? context.tr('Attachments: images (PNG, JPG, WEBP, GIF)')
        : context.tr('Attachments: images not supported by this model');
    return Tooltip(
      message: text,
      child: Container(
        padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 4),
        decoration: BoxDecoration(
          borderRadius: BorderRadius.circular(999),
          border: Border.all(color: color.withValues(alpha: 0.4)),
          color: supported
              ? theme.colorScheme.primaryContainer.withValues(alpha: 0.35)
              : theme.colorScheme.surfaceContainerHighest.withValues(alpha: 0.35),
        ),
        child: Row(
          mainAxisSize: MainAxisSize.min,
          children: <Widget>[
            Icon(
              supported ? Icons.image_outlined : Icons.hide_image_outlined,
              size: 14,
              color: color,
            ),
            const SizedBox(width: 6),
            ConstrainedBox(
              constraints: const BoxConstraints(maxWidth: 260),
              child: Text(
                text,
                style: TextStyle(fontSize: 11, color: color),
                overflow: TextOverflow.ellipsis,
              ),
            ),
          ],
        ),
      ),
    );
  }

  Widget _modelPicker() {
    if (_loadingModels) {
      return const SizedBox(
        height: 32,
        child: Align(
          alignment: Alignment.centerLeft,
          child: SizedBox(
            width: 14,
            height: 14,
            child: CircularProgressIndicator(strokeWidth: 2),
          ),
        ),
      );
    }
    final all = _allModelIdsCurrent;
    final value = all.contains(_selectedModelId) ? _selectedModelId : (all.isEmpty ? null : all.first);
    final label = value == null ? context.tr('Model') : _modelLabel(value);

    return Align(
      alignment: Alignment.centerLeft,
      child: MenuAnchor(
        builder: (context, controller, child) {
          return OutlinedButton.icon(
            onPressed: () {
              if (controller.isOpen) {
                controller.close();
              } else {
                controller.open();
              }
            },
            icon: const Icon(Icons.smart_toy_outlined, size: 16),
            label: ConstrainedBox(
              constraints: const BoxConstraints(maxWidth: 220),
              child: Text(label, overflow: TextOverflow.ellipsis, style: const TextStyle(fontSize: 12)),
            ),
            style: OutlinedButton.styleFrom(
              visualDensity: VisualDensity.compact,
              padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 6),
              tapTargetSize: MaterialTapTargetSize.shrinkWrap,
            ),
          );
        },
        menuChildren: <Widget>[
          if (all.isEmpty)
            MenuItemButton(
              onPressed: null,
              child: Text(context.tr('No models found. Is Ollama running?')),
            ),
          for (final id in all)
            MenuItemButton(
              onPressed: () {
                setState(() => _selectedModelId = id);
                widget.controller.writeAiModel(id);
              },
              leadingIcon: Icon(
                id == value ? Icons.radio_button_checked : Icons.radio_button_unchecked,
                size: 18,
              ),
              child: Text(_modelLabel(id), overflow: TextOverflow.ellipsis),
            ),
          const Divider(height: 8),
          MenuItemButton(
            onPressed: _showManageModelsDialog,
            leadingIcon: const Icon(Icons.tune, size: 18),
            child: Text(context.tr('Manage models')),
          ),
          MenuItemButton(
            onPressed: _addCustomModel,
            leadingIcon: const Icon(Icons.add, size: 18),
            child: Text(context.tr('Add model')),
          ),
          if (value != null && _isCustomModelId(value)) ...<Widget>[
            MenuItemButton(
              onPressed: _editSelectedCustomModel,
              leadingIcon: const Icon(Icons.edit_outlined, size: 18),
              child: Text(context.tr('Edit model')),
            ),
            MenuItemButton(
              onPressed: _removeSelectedCustomModel,
              leadingIcon: const Icon(Icons.delete_outline, size: 18),
              child: Text(context.tr('Delete model')),
            ),
          ],
        ],
      ),
    );
  }
}

class _ThinkingIndicator extends StatefulWidget {
  const _ThinkingIndicator({required this.elapsedSeconds, this.onCancel});
  final int elapsedSeconds;
  final VoidCallback? onCancel;

  @override
  State<_ThinkingIndicator> createState() => _ThinkingIndicatorState();
}

class _ThinkingIndicatorState extends State<_ThinkingIndicator>
    with SingleTickerProviderStateMixin {
  late final AnimationController _controller;

  @override
  void initState() {
    super.initState();
    _controller = AnimationController(
      vsync: this,
      duration: const Duration(milliseconds: 1200),
    )..repeat();
  }

  @override
  void dispose() {
    _controller.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final color = theme.colorScheme.primary;
    return Row(
      mainAxisSize: MainAxisSize.min,
      children: <Widget>[
        SizedBox(
          width: 36,
          height: 16,
          child: AnimatedBuilder(
            animation: _controller,
            builder: (context, _) {
              return Row(
                mainAxisAlignment: MainAxisAlignment.spaceEvenly,
                children: List<Widget>.generate(3, (i) {
                  final t = (_controller.value - i * 0.2) % 1.0;
                  final scale = 0.45 + 0.55 * (0.5 - (t - 0.5).abs()) * 2;
                  final opacity = 0.35 + 0.65 * (0.5 - (t - 0.5).abs()) * 2;
                  return Opacity(
                    opacity: opacity.clamp(0.25, 1.0),
                    child: Transform.scale(
                      scale: scale.clamp(0.5, 1.0),
                      child: Container(
                        width: 8,
                        height: 8,
                        decoration: BoxDecoration(
                          color: color,
                          shape: BoxShape.circle,
                        ),
                      ),
                    ),
                  );
                }),
              );
            },
          ),
        ),
        const SizedBox(width: 8),
        Text(
          '${context.tr('Thinking...')} ${widget.elapsedSeconds}s',
          style: TextStyle(
            fontSize: 12,
            color: theme.colorScheme.onSurfaceVariant,
          ),
        ),
        if (widget.onCancel != null) ...<Widget>[
          const SizedBox(width: 8),
          TextButton.icon(
            onPressed: widget.onCancel,
            icon: const Icon(Icons.stop_circle_outlined, size: 14),
            label: Text(
              context.tr('Cancel'),
              style: const TextStyle(fontSize: 12),
            ),
            style: TextButton.styleFrom(
              visualDensity: VisualDensity.compact,
              padding: const EdgeInsets.symmetric(horizontal: 6),
            ),
          ),
        ],
      ],
    );
  }
}
class _AssistantMessageContent extends StatelessWidget {
  const _AssistantMessageContent({
    required this.text,
    this.showActions = false,
    this.busy = false,
    this.compact = false,
    this.appliedCodes = const <String>{},
    this.skippedCodes = const <String>{},
    this.continuedCodes = const <String>{},
    this.onApply,
    this.onSkip,
    this.onContinue,
    this.onExpand,
  });

  final String text;
  final bool showActions;
  final bool busy;
  final bool compact;
  final Set<String> appliedCodes;
  final Set<String> skippedCodes;
  final Set<String> continuedCodes;
  final Future<void> Function(String)? onApply;
  final void Function(String)? onSkip;
  final Future<void> Function(String)? onContinue;
  final VoidCallback? onExpand;

  @override
  Widget build(BuildContext context) {
    final segments = _parseSegments(text);
    if (segments.isEmpty) {
      return SelectableText(text, style: const TextStyle(fontSize: 13));
    }
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: <Widget>[
        for (final seg in segments)
          if (seg.isCode)
            _CodeBlock(
              code: seg.content,
              language: seg.language,
              showActions: showActions,
              busy: busy,
              compact: compact,
              applied: appliedCodes.contains(seg.content),
              skipped: skippedCodes.contains(seg.content),
              continued: continuedCodes.contains(seg.content),
              onApply: onApply,
              onSkip: onSkip,
              onContinue: onContinue,
              onExpand: onExpand,
            )
          else if (seg.content.trim().isNotEmpty)
            Padding(
              padding: const EdgeInsets.only(bottom: 6),
              child: _MarkdownText(text: seg.content.trim()),
            ),
      ],
    );
  }

  static List<_MessageSegment> _parseSegments(String text) {
    final re = RegExp(r'```([^\n`]*)\n?([\s\S]*?)```', multiLine: true);
    final segments = <_MessageSegment>[];
    var last = 0;
    for (final m in re.allMatches(text)) {
      if (m.start > last) {
        final plain = text.substring(last, m.start);
        if (plain.trim().isNotEmpty) {
          segments.add(_MessageSegment(content: plain, isCode: false));
        }
      }
      final lang = (m.group(1) ?? '').trim();
      final code = (m.group(2) ?? '').replaceAll(RegExp(r'\n$'), '');
      segments.add(_MessageSegment(content: code, isCode: true, language: lang));
      last = m.end;
    }
    if (last < text.length) {
      final tail = text.substring(last);
      if (tail.trim().isNotEmpty) {
        segments.add(_MessageSegment(content: tail, isCode: false));
      }
    }
    if (segments.isEmpty && text.trim().isNotEmpty) {
      segments.add(_MessageSegment(content: text, isCode: false));
    }
    return segments;
  }
}

class _MessageSegment {
  const _MessageSegment({required this.content, required this.isCode, this.language = ''});
  final String content;
  final bool isCode;
  final String language;
}

class _CodeBlock extends StatelessWidget {
  const _CodeBlock({
    required this.code,
    required this.language,
    this.showActions = false,
    this.busy = false,
    this.compact = false,
    this.applied = false,
    this.skipped = false,
    this.continued = false,
    this.onApply,
    this.onSkip,
    this.onContinue,
    this.onExpand,
  });

  final String code;
  final String language;
  final bool showActions;
  final bool busy;
  final bool compact;
  final bool applied;
  final bool skipped;
  final bool continued;
  final Future<void> Function(String)? onApply;
  final void Function(String)? onSkip;
  final Future<void> Function(String)? onContinue;
  final VoidCallback? onExpand;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final isDark = theme.brightness == Brightness.dark;
    final bg = isDark ? const Color(0xFF1E1E1E) : const Color(0xFFF6F8FA);
    final border = isDark ? const Color(0xFF3C3C3C) : const Color(0xFFD0D7DE);
    final headerBg = isDark ? const Color(0xFF2D2D2D) : const Color(0xFFEAEEF2);
    final label = language.isEmpty ? 'code' : language;
    return Container(
      width: double.infinity,
      margin: const EdgeInsets.only(bottom: 8),
      decoration: BoxDecoration(
        color: bg,
        borderRadius: BorderRadius.circular(8),
        border: Border.all(color: border),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: <Widget>[
          Container(
            padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 4),
            decoration: BoxDecoration(
              color: headerBg,
              borderRadius: const BorderRadius.vertical(top: Radius.circular(7)),
            ),
            child: Row(
              children: <Widget>[
                Text(
                  label,
                  style: TextStyle(
                    fontSize: 11,
                    fontWeight: FontWeight.w600,
                    color: theme.colorScheme.onSurfaceVariant,
                  ),
                ),
                const Spacer(),
                InkWell(
                  borderRadius: BorderRadius.circular(4),
                  onTap: () {
                    Clipboard.setData(ClipboardData(text: code));
                    ScaffoldMessenger.of(context).showSnackBar(
                      SnackBar(
                        content: Text(context.tr('AI result copied to clipboard.')),
                        behavior: SnackBarBehavior.floating,
                        duration: const Duration(seconds: 2),
                      ),
                    );
                  },
                  child: Padding(
                    padding: const EdgeInsets.symmetric(horizontal: 4, vertical: 2),
                    child: Row(
                      mainAxisSize: MainAxisSize.min,
                      children: <Widget>[
                        Icon(Icons.copy, size: 13, color: theme.colorScheme.onSurfaceVariant),
                        const SizedBox(width: 4),
                        Text(
                          context.tr('Copy'),
                          style: TextStyle(fontSize: 11, color: theme.colorScheme.onSurfaceVariant),
                        ),
                      ],
                    ),
                  ),
                ),
              ],
            ),
          ),
          SingleChildScrollView(
            scrollDirection: Axis.horizontal,
            padding: const EdgeInsets.all(10),
            child: SelectableText(
              code,
              style: TextStyle(
                fontFamily: 'monospace',
                fontSize: 12.5,
                height: 1.45,
                color: isDark ? const Color(0xFFD4D4D4) : const Color(0xFF24292F),
              ),
            ),
          ),
          if (showActions)
            _CodeActionBar(
              code: code,
              compact: compact,
              busy: busy,
              applied: applied,
              skipped: skipped,
              continued: continued,
              onApply: onApply,
              onSkip: onSkip,
              onContinue: onContinue,
              onExpand: onExpand,
            ),
        ],
      ),
    );
  }
}

class _CodeActionBar extends StatelessWidget {
  const _CodeActionBar({
    required this.code,
    required this.compact,
    required this.busy,
    required this.applied,
    required this.skipped,
    required this.continued,
    this.onApply,
    this.onSkip,
    this.onContinue,
    this.onExpand,
  });

  final String code;
  final bool compact;
  final bool busy;
  final bool applied;
  final bool skipped;
  final bool continued;
  final Future<void> Function(String)? onApply;
  final void Function(String)? onSkip;
  final Future<void> Function(String)? onContinue;
  final VoidCallback? onExpand;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 4),
      decoration: BoxDecoration(
        color: theme.colorScheme.surfaceContainerHighest.withValues(alpha: 0.2),
        border: Border(
          top: BorderSide(color: theme.dividerColor.withValues(alpha: 0.5)),
        ),
      ),
      child: Wrap(
        spacing: 6,
        runSpacing: 4,
        crossAxisAlignment: WrapCrossAlignment.center,
        children: <Widget>[
          if (compact)
            FilledButton.icon(
              onPressed: onExpand,
              icon: const Icon(Icons.open_in_full, size: 13),
              label: Text(context.tr('Open in full chat')),
              style: FilledButton.styleFrom(
                visualDensity: VisualDensity.compact,
                padding: const EdgeInsets.symmetric(horizontal: 8),
              ),
            )
          else
            FilledButton.icon(
              onPressed: applied || busy || onApply == null
                  ? null
                  : () => onApply!(code),
              icon: Icon(
                applied ? Icons.check_circle_outline : Icons.check,
                size: 13,
              ),
              label: Text(context.tr(applied ? 'Applied' : 'Apply')),
              style: FilledButton.styleFrom(
                visualDensity: VisualDensity.compact,
                padding: const EdgeInsets.symmetric(horizontal: 8),
              ),
            ),
          TextButton.icon(
            onPressed: skipped || continued || busy || onSkip == null
                ? null
                : () => onSkip!(code),
            icon: const Icon(Icons.skip_next, size: 13),
            label: Text(context.tr(skipped ? 'Skipped' : 'Skip')),
            style: TextButton.styleFrom(
              visualDensity: VisualDensity.compact,
              padding: const EdgeInsets.symmetric(horizontal: 6),
            ),
          ),
          TextButton.icon(
            onPressed: continued || busy || onContinue == null
                ? null
                : () => onContinue!(code),
            icon: const Icon(Icons.arrow_forward, size: 13),
            label: Text(context.tr('Continue')),
            style: TextButton.styleFrom(
              visualDensity: VisualDensity.compact,
              padding: const EdgeInsets.symmetric(horizontal: 6),
            ),
          ),
        ],
      ),
    );
  }
}
class _MarkdownText extends StatelessWidget {
  const _MarkdownText({required this.text});
  final String text;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final lines = text.replaceAll('\r\n', '\n').split('\n');
    final children = <Widget>[];
    final para = <String>[];

    void flushPara() {
      if (para.isEmpty) return;
      final t = para.join('\n').trim();
      para.clear();
      if (t.isEmpty) return;
      children.add(SelectableText.rich(
        _inlineSpans(t, theme),
        style: const TextStyle(fontSize: 13, height: 1.4),
      ));
    }

    for (final raw in lines) {
      final line = raw;
      final mHeading = RegExp(r'^(#{1,6})\s+(.*)$').firstMatch(line.trimLeft());
      final mBullet = RegExp(r'^(\s*)[-*]\s+(.*)$').firstMatch(line);
      final mNum = RegExp(r'^(\s*)(\d+)[.)]\s+(.*)$').firstMatch(line);
      if (mHeading != null) {
        flushPara();
        final level = mHeading.group(1)!.length;
        final content = mHeading.group(2) ?? '';
        if (children.isNotEmpty) children.add(const SizedBox(height: 6));
        final fontSize = switch (level) {
          1 => 18.0,
          2 => 16.0,
          3 => 14.5,
          4 => 13.5,
          _ => 13.0,
        };
        children.add(SelectableText.rich(
          _inlineSpans(content, theme, boldAll: true),
          style: TextStyle(fontSize: fontSize, height: 1.3, fontWeight: FontWeight.w700),
        ));
      } else if (mBullet != null) {
        flushPara();
        final indent = (mBullet.group(1) ?? '').length;
        final content = mBullet.group(2) ?? '';
        children.add(_listItem(context, '•', content, indent));
      } else if (mNum != null) {
        flushPara();
        final indent = (mNum.group(1) ?? '').length;
        final num = mNum.group(2) ?? '1';
        final content = mNum.group(3) ?? '';
        children.add(_listItem(context, '$num.', content, indent));
      } else if (line.trim().isEmpty) {
        flushPara();
        if (children.isNotEmpty) children.add(const SizedBox(height: 4));
      } else {
        para.add(line);
      }
    }
    flushPara();

    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: children,
    );
  }

  Widget _listItem(BuildContext context, String marker, String content, int indent) {
    final theme = Theme.of(context);
    final leftPad = (indent ~/ 2) * 14.0;
    final isKey = content.trim().endsWith(':') && content.trim().length < 60;
    return Padding(
      padding: EdgeInsets.only(left: leftPad, bottom: 3),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: <Widget>[
          SizedBox(
            width: 18,
            child: Text(
              marker,
              style: TextStyle(fontSize: 13, height: 1.4, color: theme.colorScheme.primary),
            ),
          ),
          Expanded(
            child: SelectableText.rich(
              _inlineSpans(content, theme, boldAll: isKey),
              style: const TextStyle(fontSize: 13, height: 1.4),
            ),
          ),
        ],
      ),
    );
  }

  static TextSpan _inlineSpans(String text, ThemeData theme, {bool boldAll = false}) {
    final spans = <InlineSpan>[];
    final re = RegExp(r'`([^`]+)`');
    var last = 0;
    for (final m in re.allMatches(text)) {
      if (m.start > last) {
        _appendFormattedText(spans, text.substring(last, m.start));
      }
      spans.add(TextSpan(
        text: m.group(1),
        style: TextStyle(
          fontFamily: 'monospace',
          fontSize: 12.5,
          backgroundColor: theme.colorScheme.surfaceContainerHighest.withValues(alpha: 0.7),
          color: theme.colorScheme.onSurface,
        ),
      ));
      last = m.end;
    }
    if (last < text.length) {
      _appendFormattedText(spans, text.substring(last));
    }
    if (spans.isEmpty) _appendFormattedText(spans, text);
    return TextSpan(
      style: TextStyle(fontWeight: boldAll ? FontWeight.w600 : FontWeight.normal),
      children: spans,
    );
  }

  static void _appendFormattedText(List<InlineSpan> spans, String text) {
    final boldRe = RegExp(r'\*\*(.+?)\*\*|__(.+?)__');
    var last = 0;
    for (final m in boldRe.allMatches(text)) {
      if (m.start > last) {
        spans.add(TextSpan(text: text.substring(last, m.start)));
      }
      final boldText = m.group(1) ?? m.group(2) ?? '';
      spans.add(TextSpan(
        text: boldText,
        style: const TextStyle(fontWeight: FontWeight.w700),
      ));
      last = m.end;
    }
    if (last < text.length) {
      spans.add(TextSpan(text: text.substring(last)));
    }
    if (last == 0 && text.isEmpty) {
      spans.add(const TextSpan(text: ''));
    }
  }
}
