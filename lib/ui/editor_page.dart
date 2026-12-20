import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../auth/login_screen.dart';
import '../build/build_client.dart';
import '../editor/editor_controller.dart';
import '../l10n/app_localizations.dart';
import 'widgets/canvas_area.dart';
import 'widgets/downloads_dialog.dart';
import 'widgets/project_icon_picker.dart';
import 'widgets/ai_fix_panel.dart';
import 'widgets/inspector_panel.dart';
import 'widgets/outline_panel.dart';
import 'widgets/palette_panel.dart';
import 'widgets/project_panel.dart';
import 'widgets/project_settings_dialog.dart';
import 'widgets/settings_dialog.dart';
import 'widgets/status_bar.dart';
import 'widgets/validation_strip.dart';
import 'widgets/toolbar.dart';
import 'widgets/user_avatar.dart';
import 'widgets/vertical_split_view.dart';

/// Root screen of the editor: login gate + responsive three-pane layout.
class EditorPage extends StatefulWidget {
  const EditorPage({super.key, this.controller});

  /// Optional injected controller (used in tests).
  final EditorController? controller;

  @override
  State<EditorPage> createState() => _EditorPageState();
}

class _EditorPageState extends State<EditorPage> {
  late final EditorController _controller =
      widget.controller ?? EditorController();
  late final bool _ownsController = widget.controller == null;
  final GlobalKey<ScaffoldMessengerState> _messengerKey =
      GlobalKey<ScaffoldMessengerState>();

  @override
  void initState() {
    super.initState();
    // The page may be opened with an invitation link.
    WidgetsBinding.instance.addPostFrameCallback((_) {
      _checkInvitation();
    });
  }

  /// Asks the server about the invitation from the address of the page and
  /// offers to join the project.
  Future<void> _checkInvitation() async {
    final invite = _controller.pendingInviteLink;
    if (invite == null) return;
    final info = await _controller.readPendingInvite();
    if (!mounted || info == null) return;
    final join = await showDialog<bool>(
      context: context,
      builder: (context) => AlertDialog(
        title: Text(context.tr('Invitation')),
        content: Text(
          context
              .tr(
                'You are invited to the project "{0}" of {1}. Do you want to join it?',
              )
              .replaceAll('{0}', info.projectName)
              .replaceAll('{1}', info.ownerEmail),
        ),
        actions: <Widget>[
          TextButton(
            onPressed: () => Navigator.of(context).pop(false),
            child: Text(context.tr('Later')),
          ),
          FilledButton(
            onPressed: () => Navigator.of(context).pop(true),
            child: Text(context.tr('Join the project')),
          ),
        ],
      ),
    );
    if (join != true) return;
    final ok = await _controller.acceptInvite(invite);
    if (!mounted) return;
    if (ok) {
      _showMessage(context.tr('You have joined the project.'));
    } else {
      _showMessage(
        _controller.collaborationNotice ??
            context.tr('Could not join the project.'),
      );
    }
  }

  @override
  void dispose() {
    if (_ownsController) _controller.dispose();
    super.dispose();
  }

  Future<void> _open() async {
    final ok = await _controller.openFile();
    if (!ok && mounted) {
      _showMessage(context.tr('Could not open the selected file.'));
    }
  }

  /// Ctrl+S writes the document into the workspace when the save mode allows it.
  /// No file is downloaded: that is what the explicit download action is for.
  Future<void> _save() async {
    final ok = await _controller.saveDocument(trigger: 'shortcut');
    if (!mounted) return;
    if (ok) {
      _showMessage(context.tr('Document saved.'));
    }
  }

  /// Writes the document to a file the user picks.
  Future<void> _download() async {
    final ok = await _controller.saveFile();
    if (mounted) {
      _showMessage(
        ok ? context.tr('Document saved.') : context.tr('Save cancelled.'),
      );
    }
  }

  void _showMessage(String message) {
    _messengerKey.currentState
      ?..hideCurrentSnackBar()
      ..showSnackBar(
        SnackBar(
          content: Text(message),
          behavior: SnackBarBehavior.floating,
          duration: const Duration(seconds: 2),
        ),
      );
  }

  void _showCode() => _controller.editSceneSource();

  List<String> _extractTestFailureReasons(String output) {
    if (output.trim().isEmpty) return const <String>[];
    final lines = output.replaceAll('\r\n', '\n').split('\n');
    final reasons = <String>[];
    final seen = <String>{};

    void add(String s) {
      final t = s.trim();
      if (t.isEmpty) return;
      final key = t.toLowerCase();
      if (seen.add(key)) reasons.add(t);
    }

    for (var i = 0; i < lines.length; i++) {
      final line = lines[i].trim();
      if (line.isEmpty) continue;
      final lower = line.toLowerCase();

      final isCompilation = lower.contains('compilation error') ||
          lower.contains('compilation failure');
      final isTestsSummary = RegExp(r'tests run:\s*\d+', caseSensitive: false).hasMatch(line) &&
          (lower.contains('failures:') || lower.contains('errors:') || lower.contains('skipped:'));
      final isBuildFailure = lower.startsWith('[error]') && lower.contains('failed to execute goal');
      final isCannotFind = lower.contains('cannot find symbol') ||
          lower.contains('symbol:') ||
          lower.contains('location:');
      final isAssertion = lower.contains('assertionfailederror') ||
          lower.contains('comparisonfailure') ||
          lower.contains('expected:') ||
          lower.contains('but was:');
      final isException = RegExp(r'\b[A-Za-z0-9_.]+(Exception|Error)\b').hasMatch(line) &&
          (lower.contains('[error]') || lower.contains('at ') || lower.contains('caused by'));

      if (isCompilation || isTestsSummary || isBuildFailure || isAssertion) {
        add(line.replaceFirst(RegExp(r'^\[ERROR\]\s*'), ''));
        continue;
      }
      if (isCannotFind) {
        add(line.replaceFirst(RegExp(r'^\[ERROR\]\s*'), ''));
        // include next related symbol/location lines if present
        for (var j = i + 1; j < lines.length && j <= i + 2; j++) {
          final next = lines[j].trim().replaceFirst(RegExp(r'^\[ERROR\]\s*'), '');
          final nl = next.toLowerCase();
          if (nl.startsWith('symbol:') || nl.startsWith('location:')) {
            add(next);
            i = j;
          } else {
            break;
          }
        }
        continue;
      }
      if (isException && reasons.length < 8) {
        add(line.replaceFirst(RegExp(r'^\[ERROR\]\s*'), ''));
      }
    }

    if (reasons.isEmpty) {
      for (final line in lines) {
        final t = line.trim();
        if (t.toLowerCase().startsWith('[error]')) {
          add(t.replaceFirst(RegExp(r'^\[ERROR\]\s*'), ''));
          if (reasons.length >= 5) break;
        }
      }
    }
    return reasons.take(8).toList();
  }

