import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../../build/build_client.dart';
import '../../editor/code_validator.dart';
import '../../editor/editor_controller.dart';
import '../../l10n/app_localizations.dart';
import 'highlighting_text_controller.dart';
import 'markdown_parser.dart';
import 'source_view.dart' show CheckSnapshot, CompilationHistoryDialog;

/// Markdown editor with live preview. The left pane is an editable text
/// field, the right pane renders the Markdown as Flutter widgets in
/// real time.
class MarkdownEditor extends StatefulWidget {
  const MarkdownEditor({super.key, required this.controller});

  final EditorController controller;

  @override
  State<MarkdownEditor> createState() => _MarkdownEditorState();
}

class _MarkdownEditorState extends State<MarkdownEditor> {
  late final HighlightingTextEditingController _text =
      HighlightingTextEditingController(
    text: widget.controller.codeContent,
    language: HighlightLanguage.markdown,
  );
  final FocusNode _focusNode = FocusNode();
  final ScrollController _editorScrollController = ScrollController();
  final ScrollController _gutterScrollController = ScrollController();
  bool _syncingScroll = false;
  int _lastEpoch = 0;
  late ValidationResult _validation = _validate(_text.text);
  OverlayEntry? _overlayEntry;
  List<String> _suggestions = <String>[];
  int _suggestionStart = 0;
  double _previewFraction = 0.5;
  final List<CheckSnapshot> _checkHistory = <CheckSnapshot>[];
  Timer? _checkRecordTimer;

  static const List<String> _mdSuggestions = <String>[
    '# Heading 1',
    '## Heading 2',
    '### Heading 3',
    '#### Heading 4',
    '- List item',
    '- [ ] Task item',
    '- [x] Done item',
    '1. Numbered item',
    '> Blockquote',
    '---',
    '**bold**',
    '*italic*',
    '***bold italic***',
    '`inline code`',
    '```\ncode\n```',
    '[text](url)',
    '![alt](url)',
    '| Column | Column |\n| --- | --- |\n| Value | Value |',
    '<details>\n<summary>Details</summary>\n\n</details>',
  ];