  Future<void> _runCurrentTest() async {
    final path = _controller.codePath;
    if (path.isEmpty) return;

    showDialog<void>(
      context: context,
      barrierDismissible: false,
      builder: (ctx) => AlertDialog(
        content: Row(
          children: <Widget>[
            const SizedBox(
              width: 20,
              height: 20,
              child: CircularProgressIndicator(strokeWidth: 2.5),
            ),
            const SizedBox(width: 14),
            Expanded(child: Text(context.tr('Running test...'))),
          ],
        ),
      ),
    );

    BuildTestResult? result;
    String? error;
    try {
      result = await _controller.runBackendTest(path: path);
    } on BuildException catch (e) {
      error = e.message;
    } catch (e) {
      error = e.toString();
    }

    if (!mounted) return;
    Navigator.of(context, rootNavigator: true).pop(); // close loading

    final output = result?.output ?? error ?? 'Unknown error';
    final success = result?.success ?? false;
    final command = result?.command ?? '';
    final exitCode = result?.exitCode;
    final reasons = success ? const <String>[] : _extractTestFailureReasons(output);

    await showDialog<void>(
      context: context,
      builder: (ctx) {
        final theme = Theme.of(ctx);
        final color = success ? Colors.green : theme.colorScheme.error;
        return AlertDialog(
          title: Row(
            children: <Widget>[
              Icon(success ? Icons.check_circle_outline : Icons.error_outline, color: color),
              const SizedBox(width: 8),
              Expanded(child: Text(context.tr(success ? 'Test passed' : 'Test failed'))),
              if (exitCode != null)
                Text(
                  'exit $exitCode',
                  style: theme.textTheme.bodySmall?.copyWith(color: theme.hintColor),
                ),
            ],
          ),
          content: SizedBox(
            width: 760,
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: <Widget>[
                if (command.isNotEmpty)
                  Padding(
                    padding: const EdgeInsets.only(bottom: 8),
                    child: Text(
                      command,
                      style: TextStyle(
                        fontFamily: 'monospace',
                        fontSize: 12,
                        color: theme.colorScheme.onSurfaceVariant,
                      ),
                    ),
                  ),
                if (reasons.isNotEmpty)
                  Padding(
                    padding: const EdgeInsets.only(bottom: 10),
                    child: Container(
                      padding: const EdgeInsets.all(10),
                      decoration: BoxDecoration(
                        color: theme.colorScheme.errorContainer.withValues(alpha: 0.35),
                        borderRadius: BorderRadius.circular(8),
                        border: Border.all(color: theme.colorScheme.error.withValues(alpha: 0.25)),
                      ),
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: <Widget>[
                          Text(
                            context.tr('Key reasons'),
                            style: TextStyle(
                              fontWeight: FontWeight.w600,
                              color: theme.colorScheme.error,
                            ),
                          ),
                          const SizedBox(height: 6),
                          for (final reason in reasons)
                            Padding(
                              padding: const EdgeInsets.only(bottom: 4),
                              child: Row(
                                crossAxisAlignment: CrossAxisAlignment.start,
                                children: <Widget>[
                                  Text('• ', style: TextStyle(color: theme.colorScheme.error)),
                                  Expanded(
                                    child: SelectableText(
                                      reason,
                                      style: const TextStyle(fontSize: 12.5, height: 1.35),
                                    ),
                                  ),
                                ],
                              ),
                            ),
                        ],
                      ),
                    ),
                  ),
                if (!success)
                  Padding(
                    padding: const EdgeInsets.only(bottom: 10),
                    child: Align(
                      alignment: Alignment.centerLeft,
                      child: FilledButton.icon(
                        onPressed: () {
                          final source = _controller.codeContent;
                          Navigator.of(ctx).pop();
                          _controller.requestFixTestErrors(
                            path: path,
                            source: source,
                            reasons: reasons,
                            output: output,
                          );
                        },
                        icon: const Icon(Icons.auto_fix_high, size: 18),
                        label: Text(context.tr('Fix error with AI')),
                      ),
                    ),
                  ),
                ConstrainedBox(
                  constraints: const BoxConstraints(maxHeight: 420),
                  child: Container(
                    decoration: BoxDecoration(
                      color: theme.brightness == Brightness.dark
                          ? const Color(0xFF1E1E1E)
                          : const Color(0xFFF6F8FA),
                      borderRadius: BorderRadius.circular(8),
                      border: Border.all(color: theme.dividerColor),
                    ),
                    child: SingleChildScrollView(
                      padding: const EdgeInsets.all(12),
                      child: SelectableText(
                        output.isEmpty ? '(no output)' : output,
                        style: TextStyle(
                          fontFamily: 'monospace',
                          fontSize: 12.5,
                          height: 1.4,
                          color: theme.brightness == Brightness.dark
                              ? const Color(0xFFD4D4D4)
                              : const Color(0xFF24292F),
                        ),
                      ),
                    ),
                  ),
                ),
              ],
            ),
          ),
          actions: <Widget>[
            TextButton(
              onPressed: () {
                Clipboard.setData(ClipboardData(text: output));
                ScaffoldMessenger.of(ctx).showSnackBar(
                  SnackBar(
                    content: Text(context.tr('Copied to clipboard.')),
                    behavior: SnackBarBehavior.floating,
                    duration: const Duration(seconds: 2),
                  ),
                );
              },
              child: Text(context.tr('Copy')),
            ),
            FilledButton(
              onPressed: () => Navigator.of(ctx).pop(),
              child: Text(context.tr('Close')),
            ),
          ],
        );
      },
    );
  }

  Future<void> _attachStylesheet(BuildContext context) async {
    final paths = _controller.projectStylesheetPaths;
    if (paths.isEmpty) {
      _showMessage(context.tr('No stylesheet files found in the project.'));
      return;
    }
    final selected = await showDialog<String>(
      context: context,
      builder: (dialogContext) => SimpleDialog(
        title: Text(context.tr('Attach stylesheet')),
        children: <Widget>[
          for (final p in paths)
            () {
              final attached =
                  _controller.isStylesheetAttachedToActiveScene(p);
              return SimpleDialogOption(
                onPressed: () => Navigator.of(dialogContext).pop(p),
                child: Row(
                  children: <Widget>[
                    Icon(
                      attached ? Icons.link : Icons.style_outlined,
                      size: 18,
                      color: attached
                          ? Theme.of(dialogContext).colorScheme.primary
                          : Theme.of(dialogContext)
                              .colorScheme
                              .onSurfaceVariant,
                    ),
                    const SizedBox(width: 10),
                    Expanded(
                      child: Text(
                        p,
                        style: TextStyle(
                          fontFamily: 'monospace',
                          color: attached
                              ? Theme.of(dialogContext).colorScheme.primary
                              : null,
                        ),
                      ),
                    ),
                    if (attached) ...<Widget>[
                      const SizedBox(width: 8),
                      Icon(
                        Icons.check_circle,
                        size: 16,
                        color: Theme.of(dialogContext).colorScheme.primary,
                      ),
                    ],
                  ],
                ),
              );
            }(),
        ],
      ),
    );
    if (selected == null || !mounted) return;
    final ok = await _controller.attachStylesheetToScene(selected);
    if (!context.mounted) return;
    _showMessage(
      ok
          ? context.tr('Stylesheet attached to the scene.')
          : context.tr('Could not attach stylesheet.'),
    );
  }

  List<Widget> _accountActions() {
    return <Widget>[
      PopupMenuButton<String>(
        tooltip: context.tr('Account'),
        onSelected: (value) {
          switch (value) {
            case 'profile':
            case 'settings':
              showSettingsDialog(context, controller: _controller);
            case 'download':
              DownloadsDialog.show(context);
            case 'out':
              _controller.signOut();
          }
        },
        itemBuilder: (context) => <PopupMenuEntry<String>>[
          // Tapping the login opens the profile, so it is no longer inert.
          PopupMenuItem<String>(
            value: 'profile',
            child: ListTile(
              dense: true,
              contentPadding: EdgeInsets.zero,
              leading: UserAvatar(
                dataUrl: _controller.avatarDataUrl,
                email: _controller.userEmail,
                radius: 16,
              ),
              title: Text(
                (_controller.userEmail ?? '').isEmpty
                    ? context.tr('Signed in')
                    : _controller.userEmail!,
                overflow: TextOverflow.ellipsis,
              ),
              subtitle: Text(
                context.tr('Settings'),
                style: Theme.of(context).textTheme.bodySmall,
              ),
            ),
          ),
          const PopupMenuDivider(),
          PopupMenuItem<String>(
            value: 'settings',
            child: ListTile(
              dense: true,
              contentPadding: EdgeInsets.zero,
              leading: const Icon(Icons.settings_outlined),
              title: Text(context.tr('Settings')),
            ),
          ),
          PopupMenuItem<String>(
            value: 'download',
            child: ListTile(
              dense: true,
              contentPadding: EdgeInsets.zero,
              leading: const Icon(Icons.download_outlined),
              title: Text(context.tr('Download client')),
            ),
          ),
          PopupMenuItem<String>(
            value: 'out',
            child: Text(context.tr('Sign out')),
          ),
        ],
        icon: _AccountButton(controller: _controller),
      ),
    ];
  }

  @override
  Widget build(BuildContext context) {
    return ScaffoldMessenger(
      key: _messengerKey,
      child: ListenableBuilder(
        listenable: _controller,
        builder: (context, _) {
          switch (_controller.authStatus) {
            case AuthStatus.loading:
              return const Scaffold(
                body: Center(child: CircularProgressIndicator()),
              );
            case AuthStatus.signedOut:
              return LoginScreen(controller: _controller);
            case AuthStatus.signedIn:
              break;
          }
          return LayoutBuilder(
            builder: (context, constraints) {
              final wide = constraints.maxWidth >= 1040;
              if (_controller.aiChatFullScreen && _controller.aiChatPanelOpen) {
                return Scaffold(
                  appBar: AppBar(
                    automaticallyImplyLeading: false,
                    titleSpacing: 16,
                    elevation: 0,
                    scrolledUnderElevation: 0,
                    surfaceTintColor: Colors.transparent,
                    shadowColor: Colors.transparent,
                    backgroundColor: Theme.of(context).colorScheme.surface,
                    title: Row(children: [
                      const Icon(Icons.auto_awesome),
                      const SizedBox(width: 8),
                      Text(context.tr('AI chat')),
                    ]),
                    actions: [
                      IconButton(
                        tooltip: context.tr('Close'),
                        onPressed: _controller.closeAiChatPanel,
                        icon: const Icon(Icons.close),
                      ),
                    ],
                  ),
                  body: AiChatPanel(
                    controller: _controller,
                    onClose: _controller.closeAiChatPanel,
                    showHeader: false,
                  ),
                );
              }
              return Scaffold(
                appBar: AppBar(
                  titleSpacing: 12,
                  elevation: 0,
                  scrolledUnderElevation: 0,
                  surfaceTintColor: Colors.transparent,
                  shadowColor: Colors.transparent,
                  backgroundColor: Theme.of(context).colorScheme.surface,
                  // Leaving a project belongs to the editor header, next to
                  // the name it applies to.
                  leading: _controller.currentProject != null
                      ? IconButton(
                          tooltip: context.tr('Back to projects'),
                          icon: const Icon(Icons.arrow_back),
                          onPressed: _controller.backToProjects,
                        )
                      : null,
                  title: Row(
                    mainAxisSize: MainAxisSize.min,
                    children: <Widget>[
                      _Title(controller: _controller),
                      if (_controller.currentProject != null &&
                          _controller.hasOpenDocument) ...<Widget>[
                        const SizedBox(width: 12),
                        _SaveStatus(controller: _controller),
                      ],
                      if (_controller.currentProject != null) ...<Widget>[
                        const SizedBox(width: 4),
                        IconButton(
                          tooltip: context.tr('Project settings'),
                          icon: const Icon(Icons.settings_outlined, size: 20),
                          onPressed: () => showProjectSettingsDialog(
                            context,
                            controller: _controller,
                            project: _controller.currentProject!,
                          ),
                        ),
                      ],
                    ],
                  ),
                  actions: <Widget>[
                    // Inside a project the header is crowded, so the account
                    // button moves to the far right instead of leading the
                    // actions. On the project list it stays on the left.
                    if (_controller.currentProject != null) ...<Widget>[
                      if (_controller.hasOpenFxml)
                        _PresenceBar(controller: _controller),
                      if (_controller.hasOpenFxml)
                        TextButton.icon(
                          onPressed: () => _attachStylesheet(context),
                          icon: const Icon(Icons.style_outlined, size: 18),
                          label: Text(context.tr('Attach stylesheet')),
                        ),
                      if (_controller.codeMode || _controller.openSource != null) ...<Widget>[
                        TextButton.icon(
                          onPressed: _controller.aiFixHandler == null
                              ? null
                              : () => _controller.aiFixHandler!.call(),
                          icon: const Icon(Icons.auto_fix_high, size: 18),
                          label: Text(context.tr('AI chat')),
                        ),
                        if (_controller.isOpenJavaTestFile)
                          TextButton.icon(
                            onPressed: _controller.requestGenerateTestsForCurrentFile,
                            icon: const Icon(Icons.fact_check_outlined, size: 18),
                            label: Text(context.tr('Generate test')),
                          ),
                        if (_controller.isOpenJavaTestFile)
                          TextButton.icon(
                            onPressed: _runCurrentTest,
                            icon: const Icon(Icons.play_arrow_rounded, size: 18),
                            label: Text(context.tr('Run test')),
                          ),
                        if (_controller.canRestoreOriginalRunScript)
                          TextButton.icon(
                            onPressed: _controller.restoreOriginalRunScript,
                            icon: const Icon(Icons.restore, size: 18),
                            label: Text(context.tr('Restore original script')),
                          ),
                        if (_controller.canSwitchToGradle)
                          TextButton.icon(
                            onPressed: _controller.switchToGradle,
                            icon: Container(
                              width: 18,
                              height: 18,
                              alignment: Alignment.center,
                              decoration: BoxDecoration(
                                color: const Color(0xFF02303A),
                                borderRadius: BorderRadius.circular(4),
                              ),
                              child: const Text(
                                'G',
                                style: TextStyle(
                                  color: Colors.white,
                                  fontSize: 11,
                                  fontWeight: FontWeight.w800,
                                  height: 1,
                                ),
                              ),
                            ),
                            label: Text(context.tr('Switch to Gradle')),
                          ),
                        if (_controller.canSwitchToPom)
                          TextButton.icon(
                            onPressed: _controller.switchToPom,
                            icon: Container(
                              width: 18,
                              height: 18,
                              alignment: Alignment.center,
                              decoration: BoxDecoration(
                                color: const Color(0xFFC71A36),
                                borderRadius: BorderRadius.circular(4),
                              ),
                              child: const Text(
                                'M',
                                style: TextStyle(
                                  color: Colors.white,
                                  fontSize: 11,
                                  fontWeight: FontWeight.w800,
                                  height: 1,
                                ),
                              ),
                            ),
                            label: Text(context.tr('Switch to pom.xml')),
                          ),
                      ],
                      EditorToolbar(
                        controller: _controller,
                        onShowCode: _showCode,
                      ),
                      ..._accountActions(),
                    ] else
                      ..._accountActions(),
                  ],
                  bottom: const PreferredSize(
                    preferredSize: Size.fromHeight(1),
                    child: Divider(height: 1),
                  ),
                ),
                body: _ShortcutScope(
                  controller: _controller,
                  onSave: _save,
                  child: Stack(
                    children: <Widget>[
                      Positioned.fill(
                        child: wide
                            ? _WideLayout(
                                controller: _controller,
                                onShowCode: _showCode,
                                onOpen: _open,
                                onSave: _save,
                                onDownload: _download,
                              )
                            : _NarrowLayout(
                                controller: _controller,
                                onOpen: _open,
                                onSave: _save,
                                onDownload: _download,
                                onShowCode: _showCode,
                              ),
                      ),
                      if (_controller.projectSectionsDragMode)
                        Positioned(
                          top: 10,
                          left: 0,
                          right: 0,
                          child: Center(
                            child: ConstrainedBox(
                              constraints: const BoxConstraints(maxWidth: 620),
                              child: Material(
                              elevation: 4,
                              borderRadius: BorderRadius.circular(24),
                              color: Theme.of(context).colorScheme.primaryContainer,
                              child: Padding(
                                padding: const EdgeInsets.only(
                                  left: 14,
                                  right: 6,
                                  top: 2,
                                  bottom: 2,
                                ),
                                child: Row(
                                  mainAxisSize: MainAxisSize.min,
                                  children: <Widget>[
                                    Icon(
                                      Icons.drag_indicator,
                                      size: 18,
                                      color: Theme.of(context)
                                          .colorScheme
                                          .onPrimaryContainer,
                                    ),
                                    const SizedBox(width: 8),
                                    Text(
                                      context.tr(
                                        'Drag to reorder, drag a title or ⇆ onto the other panel.',
                                      ),
                                      style: TextStyle(
                                        fontSize: 12,
                                        fontWeight: FontWeight.w600,
                                        color: Theme.of(context)
                                            .colorScheme
                                            .onPrimaryContainer,
                                      ),
                                    ),
                                    const SizedBox(width: 12),
                                    TextButton(
                                      onPressed: () => _controller
                                          .setProjectSectionsDragMode(false),
                                      child: Text(context.tr('Done')),
                                    ),
                                  ],
                                ),
                              ),
                            ),
                          ),
                        ),
                      ),
                    ],
                  ),
                ),
                // The status bar describes an open document, so it stays hidden on the
                // project picker. The validation strip above it reports build
                // problems found by the check that runs on every save.
                extendBody: true,
               resizeToAvoidBottomInset: false,
               bottomNavigationBar: (_controller.hasOpenDocument &&
                        (_controller.hasOpenFxml ||
                            (_controller.validation?.issues.isNotEmpty ?? false)))
                    ? Column(
                        mainAxisSize: MainAxisSize.min,
                        children: <Widget>[
                          ValidationStrip(controller: _controller),
                          StatusBar(controller: _controller),
                        ],
                      )
                    : null,
              );
            },
          );
        },
      ),
    );
  }
}

/// Avatar with the signed in login next to it, so the account is recognisable
/// without opening the menu.
class _AccountButton extends StatelessWidget {
  const _AccountButton({required this.controller});

  final EditorController controller;

  @override
  Widget build(BuildContext context) {
    final email = controller.userEmail ?? '';
    final theme = Theme.of(context);
    return Padding(
      padding: const EdgeInsets.symmetric(horizontal: 4),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: <Widget>[
          if (email.isNotEmpty) ...<Widget>[
            ConstrainedBox(
              constraints: const BoxConstraints(maxWidth: 140),
              child: Text(
                email,
                overflow: TextOverflow.ellipsis,
                softWrap: false,
                maxLines: 1,
                style: theme.textTheme.bodySmall,
              ),
            ),
            const SizedBox(width: 8),
          ],
          UserAvatar(
            dataUrl: controller.avatarDataUrl,
            email: controller.userEmail,
            radius: 15,
          ),
        ],
      ),
    );
  }
}

class _Title extends StatelessWidget {
  const _Title({required this.controller});
  final EditorController controller;

  @override
  Widget build(BuildContext context) {
    final title = controller.displayTitle;
    final text = switch (title) {
      'Projects' => context.tr('Projects'),
      'Loading…' => context.tr('Loading…'),
      _ => title,
    };
    // The theme colour is explicit: a hard coded style here lost its contrast
    // on the dark theme and the project name became invisible.
    final titleStyle = Theme.of(context).textTheme.titleMedium
        ?.copyWith(fontSize: 15, fontWeight: FontWeight.w600);
    final iconKey = controller.homeIcon;
    final iconWidget = iconKey != null
        ? projectIconWidget(iconKey, size: 20, color: Theme.of(context).colorScheme.onSurface)
        : Icon(Icons.account_tree_outlined, size: 20, color: Theme.of(context).colorScheme.onSurface);
    return Row(
      mainAxisSize: MainAxisSize.min,
      children: <Widget>[
        Tooltip(
          message: context.tr('Change icon'),
          child: InkWell(
            borderRadius: BorderRadius.circular(6),
            onTap: () async {
              final selected = await showIconPickerDialog(
                context,
                currentIcon: controller.homeIcon,
              );
              if (selected != null) controller.setHomeIcon(selected);
            },
            child: Padding(
              padding: const EdgeInsets.all(2),
              child: iconWidget,
            ),
          ),
        ),
        const SizedBox(width: 8),
        Flexible(
          child: Text(
            text,
            // The project name must survive a crowded header, so it keeps a
            // readable minimum and only then starts to ellipsize.
            overflow: TextOverflow.ellipsis,
            style: titleStyle,
          ),
        ),
      ],
    );
  }
}