  @override
  void initState() {
    super.initState();
    _lastEpoch = widget.controller.codeEpoch;
    _text.addListener(_onChanged);
    widget.controller.addListener(_onControllerChanged);
    _focusNode.addListener(_onFocusChanged);
    _editorScrollController.addListener(_onEditorScroll);
    widget.controller.aiFixHandler = _fixWithAi;
    widget.controller.aiApplyHandler = _applyAiSuggestion;
    _recordLocalCheckSnapshot(_text.text, _validation);
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted) _syncHighlighting();
    });
  }

  void _syncHighlighting() {
    final dark = Theme.of(context).brightness == Brightness.dark;
    if (_text.dark != dark || _text.language != HighlightLanguage.markdown) {
      _text.dark = dark;
      _text.language = HighlightLanguage.markdown;
      _text.refresh();
    }
  }

  void _onEditorScroll() {
    if (_syncingScroll) return;
    if (!_gutterScrollController.hasClients ||
        !_editorScrollController.hasClients) {
      return;
    }
    _syncingScroll = true;
    final target = _editorScrollController.offset.clamp(
      0.0,
      _gutterScrollController.position.maxScrollExtent,
    );
    _gutterScrollController.jumpTo(target);
    _syncingScroll = false;
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    _syncHighlighting();
  }

  @override
  void dispose() {
    _checkRecordTimer?.cancel();
    _editorScrollController.removeListener(_onEditorScroll);
    _hideSuggestions();
    if (identical(widget.controller.aiFixHandler, _fixWithAi)) {
      widget.controller.aiFixHandler = null;
    }
    if (identical(widget.controller.aiApplyHandler, _applyAiSuggestion)) {
      widget.controller.aiApplyHandler = null;
    }
    widget.controller.removeListener(_onControllerChanged);
    _text.removeListener(_onChanged);
    _focusNode.removeListener(_onFocusChanged);
    _text.dispose();
    _focusNode.dispose();
    _editorScrollController.dispose();
    _gutterScrollController.dispose();
    super.dispose();
  }

  void _onControllerChanged() {
    if (!mounted) return;
    final epoch = widget.controller.codeEpoch;
    if (epoch != _lastEpoch) {
      _lastEpoch = epoch;
      _text.text = widget.controller.codeContent;
      _validation = _validate(_text.text);
      _recordLocalCheckSnapshot(_text.text, _validation);
      _syncHighlighting();
      setState(() {});
    } else {
      _syncHighlighting();
    }
  }

  void _onChanged() {
    final validation = _validate(_text.text);
    setState(() {
      _validation = validation;
    });
    widget.controller.applyCode(_text.text);
    _updateSuggestions(_text.text);
    _scheduleRecordLocalCheck(_text.text, validation);
  }

  bool _apply() {
    if (!_validation.isValid) {
      final error = _validation.errors.first;
      _showMessage(error.render(context.tr));
      return false;
    }
    final controller = widget.controller;
    final ok = controller.applyCode(_text.text);
    setState(() {
      _validation = _validate(_text.text);
    });
    _showMessage(
        ok ? context.tr('Markdown source applied.') : context.tr('Apply failed.'));
    return ok;
  }

  void _showMessage(String message) {
    ScaffoldMessenger.of(context)
      ..hideCurrentSnackBar()
      ..showSnackBar(SnackBar(
        content: Text(message),
        behavior: SnackBarBehavior.floating,
        duration: const Duration(seconds: 2),
      ));
  }

  void _applyAiSuggestion(String fixed) {
    if (!mounted) return;
    _text.text = fixed;
    final validation = _validate(_text.text);
    setState(() {
      _validation = validation;
    });
    widget.controller.applyCode(_text.text);
    _recordLocalCheckSnapshot(_text.text, validation);
  }

  Future<void> _fixWithAi() async {
    widget.controller.openAiFixPanel(
      newChat: true,
      path: widget.controller.codePath,
      source: _text.text,
      errors: _validation.issues.map((i) => i.toString()).toList(),
      onApply: _applyAiSuggestion,
    );
  }

  ValidationResult _validate(String source) =>
      CodeValidator.validateMarkdown(source);

  void _scheduleRecordLocalCheck(String content, ValidationResult validation) {
    _checkRecordTimer?.cancel();
    _checkRecordTimer = Timer(const Duration(milliseconds: 800), () {
      if (!mounted) return;
      _recordLocalCheckSnapshot(content, validation);
    });
  }

  void _recordLocalCheckSnapshot(String content, ValidationResult validation) {
    final path = widget.controller.codePath;
    if (path.isEmpty) return;
    final contentHash = _stableContentHash(content);
    final issues = validation.issues
        .map((e) => ValidationIssue(
              e.message,
              line: e.line,
              column: e.column,
              severity: e.severity,
            ))
        .toList(growable: false);
    final snapshot = CheckSnapshot(
      time: DateTime.now(),
      issues: issues,
      contentHash: contentHash,
      content: content,
    );
    setState(() {
      if (_checkHistory.isNotEmpty &&
          _checkHistory.first.contentHash == snapshot.contentHash &&
          _checkHistory.first.issues.length == snapshot.issues.length) {
        // Skip identical consecutive snapshot.
      } else {
        _checkHistory.insert(0, snapshot);
        if (_checkHistory.length > 20) {
          _checkHistory.removeRange(20, _checkHistory.length);
        }
      }
    });

    final diagnostics = validation.issues
        .map((e) => BuildDiagnostic(
              file: path,
              line: e.line ?? 1,
              column: e.column ?? 1,
              kind: e.isError ? 'error' : 'warning',
              message: e.message,
            ))
        .toList(growable: false);
    // ignore: discarded_futures
    widget.controller.recordFileCheck(
      file: path,
      diagnostics: diagnostics,
      contentHash: contentHash,
      content: content,
    );
  }

  Future<void> _showCompilationHistoryDialog() async {
    final path = widget.controller.codePath;
    if (!mounted || path.isEmpty) return;
    await showDialog<void>(
      context: context,
      builder: (dialogContext) {
        return CompilationHistoryDialog(
          path: path,
          controller: widget.controller,
          localSnapshots: () => List<CheckSnapshot>.from(_checkHistory),
        );
      },
    );
  }

  String _stableContentHash(String s) {
    var h1 = 0;
    var h2 = 0;
    for (var i = 0; i < s.length; i++) {
      final c = s.codeUnitAt(i);
      h1 = (h1 * 31 + c) & 0x7fffffff;
      h2 = (h2 * 131 + c + i) & 0x7fffffff;
    }
    return '${h1.toRadixString(16)}-${h2.toRadixString(16)}-${s.length}';
  }

  void _onFocusChanged() {
    if (!_focusNode.hasFocus) _hideSuggestions();
  }

  void _updateSuggestions(String value) {
    _hideSuggestions();
    if (!_focusNode.hasFocus) return;
    final sel = _text.selection;
    if (!sel.isValid || sel.baseOffset != sel.extentOffset) return;
    final cursor = sel.baseOffset;
    if (cursor <= 0 || cursor > value.length) return;

    // Prefix-based suggestions (typing words).
    var start = cursor;
    while (start > 0) {
      final c = value.codeUnitAt(start - 1);
      final isAlpha = (c >= 65 && c <= 90) || (c >= 97 && c <= 122);
      final isDigit = c >= 48 && c <= 57;
      final isOther = c == 35 || c == 95 || c == 45 || c == 42 || c == 91 || c == 33; // # _ - * [ !
      if (isAlpha || isDigit || isOther) {
        start--;
      } else {
        break;
      }
    }
    final prefix = value.substring(start, cursor);
    if (prefix.isNotEmpty) {
      final lower = prefix.toLowerCase();
      final matches = <String>[];
      final seen = <String>{};
      for (final s in _mdSuggestions) {
        final sl = s.toLowerCase();
        if (sl == lower) continue;
        // Match by prefix or by contained keyword for convenience.
        if ((sl.startsWith(lower) ||
                sl.contains(lower) ||
                s.replaceAll(RegExp(r'[^a-zA-Z]'), '').toLowerCase().startsWith(
                    lower.replaceAll(RegExp(r'[^a-zA-Z]'), ''))) &&
            seen.add(s)) {
          matches.add(s);
        }
      }
      if (matches.isNotEmpty) {
        _suggestions = matches.take(10).toList();
        _suggestionStart = start;
        _showSuggestions();
        return;
      }
    }

    // Fallback: single-character triggers.
    final ch = value[cursor - 1];
    List<String> suggs;
    switch (ch) {
      case '#':
        suggs = <String>['# ', '## ', '### ', '#### '];
        break;
      case '*':
        suggs = <String>['**bold**', '*italic*', '***bold italic***'];
        break;
      case '-':
        suggs = <String>['- ', '- [ ] '];
        break;
      case '>':
        suggs = <String>['> '];
        break;
      case '`':
        suggs = <String>['`code`', '```\ncode\n```'];
        break;
      case '[':
        suggs = <String>['[text](url)'];
        break;
      case '!':
        suggs = <String>['![alt](url)'];
        break;
      default:
        suggs = <String>[];
    }
    if (suggs.isEmpty) return;
    _suggestions = suggs;
    _suggestionStart = cursor - 1;
    _showSuggestions();
  }

  void _showSuggestions() {
    _hideSuggestions();
    final pos = _caretGlobalPosition();
    if (pos == null) return;
    _overlayEntry = OverlayEntry(
      builder: (ctx) => Positioned(
        left: pos.dx,
        top: pos.dy + 20,
        child: Material(
          elevation: 4,
          borderRadius: BorderRadius.circular(4),
          child: ConstrainedBox(
            constraints: const BoxConstraints(maxWidth: 240, maxHeight: 200),
            child: ListView.builder(
              shrinkWrap: true,
              padding: EdgeInsets.zero,
              itemCount: _suggestions.length,
              itemBuilder: (ctx, i) => InkWell(
                onTap: () => _applySuggestion(_suggestions[i]),
                child: Padding(
                  padding:
                      const EdgeInsets.symmetric(horizontal: 8, vertical: 6),
                  child: Text(
                    _suggestions[i],
                    style: const TextStyle(
                      fontFamily: 'monospace',
                      fontSize: 12,
                    ),
                  ),
                ),
              ),
            ),
          ),
        ),
      ),
    );
    Overlay.of(context).insert(_overlayEntry!);
  }

  void _applySuggestion(String snippet) {
    _hideSuggestions();
    final cursor = _text.selection.baseOffset;
    final text = _text.text;
    final start = _suggestionStart.clamp(0, cursor.clamp(0, text.length));
    final end = cursor.clamp(0, text.length);
    final newText = text.substring(0, start) + snippet + text.substring(end);
    var caret = start + snippet.length;
    // Place caret inside common placeholders for convenience.
    final placeholders = <String>['text', 'url', 'alt', 'code', 'Heading 1', 'Heading 2', 'Heading 3', 'Heading 4', 'List item', 'Task item', 'Done item', 'Numbered item', 'Blockquote', 'Column', 'Value', 'Details'];
    for (final p in placeholders) {
      final idx = snippet.indexOf(p);
      if (idx >= 0) {
        caret = start + idx;
        break;
      }
    }
    _text.value = TextEditingValue(
      text: newText,
      selection: TextSelection.collapsed(offset: caret),
    );
  }

  void _hideSuggestions() {
    _overlayEntry?.remove();
    _overlayEntry = null;
  }

  Offset? _caretGlobalPosition() {
    final rb = _focusNode.context?.findRenderObject() as RenderBox?;
    if (rb == null) return null;
    final sel = _text.selection;
    if (!sel.isValid) return null;
    final style = TextStyle(
      fontFamily: 'monospace',
      fontSize: 12.5,
      height: 1.45,
      color: Theme.of(context).brightness == Brightness.dark
          ? const Color(0xFFE6E6E6)
          : const Color(0xFF1F1F1F),
    );
    final painter = TextPainter(
      text: TextSpan(text: _text.text, style: style),
      textDirection: TextDirection.ltr,
    );
    painter.layout(maxWidth: rb.size.width - 32);
    final caret = painter.getOffsetForCaret(
      TextPosition(offset: sel.baseOffset),
      Rect.zero,
    );
    return rb.localToGlobal(Offset(16 + caret.dx, 16 + caret.dy));
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final dark = theme.brightness == Brightness.dark;

    return CallbackShortcuts(
      bindings: <ShortcutActivator, VoidCallback>{
        const SingleActivator(LogicalKeyboardKey.keyS, control: true): _apply,
        const SingleActivator(LogicalKeyboardKey.escape): _hideSuggestions,
      },
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: <Widget>[
          _MarkdownValidationBar(
            validation: _validation,
            onTap: _showCompilationHistoryDialog,
          ),
          Expanded(
            child: LayoutBuilder(
              builder: (context, constraints) {
                const dividerWidth = 8.0;
                const minEditor = 120.0;
                const minPreview = 160.0;
                final usable = (constraints.maxWidth - dividerWidth)
                    .clamp(0.0, double.infinity);
                final room = (usable - minPreview).clamp(minEditor, usable);
                final previewWidth =
                    (_previewFraction * usable).clamp(minPreview, room);
                final editorWidth = (usable - previewWidth).clamp(minEditor, usable);
                bool hovering = false;
                return StatefulBuilder(
                  builder: (context, setLocal) => Row(
                    children: <Widget>[
                      SizedBox(
                        width: editorWidth,
                        child: Container(
                          color: dark
                              ? const Color(0xFF1E1E1E)
                              : const Color(0xFFFBFBFB),
                          child: Row(
                            crossAxisAlignment: CrossAxisAlignment.stretch,
                            children: <Widget>[
                              _MarkdownLineNumberGutter(
                                controller: _gutterScrollController,
                                lineCount:
                                    '\n'.allMatches(_text.text).length + 1,
                                dark: dark,
                              ),
                              Container(
                                width: 1,
                                color: dark
                                    ? const Color(0xFF2D2D2D)
                                    : const Color(0xFFE0E0E0),
                              ),
                              Expanded(
                                child: TextField(
                                  controller: _text,
                                  focusNode: _focusNode,
                                  scrollController: _editorScrollController,
                                  maxLines: null,
                                  expands: true,
                                  textAlignVertical: TextAlignVertical.top,
                                  style: TextStyle(
                                    fontFamily: 'monospace',
                                    fontSize: 12.5,
                                    height: 1.45,
                                    color: dark
                                        ? const Color(0xFFE6E6E6)
                                        : const Color(0xFF1F1F1F),
                                  ),
                                  decoration: const InputDecoration(
                                    border: InputBorder.none,
                                    contentPadding: EdgeInsets.all(16),
                                  ),
                                ),
                              ),
                            ],
                          ),
                        ),
                      ),
                      MouseRegion(
                        cursor: SystemMouseCursors.resizeColumn,
                        onEnter: (_) => setLocal(() => hovering = true),
                        onExit: (_) => setLocal(() => hovering = false),
                        child: GestureDetector(
                          behavior: HitTestBehavior.opaque,
                          onDoubleTap: () =>
                              setState(() => _previewFraction = 0.5),
                          onHorizontalDragUpdate: (details) {
                            setState(() {
                              _previewFraction =
                                  ((_previewFraction * usable - details.delta.dx) /
                                          usable)
                                      .clamp(0.0, 1.0);
                            });
                          },
                          child: Container(
                            width: dividerWidth,
                            alignment: Alignment.center,
                            color: hovering
                                ? theme.colorScheme.primary
                                    .withValues(alpha: 0.10)
                                : null,
                            child: Container(
                              width: 1,
                              color: theme.dividerColor,
                            ),
                          ),
                        ),
                      ),
                      SizedBox(
                        width: previewWidth,
                        child: Container(
                          color: theme.colorScheme.surface,
                          padding: const EdgeInsets.all(16),
                          child: Align(
                            alignment: Alignment.topLeft,
                            child: SingleChildScrollView(
                              child: SizedBox(
                                width: double.infinity,
                                child: MarkdownPreview(
                                  source: _text.text,
                                  theme: theme,
                                ),
                              ),
                            ),
                          ),
                        ),
                      ),
                    ],
                  ),
                );
              },
            ),
          ),
        ],
      ),
    );
  }


}