class _OpenTabsBar extends StatefulWidget {
  const _OpenTabsBar({required this.controller});

  final EditorController controller;

  @override
  State<_OpenTabsBar> createState() => _OpenTabsBarState();
}

class _OpenTabsBarState extends State<_OpenTabsBar> {
  int _hovered = -1;

  EditorController get controller => widget.controller;

  IconData _iconFor(String name) {
    final lower = name.toLowerCase();
    if (lower.endsWith('.java')) return Icons.data_object;
    if (lower.endsWith('.fxml') || lower.endsWith('.xml')) {
      return Icons.code;
    }
    if (lower.endsWith('.bat') || lower.endsWith('.sh') || lower.endsWith('.cmd')) {
      return Icons.terminal;
    }
    if (lower.endsWith('.json')) return Icons.data_object;
    if (lower.endsWith('.md')) return Icons.article_outlined;
    if (lower.endsWith('.gitignore')) return Icons.visibility_off_outlined;
    return Icons.insert_drive_file_outlined;
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    return Container(
      height: 36,
      decoration: BoxDecoration(
        color: theme.colorScheme.surfaceContainerHighest,
        border: Border(
          bottom: BorderSide(color: theme.dividerColor, width: 1),
        ),
      ),
      child: ListenableBuilder(
        listenable: controller,
        builder: (context, _) {
          final tabs = controller.openTabs;
          return ListView.builder(
            scrollDirection: Axis.horizontal,
            itemCount: tabs.length,
            itemBuilder: (context, index) {
              final tab = tabs[index];
              final active = index == controller.activeTabIndex;
              final hovered = _hovered == index;
              final name = tab.path.split('/').last;
              return MouseRegion(
                onEnter: (_) => setState(() => _hovered = index),
                onExit: (_) => setState(() => _hovered = -1),
                child: Material(
                  type: MaterialType.transparency,
                  child: InkWell(
                    onTap: () => controller.activateTab(index),
                    child: Container(
                    constraints: const BoxConstraints(minWidth: 90, maxWidth: 200),
                    padding: const EdgeInsets.symmetric(horizontal: 8),
                    decoration: BoxDecoration(
                      color: active
                          ? theme.colorScheme.surface
                          : (hovered
                              ? theme.colorScheme.surface.withValues(alpha: 0.5)
                              : Colors.transparent),
                      border: Border(
                        right: BorderSide(color: theme.dividerColor, width: 1),
                        bottom: BorderSide(
                          color: active
                              ? theme.colorScheme.primary
                              : Colors.transparent,
                          width: 2,
                        ),
                      ),
                    ),
                    child: Row(
                      mainAxisSize: MainAxisSize.min,
                      children: <Widget>[
                        Icon(
                          _iconFor(name),
                          size: 14,
                          color: active
                              ? theme.colorScheme.primary
                              : theme.colorScheme.onSurfaceVariant,
                        ),
                        const SizedBox(width: 6),
                        Flexible(
                          child: Text(
                            name,
                            style: TextStyle(
                              fontSize: 12,
                              fontWeight:
                                  active ? FontWeight.w600 : FontWeight.normal,
                              color: active
                                  ? theme.colorScheme.onSurface
                                  : theme.colorScheme.onSurfaceVariant,
                            ),
                            overflow: TextOverflow.ellipsis,
                            maxLines: 1,
                          ),
                        ),
                        const SizedBox(width: 4),
                        if (active || hovered)
                          InkWell(
                            onTap: () => controller.closeTab(index),
                            borderRadius: BorderRadius.circular(4),
                            child: Padding(
                              padding: const EdgeInsets.all(2),
                              child: Icon(
                                Icons.close,
                                size: 12,
                                color: theme.colorScheme.onSurfaceVariant,
                              ),
                            ),
                          ),
                      ],
                    ),
                  ),
                ),
                ),
              );
            },
          );
        },
      ),
    );
  }
}


class _SectionItem {
  const _SectionItem({
    required this.id,
    required this.label,
    required this.icon,
    required this.child,
  });

  final String id;
  final String label;
  final IconData icon;
  final Widget child;
}

/// Vertical list used while the "drag sections on screen" mode is on.
///
/// The sections are reordered with Flutter's battle-tested
/// [ReorderableListView] instead of hand rolled drag targets: the drag starts
/// only from the grip handle, so the panels themselves stay interactive.
class _SectionReorderList extends StatelessWidget {
  const _SectionReorderList({
    required this.controller,
    required this.projectId,
    required this.items,
    this.zone,
  });