/// Validation bar for the Markdown editor.
class _MarkdownValidationBar extends StatelessWidget {
  const _MarkdownValidationBar({required this.validation, this.onTap});

  final ValidationResult validation;
  final VoidCallback? onTap;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final issues = validation.issues;

    Widget wrap(Widget child) {
      if (onTap == null) return child;
      return InkWell(
        onTap: onTap,
        mouseCursor: SystemMouseCursors.click,
        child: child,
      );
    }

    if (issues.isEmpty) {
      final color = theme.colorScheme.primary;
      return wrap(Container(
        width: double.infinity,
        color: color.withValues(alpha: 0.08),
        padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 4),
        child: Row(
          children: <Widget>[
            Icon(Icons.check_circle_outline, size: 14, color: color),
            const SizedBox(width: 6),
            Text(
              context.tr('No issues found.'),
              style: TextStyle(fontSize: 11.5, color: color),
            ),
          ],
        ),
      ));
    }

    final hasErrors = validation.hasErrors;
    final warnColor = Colors.amber.shade800;
    final color = hasErrors ? theme.colorScheme.error : warnColor;
    return wrap(Container(
      width: double.infinity,
      color: color.withValues(alpha: 0.08),
      padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 4),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: <Widget>[
          Row(
            children: <Widget>[
              Icon(
                hasErrors ? Icons.error_outline : Icons.warning_amber_outlined,
                size: 14,
                color: color,
              ),
              const SizedBox(width: 6),
              Text(
                context.l10n.validationSummary(
                  validation.errorCount,
                  validation.warningCount,
                ),
                style: TextStyle(
                  fontSize: 11.5,
                  fontWeight: FontWeight.w600,
                  color: color,
                ),
              ),
            ],
          ),
          const SizedBox(height: 2),
          ConstrainedBox(
            constraints: const BoxConstraints(maxHeight: 80),
            child: ListView.builder(
              shrinkWrap: true,
              padding: EdgeInsets.zero,
              itemCount: issues.length,
              itemBuilder: (context, index) {
                final issue = issues[index];
                final issueColor =
                    issue.isError ? theme.colorScheme.error : warnColor;
                return Padding(
                  padding: const EdgeInsets.only(left: 20, bottom: 2),
                  child: Text(
                    issue.toString(),
                    style: TextStyle(fontSize: 11.5, color: issueColor),
                  ),
                );
              },
            ),
          ),
        ],
      ),
    ));
  }
}

class _MarkdownLineNumberGutter extends StatelessWidget {
  const _MarkdownLineNumberGutter({
    required this.controller,
    required this.lineCount,
    required this.dark,
  });

  final ScrollController controller;
  final int lineCount;
  final bool dark;

  @override
  Widget build(BuildContext context) {
    final count = lineCount < 1 ? 1 : lineCount;
    final text = List<String>.generate(count, (i) => '${i + 1}').join('\n');
    final style = TextStyle(
      fontFamily: 'monospace',
      fontSize: 12.5,
      height: 1.45,
      color: dark ? const Color(0xFF858585) : const Color(0xFF6E7681),
    );
    return SizedBox(
      width: 48,
      child: SingleChildScrollView(
        controller: controller,
        physics: const NeverScrollableScrollPhysics(),
        padding: const EdgeInsets.symmetric(vertical: 16),
        child: Padding(
          padding: const EdgeInsets.only(right: 8, left: 8),
          child: Text(text, textAlign: TextAlign.right, style: style),
        ),
      ),
    );
  }
}

/// Widget that renders Markdown source as Flutter widgets.
class MarkdownPreview extends StatelessWidget {
  const MarkdownPreview({super.key, required this.source, required this.theme});

  final String source;
  final ThemeData theme;

  @override
  Widget build(BuildContext context) {
    return Column(
      mainAxisSize: MainAxisSize.min,
      mainAxisAlignment: MainAxisAlignment.start,
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: MarkdownParser.parse(source, theme: theme),
    );
  }
}