  final EditorController controller;
  final String projectId;
  final List<_SectionItem> items;

  /// `left`/`right` while the wide layout is shown, so a section can be moved
  /// between the two panels. Null in the narrow layout (single list).
  final String? zone;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final count = items.length;
    if (count == 0) return const SizedBox.shrink();

    Widget list() {
      return LayoutBuilder(
        builder: (context, constraints) {
          const gap = 6.0;
          final available = constraints.maxHeight.isFinite && constraints.maxHeight > 0
              ? constraints.maxHeight
              : 480.0;
          final itemHeight =
              ((available - gap * (count - 1)) / count).clamp(90.0, 10000.0).toDouble();
          return ReorderableListView.builder(
            padding: EdgeInsets.zero,
            buildDefaultDragHandles: false,
            itemCount: count,
            proxyDecorator: (child, index, animation) => Material(
              elevation: 8,
              color: theme.colorScheme.surface,
              borderRadius: BorderRadius.circular(6),
              clipBehavior: Clip.antiAlias,
              child: child,
            ),
            onReorder: (oldIndex, newIndex) {
              final ids = [for (final item in items) item.id];
              if (oldIndex < 0 || oldIndex >= ids.length) return;
              var target = newIndex;
              if (oldIndex < target) target -= 1;
              target = target.clamp(0, ids.length - 1);
              if (oldIndex == target) return;
              final moved = ids.removeAt(oldIndex);
              ids.insert(target, moved);
              controller.applyProjectSettingsSectionOrder(projectId, ids);
            },
            itemBuilder: (context, index) {
              final item = items[index];
              final onColor = theme.colorScheme.onPrimaryContainer;

              final moveChip = Tooltip(
                message: context.tr('Move to the other panel'),
                child: Container(
                  padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 4),
                  decoration: BoxDecoration(
                    color: theme.colorScheme.primary.withValues(alpha: 0.20),
                    borderRadius: BorderRadius.circular(4),
                  ),
                  child: Icon(Icons.swap_horiz, size: 16, color: onColor),
                ),
              );

              final moveFeedback = Material(
                elevation: 8,
                color: theme.colorScheme.primaryContainer,
                borderRadius: BorderRadius.circular(6),
                child: Padding(
                  padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 6),
                  child: Row(
                    mainAxisSize: MainAxisSize.min,
                    children: <Widget>[
                      Icon(Icons.swap_horiz, size: 16, color: onColor),
                      const SizedBox(width: 6),
                      Text(
                        item.label,
                        style: TextStyle(
                          fontSize: 12,
                          fontWeight: FontWeight.w700,
                          color: onColor,
                        ),
                      ),
                    ],
                  ),
                ),
              );

              final headerTitle = Row(
                children: <Widget>[
                  Expanded(
                    child: Text(
                      item.label,
                      overflow: TextOverflow.ellipsis,
                      style: TextStyle(
                        fontSize: 12,
                        fontWeight: FontWeight.w700,
                        color: onColor,
                      ),
                    ),
                  ),
                  Padding(
                    padding: const EdgeInsets.all(6),
                    child: Icon(
                      item.icon,
                      size: 16,
                      color: onColor.withValues(alpha: 0.8),
                    ),
                  ),
                ],
              );

              return SizedBox(
                key: ValueKey<String>(item.id),
                height: itemHeight,
                child: Padding(
                  padding: EdgeInsets.only(bottom: index == count - 1 ? 0 : gap),
                  child: Container(
                    clipBehavior: Clip.antiAlias,
                    decoration: BoxDecoration(
                      border: Border.all(
                        color: theme.colorScheme.primary.withValues(alpha: 0.4),
                      ),
                      borderRadius: BorderRadius.circular(6),
                    ),
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.stretch,
                      children: <Widget>[
                        Container(
                          color: theme.colorScheme.primaryContainer,
                          padding: const EdgeInsets.symmetric(horizontal: 2),
                          child: Row(
                            children: <Widget>[
                              ReorderableDragStartListener(
                                index: index,
                                child: Tooltip(
                                  message: context.tr('Drag section'),
                                  child: Padding(
                                    padding: const EdgeInsets.all(6),
                                    child: Icon(
                                      Icons.drag_indicator,
                                      size: 20,
                                      color: onColor,
                                    ),
                                  ),
                                ),
                              ),
                              Expanded(
                                child: zone == null
                                    ? headerTitle
                                    : Draggable<String>(
                                        data: item.id,
                                        feedback: moveFeedback,
                                        childWhenDragging: Opacity(
                                          opacity: 0.35,
                                          child: headerTitle,
                                        ),
                                        child: headerTitle,
                                      ),
                              ),
                              if (zone != null)
                                Padding(
                                  padding: const EdgeInsets.only(right: 4),
                                  child: Draggable<String>(
                                    data: item.id,
                                    feedback: moveFeedback,
                                    childWhenDragging: Opacity(
                                      opacity: 0.35,
                                      child: moveChip,
                                    ),
                                    child: moveChip,
                                  ),
                                ),
                            ],
                          ),
                        ),
                        Expanded(child: item.child),
                      ],
                    ),
                  ),
                ),
              );
            },
          );
        },
      );
    }

    if (zone == null) return list();
    return DragTarget<String>(
      onWillAcceptWithDetails: (details) {
        final zones = controller.projectSettingsSectionZonesFor(projectId);
        return zones[details.data] != zone;
      },
      onAcceptWithDetails: (details) {
        controller.setProjectSettingsSectionZone(projectId, details.data, zone!);
      },
      builder: (context, candidate, rejected) {
        final active = candidate.isNotEmpty;
        return Container(
          foregroundDecoration: active
              ? BoxDecoration(
                  border: Border.all(color: theme.colorScheme.primary, width: 2),
                  color: theme.colorScheme.primary.withValues(alpha: 0.06),
                )
              : null,
          child: list(),
        );
      },
    );
  }
}

String _sectionTitle(BuildContext context, String id) {
  switch (id) {
    case 'project_tree':
      return context.tr('Project');
    case 'components':
      return context.tr('Components');
    case 'outline':
      return context.tr('Outline');
    case 'inspector':
      return context.tr('Inspector');
    default:
      return id;
  }
}

IconData _sectionIconFor(String id) {
  switch (id) {
    case 'project_tree':
      return Icons.folder_copy_outlined;
    case 'components':
      return Icons.widgets;
    case 'outline':
      return Icons.account_tree;
    case 'inspector':
      return Icons.tune;
    default:
      return Icons.view_agenda_outlined;
  }
}

Widget _sectionPanel(
  EditorController controller,
  String id, {
  required Future<void> Function() onOpen,
  required Future<void> Function() onSave,
  required Future<void> Function() onDownload,
}) {
  switch (id) {
    case 'project_tree':
      return ProjectPanel(
        controller: controller,
        onOpen: onOpen,
        onSave: onSave,
        onDownload: onDownload,
      );
    case 'components':
      return PalettePanel(controller: controller);
    case 'outline':
      return OutlinePanel(controller: controller);
    case 'inspector':
      return InspectorPanel(controller: controller);
    default:
      return const SizedBox.shrink();
  }
}

/// Placeholder shown in a panel that has no sections while the drag mode is on,
/// so a section can still be dragged into that panel.
class _SectionDropZone extends StatelessWidget {
  const _SectionDropZone({
    required this.controller,
    required this.projectId,
    required this.zone,
  });

  final EditorController controller;
  final String projectId;
  final String zone;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    return DragTarget<String>(
      onWillAcceptWithDetails: (details) {
        final zones = controller.projectSettingsSectionZonesFor(projectId);
        return zones[details.data] != zone;
      },
      onAcceptWithDetails: (details) {
        controller.setProjectSettingsSectionZone(projectId, details.data, zone);
      },
      builder: (context, candidate, rejected) {
        final active = candidate.isNotEmpty;
        return Container(
          margin: const EdgeInsets.all(4),
          decoration: BoxDecoration(
            color: active
                ? theme.colorScheme.primary.withValues(alpha: 0.10)
                : theme.colorScheme.surfaceContainerHighest.withValues(alpha: 0.4),
            border: Border.all(
              color: theme.colorScheme.primary.withValues(alpha: active ? 0.8 : 0.3),
              width: active ? 2 : 1,
            ),
            borderRadius: BorderRadius.circular(6),
          ),
          alignment: Alignment.center,
          padding: const EdgeInsets.all(12),
          child: Text(
            context.tr('Drop a section here'),
            textAlign: TextAlign.center,
            style: TextStyle(
              fontSize: 12,
              color: theme.colorScheme.onSurfaceVariant,
            ),
          ),
        );
      },
    );
  }
}

class _WideLayout extends StatelessWidget {
  const _WideLayout({
    required this.controller,
    required this.onShowCode,
    required this.onOpen,
    required this.onSave,
    required this.onDownload,
  });

  final EditorController controller;
  final VoidCallback onShowCode;
  final Future<void> Function() onOpen;
  final Future<void> Function() onSave;
  final Future<void> Function() onDownload;

  @override
  Widget build(BuildContext context) {
    // Without an open project the centre shows the project picker full width:
    // the side panels describe the document, so they are not built at all.
    if (!controller.hasOpenDocument) {
      return CanvasArea(controller: controller, onShowCode: onShowCode);
    }
    return Row(
      children: <Widget>[
        ListenableBuilder(
            listenable: controller,
            builder: (context, _) {
              final projectId = controller.currentProject?.id;
              final sections = projectId == null
                  ? const <String, bool>{}
                  : controller.projectSettingsSectionsFor(projectId);
              final order = projectId == null
                  ? EditorController.projectSettingsSectionIds
                  : controller.projectSettingsSectionOrderFor(projectId);
              final zones = projectId == null
                  ? EditorController.defaultSectionZones()
                  : controller.projectSettingsSectionZonesFor(projectId);
              final dragMode = controller.projectSectionsDragMode;
              final leftIds = <String>[
                for (final id in order)
                  if ((sections[id] ?? true) &&
                      zones[id] == 'left' &&
                      (dragMode ||
                          !(projectId != null &&
                              controller.isProjectSectionHiddenByRules(
                                projectId,
                                id,
                              ))))
                    id,
              ];
              if (leftIds.isEmpty && !dragMode) return const SizedBox.shrink();
              Widget leftContent;
              if (dragMode && projectId != null) {
                leftContent = leftIds.isEmpty
                    ? _SectionDropZone(
                        controller: controller,
                        projectId: projectId,
                        zone: 'left',
                      )
                    : _SectionReorderList(
                        controller: controller,
                        projectId: projectId,
                        zone: 'left',
                        items: <_SectionItem>[
                          for (final id in leftIds)
                            _SectionItem(
                              id: id,
                              label: _sectionTitle(context, id),
                              icon: _sectionIconFor(id),
                              child: _sectionPanel(
                                controller,
                                id,
                                onOpen: onOpen,
                                onSave: onSave,
                                onDownload: onDownload,
                              ),
                            ),
                        ],
                      );
              } else if (leftIds.length == 1) {
                leftContent = _sectionPanel(
                  controller,
                  leftIds.first,
                  onOpen: onOpen,
                  onSave: onSave,
                  onDownload: onDownload,
                );
              } else {
                leftContent = DefaultTabController(
                  key: ValueKey('left-${leftIds.join('|')}'),
                  length: leftIds.length,
                  child: Column(
                    children: <Widget>[
                      TabBar(
                        tabs: <Widget>[
                          for (final id in leftIds)
                            Tab(
                              icon: Icon(_sectionIconFor(id), size: 18),
                              text: _sectionTitle(context, id),
                            ),
                        ],
                        labelStyle: const TextStyle(fontSize: 12),
                      ),
                      Expanded(
                        child: TabBarView(
                          children: <Widget>[
                            for (final id in leftIds)
                              _sectionPanel(
                                controller,
                                id,
                                onOpen: onOpen,
                                onSave: onSave,
                                onDownload: onDownload,
                              ),
                          ],
                        ),
                      ),
                    ],
                  ),
                );
              }
              return Row(
                mainAxisSize: MainAxisSize.min,
                children: <Widget>[
                  SizedBox(
                    width: controller.leftPanelWidth,
                    child: leftContent,
                  ),
                  MouseRegion(
                    cursor: SystemMouseCursors.resizeColumn,
                    child: GestureDetector(
                      behavior: HitTestBehavior.opaque,
                      onHorizontalDragUpdate: (details) {
                        controller.setLeftPanelWidth(controller.leftPanelWidth + details.delta.dx);
                      },
                      child: const SizedBox(
                        width: 6,
                        child: Center(child: VerticalDivider(width: 1, thickness: 1)),
                      ),
                    ),
                  ),
                ],
              );
            },
          ),
        Expanded(
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: <Widget>[
              ListenableBuilder(
                listenable: controller,
                builder: (context, _) => controller.openTabs.isNotEmpty
                    ? _OpenTabsBar(controller: controller)
                    : const SizedBox.shrink(),
              ),
              Expanded(
                child: CanvasArea(controller: controller, onShowCode: onShowCode),
              ),
            ],
          ),
        ),
        ListenableBuilder(
          listenable: controller,
          builder: (context, _) {
            final projectId = controller.currentProject?.id;
            final sections = projectId == null
                ? const <String, bool>{}
                : controller.projectSettingsSectionsFor(projectId);
            final order = projectId == null
                ? EditorController.projectSettingsSectionIds
                : controller.projectSettingsSectionOrderFor(projectId);
            final zones = projectId == null
                ? EditorController.defaultSectionZones()
                : controller.projectSettingsSectionZonesFor(projectId);
            final rightIds = <String>[
              for (final id in order)
                if ((sections[id] ?? true) &&
                    zones[id] == 'right' &&
                    (controller.projectSectionsDragMode ||
                        !(projectId != null &&
                            controller.isProjectSectionHiddenByRules(
                              projectId,
                              id,
                            ))))
                  id,
            ];
            final showAi = controller.aiChatPanelOpen;
            if (rightIds.isEmpty && !showAi && !controller.projectSectionsDragMode) {
              return const SizedBox.shrink();
            }
            return Row(
              mainAxisSize: MainAxisSize.min,
              children: <Widget>[
                const VerticalDivider(width: 1),
                _ResizableRightPanel(
                  controller: controller,
                  onOpen: onOpen,
                  onSave: onSave,
                  onDownload: onDownload,
                  rightIds: rightIds,
                ),
              ],
            );
          },
        ),
      ],
    );
  }
}

class _NarrowLayout extends StatefulWidget {
  const _NarrowLayout({
    required this.controller,
    required this.onOpen,
    required this.onSave,
    required this.onDownload,
    required this.onShowCode,
  });

  final EditorController controller;
  final Future<void> Function() onOpen;
  final Future<void> Function() onSave;
  final Future<void> Function() onDownload;
  final VoidCallback onShowCode;

  @override
  State<_NarrowLayout> createState() => _NarrowLayoutState();
}

class _NarrowLayoutState extends State<_NarrowLayout> {
  int _tab = 0;
  double _bottomHeight = 300;

  @override
  Widget build(BuildContext context) {
    // The panels below the canvas describe the open document, so they are not
    // built while the project picker is showing.
    if (!widget.controller.hasOpenDocument) {
      return CanvasArea(
        controller: widget.controller,
        onShowCode: widget.onShowCode,
      );
    }
    return Column(
      children: <Widget>[
        ListenableBuilder(
          listenable: widget.controller,
          builder: (context, _) => widget.controller.openTabs.isNotEmpty
              ? _OpenTabsBar(controller: widget.controller)
              : const SizedBox.shrink(),
        ),
        Expanded(
          child: CanvasArea(
            controller: widget.controller,
            onShowCode: widget.onShowCode,
          ),
        ),
        MouseRegion(
          cursor: SystemMouseCursors.resizeRow,
          child: GestureDetector(
            behavior: HitTestBehavior.opaque,
            onVerticalDragUpdate: (details) {
              setState(() {
                _bottomHeight = (_bottomHeight - details.delta.dy).clamp(180.0, 700.0);
              });
            },
            child: const SizedBox(
              height: 8,
              child: Center(child: Divider(height: 1, thickness: 1)),
            ),
          ),
        ),
        ListenableBuilder(
          listenable: widget.controller,
          builder: (context, _) {
            final projectId = widget.controller.currentProject?.id;
            final sections = projectId == null ? const <String, bool>{} : widget.controller.projectSettingsSectionsFor(projectId);
            final order = projectId == null ? EditorController.projectSettingsSectionIds : widget.controller.projectSettingsSectionOrderFor(projectId);
            final tabs = <Tab>[];
            final views = <Widget>[];
            for (final id in order) {
              if (!(sections[id] ?? true)) continue;
              if (!widget.controller.projectSectionsDragMode &&
                  projectId != null &&
                  widget.controller.isProjectSectionHiddenByRules(
                    projectId,
                    id,
                  )) {
                continue;
              }
              switch (id) {
                case 'project_tree':
                  tabs.add(Tab(icon: const Icon(Icons.folder_copy_outlined, size: 18), text: context.tr('Project')));
                  views.add(ProjectPanel(controller: widget.controller, onOpen: widget.onOpen, onSave: widget.onSave, onDownload: widget.onDownload));
                  break;
                case 'components':
                  tabs.add(Tab(icon: const Icon(Icons.widgets, size: 18), text: context.tr('Components')));
                  views.add(PalettePanel(controller: widget.controller));
                  break;
                case 'outline':
                  tabs.add(Tab(icon: const Icon(Icons.account_tree, size: 18), text: context.tr('Outline')));
                  views.add(OutlinePanel(controller: widget.controller));
                  break;
                case 'inspector':
                  tabs.add(Tab(icon: const Icon(Icons.tune, size: 18), text: context.tr('Inspector')));
                  views.add(InspectorPanel(controller: widget.controller));
                  break;
              }
            }
            if (tabs.isEmpty) return const SizedBox.shrink();
            if (widget.controller.projectSectionsDragMode && projectId != null) {
              final ids = <String>[
                for (final id in order)
                  if ((sections[id] ?? true) &&
                      !widget.controller.isProjectSectionHiddenByRules(
                        projectId,
                        id,
                      ))
                    id,
              ];
              String labelFor(String id) {
                switch (id) {
                  case 'project_tree':
                    return context.tr('Project');
                  case 'components':
                    return context.tr('Components');
                  case 'outline':
                    return context.tr('Outline');
                  case 'inspector':
                    return context.tr('Inspector');
                  default:
                    return id;
                }
              }

              IconData iconFor(String id) {
                switch (id) {
                  case 'project_tree':
                    return Icons.folder_copy_outlined;
                  case 'components':
                    return Icons.widgets;
                  case 'outline':
                    return Icons.account_tree;
                  case 'inspector':
                    return Icons.tune;
                  default:
                    return Icons.view_agenda_outlined;
                }
              }

              return SizedBox(
                height: _bottomHeight,
                child: _SectionReorderList(
                  controller: widget.controller,
                  projectId: projectId,
                  items: <_SectionItem>[
                    for (var i = 0; i < ids.length; i++)
                      _SectionItem(
                        id: ids[i],
                        label: labelFor(ids[i]),
                        icon: iconFor(ids[i]),
                        child: views[i],
                      ),
                  ],
                ),
              );
            }
            final initial = _tab.clamp(0, tabs.length - 1);
            return SizedBox(
              height: _bottomHeight,
              child: DefaultTabController(
                key: ValueKey('narrow-${tabs.length}-${tabs.map((t)=>t.text).join(',')}'),
                length: tabs.length,
                initialIndex: initial,
                child: Column(
                  children: <Widget>[
                    TabBar(
                      onTap: (index) => setState(() => _tab = index),
                      tabs: tabs,
                      labelStyle: const TextStyle(fontSize: 12),
                    ),
                    Expanded(
                      child: TabBarView(children: views),
                    ),
                  ],
                ),
              ),
            );
          },
        ),
      ],
    );
  }
}

class _ShortcutScope extends StatefulWidget {
  const _ShortcutScope({
    required this.controller,
    required this.onSave,
    required this.child,
  });

  final EditorController controller;
  final VoidCallback onSave;
  final Widget child;

  @override
  State<_ShortcutScope> createState() => _ShortcutScopeState();
}

class _ShortcutScopeState extends State<_ShortcutScope> {
  /// True while a text field owns the keyboard.
  bool _editingText = false;

  @override
  void initState() {
    super.initState();
    FocusManager.instance.addListener(_onFocusChanged);
  }

  @override
  void dispose() {
    FocusManager.instance.removeListener(_onFocusChanged);
    super.dispose();
  }

  /// A shortcut consumes the key even when its action does nothing, so the
  /// canvas bindings have to disappear while a text field is focused - you
  /// cannot press Backspace while editing text.
  void _onFocusChanged() {
    final editing = _isEditingText();
    if (editing == _editingText) return;
    setState(() => _editingText = editing);
  }

  bool _isEditingText() {
    final BuildContext? focusContext =
        FocusManager.instance.primaryFocus?.context;
    if (focusContext == null) return false;
    var editing = focusContext.widget is EditableText;
    if (editing) return true;
    focusContext.visitAncestorElements((Element element) {
      if (element.widget is EditableText) {
        editing = true;
        return false;
      }
      return true;
    });
    return editing;
  }

  @override
  Widget build(BuildContext context) {
    // The canvas shortcuts (delete, arrows, undo/redo) must not fire while the
    // code editor is active - otherwise Backspace/arrows would edit the model
    // instead of the text field. Ctrl+S is always available.
    final controller = widget.controller;
    final bindings = <ShortcutActivator, VoidCallback>{
      const SingleActivator(LogicalKeyboardKey.keyS, control: true):
          widget.onSave,
      if (!controller.codeMode &&
          !_editingText) ...<ShortcutActivator, VoidCallback>{
        const SingleActivator(LogicalKeyboardKey.keyZ, control: true):
            controller.undo,
        const SingleActivator(LogicalKeyboardKey.keyY, control: true):
            controller.redo,
        const SingleActivator(LogicalKeyboardKey.delete):
            controller.deleteSelected,
        const SingleActivator(LogicalKeyboardKey.backspace):
            controller.deleteSelected,
        const SingleActivator(LogicalKeyboardKey.arrowUp): () =>
            controller.moveSelected(0, 1),
        const SingleActivator(LogicalKeyboardKey.arrowDown): () =>
            controller.moveSelected(1, 1),
        const SingleActivator(LogicalKeyboardKey.arrowLeft): () =>
            controller.moveSelected(2, 1),
        const SingleActivator(LogicalKeyboardKey.arrowRight): () =>
            controller.moveSelected(3, 1),
      },
    };
    return CallbackShortcuts(
      bindings: bindings,
      child: Focus(autofocus: true, child: widget.child),
    );
  }
}

/// Save status indicator shown in the header next to the project name.
class _SaveStatus extends StatelessWidget {
  const _SaveStatus({required this.controller});

  final EditorController controller;

  Future<void> _showSaveSettings(BuildContext context) async {
    await showDialog<void>(
      context: context,
      builder: (dialogContext) {
        return ListenableBuilder(
          listenable: controller,
          builder: (dialogContext, _) {
            final mode = controller.saveMode == 'shortcut' ? 'shortcut' : 'auto';
            return AlertDialog(
              title: Text(context.tr('Save settings')),
              content: RadioGroup<String>(
                groupValue: mode,
                onChanged: (v) {
                  if (v != null) controller.setSaveMode(v);
                },
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  children: <Widget>[
                    RadioListTile<String>(
                      value: 'auto',
                      title: Text(context.tr('Automatically')),
                      subtitle: Text(context.tr('Save changes automatically')),
                    ),
                    RadioListTile<String>(
                      value: 'shortcut',
                      title: Text(context.tr('By Ctrl+S')),
                      subtitle: Text(context.tr('Save only with Ctrl+S')),
                    ),
                  ],
                ),
              ),
              actions: <Widget>[
                TextButton(
                  onPressed: () => Navigator.of(dialogContext).pop(),
                  child: Text(context.tr('Close')),
                ),
              ],
            );
          },
        );
      },
    );
  }

  @override
  Widget build(BuildContext context) {
    final dirty = controller.dirty;
    final color = dirty ? Colors.orange : Colors.green;
    return Padding(
      padding: const EdgeInsets.only(right: 8),
      child: InkWell(
        borderRadius: BorderRadius.circular(12),
        onTap: () => _showSaveSettings(context),
        child: Container(
          padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 4),
          decoration: BoxDecoration(
            color: color.withValues(alpha: 0.12),
            borderRadius: BorderRadius.circular(12),
            border: Border.all(color: color.withValues(alpha: 0.35)),
          ),
          child: Row(
            mainAxisSize: MainAxisSize.min,
            children: <Widget>[
              Icon(
                dirty ? Icons.circle_outlined : Icons.check_circle_outline,
                size: 14,
                color: color,
              ),
              const SizedBox(width: 4),
              Text(
                dirty ? context.tr('Unsaved changes') : context.tr('Saved'),
                style: TextStyle(fontSize: 11, color: color),
              ),
            ],
          ),
        ),
      ),
    );
  }
}

class _PresenceBar extends StatelessWidget {
  const _PresenceBar({required this.controller});

  final EditorController controller;

  @override
  Widget build(BuildContext context) {
    final participants = controller.onlineParticipants;
    if (participants.isEmpty) return const SizedBox.shrink();

    // Show at most four avatars, then a "+N" badge.
    const maxShown = 4;
    final shown = participants.take(maxShown).toList();
    final overflow = participants.length - shown.length;

    return Padding(
      padding: const EdgeInsets.only(right: 8),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: <Widget>[
          for (final p in shown)
            Padding(
              padding: const EdgeInsets.only(left: 2),
              child: Tooltip(
                message: (p['email'] as String?) ?? '',
                child: Stack(
                  clipBehavior: Clip.none,
                  children: <Widget>[
                    CircleAvatar(
                      radius: 12,
                      backgroundColor: Theme.of(context).colorScheme.primary,
                      child: Text(
                        _initial(p['email'] as String?),
                        style: const TextStyle(
                          fontSize: 10,
                          color: Colors.white,
                          fontWeight: FontWeight.w600,
                        ),
                      ),
                    ),
                    Positioned(
                      right: -1,
                      bottom: -1,
                      child: Container(
                        width: 8,
                        height: 8,
                        decoration: BoxDecoration(
                          color: Colors.green,
                          shape: BoxShape.circle,
                          border: Border.all(
                            color: Theme.of(context).colorScheme.surface,
                            width: 1.5,
                          ),
                        ),
                      ),
                    ),
                  ],
                ),
              ),
            ),
          if (overflow > 0)
            Padding(
              padding: const EdgeInsets.only(left: 4),
              child: Text(
                '+$overflow',
                style: const TextStyle(fontSize: 11, fontWeight: FontWeight.w600),
              ),
            ),
          Padding(
            padding: const EdgeInsets.only(left: 6),
            child: Text(
              '${participants.length}',
              style: const TextStyle(fontSize: 11),
            ),
          ),
        ],
      ),
    );
  }

  String _initial(String? email) {
    if (email == null || email.isEmpty) return '?';
    return email[0].toUpperCase();
  }
}

class _ResizableRightPanel extends StatefulWidget {
  const _ResizableRightPanel({
    required this.controller,
    required this.onOpen,
    required this.onSave,
    required this.onDownload,
    this.rightIds = const <String>['project_tree', 'inspector'],
  });

  final EditorController controller;
  final Future<void> Function() onOpen;
  final Future<void> Function() onSave;
  final Future<void> Function() onDownload;
  final List<String> rightIds;

  @override
  State<_ResizableRightPanel> createState() => _ResizableRightPanelState();
}

class _ResizableRightPanelState extends State<_ResizableRightPanel> {
  bool _hovering = false;
  double? _dragBase;
  double _dragDelta = 0;
  double _aiWidth = 460;
  double? _dragBaseAi;
  double _dragDeltaAi = 0;

  @override
  Widget build(BuildContext context) {
    final controller = widget.controller;
    return ListenableBuilder(
      listenable: controller,
      builder: (context, _) {
        final showAi = controller.aiFixPanelOpen;
        return Row(
          children: <Widget>[
            MouseRegion(
              cursor: SystemMouseCursors.resizeColumn,
              onEnter: (_) => setState(() => _hovering = true),
              onExit: (_) => setState(() => _hovering = false),
              child: GestureDetector(
                behavior: HitTestBehavior.opaque,
                onHorizontalDragStart: (_) {
                  _dragBase = showAi ? _aiWidth : controller.rightPanelWidth;
                  _dragDelta = 0;
                },
                onHorizontalDragUpdate: (details) {
                  _dragDelta += details.delta.dx;
                  final base = _dragBase ?? (showAi ? _aiWidth : controller.rightPanelWidth);
                  if (showAi) {
                    setState(() {
                      _aiWidth = (base - _dragDelta).clamp(280.0, 900.0);
                    });
                  } else {
                    controller.setRightPanelWidth(base - _dragDelta);
                  }
                },
                child: Container(
                  width: 6,
                  alignment: Alignment.center,
                  color: _hovering
                      ? Theme.of(context).colorScheme.primary.withValues(alpha: 0.10)
                      : Colors.transparent,
                  child: Container(
                    width: 1,
                    height: double.infinity,
                    color: Theme.of(context).dividerColor,
                  ),
                ),
              ),
            ),
            if (showAi)
              SizedBox(
                width: _aiWidth,
                child: AiChatPanel(
                  controller: controller,
                  onClose: controller.closeAiChatPanel,
                ),
              ),
            if (showAi)
              MouseRegion(
                cursor: SystemMouseCursors.resizeColumn,
                child: GestureDetector(
                  behavior: HitTestBehavior.opaque,
                  onHorizontalDragStart: (_) {
                    _dragBaseAi = controller.rightPanelWidth;
                    _dragDeltaAi = 0;
                  },
                  onHorizontalDragUpdate: (details) {
                    _dragDeltaAi += details.delta.dx;
                    final base = _dragBaseAi ?? controller.rightPanelWidth;
                    controller.setRightPanelWidth(base - _dragDeltaAi);
                  },
                  child: const SizedBox(
                    width: 6,
                    child: Center(child: VerticalDivider(width: 1, thickness: 1)),
                  ),
                ),
              ),
            if (widget.rightIds.isNotEmpty || controller.projectSectionsDragMode)
            SizedBox(
              width: controller.rightPanelWidth,
              child: () {
                final projectId = controller.currentProject?.id;
                if (controller.projectSectionsDragMode && projectId != null) {
                  return widget.rightIds.isEmpty
                      ? _SectionDropZone(
                          controller: controller,
                          projectId: projectId,
                          zone: 'right',
                        )
                      : _SectionReorderList(
                          controller: controller,
                          projectId: projectId,
                          zone: 'right',
                          items: <_SectionItem>[
                            for (final id in widget.rightIds)
                              _SectionItem(
                                id: id,
                                label: _sectionTitle(context, id),
                                icon: _sectionIconFor(id),
                                child: _sectionPanel(
                                  controller,
                                  id,
                                  onOpen: widget.onOpen,
                                  onSave: widget.onSave,
                                  onDownload: widget.onDownload,
                                ),
                              ),
                          ],
                        );
                }
                final right = widget.rightIds;
                Widget panel(String id) => _sectionPanel(
                      controller,
                      id,
                      onOpen: widget.onOpen,
                      onSave: widget.onSave,
                      onDownload: widget.onDownload,
                    );
                if (right.length >= 2) {
                  return VerticalSplitView(
                    fraction: controller.treeFraction,
                    onChanged: controller.setTreeFraction,
                    onReset: controller.clearTreeFraction,
                    top: panel(right[0]),
                    bottom: panel(right[1]),
                  );
                }
                if (right.length == 1) return panel(right[0]);
                return const SizedBox.shrink();
              }(),
            ),
          ],
        );
      },
    );
  }
}
