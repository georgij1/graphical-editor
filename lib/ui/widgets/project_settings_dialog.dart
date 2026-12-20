import 'dart:async';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../../editor/editor_controller.dart';
import '../../editor/build_analyzer.dart';
import '../../auth/api_client.dart';
import '../../l10n/app_localizations.dart';
import '../../project/project.dart';
import '../../project/default_app_icon.dart';
import '../../project/project_history.dart';
import 'build_report_dialog.dart';
import 'user_avatar.dart';
import 'export_dialog.dart';
import 'project_dialogs.dart';
import 'project_icon_picker.dart';

/// Opens the settings window of a single project.
Future<void> showProjectSettingsDialog(
  BuildContext context, {
  required EditorController controller,
  required Project project,
}) {
  return showDialog<void>(
    context: context,
    builder: (_) => ProjectSettingsDialog(
      controller: controller,
      project: project,
    ),
  );
}

Future<void> showSectionManagementDialog(
  BuildContext context, {
  required EditorController controller,
  required Project project,
  bool closeParentOnDragMode = false,
}) async {
  final entries = <(String, String, IconData)>[
    ('project_tree', context.tr('Project'), Icons.folder_copy_outlined),
    ('components', context.tr('Components'), Icons.widgets_outlined),
    ('outline', context.tr('Outline'), Icons.account_tree_outlined),
    ('inspector', context.tr('Inspector'), Icons.tune_outlined),
  ];
  await showDialog<void>(
    context: context,
    builder: (ctx) {
      return StatefulBuilder(
        builder: (ctx, setDialogState) {
          return AlertDialog(
            title: Text(ctx.tr('Manage sections')),
            content: SizedBox(
              width: 420,
              child: ListenableBuilder(
                listenable: controller,
                builder: (context, _) {
                  final values = controller.projectSettingsSectionsFor(project.id);
                  final order = controller.projectSettingsSectionOrderFor(project.id);
                  final zones = controller.projectSettingsSectionZonesFor(project.id);
                  final byId = {for (final e in entries) e.$1: e};
                  final ordered = [for (final id in order) if (byId[id] != null) byId[id]!];
                  return Column(
                    mainAxisSize: MainAxisSize.min,
                    crossAxisAlignment: CrossAxisAlignment.stretch,
                    children: <Widget>[
                      Text(ctx.tr('Choose which sections are visible for this project. Drag to reorder.'),
                          style: Theme.of(ctx).textTheme.bodySmall),
                      const SizedBox(height: 8),
                      ListTile(
                        contentPadding: EdgeInsets.zero,
                        dense: true,
                        leading: const Icon(Icons.visibility_off_outlined, size: 20),
                        title: Text(ctx.tr('Hide conditions')),
                        subtitle: Text(ctx.tr('Rules that hide sections automatically.')),
                        trailing: Row(
                          mainAxisSize: MainAxisSize.min,
                          children: <Widget>[
                            Text(
                              '${controller.projectSectionHideRulesFor(project.id).length}',
                              style: Theme.of(ctx).textTheme.bodySmall,
                            ),
                            const Icon(Icons.chevron_right, size: 18),
                          ],
                        ),
                        onTap: () async {
                          await _showSectionHideConditionsDialog(
                            context,
                            controller: controller,
                            project: project,
                          );
                          setDialogState(() {});
                        },
                      ),
                      const SizedBox(height: 4),
                      SwitchListTile(
                        contentPadding: EdgeInsets.zero,
                        dense: true,
                        title: Text(ctx.tr('Drag sections on screen')),
                        subtitle: Text(ctx.tr('Enable to drag and reorder sections directly in the editor.')),
                        value: controller.projectSectionsDragMode,
                        onChanged: (v) {
                          controller.setProjectSectionsDragMode(v);
                          setDialogState(() {});
                          if (v) {
                            // Dragging happens in the editor, so close both the
                            // "Manage sections" sheet and the project settings
                            // dialog itself; the drag banner explains the mode.
                            final navigator = Navigator.of(ctx);
                            navigator.pop();
                            if (closeParentOnDragMode) navigator.pop();
                          }
                        },
                      ),
                      const SizedBox(height: 4),
                      SizedBox(
                        height: 260,
                        child: ReorderableListView.builder(
                          buildDefaultDragHandles: false,
                          itemCount: ordered.length,
                          onReorder: (oldIndex, newIndex) async {
                            await controller.reorderProjectSettingsSections(project.id, oldIndex, newIndex);
                            setDialogState(() {});
                          },
                          itemBuilder: (context, index) {
                            final e = ordered[index];
                            return Material(
                              key: ValueKey(e.$1),
                              color: Colors.transparent,
                              child: Row(
                                children: <Widget>[
                                  ReorderableDragStartListener(
                                    index: index,
                                    child: const Padding(
                                      padding: EdgeInsets.symmetric(horizontal: 4, vertical: 10),
                                      child: Icon(Icons.drag_indicator, size: 20),
                                    ),
                                  ),
                                  Expanded(
                                    child: CheckboxListTile(
                                      contentPadding: EdgeInsets.zero,
                                      dense: true,
                                      controlAffinity: ListTileControlAffinity.leading,
                                      secondary: Icon(e.$3, size: 18),
                                      title: Text(e.$2),
                                      value: values[e.$1] ?? true,
                                      onChanged: (v) async {
                                        await controller.setProjectSettingsSectionVisible(project.id, e.$1, v ?? true);
                                        setDialogState(() {});
                                      },
                                    ),
                                  ),
                                  Padding(
                                    padding: const EdgeInsets.only(left: 8),
                                    child: _ZoneButtons(
                                      zone: zones[e.$1] ?? 'right',
                                      onChanged: (zone) async {
                                        await controller.setProjectSettingsSectionZone(project.id, e.$1, zone);
                                        setDialogState(() {});
                                      },
                                    ),
                                  ),
                                ],
                              ),
                            );
                          },
                        ),
                      ),
                    ],
                  );
                },
              ),
            ),
            actions: <Widget>[
              TextButton(
                onPressed: () => Navigator.of(ctx).pop(),
                child: Text(ctx.tr('Close')),
              ),
            ],
          );
        },
      );
    },
  );
}

Future<void> _showSectionHideConditionsDialog(
  BuildContext context, {
  required EditorController controller,
  required Project project,
}) async {
  await showDialog<void>(
    context: context,
    builder: (ctx) {
      return AlertDialog(
        title: Text(ctx.tr('Hide conditions')),
        content: SizedBox(
          width: 560,
          child: ListenableBuilder(
            listenable: controller,
            builder: (context, _) {
              final rules = controller.projectSectionHideRulesFor(project.id);
              return Column(
                mainAxisSize: MainAxisSize.min,
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: <Widget>[
                  Text(
                    ctx.tr('A section is hidden when any of its enabled conditions matches.'),
                    style: Theme.of(ctx).textTheme.bodySmall,
                  ),
                  const SizedBox(height: 8),
                  if (rules.isEmpty)
                    Padding(
                      padding: const EdgeInsets.symmetric(vertical: 12),
                      child: Text(
                        ctx.tr('No hide conditions. Sections stay visible.'),
                        style: Theme.of(ctx).textTheme.bodySmall,
                      ),
                    )
                  else
                    ConstrainedBox(
                      constraints: const BoxConstraints(maxHeight: 360),
                      child: SingleChildScrollView(
                        child: Column(
                          children: <Widget>[
                            for (final rule in rules) ...<Widget>[
                              _HideRuleCard(
                                rule: rule,
                                onChanged: (next) {
                                  controller.setProjectSectionHideRules(
                                    project.id,
                                    <SectionHideRule>[
                                      for (final item in rules)
                                        item.id == rule.id ? next : item,
                                    ],
                                  );
                                },
                                onDelete: () {
                                  controller.setProjectSectionHideRules(
                                    project.id,
                                    <SectionHideRule>[
                                      for (final item in rules)
                                        if (item.id != rule.id) item,
                                    ],
                                  );
                                },
                              ),
                              const SizedBox(height: 8),
                            ],
                          ],
                        ),
                      ),
                    ),
                  Align(
                    alignment: Alignment.centerLeft,
                    child: TextButton.icon(
                      onPressed: () {
                        final used = rules.map((r) => r.section).toSet();
                        var section = 'components';
                        for (final id in EditorController.projectSettingsSectionIds) {
                          if (!used.contains(id)) {
                            section = id;
                            break;
                          }
                        }
                        controller.setProjectSectionHideRules(
                          project.id,
                          <SectionHideRule>[
                            ...rules,
                            SectionHideRule(
                              id: 'rule-${DateTime.now().microsecondsSinceEpoch}',
                              section: section,
                              when: 'noFxml',
                            ),
                          ],
                        );
                      },
                      icon: const Icon(Icons.add, size: 18),
                      label: Text(ctx.tr('Add condition')),
                    ),
                  ),
                ],
              );
            },
          ),
        ),
        actions: <Widget>[
          FilledButton(
            onPressed: () => Navigator.of(ctx).pop(),
            child: Text(ctx.tr('Done')),
          ),
        ],
      );
    },
  );
}


/// Project settings: the name, a summary and every action that used to live in
/// the card's overflow menu.
class ProjectSettingsDialog extends StatefulWidget {
  const ProjectSettingsDialog({
    super.key,
    required this.controller,
    required this.project,
  });

  final EditorController controller;
  final Project project;

  @override
  State<ProjectSettingsDialog> createState() => _ProjectSettingsDialogState();
}

class _ProjectSettingsDialogState extends State<ProjectSettingsDialog> {
  late final TextEditingController _name =
      TextEditingController(text: widget.project.name);
  late final TextEditingController _description =
      TextEditingController(text: widget.project.description);
  late final TextEditingController _packageController =
      TextEditingController(text: widget.project.package);
  late final TextEditingController _mainClassController =
      TextEditingController(text: widget.project.mainClass);
  String _inviteRole = 'editor';

  bool _busy = false;
  OverlayEntry? _toastEntry;

  /// Debounce timer for auto-saving name/description after the user stops
  /// typing.
  Timer? _saveTimer;

  EditorController get controller => widget.controller;

  /// The accounts that may still be invited.
  List<Account> get available => controller.availableAccounts(widget.project);

  static Color _avatarColor(String email) {
    final hash = email.hashCode.abs();
    final colors = <Color>[
      Colors.blue, Colors.indigo, Colors.purple, Colors.pink, Colors.red,
      Colors.orange, Colors.amber, Colors.green, Colors.teal, Colors.cyan,
    ];
    return colors[hash % colors.length];
  }

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addPostFrameCallback((_) async {
      if (!mounted) return;
      await controller.loadAccounts();
      if (!mounted) return;
      await controller.loadHistory(widget.project);
    });
  }

  @override
  void dispose() {
    _saveTimer?.cancel();
    _toastEntry?.remove();
    _toastEntry = null;
    _name.dispose();
    _description.dispose();
    _packageController.dispose();
    _mainClassController.dispose();
    super.dispose();
  }

  void _showOverlayToast(String message, {bool error = false}) {
    _toastEntry?.remove();
    _toastEntry = null;
    final overlay = Overlay.of(context, rootOverlay: true);
    late OverlayEntry entry;
    entry = OverlayEntry(
      builder: (ctx) => Positioned(
        left: 24,
        right: 24,
        bottom: 24,
        child: IgnorePointer(
          child: Material(
            color: Colors.transparent,
            child: Center(
              child: Container(
                constraints: const BoxConstraints(maxWidth: 560),
                padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 12),
                decoration: BoxDecoration(
                  color: error ? const Color(0xFFB3261E) : const Color(0xFF323232),
                  borderRadius: BorderRadius.circular(8),
                  boxShadow: const [BoxShadow(color: Colors.black26, blurRadius: 8, offset: Offset(0, 2))],
                ),
                child: Text(
                  message,
                  style: const TextStyle(color: Colors.white, fontSize: 14),
                  textAlign: TextAlign.center,
                ),
              ),
            ),
          ),
        ),
      ),
    );
    _toastEntry = entry;
    overlay.insert(entry);
    Future<void>.delayed(const Duration(seconds: 2), () {
      if (_toastEntry == entry) {
        entry.remove();
        _toastEntry = null;
      }
    });
  }

  void _say(String message, {bool error = false}) {
    _showOverlayToast(message, error: error);
  }

  /// Saves the name, description, package and main class together.
  void _saveDetails() {
    final name = _name.text.trim();
    if (name.isEmpty) {
      _say(context.tr('Project name is empty.'), error: true);
      return;
    }

    final package = _packageController.text.trim();
    final description = _description.text.trim();
    final renamed = name != widget.project.name;
    final described = description != widget.project.description;
    final repackaged = package != widget.project.package;
    final reclassed =
        _mainClassController.text.trim() != widget.project.mainClass;

    if (repackaged) {
      final error = _validatePackage(package);
      if (error != null) {
        _say(error, error: true);
        return;
      }
    }

    if (!renamed && !described && !repackaged && !reclassed) return;
    final changed = <String>[];
    if (renamed) {
      final ok = controller.renameProject(widget.project, name);
      if (!ok) {
        _say(controller.collaborationNotice ?? context.tr('A project with this name already exists.'), error: true);
        return;
      }
      changed.add(context.tr('name'));
    }
    if (described) {
      controller.setProjectDescription(widget.project, description);
      changed.add(context.tr('description'));
    }
    if (repackaged) {
      controller.setProjectPackage(widget.project, package);
      changed.add(context.tr('package'));
    }
    if (reclassed) {
      controller.setProjectMainClass(widget.project, _mainClassController.text);
      changed.add(context.tr('main class'));
    }
    if (changed.isEmpty) return;
    _say(
      '${context.tr('Project updated')} (${changed.join(', ')}).',
    );
  }

  /// Validates a Java package name. Returns an error message, or null when
  /// valid.
  String? _validatePackage(String package) {
    if (package.isEmpty) {
      return context.tr('Package cannot be empty.');
    }
    if (package.startsWith('.') || package.endsWith('.')) {
      return context.tr('Package must not start or end with a dot.');
    }
    if (package.contains('..')) {
      return context.tr('Package must not contain consecutive dots.');
    }
    if (package.contains(' ')) {
      return context.tr('Package must not contain spaces.');
    }
    final segments = package.split('.');
    for (final segment in segments) {
      if (segment.isEmpty) {
        return context.tr('Each package segment must not be empty.');
      }
      if (!_isValidJavaIdentifier(segment)) {
        return context.tr(
            'Each segment must start with a letter and contain only letters, digits and underscores.');
      }
      if (_javaKeywords.contains(segment.toLowerCase())) {
        return context.tr('Segment cannot be a Java keyword.');
      }
    }
    return null;
  }

  /// Java reserved keywords and literals that cannot be used as package
  /// segments.
  static final Set<String> _javaKeywords = {
    'abstract', 'assert', 'boolean', 'break', 'byte', 'case', 'catch', 'char',
    'class', 'const', 'continue', 'default', 'do', 'double', 'else', 'enum',
    'extends', 'final', 'finally', 'float', 'for', 'goto', 'if', 'implements',
    'import', 'instanceof', 'int', 'interface', 'long', 'native', 'new', 'null',
    'package', 'private', 'protected', 'public', 'return', 'short', 'static',
    'strictfp', 'super', 'switch', 'synchronized', 'this', 'throw', 'throws',
    'transient', 'try', 'void', 'volatile', 'while', 'true', 'false',
  };

  /// True when [segment] is a valid Java identifier.
  static bool _isValidJavaIdentifier(String segment) {
    return RegExp(r'^[a-zA-Z][a-zA-Z0-9_]*$').hasMatch(segment);
  }

  /// Saves after the user stops typing for a short moment, so there is no
  /// explicit Save button.
  void _scheduleSave() {
    _saveTimer?.cancel();
    _saveTimer = Timer(const Duration(milliseconds: 600), _saveDetails);
  }

  Future<void> _run(Future<void> Function() action) async {
    setState(() => _busy = true);
    await action();
    if (mounted) setState(() => _busy = false);
  }

  Future<void> _export() => _run(() async {
        final options = await showExportDialog(context);
        if (options == null || !mounted) return;

        // Pre-export check: the mini neural network looks for inconsistencies
        // (for example an FXML controller outside the project package that
        // would fail with ClassNotFoundException at launch).
        final report = BuildAnalyzer.validate(widget.project);
        if (!mounted) return;
        final action = await showBuildReportDialog(
          context,
          report: report,
          mode: ReportDialogMode.export,
        );
        if (!mounted) return;
        if (action == ReportDialogAction.fix) {
          controller.fixSceneControllers(widget.project);
        } else if (action != ReportDialogAction.proceed) {
          return;
        }

        bool ok;
        if (options.kioskMode) {
          ok = await controller.buildProject(
            widget.project,
            bundle: true,
            options: options,
            targetPlatform: options.targetPlatform,
            release: false,
          );
        } else {
          ok = await controller.exportProject(widget.project, options);
        }
        if (!mounted) return;
        _say(
          ok ? context.tr('Project exported.') : context.tr('Export failed.'),
          error: !ok,
        );
      });

  Future<void> _delete() async {
    final ok = await confirmDialog(
      context,
      title: context.tr('Delete project'),
      message: context.l10n.deleteProject(widget.project.name),
    );
    if (ok != true || !mounted) return;
    controller.deleteProject(widget.project);
    Navigator.of(context).pop();
  }

  /// Publishes the project, so the participants see the current state.
  Future<void> _publish() async {
    await _run(() async {
      final ok = await controller.publishSharedProject(widget.project);
      _say(
        ok
            ? context.tr('The project has been published for the participants.')
            : controller.collaborationNotice ?? context.tr('Could not publish the project.'),
        error: !ok,
      );
    });
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final project = widget.project;
    final initials = project.name.isEmpty
        ? '?'
        : project.name
            .split(' ')
            .map((w) => w.isNotEmpty ? w[0].toUpperCase() : '')
            .take(2)
            .join();

    return Dialog(
      insetPadding: const EdgeInsets.all(20),
      child: ConstrainedBox(
        constraints: const BoxConstraints(maxWidth: 560),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: <Widget>[
            // ============ Header ============
            _DialogHeader(
              title: context.tr('Project settings'),
              project: project,
              initials: initials,
              color: _ProjectSettingsDialogState._avatarColor(project.name),
              onClose: () => Navigator.of(context).pop(),
            ),
            const Divider(height: 1),

            // ============ Body ============
            Expanded(
              child: SingleChildScrollView(
                padding: const EdgeInsets.all(20),
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: <Widget>[
                    // ---- Project details ----
                    _SectionCard(
                      title: context.tr('Project details'),
                      icon: Icons.info_outline,
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.stretch,
                        children: <Widget>[
                          ListenableBuilder(
                            listenable: controller,
                            builder: (context, _) {
                              return Row(
                                children: <Widget>[
                                  Container(
                                    width: 44,
                                    height: 44,
                                    decoration: BoxDecoration(
                                      color: theme
                                          .colorScheme.surfaceContainerHighest,
                                      borderRadius: BorderRadius.circular(10),
                                    ),
                                    alignment: Alignment.center,
                                    child: projectIconWidget(
                                      widget.project.icon,
                                      size: 28,
                                      color: theme.colorScheme.primary,
                                    ),
                                  ),
                                  const SizedBox(width: 12),
                                  OutlinedButton.icon(
                                    onPressed: _busy
                                        ? null
                                        : () async {
                                            await showProjectIconPickerDialog(
                                              context,
                                              controller: controller,
                                              project: widget.project,
                                            );
                                          },
                                    icon: const Icon(Icons.edit_outlined, size: 18),
                                    label: Text(context.tr('Change icon')),
                                  ),
                                ],
                              );
                            },
                          ),
                          const SizedBox(height: 12),
                          TextField(
                            controller: _name,
                            enabled: !_busy,
                            autofocus: true,
                            style: theme.textTheme.titleMedium,
                            decoration: InputDecoration(
                              labelText: context.tr('Project name'),
                              border: const OutlineInputBorder(),
                              isDense: true,
                            ),
                            onChanged: (_) => _scheduleSave(),
                          ),
                          const SizedBox(height: 12),
                          TextField(
                            controller: _description,
                            enabled: !_busy,
                            minLines: 2,
                            maxLines: 4,
                            style: theme.textTheme.bodyMedium,
                            decoration: InputDecoration(
                              labelText: context.tr('Description'),
                              helperText: context.tr(
                                  'Shown in the README of the export.'),
                              border: const OutlineInputBorder(),
                              isDense: true,
                            ),
                            onChanged: (_) => _scheduleSave(),
                          ),
                          const SizedBox(height: 16),
                          // Owner badge.
                          if (project.ownerEmail != null) ...<Widget>[
                            Builder(builder: (context) {
                              final isProjectOwner =
                                  controller.userEmail?.toLowerCase() ==
                                          project.ownerEmail?.toLowerCase() ||
                                      (controller.userId != null &&
                                          controller.userId!.isNotEmpty &&
                                          controller.userId == project.ownerId);
                              final borderColor = theme.colorScheme.outlineVariant
                                  .withValues(alpha: 0.5);
                              return Container(
                                padding: const EdgeInsets.symmetric(
                                    horizontal: 12, vertical: 10),
                                decoration: BoxDecoration(
                                  color: theme.colorScheme.surfaceContainerHighest
                                      .withValues(alpha: 0.35),
                                  borderRadius: BorderRadius.circular(12),
                                  border: Border.all(color: borderColor),
                                ),
                                child: Row(
                                  children: <Widget>[
                                    UserAvatar(
                                      dataUrl: null,
                                      email: project.ownerEmail,
                                      radius: 18,
                                    ),
                                    const SizedBox(width: 12),
                                    Expanded(
                                      child: Column(
                                        crossAxisAlignment: CrossAxisAlignment.start,
                                        children: <Widget>[
                                          Text(
                                            context.tr('Owner'),
                                            style: theme.textTheme.labelSmall?.copyWith(
                                              color: theme.colorScheme.onSurfaceVariant,
                                              letterSpacing: 0.2,
                                            ),
                                          ),
                                          const SizedBox(height: 2),
                                          Text(
                                            project.ownerEmail ?? '',
                                            maxLines: 1,
                                            overflow: TextOverflow.ellipsis,
                                            style: theme.textTheme.bodyMedium?.copyWith(
                                              fontWeight: FontWeight.w500,
                                            ),
                                          ),
                                        ],
                                      ),
                                    ),
                                    if (isProjectOwner) ...<Widget>[
                                      const SizedBox(width: 8),
                                      Tooltip(
                                        message: context.tr('Transfer project'),
                                        child: OutlinedButton.icon(
                                          onPressed: _showTransferDialog,
                                          icon: const Icon(Icons.swap_horiz, size: 16),
                                          label: Text(context.tr('Transfer')),
                                          style: OutlinedButton.styleFrom(
                                            visualDensity: VisualDensity.compact,
                                            padding: const EdgeInsets.symmetric(
                                                horizontal: 12, vertical: 8),
                                          ),
                                        ),
                                      ),
                                    ],
                                  ],
                                ),
                              );
                            }),
                          ],
                          const SizedBox(height: 16),
                        ],
                      ),
                    ),
                    const SizedBox(height: 16),

                    // ---- Actions ----
                    _SectionCard(
                      title: context.tr('Actions'),
                      icon: Icons.play_circle_outline,
                      child: Wrap(
                        spacing: 10,
                        runSpacing: 10,
                        alignment: WrapAlignment.start,
                        children: <Widget>[
                          _ActionButton(
                            icon: Icons.tune_outlined,
                            label: context.tr('Edit main components'),
                            onPressed: _busy ? null : _showEditMainComponentsDialog,
                          ),
                          _ActionButton(
                            icon: Icons.view_agenda_outlined,
                            label: context.tr('Manage sections'),
                            onPressed: _busy ? null : _showManageSectionsDialog,
                          ),
                          _ActionButton(
                            icon: Icons.copy_all_outlined,
                            label: context.tr('Duplicate'),
                            onPressed: _busy
                                ? null
                                : () => _run(() async {
                                      controller.duplicateProject(
                                          widget.project);
                                      _say(context.tr('Project duplicated.'));
                                    }),
                          ),
                          TextButton.icon(
                            onPressed: _busy ? null : _delete,
                            icon: const Icon(Icons.delete_outline, size: 18),
                            style: TextButton.styleFrom(
                              foregroundColor: theme.colorScheme.error,
                            ),
                            label: Text(context.tr('Delete')),
                          ),
                        ],
                      ),
                    ),
                    const SizedBox(height: 16),

                    // ---- Participants ----
                    _SectionCard(
                      title: context.tr('Participants'),
                      icon: Icons.group_outlined,
                      trailing: project.collaborative
                          ? Container(
                              padding: const EdgeInsets.symmetric(
                                  horizontal: 8, vertical: 3),
                              decoration: BoxDecoration(
                                color: theme.colorScheme.primaryContainer,
                                borderRadius: BorderRadius.circular(999),
                              ),
                              child: Row(
                                mainAxisSize: MainAxisSize.min,
                                children: <Widget>[
                                  Icon(Icons.sync,
                                      size: 13,
                                      color:
                                          theme.colorScheme.onPrimaryContainer),
                                  const SizedBox(width: 4),
                                  Text(
                                    context.tr('Shared mode'),
                                    style: theme.textTheme.labelSmall
                                        ?.copyWith(
                                      color: theme.colorScheme
                                          .onPrimaryContainer,
                                    ),
                                  ),
                                ],
                              ),
                            )
                          : null,
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.stretch,
                        children: <Widget>[
                          const SizedBox(height: 8),
                          if (project.participants.isEmpty)
                            _EmptyParticipants()
                          else
                            ...project.participants.map((member) =>
                                _ParticipantRow(
                                  member: member,
                                  isOwner: controller.userEmail?.toLowerCase() ==
                                          project.ownerEmail?.toLowerCase() ||
                                      (controller.userId != null &&
                                          controller.userId!.isNotEmpty &&
                                          controller.userId == project.ownerId),
                                  enabled: !_busy,
                                  onRoleChanged: (role) =>
                                      _changeRole(member, role),
                                  onNameChanged: (name) =>
                                      _changeMemberName(member, name),
                                  onRemove: () => _removeParticipant(
                                      member.email),
                                )),
                          const SizedBox(height: 10),
                          Autocomplete<String>(
                            displayStringForOption: (option) => option,
                            optionsBuilder: (value) {
                              final query = value.text.trim().toLowerCase();
                              final accounts = controller
                                  .availableAccounts(widget.project)
                                  .map((a) => a.email)
                                  .where((email) =>
                                      query.isEmpty ||
                                      email.toLowerCase().contains(query))
                                  .toList();
                              if (query.contains('@') &&
                                  !accounts.contains(query)) {
                                accounts.insert(0, query);
                              }
                              return accounts;
                            },
                            onSelected: (email) => _inviteParticipant(email),
                            fieldViewBuilder:
                                (context, fieldController, focusNode,
                                    onSubmitted) {
                              return TextField(
                                controller: fieldController,
                                focusNode: focusNode,
                                enabled: !_busy,
                                decoration: InputDecoration(
                                  labelText: context.tr('Participant'),
                                  hintText: context.tr(
                                      'Pick an account or type an email'),
                                  prefixIcon:
                                      const Icon(Icons.person_add_alt,
                                          size: 18),
                                  border: const OutlineInputBorder(),
                                  isDense: true,
                                ),
                                onSubmitted: (value) =>
                                    _inviteParticipant(value),
                              );
                            },
                            optionsViewBuilder:
                                (context, onSelected, options) {
                              return Align(
                                alignment: Alignment.topLeft,
                                child: Material(
                                  elevation: 4,
                                  borderRadius: BorderRadius.circular(8),
                                  child: ConstrainedBox(
                                    constraints: const BoxConstraints(
                                        maxHeight: 220),
                                    child: ListView.builder(
                                      shrinkWrap: true,
                                      itemCount: options.length,
                                      itemBuilder: (context, index) {
                                        final option =
                                            options.elementAt(index);
                                        return ListTile(
                                          dense: true,
                                          leading: UserAvatar(
                                            dataUrl: null,
                                            email: option,
                                            radius: 13,
                                          ),
                                          title: Text(option,
                                              maxLines: 1,
                                              overflow:
                                                  TextOverflow.ellipsis),
                                          onTap: () => onSelected(option),
                                        );
                                      },
                                    ),
                                  ),
                                ),
                              );
                            },
                          ),
                          const SizedBox(height: 8),
                          Row(
                            children: <Widget>[
                              Text(context.tr('Rights'),
                                  style: theme.textTheme.bodySmall
                                      ?.copyWith(
                                    color: theme.colorScheme.onSurfaceVariant,
                                  )),
                              const SizedBox(width: 8),
                              _RoleChoice(
                                value: _inviteRole,
                                enabled: !_busy,
                                onChanged: (value) =>
                                    setState(() => _inviteRole = value ??
                                        'editor'),
                              ),
                            ],
                          ),
                          const SizedBox(height: 10),
                          OutlinedButton.icon(
                            onPressed: _busy
                                ? null
                                : () => _run(() async {
                                      final link =
                                          await controller.createInviteLink(
                                              _inviteRole);
                                      if (!mounted) return;
                                      if (link == null) {
                                        _say(
                                            controller.collaborationNotice ??
                                                context.tr('Could not create the link.'),
                                            error: true);
                                        return;
                                      }
                                      if (!mounted || !context.mounted) {
                                        return;
                                      }
                                      await showDialog<void>(
                                        context: context,
                                        builder: (context) =>
                                            _InviteLinkDialog(link: link),
                                      );
                                    }),
                            icon: const Icon(Icons.link, size: 18),
                            label: Text(context.tr('Invite by link')),
                          ),
                        ],
                      ),
                    ),
                    const SizedBox(height: 16),

                    // ---- History ----
                    _SectionCard(
                      title: context.tr('History'),
                      icon: Icons.history,
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.stretch,
                        children: <Widget>[
                          const SizedBox(height: 8),
                          ListenableBuilder(
                            listenable: controller,
                            builder: (context, _) {
                              final history = controller.history;
                              final myEmail = controller.userEmail?.toLowerCase().trim() ?? '';
                              final myVersions = history.versions
                                  .where((v) => myEmail.isEmpty || v.author.toLowerCase().trim() == myEmail)
                                  .toList();
                              if (myVersions.isEmpty && history.builds.isEmpty) {
                                return Text(
                                  context.tr(
                                      'The project has no versions yet: build it to release the first one.'),
                                  style: theme.textTheme.bodySmall
                                      ?.copyWith(
                                    color: theme.colorScheme.onSurfaceVariant,
                                  ),
                                );
                              }
                              final versions = myVersions.take(5).toList();
                              return Column(
                                crossAxisAlignment:
                                    CrossAxisAlignment.stretch,
                                children: <Widget>[
                                  for (var i = 0; i < versions.length; i++)
                                    _VersionLine(
                                      version: versions[i],
                                      previous: i + 1 < versions.length
                                          ? versions[i + 1]
                                          : null,
                                      controller: controller,
                                      project: widget.project,
                                    ),
                                  for (final build
                                      in history.builds.take(5))
                                    _BuildHistoryLine(record: build),
                                ],
                              );
                            },
                          ),
                        ],
                      ),
                    ),
                    const SizedBox(height: 16),

                    // ---- Publish ----
                    _SectionCard(
                      title: context.tr('Publication'),
                      icon: Icons.cloud_outlined,
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: <Widget>[
                          Row(
                            children: <Widget>[
                              Icon(
                                project.shared
                                    ? Icons.check_circle
                                    : Icons.cloud_off_outlined,
                                size: 18,
                                color: project.shared
                                    ? Colors.green
                                    : theme.colorScheme.onSurfaceVariant,
                              ),
                              const SizedBox(width: 8),
                              Text(
                                context.tr(project.shared
                                    ? 'Published'
                                    : 'Not published'),
                                style: theme.textTheme.bodyMedium,
                              ),
                            ],
                          ),
                          const SizedBox(height: 10),
                          OutlinedButton.icon(
                            onPressed: _busy ? null : _publish,
                            icon: const Icon(Icons.cloud_upload_outlined, size: 18),
                            label: Text(context.tr(project.shared
                                ? 'Publish again'
                                : 'Publish project')),
                          ),
                          const SizedBox(height: 12),
                          Text(
                            context.tr('Publication history'),
                            style: theme.textTheme.titleSmall?.copyWith(fontWeight: FontWeight.w600),
                          ),
                          const SizedBox(height: 8),
                          ListenableBuilder(
                            listenable: controller,
                            builder: (context, _) {
                              final pubs = controller.history.publications.take(10).toList();
                              if (pubs.isEmpty) {
                                return Text(
                                  context.tr('No publications yet.'),
                                  style: theme.textTheme.bodySmall?.copyWith(color: theme.colorScheme.onSurfaceVariant),
                                );
                              }
                              String two(int v) => v.toString().padLeft(2, '0');
                              return Column(
                                children: <Widget>[
                                  for (final p in pubs)
                                    InkWell(
                                      borderRadius: BorderRadius.circular(8),
                                      onTap: () {
                                        final versions = controller.history.versions;
                                        final pubIdx = pubs.indexOf(p);
                                        final prevPubRev = (pubIdx >= 0 && pubIdx + 1 < pubs.length) ? pubs[pubIdx + 1].revision : -1;
                                        final relevant = versions.where((v) => v.revision > prevPubRev && v.revision <= p.revision).toList();
                                        if (relevant.isEmpty) {
                                          final exact = versions.cast<ProjectVersion?>().firstWhere((v) => v!.revision == p.revision, orElse: () => null);
                                          if (exact != null) relevant.add(exact);
                                        }
                                        showDialog<void>(
                                          context: context,
                                          builder: (_) => _PublicationDetailDialog(
                                            publication: p,
                                            versions: relevant,
                                            controller: controller,
                                            project: widget.project,
                                          ),
                                        );
                                      },
                                      child: Container(
                                        width: double.infinity,
                                        margin: const EdgeInsets.only(bottom: 6),
                                        padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 8),
                                        decoration: BoxDecoration(
                                          color: theme.colorScheme.surfaceContainerHighest,
                                          borderRadius: BorderRadius.circular(8),
                                        ),
                                        child: Row(
                                          children: <Widget>[
                                            Icon(Icons.cloud_done_outlined, size: 16, color: theme.colorScheme.primary),
                                            const SizedBox(width: 8),
                                            Expanded(
                                              child: Text(
                                                p.author.isEmpty ? context.tr('Unknown') : p.author,
                                                style: theme.textTheme.bodyMedium,
                                                overflow: TextOverflow.ellipsis,
                                              ),
                                            ),
                                            Text(
                                              '${p.date.toLocal().year}-${two(p.date.toLocal().month)}-${two(p.date.toLocal().day)} ${two(p.date.toLocal().hour)}:${two(p.date.toLocal().minute)}',
                                              style: theme.textTheme.bodySmall?.copyWith(color: theme.colorScheme.onSurfaceVariant),
                                            ),
                                            const SizedBox(width: 4),
                                            Icon(Icons.chevron_right, size: 16, color: theme.colorScheme.onSurfaceVariant),
                                          ],
                                        ),
                                      ),
                                    ),
                                ],
                              );
                            },
                          ),
                        ],
                      ),
                    ),
                  ],
                ),
              ),
            ),

            // ============ Footer ============
            _DialogFooter(
              onClose: () => Navigator.of(context).pop(),
              showClose: false,
            ),
          ],
        ),
      ),
    );
  }

  Future<void> _showManageSectionsDialog() => showSectionManagementDialog(
        context,
        controller: controller,
        project: widget.project,
        closeParentOnDragMode: true,
      );

  Future<void> _showEditMainComponentsDialog() async {
    final packageCtrl = TextEditingController(text: widget.project.package);
    final mainClassCtrl = TextEditingController(text: widget.project.mainClass);
    String? packageError;
    final saved = await showDialog<bool>(
      context: context,
      builder: (ctx) {
        return StatefulBuilder(builder: (ctx, setDialogState) {
          final theme = Theme.of(ctx);
          return AlertDialog(
            title: Text(ctx.tr('Edit main components')),
            content: SizedBox(
              width: 460,
              child: Column(
                mainAxisSize: MainAxisSize.min,
                children: <Widget>[
                  TextField(
                    controller: packageCtrl,
                    autofocus: true,
                    decoration: InputDecoration(
                      labelText: ctx.tr('Java package'),
                      helperText: ctx.tr('Used for the generated Java sources.'),
                      errorText: packageError,
                      border: const OutlineInputBorder(),
                      isDense: true,
                    ),
                    onChanged: (v) => setDialogState(() {
                      packageError = _validatePackage(v);
                    }),
                  ),
                  const SizedBox(height: 12),
                  TextField(
                    controller: mainClassCtrl,
                    decoration: InputDecoration(
                      labelText: ctx.tr('Main class'),
                      helperText: ctx.tr('Entry point of the generated application.'),
                      border: const OutlineInputBorder(),
                      isDense: true,
                    ),
                  ),
                  const SizedBox(height: 16),
                  const Divider(height: 1),
                  const SizedBox(height: 12),
                  ListenableBuilder(
                    listenable: controller,
                    builder: (context, _) {
                      final hasAppIcon = (widget.project.appIconBase64 ?? '').trim().isNotEmpty;
                      return Row(
                        children: <Widget>[
                          Container(
                            width: 44,
                            height: 44,
                            decoration: BoxDecoration(
                              color: theme.colorScheme.surfaceContainerHighest,
                              borderRadius: BorderRadius.circular(10),
                            ),
                            alignment: Alignment.center,
                            child: ClipRRect(
                              borderRadius: BorderRadius.circular(8),
                              child: projectIconWidget(
                                hasAppIcon ? widget.project.appIconBase64 : kDefaultAppIconDataUrl,
                                size: 32,
                                color: theme.colorScheme.primary,
                              ),
                            ),
                          ),
                          const SizedBox(width: 12),
                          Expanded(
                            child: Column(
                              crossAxisAlignment: CrossAxisAlignment.start,
                              children: <Widget>[
                                Text(ctx.tr('Application icon'), style: theme.textTheme.bodyMedium),
                                Text(
                                  hasAppIcon
                                      ? ctx.tr('Used for the exported/built app (window and exe icon).')
                                      : ctx.tr('No custom icon selected. The default OS icon will be used.'),
                                  style: theme.textTheme.bodySmall?.copyWith(color: theme.colorScheme.onSurfaceVariant),
                                ),
                              ],
                            ),
                          ),
                          const SizedBox(width: 8),
                          OutlinedButton.icon(
                            onPressed: () async {
                              var selected = await showIconPickerDialog(
                                context,
                                currentIcon: widget.project.appIconBase64,
                              );
                              if (selected != null) {
                                if (!selected.startsWith('data:image') && kProjectIcons.containsKey(selected)) {
                                  selected = await iconKeyToDataUrl(selected);
                                }
                                controller.setProjectAppIcon(widget.project, selected);
                              }
                            },
                            icon: const Icon(Icons.edit_outlined, size: 18),
                            label: Text(ctx.tr('Change')),
                          ),
                          if (hasAppIcon) ...<Widget>[
                            const SizedBox(width: 4),
                            IconButton(
                              tooltip: ctx.tr('Remove'),
                              onPressed: () => controller.setProjectAppIcon(widget.project, null),
                              icon: const Icon(Icons.delete_outline),
                            ),
                          ],
                        ],
                      );
                    },
                  ),
                ],
              ),
            ),
            actions: <Widget>[
              TextButton(
                onPressed: () => Navigator.of(ctx).pop(false),
                child: Text(ctx.tr('Cancel')),
              ),
              FilledButton(
                onPressed: () {
                  final err = _validatePackage(packageCtrl.text);
                  if (err != null) {
                    setDialogState(() => packageError = err);
                    return;
                  }
                  Navigator.of(ctx).pop(true);
                },
                child: Text(ctx.tr('Save')),
              ),
            ],
          );
        });
      },
    );
    if (saved != true || !mounted) {
      packageCtrl.dispose();
      mainClassCtrl.dispose();
      return;
    }
    final newPackage = packageCtrl.text.trim();
    final newMainClass = mainClassCtrl.text.trim().isEmpty ? widget.project.mainClass : mainClassCtrl.text.trim();
    final changed = <String>[];
    if (newPackage != widget.project.package) {
      controller.setProjectPackage(widget.project, newPackage);
      _packageController.text = newPackage;
      changed.add(context.tr('package'));
    }
    if (newMainClass != widget.project.mainClass) {
      controller.setProjectMainClass(widget.project, newMainClass);
      _mainClassController.text = newMainClass;
      changed.add(context.tr('main class'));
    }
    packageCtrl.dispose();
    mainClassCtrl.dispose();
    if (changed.isNotEmpty) {
      _say('${context.tr('Project updated')} (${changed.join(', ')}).');
    }
  }

  void _showTransferDialog() async {
    await controller.loadAccounts();
    final candidates = <Account>[];
    final seen = <String>{};
    final ownerEmail = widget.project.ownerEmail?.toLowerCase();
    final myEmail = controller.userEmail?.toLowerCase();
    for (final m in widget.project.members) {
      final email = m.email.trim();
      if (email.isEmpty) continue;
      final lower = email.toLowerCase();
      if (lower == ownerEmail || lower == myEmail) continue;
      if (seen.add(lower)) {
        final acc = controller.accounts.cast<Account?>().firstWhere(
              (a) => a!.email.toLowerCase() == lower,
              orElse: () => null,
            );
        candidates.add(acc ?? Account(id: '', email: email));
      }
    }
    for (final a in controller.accounts) {
      final lower = a.email.toLowerCase();
      if (lower == ownerEmail || lower == myEmail) continue;
      if (seen.add(lower)) candidates.add(a);
    }

    if (!mounted) return;
    if (candidates.isEmpty) {
      _say(context.tr('No other users available.'));
      return;
    }

    String? selected = candidates.first.email;
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (ctx) {
        return StatefulBuilder(builder: (ctx, setDialogState) {
          return AlertDialog(
            title: Text(ctx.tr('Transfer ownership')),
            content: SizedBox(
              width: 420,
              child: Column(
                mainAxisSize: MainAxisSize.min,
                crossAxisAlignment: CrossAxisAlignment.start,
                children: <Widget>[
                  Text(ctx.tr('Select the new owner:')),
                  const SizedBox(height: 12),
                  Flexible(
                    child: SingleChildScrollView(
                      child: Column(
                        children: candidates.map<Widget>((Account a) {
                          return RadioListTile<String>(
                            value: a.email,
                            groupValue: selected,
                            title: Text(a.email),
                            secondary: UserAvatar(
                              dataUrl: null,
                              email: a.email,
                              radius: 16,
                            ),
                            onChanged: (v) => setDialogState(() => selected = v),
                          );
                        }).toList(),
                      ),
                    ),
                  ),
                ],
              ),
            ),
            actions: <Widget>[
              TextButton(
                onPressed: () => Navigator.of(ctx).pop(false),
                child: Text(ctx.tr('Cancel')),
              ),
              FilledButton(
                onPressed: selected == null
                    ? null
                    : () => Navigator.of(ctx).pop(true),
                child: Text(ctx.tr('Transfer')),
              ),
            ],
          );
        });
      },
    );

    if (confirmed != true || selected == null || !mounted) return;
    final ok = await controller.transferProjectOwnership(widget.project, selected!);
    if (!mounted) return;
    _say(
      ok
          ? context.tr('Ownership transferred.')
          : (controller.collaborationNotice ?? context.tr('Failed to transfer ownership.')),
      error: !ok,
    );
  }

  /// Adds a participant to the project and switches it to the shared mode.
  Future<void> _inviteParticipant(String email) async {
    final address = email.trim();
    if (address.isEmpty) {
      _say(context.tr('Enter the email of the participant.'), error: true);
      return;
    }
    await _run(() async {
      final ok = await controller.inviteCollaborator(address, _inviteRole, widget.project);
      if (!mounted) return;
      if (!ok) {
        _say(controller.collaborationNotice ?? context.tr('Could not add the participant.'),
            error: true);
        return;
      }
      _say(context.tr('The participant has been added.'));
    });
  }

  /// Changes the rights of a participant.
  Future<void> _changeRole(ProjectMember member, String role) async {
    await _run(() async {
      final ok = await controller.changeCollaboratorRole(member.email, role, widget.project);
      if (!mounted) return;
      if (!ok) {
        _say(controller.collaborationNotice ??
            context.tr('Could not change the rights.'),
            error: true);
        return;
      }
      _say(context.tr('The rights have been changed.'));
    });
  }

  /// Changes the display name tag of a participant.
  Future<void> _changeMemberName(ProjectMember member, String name) async {
    await _run(() async {
      final ok = await controller.changeCollaboratorName(member.email, name, widget.project);
      if (!mounted) return;
      if (!ok) {
        _say(controller.collaborationNotice ??
            context.tr('Could not update the participant name.'),
            error: true);
        return;
      }
      _say(context.tr('Participant name updated.'));
    });
  }

  /// Removes a participant from the project.
  Future<void> _removeParticipant(String email) async {
    await _run(() async {
      final ok = await controller.removeCollaborator(email, widget.project);
      if (!mounted) return;
      if (!ok) {
        _say(controller.collaborationNotice ??
            context.tr('Could not remove the participant.'),
            error: true);
        return;
      }
      _say(context.tr('The participant has been removed.'));
    });
  }
}

/// Shows the invitation link so that it can be copied and sent.
class _InviteLinkDialog extends StatefulWidget {
  const _InviteLinkDialog({required this.link});

  final String link;

  @override
  State<_InviteLinkDialog> createState() => _InviteLinkDialogState();
}

class _InviteLinkDialogState extends State<_InviteLinkDialog> {
  bool _copied = false;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    return Dialog(
      insetPadding: const EdgeInsets.all(20),
      child: ConstrainedBox(
        constraints: const BoxConstraints(maxWidth: 420),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: <Widget>[
            _DialogHeader(
              title: context.tr('Invitation link'),
              icon: Icons.link,
              color: theme.colorScheme.primary,
              onClose: () => Navigator.of(context).pop(),
            ),
            const Divider(height: 1),
            Padding(
              padding: const EdgeInsets.all(20),
              child: Column(
                mainAxisSize: MainAxisSize.min,
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: <Widget>[
                  Text(
                    context.tr(
                        'Send the link to the person: they join the project when they open it.'),
                    style: theme.textTheme.bodySmall?.copyWith(
                      color: theme.colorScheme.onSurfaceVariant,
                    ),
                  ),
                  const SizedBox(height: 12),
                  SelectableText(
                    widget.link,
                    style: theme.textTheme.bodySmall?.copyWith(
                      fontFamily: 'monospace',
                    ),
                  ),
                ],
              ),
            ),
            const Divider(height: 1),
            _DialogFooter(
              onClose: () => Navigator.of(context).pop(),
              actions: <Widget>[
                TextButton.icon(
                  onPressed: () async {
                    await Clipboard.setData(ClipboardData(text: widget.link));
                    if (mounted) setState(() => _copied = true);
                  },
                  icon: Icon(_copied ? Icons.check : Icons.copy, size: 16),
                  label: Text(context.tr(_copied ? 'Copied' : 'Copy')),
                ),
                TextButton(
                  onPressed: () => Navigator.of(context).pop(),
                  child: Text(context.tr('Close')),
                ),
              ],
            ),
          ],
        ),
      ),
    );
  }
}

/// A participant of the project with his picture, his rights and the button
/// that removes him.
class _ParticipantRow extends StatelessWidget {
  const _ParticipantRow({
    required this.member,
    required this.isOwner,
    required this.enabled,
    required this.onRoleChanged,
    required this.onNameChanged,
    required this.onRemove,
  });

  final ProjectMember member;
  final bool isOwner;
  final bool enabled;
  final ValueChanged<String> onRoleChanged;
  final ValueChanged<String> onNameChanged;
  final VoidCallback onRemove;

  Future<void> _editName(BuildContext context) async {
    final ctrl = TextEditingController(text: member.name);
    final result = await showDialog<String>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: Text(ctx.tr('Participant name tag')),
        content: SizedBox(
          width: 360,
          child: TextField(
            controller: ctrl,
            autofocus: true,
            decoration: InputDecoration(
              labelText: ctx.tr('Name tag'),
              hintText: ctx.tr('e.g. Frontend developer'),
              border: const OutlineInputBorder(),
              isDense: true,
            ),
            onSubmitted: (v) => Navigator.of(ctx).pop(v),
          ),
        ),
        actions: <Widget>[
          TextButton(
            onPressed: () => Navigator.of(ctx).pop(),
            child: Text(ctx.tr('Cancel')),
          ),
          FilledButton(
            onPressed: () => Navigator.of(ctx).pop(ctrl.text),
            child: Text(ctx.tr('Save')),
          ),
        ],
      ),
    );
    ctrl.dispose();
    if (result == null) return;
    onNameChanged(result.trim());
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final nameTag = member.name.trim();
    return Container(
      margin: const EdgeInsets.only(bottom: 6),
      padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 8),
      decoration: BoxDecoration(
        color: theme.colorScheme.surfaceContainerHighest,
        borderRadius: BorderRadius.circular(10),
      ),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: <Widget>[
          Padding(
            padding: const EdgeInsets.only(top: 2),
            child: UserAvatar(dataUrl: null, email: member.email, radius: 16),
          ),
          const SizedBox(width: 10),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: <Widget>[
                Row(
                  children: <Widget>[
                    Flexible(
                      child: Text(
                        nameTag.isNotEmpty ? nameTag : member.email,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: theme.textTheme.bodyMedium?.copyWith(
                          fontWeight: FontWeight.w500,
                        ),
                      ),
                    ),
                    if (nameTag.isNotEmpty) ...<Widget>[
                      const SizedBox(width: 6),
                      Flexible(
                        child: Text(
                          member.email,
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: theme.textTheme.bodySmall?.copyWith(
                            color: theme.colorScheme.onSurfaceVariant,
                          ),
                        ),
                      ),
                    ],
                  ],
                ),
                if (isOwner) ...<Widget>[
                  const SizedBox(height: 4),
                  Wrap(
                    spacing: 6,
                    runSpacing: 4,
                    crossAxisAlignment: WrapCrossAlignment.center,
                    children: <Widget>[
                      _RoleChoice(
                        value: member.role,
                        enabled: enabled,
                        onChanged: (value) => onRoleChanged(value ?? 'editor'),
                      ),
                      InkWell(
                        borderRadius: BorderRadius.circular(999),
                        onTap: enabled ? () => _editName(context) : null,
                        child: Container(
                          padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 4),
                          decoration: BoxDecoration(
                            borderRadius: BorderRadius.circular(999),
                            border: Border.all(color: theme.colorScheme.outlineVariant),
                          ),
                          child: Row(
                            mainAxisSize: MainAxisSize.min,
                            children: <Widget>[
                              Icon(Icons.badge_outlined, size: 14, color: theme.colorScheme.onSurfaceVariant),
                              const SizedBox(width: 4),
                              Text(
                                nameTag.isNotEmpty ? context.tr('Edit tag') : context.tr('Add tag'),
                                style: theme.textTheme.labelSmall?.copyWith(color: theme.colorScheme.onSurfaceVariant),
                              ),
                            ],
                          ),
                        ),
                      ),
                    ],
                  ),
                ] else ...<Widget>[
                  const SizedBox(height: 4),
                  _RoleTag(role: member.role),
                ],
              ],
            ),
          ),
          IconButton(
            tooltip: context.tr('Remove participant'),
            onPressed: enabled ? onRemove : null,
            icon: const Icon(Icons.close, size: 16),
            visualDensity: VisualDensity.compact,
            color: theme.colorScheme.onSurfaceVariant,
          ),
        ],
      ),
    );
  }
}

class _RoleTag extends StatelessWidget {
  const _RoleTag({required this.role});
  final String role;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final isEditor = role == 'editor';
    final color = isEditor ? theme.colorScheme.primary : theme.colorScheme.tertiary;
    final bg = color.withValues(alpha: 0.12);
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 3),
      decoration: BoxDecoration(
        color: bg,
        borderRadius: BorderRadius.circular(999),
        border: Border.all(color: color.withValues(alpha: 0.25)),
      ),
      child: Text(
        context.tr(isEditor ? 'Editor' : 'Viewer'),
        style: theme.textTheme.labelSmall?.copyWith(
          color: color,
          fontWeight: FontWeight.w600,
        ),
      ),
    );
  }
}

/// The rights of a participant: editor or viewer.
class _RoleChoice extends StatelessWidget {
  const _RoleChoice({
    required this.value,
    required this.enabled,
    required this.onChanged,
  });

  final String value;
  final bool enabled;
  final ValueChanged<String?> onChanged;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final isEditor = value == 'editor';
    final color = isEditor ? theme.colorScheme.primary : theme.colorScheme.tertiary;
    final bg = color.withValues(alpha: 0.12);
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 1),
      decoration: BoxDecoration(
        color: bg,
        borderRadius: BorderRadius.circular(999),
        border: Border.all(color: color.withValues(alpha: 0.25)),
      ),
      child: DropdownButtonHideUnderline(
        child: DropdownButton<String>(
          value: value,
          isDense: true,
          underline: const SizedBox.shrink(),
          borderRadius: BorderRadius.circular(8),
          style: theme.textTheme.labelSmall?.copyWith(
            color: color,
            fontWeight: FontWeight.w600,
          ),
          icon: Icon(Icons.expand_more, size: 16, color: color),
          onChanged: enabled ? onChanged : null,
          items: <DropdownMenuItem<String>>[
            DropdownMenuItem<String>(
              value: 'editor',
              child: Text(context.tr('Editor')),
            ),
            DropdownMenuItem<String>(
              value: 'viewer',
              child: Text(context.tr('Viewer')),
            ),
          ],
        ),
      ),
    );
  }
}

/// Shown when nobody has been invited yet.
class _EmptyParticipants extends StatelessWidget {
  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    return Container(
      width: double.infinity,
      margin: const EdgeInsets.only(bottom: 6),
      padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 12),
      decoration: BoxDecoration(
        color: theme.colorScheme.surfaceContainerHighest,
        borderRadius: BorderRadius.circular(10),
        border: Border.all(
          color: theme.colorScheme.outlineVariant.withValues(alpha: 0.5),
        ),
      ),
      child: Text(
        context.tr(
            'Nobody has been invited yet. Add a participant to work on the project together.'),
        style: theme.textTheme.bodySmall?.copyWith(
          color: theme.colorScheme.onSurfaceVariant,
        ),
      ),
    );
  }
}

class _InfoRow extends StatelessWidget {
  const _InfoRow({required this.label, required this.value});

  final String label;
  final String value;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    return Padding(
      padding: const EdgeInsets.only(bottom: 6),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: <Widget>[
          SizedBox(
            width: 120,
            child: Text(
              label,
              style: theme.textTheme.bodySmall?.copyWith(
                color: theme.colorScheme.onSurfaceVariant,
              ),
            ),
          ),
          Expanded(
            child: Text(value, style: theme.textTheme.bodyMedium),
          ),
        ],
      ),
    );
  }
}

/// A released version in the history of the project.
class _VersionLine extends StatelessWidget {
  const _VersionLine({
    required this.version,
    this.previous,
    required this.controller,
    required this.project,
  });

  final ProjectVersion version;
  final ProjectVersion? previous;
  final EditorController controller;
  final Project project;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    return InkWell(
      borderRadius: BorderRadius.circular(10),
      onTap: () => showDialog<void>(
        context: context,
        builder: (_) => _VersionDetailDialog(
          version: version,
          previous: previous,
          controller: controller,
          project: project,
        ),
      ),
      child: Container(
        margin: const EdgeInsets.only(bottom: 6),
        padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 8),
        decoration: BoxDecoration(
          color: theme.colorScheme.surfaceContainerHighest,
          borderRadius: BorderRadius.circular(10),
        ),
        child: Row(
          children: <Widget>[
            Icon(Icons.new_releases_outlined,
                size: 16, color: theme.colorScheme.primary),
            const SizedBox(width: 8),
            Text('v${version.revision}',
                style: theme.textTheme.bodyMedium?.copyWith(
                  fontWeight: FontWeight.w700,
                )),
            const SizedBox(width: 8),
            Expanded(
              child: Text(
                version.summary.isEmpty
                    ? context.tr('No notes')
                    : version.summary,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: theme.textTheme.bodyMedium,
              ),
            ),
            Icon(Icons.chevron_right, size: 14,
                color: theme.colorScheme.onSurfaceVariant),
            const SizedBox(width: 6),
            Text(version.author,
                style: theme.textTheme.bodySmall?.copyWith(
                  color: theme.colorScheme.onSurfaceVariant,
                )),
          ],
        ),
      ),
    );
  }
}

enum _VDiffKind { equal, insert, delete }

class _VDiffOp {
  const _VDiffOp(this.kind, this.text, {this.oldLine, this.newLine});
  final _VDiffKind kind;
  final String text;
  final int? oldLine;
  final int? newLine;
}

List<_VDiffOp> _computeVersionLineDiff(String oldText, String newText) {
  List<String> splitLines(String s) {
    if (s.isEmpty) return const <String>[];
    final normalized = s.replaceAll('\r\n', '\n').replaceAll('\r', '\n');
    final parts = normalized.split('\n');
    if (normalized.endsWith('\n') && parts.isNotEmpty) {
      return parts.sublist(0, parts.length - 1);
    }
    return parts;
  }
  final a = splitLines(oldText);
  final b = splitLines(newText);
  final n = a.length;
  final m = b.length;
  final dp = List<List<int>>.generate(n + 1, (_) => List<int>.filled(m + 1, 0));
  for (int i = n - 1; i >= 0; i--) {
    for (int j = m - 1; j >= 0; j--) {
      if (a[i] == b[j]) {
        dp[i][j] = dp[i + 1][j + 1] + 1;
      } else {
        dp[i][j] = dp[i + 1][j] >= dp[i][j + 1] ? dp[i + 1][j] : dp[i][j + 1];
      }
    }
  }
  final ops = <_VDiffOp>[];
  int i = 0, j = 0, oldLine = 1, newLine = 1;
  while (i < n && j < m) {
    if (a[i] == b[j]) {
      ops.add(_VDiffOp(_VDiffKind.equal, a[i], oldLine: oldLine, newLine: newLine));
      i++; j++; oldLine++; newLine++;
    } else if (dp[i + 1][j] >= dp[i][j + 1]) {
      ops.add(_VDiffOp(_VDiffKind.delete, a[i], oldLine: oldLine));
      i++; oldLine++;
    } else {
      ops.add(_VDiffOp(_VDiffKind.insert, b[j], newLine: newLine));
      j++; newLine++;
    }
  }
  while (i < n) {
    ops.add(_VDiffOp(_VDiffKind.delete, a[i], oldLine: oldLine));
    i++; oldLine++;
  }
  while (j < m) {
    ops.add(_VDiffOp(_VDiffKind.insert, b[j], newLine: newLine));
    j++; newLine++;
  }
  return ops;
}

class _VersionFileDiff extends StatelessWidget {
  const _VersionFileDiff({required this.path, required this.before, required this.after});
  final String path;
  final String before;
  final String after;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final ops = _computeVersionLineDiff(before, after);
    final hasChanges = ops.any((o) => o.kind != _VDiffKind.equal);
    const contextLines = 2;
    final show = List<bool>.filled(ops.length, false);
    for (int i = 0; i < ops.length; i++) {
      if (ops[i].kind == _VDiffKind.equal) continue;
      final start = (i - contextLines) < 0 ? 0 : i - contextLines;
      final end = (i + contextLines) >= ops.length ? ops.length - 1 : i + contextLines;
      for (int j = start; j <= end; j++) {
        show[j] = true;
      }
    }
    final rows = <Widget>[];
    bool inGap = false;
    for (int i = 0; i < ops.length; i++) {
      if (!show[i]) { inGap = true; continue; }
      if (inGap && rows.isNotEmpty) {
        rows.add(Padding(
          padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 4),
          child: Text('...', style: theme.textTheme.bodySmall?.copyWith(fontFamily: 'monospace', color: theme.colorScheme.onSurfaceVariant)),
        ));
      }
      inGap = false;
      final op = ops[i];
      Color? bg;
      Color fg = theme.colorScheme.onSurface;
      String prefix = ' ';
      Color prefixColor = theme.colorScheme.onSurfaceVariant;
      if (op.kind == _VDiffKind.insert) {
        bg = Colors.green.withValues(alpha: 0.10);
        fg = Colors.green.shade800;
        prefix = '+';
        prefixColor = Colors.green.shade800;
      } else if (op.kind == _VDiffKind.delete) {
        bg = theme.colorScheme.error.withValues(alpha: 0.08);
        fg = theme.colorScheme.error;
        prefix = '-';
        prefixColor = theme.colorScheme.error;
      }
      rows.add(Container(
        width: double.infinity,
        color: bg,
        padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 2),
        child: Row(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: <Widget>[
            SizedBox(width: 34, child: Text(op.oldLine?.toString() ?? '', textAlign: TextAlign.right, style: theme.textTheme.bodySmall?.copyWith(fontFamily: 'monospace', color: theme.colorScheme.onSurfaceVariant, fontSize: 11))),
            const SizedBox(width: 6),
            SizedBox(width: 34, child: Text(op.newLine?.toString() ?? '', textAlign: TextAlign.right, style: theme.textTheme.bodySmall?.copyWith(fontFamily: 'monospace', color: theme.colorScheme.onSurfaceVariant, fontSize: 11))),
            const SizedBox(width: 8),
            Text(prefix, style: TextStyle(fontFamily: 'monospace', fontWeight: FontWeight.w700, color: prefixColor, fontSize: 12.5)),
            const SizedBox(width: 6),
            Expanded(child: SelectableText(op.text.isEmpty ? ' ' : op.text, style: TextStyle(fontFamily: 'monospace', fontSize: 12.5, color: fg, height: 1.35))),
          ],
        ),
      ));
    }

    return Container(
      width: double.infinity,
      margin: const EdgeInsets.only(bottom: 12),
      decoration: BoxDecoration(
        borderRadius: BorderRadius.circular(10),
        border: Border.all(color: theme.colorScheme.outlineVariant.withValues(alpha: 0.7)),
      ),
      clipBehavior: Clip.antiAlias,
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: <Widget>[
          Container(
            width: double.infinity,
            padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 8),
            color: theme.colorScheme.surfaceContainerHighest,
            child: Row(
              children: <Widget>[
                Icon(Icons.difference_outlined, size: 15, color: theme.colorScheme.primary),
                const SizedBox(width: 8),
                Expanded(child: Text(path, style: theme.textTheme.bodySmall?.copyWith(fontFamily: 'monospace', fontWeight: FontWeight.w600))),
              ],
            ),
          ),
          if (!hasChanges)
            Padding(
              padding: const EdgeInsets.all(10),
              child: Text(context.tr('No file content changes.'), style: theme.textTheme.bodySmall?.copyWith(color: theme.colorScheme.onSurfaceVariant)),
            )
          else
            SingleChildScrollView(
              scrollDirection: Axis.horizontal,
              child: ConstrainedBox(
                constraints: const BoxConstraints(minWidth: 480),
                child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: rows),
              ),
            ),
        ],
      ),
    );
  }
}

class _PublicationDetailDialog extends StatefulWidget {
  const _PublicationDetailDialog({
    required this.publication,
    required this.versions,
    required this.controller,
    required this.project,
  });

  final PublicationRecord publication;
  final List<ProjectVersion> versions;
  final EditorController controller;
  final Project project;

  @override
  State<_PublicationDetailDialog> createState() => _PublicationDetailDialogState();
}

class _PublicationDetailDialogState extends State<_PublicationDetailDialog> {
  bool _busy = false;

  Future<void> _export() async {
    final options = await showExportDialog(context);
    if (options == null) return;
    if (!mounted) return;
    setState(() => _busy = true);
    bool result = false;
    try {
      if (options.kioskMode) {
        result = await widget.controller.buildProject(
          widget.project,
          bundle: true,
          options: options,
          targetPlatform: options.targetPlatform,
          release: false,
        );
      } else {
        result = await widget.controller.exportProject(widget.project, options);
      }
    } catch (_) {
      result = false;
    }
    if (!mounted) return;
    setState(() => _busy = false);
    ScaffoldMessenger.maybeOf(context)?.showSnackBar(SnackBar(
      content: Text(context.tr(result ? 'Project exported.' : 'Export failed.')),
    ));
  }

  Future<void> _downloadSources() async {
    setState(() => _busy = true);
    final ok = await widget.controller.downloadProjectSources(widget.project);
    if (!mounted) return;
    setState(() => _busy = false);
    ScaffoldMessenger.maybeOf(context)?.showSnackBar(SnackBar(
      content: Text(context.tr(ok ? 'Project sources downloaded.' : 'Could not download project sources.')),
    ));
  }

  Future<void> _deletePublication() async {
    final confirm = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: Text(ctx.tr('Delete publication')),
        content: Text(ctx.tr('Delete this publication from history?')),
        actions: <Widget>[
          TextButton(onPressed: () => Navigator.of(ctx).pop(false), child: Text(ctx.tr('Cancel'))),
          FilledButton(onPressed: () => Navigator.of(ctx).pop(true), child: Text(ctx.tr('Delete'))),
        ],
      ),
    );
    if (confirm != true || !mounted) return;
    setState(() => _busy = true);
    final ok = await widget.controller.deleteProjectPublication(widget.project, widget.publication);
    if (!mounted) return;
    setState(() => _busy = false);
    final messenger = ScaffoldMessenger.maybeOf(context);
    if (ok) {
      Navigator.of(context).pop();
      messenger?.showSnackBar(SnackBar(content: Text(context.tr('Publication deleted.'))));
    } else {
      messenger?.showSnackBar(SnackBar(content: Text(context.tr('Could not delete publication.'))));
    }
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final date = widget.publication.date.toLocal();
    String two(int v) => v.toString().padLeft(2, '0');
    final dateStr = '${date.year}-${two(date.month)}-${two(date.day)} ${two(date.hour)}:${two(date.minute)}';
    final allChanges = <FileChangeRecord>[
      for (final v in widget.versions) ...v.changes,
    ];
    return Dialog(
      insetPadding: const EdgeInsets.all(20),
      child: ConstrainedBox(
        constraints: const BoxConstraints(maxWidth: 760),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: <Widget>[
            _DialogHeader(
              title: context.tr('Publication'),
              subtitle: dateStr,
              icon: Icons.cloud_done_outlined,
              color: theme.colorScheme.primary,
              onClose: () => Navigator.of(context).pop(),
            ),
            const Divider(height: 1),
            Flexible(
              child: SingleChildScrollView(
                padding: const EdgeInsets.all(20),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: <Widget>[
                    _DetailRow(label: context.tr('Author'), value: widget.publication.author.isEmpty ? context.tr('Unknown') : widget.publication.author),
                    if (widget.publication.summary.isNotEmpty) ...<Widget>[
                      const SizedBox(height: 8),
                      Text(widget.publication.summary, style: theme.textTheme.bodyMedium),
                    ],
                    const SizedBox(height: 16),
                    Text(context.tr('What changed'), style: theme.textTheme.titleMedium?.copyWith(fontWeight: FontWeight.w600)),
                    const SizedBox(height: 8),
                    if (allChanges.isEmpty && widget.versions.isEmpty)
                      Text(context.tr('No specific changes recorded.'), style: theme.textTheme.bodySmall?.copyWith(color: theme.colorScheme.onSurfaceVariant))
                    else if (allChanges.isEmpty)
                      for (final v in widget.versions)
                        Padding(
                          padding: const EdgeInsets.only(bottom: 8),
                          child: Text(v.summary.isEmpty ? context.tr('No specific changes recorded.') : v.summary, style: theme.textTheme.bodyMedium),
                        )
                    else
                      for (final c in allChanges)
                        _VersionFileDiff(path: c.path, before: c.before, after: c.after),
                  ],
                ),
              ),
            ),
            const Divider(height: 1),
            Padding(
              padding: const EdgeInsets.fromLTRB(16, 12, 16, 16),
              child: Wrap(
                alignment: WrapAlignment.end,
                spacing: 8,
                runSpacing: 8,
                children: <Widget>[
                  OutlinedButton.icon(
                    onPressed: _busy ? null : _downloadSources,
                    icon: const Icon(Icons.download_outlined, size: 18),
                    label: Text(context.tr('Download project sources')),
                  ),
                  OutlinedButton.icon(
                    onPressed: _busy ? null : _deletePublication,
                    icon: const Icon(Icons.delete_outline, size: 18),
                    style: OutlinedButton.styleFrom(foregroundColor: Theme.of(context).colorScheme.error),
                    label: Text(context.tr('Delete publication')),
                  ),
                  FilledButton.icon(
                    onPressed: _busy ? null : _export,
                    icon: const Icon(Icons.download_outlined, size: 18),
                    label: Text(context.tr('Download build')),
                  ),
                ],
              ),
            ),
          ],
        ),
      ),
    );
  }
}

/// Detail modal of a released version: what changed compared to the previous
/// version.
class _VersionDetailDialog extends StatefulWidget {
  const _VersionDetailDialog({
    required this.version,
    this.previous,
    required this.controller,
    required this.project,
  });

  final ProjectVersion version;
  final ProjectVersion? previous;
  final EditorController controller;
  final Project project;

  @override
  State<_VersionDetailDialog> createState() => _VersionDetailDialogState();
}

class _VersionDetailDialogState extends State<_VersionDetailDialog> {
  bool _publishing = false;

  ProjectVersion get version => widget.version;
  ProjectVersion? get previous => widget.previous;

  List<String> get addedScenes => version.sceneNames
      .where((name) => previous == null || !previous!.sceneNames.contains(name))
      .toList();

  List<String> get removedScenes => previous == null
      ? <String>[]
      : previous!.sceneNames
          .where((name) => !version.sceneNames.contains(name))
          .toList();

  String? get _changedFile {
    final s = version.summary.trim();
    const prefix = 'Updated file: ';
    if (s.startsWith(prefix)) return s.substring(prefix.length).trim();
    return null;
  }

  Future<void> _publishVersion() async {
    setState(() => _publishing = true);
    final ok = await widget.controller.publishSharedProject(widget.project);
    if (!mounted) return;
    setState(() => _publishing = false);
    final msg = ok
        ? context.tr('Version published.')
        : (widget.controller.collaborationNotice ?? context.tr('Could not publish the project.'));
    ScaffoldMessenger.maybeOf(context)?.showSnackBar(SnackBar(content: Text(msg)));
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final date = '${version.date.day.toString().padLeft(2, '0')}'
        '.${version.date.month.toString().padLeft(2, '0')}'
        '.${version.date.year} '
        '${version.date.hour.toString().padLeft(2, '0')}'
        ':${version.date.minute.toString().padLeft(2, '0')}';

    final changedFile = _changedFile;
    final sceneDelta = previous == null ? null : version.scenesCount - previous!.scenesCount;
    final filesDelta = previous == null ? null : version.filesCount - previous!.filesCount;
    final hasSceneChanges = addedScenes.isNotEmpty || removedScenes.isNotEmpty;
    final hasCountChanges = (sceneDelta != null && sceneDelta != 0) || (filesDelta != null && filesDelta != 0);
    final hasFileDiffs = version.changes.isNotEmpty;
    final hasAnyChange = changedFile != null || hasSceneChanges || hasCountChanges || version.summary.trim().isNotEmpty || hasFileDiffs;

    return Dialog(
      insetPadding: const EdgeInsets.all(20),
      child: ConstrainedBox(
        constraints: const BoxConstraints(maxWidth: 760),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: <Widget>[
            _DialogHeader(
              title: 'v${version.revision}',
              subtitle: date,
              icon: Icons.new_releases_outlined,
              color: theme.colorScheme.primary,
              onClose: () => Navigator.of(context).pop(),
            ),
            const Divider(height: 1),
            Flexible(
              child: SingleChildScrollView(
                padding: const EdgeInsets.all(20),
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: <Widget>[
                    _DetailRow(
                      label: context.tr('Author'),
                      value: version.author,
                    ),
                    _DetailRow(
                      label: context.tr('Scenes'),
                      value: '${version.scenesCount} (${version.filesCount} files)',
                    ),
                    if (version.summary.isNotEmpty) ...<Widget>[
                      const SizedBox(height: 16),
                      Text(context.tr('Notes'),
                          style: theme.textTheme.bodySmall?.copyWith(
                            color: theme.colorScheme.onSurfaceVariant,
                          )),
                      const SizedBox(height: 6),
                      Text(version.summary, style: theme.textTheme.bodyMedium),
                    ],
                    const SizedBox(height: 16),
                    Text(
                      context.tr('What changed'),
                      style: theme.textTheme.titleMedium?.copyWith(fontWeight: FontWeight.w600),
                    ),
                    const SizedBox(height: 8),
                    if (changedFile != null)
                      _ChangeRow(
                        icon: Icons.description_outlined,
                        color: theme.colorScheme.primary,
                        title: context.tr('Changed file'),
                        detail: changedFile,
                      ),
                    if (previous != null && !hasSceneChanges && !hasCountChanges && changedFile == null && version.summary.trim().isNotEmpty)
                      _ChangeRow(
                        icon: Icons.edit_outlined,
                        color: theme.colorScheme.primary,
                        title: context.tr('Change'),
                        detail: version.summary.trim(),
                      ),
                    if (sceneDelta != null && sceneDelta != 0)
                      _ChangeRow(
                        icon: sceneDelta > 0 ? Icons.add_circle_outline : Icons.remove_circle_outline,
                        color: sceneDelta > 0 ? Colors.green : Colors.orange,
                        title: context.tr('Scenes count'),
                        detail: '${sceneDelta > 0 ? '+' : ''}$sceneDelta (${previous!.scenesCount} → ${version.scenesCount})',
                      ),
                    if (filesDelta != null && filesDelta != 0)
                      _ChangeRow(
                        icon: filesDelta > 0 ? Icons.add_circle_outline : Icons.remove_circle_outline,
                        color: filesDelta > 0 ? Colors.green : Colors.orange,
                        title: context.tr('Files count'),
                        detail: '${filesDelta > 0 ? '+' : ''}$filesDelta (${previous!.filesCount} → ${version.filesCount})',
                      ),
                    if (addedScenes.isNotEmpty)
                      _ChangeRow(
                        icon: Icons.add_circle_outline,
                        color: Colors.green,
                        title: context.tr('Added scenes:'),
                        detail: addedScenes.join(', '),
                      ),
                    if (removedScenes.isNotEmpty)
                      _ChangeRow(
                        icon: Icons.remove_circle_outline,
                        color: Colors.orange,
                        title: context.tr('Removed scenes:'),
                        detail: removedScenes.join(', '),
                      ),
                    if (hasFileDiffs) ...<Widget>[
                      const SizedBox(height: 12),
                      Text(
                        context.tr('File diff'),
                        style: theme.textTheme.titleSmall?.copyWith(fontWeight: FontWeight.w600),
                      ),
                      const SizedBox(height: 8),
                      for (final change in version.changes)
                        _VersionFileDiff(
                          path: change.path,
                          before: change.before,
                          after: change.after,
                        ),
                    ],
                    if (!hasAnyChange)
                      Text(
                        previous == null
                            ? context.tr('This is the first version of the project.')
                            : context.tr('No specific changes recorded.'),
                        style: theme.textTheme.bodySmall?.copyWith(
                          color: theme.colorScheme.onSurfaceVariant,
                        ),
                      ),
                  ],
                ),
              ),
            ),
            const Divider(height: 1),
            Padding(
              padding: const EdgeInsets.fromLTRB(16, 12, 16, 16),
              child: Row(
                mainAxisAlignment: MainAxisAlignment.end,
                children: <Widget>[
                  FilledButton.icon(
                    onPressed: _publishing ? null : _publishVersion,
                    icon: _publishing
                        ? const SizedBox(width: 16, height: 16, child: CircularProgressIndicator(strokeWidth: 2))
                        : const Icon(Icons.cloud_upload_outlined, size: 18),
                    label: Text(context.tr('Publish version')),
                  ),
                ],
              ),
            ),
          ],
        ),
      ),
    );
  }
}

class _ChangeRow extends StatelessWidget {
  const _ChangeRow({
    required this.icon,
    required this.color,
    required this.title,
    required this.detail,
  });

  final IconData icon;
  final Color color;
  final String title;
  final String detail;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    return Padding(
      padding: const EdgeInsets.only(bottom: 8),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: <Widget>[
          Icon(icon, size: 16, color: color),
          const SizedBox(width: 8),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: <Widget>[
                Text(title, style: theme.textTheme.bodyMedium?.copyWith(fontWeight: FontWeight.w600)),
                const SizedBox(height: 2),
                SelectableText(
                  detail,
                  style: theme.textTheme.bodySmall?.copyWith(
                    color: theme.colorScheme.onSurfaceVariant,
                    fontFamily: detail.contains('/') || detail.contains('\\') ? 'monospace' : null,
                  ),
                ),
              ],
            ),
          ),
        ],
      ),
    );
  }
}

/// A single label/value row inside the version detail dialog.
class _DetailRow extends StatelessWidget {
  const _DetailRow({required this.label, required this.value});

  final String label;
  final String value;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    return Padding(
      padding: const EdgeInsets.only(bottom: 6),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: <Widget>[
          SizedBox(
            width: 80,
            child: Text(
              label,
              style: theme.textTheme.bodySmall?.copyWith(
                color: theme.colorScheme.onSurfaceVariant,
                fontWeight: FontWeight.w600,
              ),
            ),
          ),
          Expanded(child: Text(value, style: theme.textTheme.bodyMedium)),
        ],
      ),
    );
  }
}

/// A build in the history of the project.
class _BuildHistoryLine extends StatelessWidget {
  const _BuildHistoryLine({required this.record});

  final BuildRecord record;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    return Padding(
      padding: const EdgeInsets.only(bottom: 4, left: 23),
      child: Row(
        children: <Widget>[
          Icon(
            record.succeeded ? Icons.check_circle_outline : Icons.error_outline,
            size: 13,
            color: record.succeeded ? Colors.green : theme.colorScheme.error,
          ),
          const SizedBox(width: 6),
          Expanded(
            child: Text(
              'v${record.version} · '
              '${record.artifact.isEmpty ? record.status : record.artifact}',
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: theme.textTheme.bodySmall,
            ),
          ),
          Text(
            '${(record.durationMs / 1000).toStringAsFixed(1)} s',
            style: theme.textTheme.bodySmall?.copyWith(
              color: theme.colorScheme.onSurfaceVariant,
            ),
          ),
        ],
      ),
    );
  }
}

/// The top bar of a dialog: title, optional subtitle, icon and close button.
class _DialogHeader extends StatelessWidget {
  const _DialogHeader({
    this.title,
    this.subtitle,
    this.icon,
    this.color,
    required this.onClose,
    this.project,
    this.initials,
  });

  final String? title;
  final String? subtitle;
  final IconData? icon;
  final Color? color;
  final VoidCallback onClose;
  final Project? project;
  final String? initials;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    return Container(
      padding: const EdgeInsets.all(16),
      decoration: BoxDecoration(
        color: theme.colorScheme.surfaceContainerHighest.withValues(alpha: 0.3),
        borderRadius: const BorderRadius.only(
          topLeft: Radius.circular(12),
          topRight: Radius.circular(12),
        ),
      ),
      child: Row(
        children: <Widget>[
          if (icon != null) ...<Widget>[
            CircleAvatar(
              radius: 16,
              backgroundColor: color ?? theme.colorScheme.primaryContainer,
              child: project != null && initials != null
                  ? Text(
                      initials!,
                      style: const TextStyle(
                        fontWeight: FontWeight.w700,
                        fontSize: 14,
                      ),
                    )
                  : Icon(icon!,
                      size: 18,
                      color: theme.colorScheme.onPrimaryContainer),
            ),
            const SizedBox(width: 12),
          ],
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              mainAxisSize: MainAxisSize.min,
              children: <Widget>[
                if (title != null)
                  Text(
                    title!,
                    style: theme.textTheme.titleLarge?.copyWith(
                      fontWeight: FontWeight.w600,
                    ),
                  ),
                if (subtitle != null) ...<Widget>[
                  const SizedBox(height: 2),
                  Text(
                    subtitle!,
                    style: theme.textTheme.bodySmall?.copyWith(
                      color: theme.colorScheme.onSurfaceVariant,
                    ),
                  ),
                ],
              ],
            ),
          ),
          IconButton(
            tooltip: context.tr('Close'),
            onPressed: onClose,
            icon: const Icon(Icons.close, size: 18),
            visualDensity: VisualDensity.compact,
            color: theme.colorScheme.onSurfaceVariant,
          ),
        ],
      ),
    );
  }
}

/// Two compact buttons that place a section in the left or the right editor
/// panel. Kept next to the drag handle in "Manage sections" so the panel can be
/// changed even when dragging is awkward.
class _ZoneButtons extends StatelessWidget {
  const _ZoneButtons({required this.zone, required this.onChanged});

  final String zone;
  final ValueChanged<String> onChanged;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    Widget segment(String value, IconData icon, String tooltip) {
      final selected = zone == value;
      return Tooltip(
        message: tooltip,
        child: InkWell(
          borderRadius: BorderRadius.circular(6),
          onTap: selected ? null : () => onChanged(value),
          child: AnimatedContainer(
            duration: const Duration(milliseconds: 150),
            curve: Curves.easeOut,
            padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 6),
            decoration: BoxDecoration(
              color: selected ? theme.colorScheme.primary : Colors.transparent,
              borderRadius: BorderRadius.circular(6),
            ),
            child: Icon(
              icon,
              size: 15,
              color: selected
                  ? theme.colorScheme.onPrimary
                  : theme.colorScheme.onSurfaceVariant,
            ),
          ),
        ),
      );
    }

    return Container(
      padding: const EdgeInsets.all(2),
      decoration: BoxDecoration(
        color: theme.colorScheme.surfaceContainerHighest.withValues(alpha: 0.45),
        borderRadius: BorderRadius.circular(8),
        border: Border.all(color: theme.colorScheme.outlineVariant),
      ),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: <Widget>[
          segment('left', Icons.align_horizontal_left_rounded, context.tr('Left panel')),
          const SizedBox(width: 2),
          segment('right', Icons.align_horizontal_right_rounded, context.tr('Right panel')),
        ],
      ),
    );
  }
}

String _hideSectionLabel(BuildContext context, String id) {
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

IconData _hideSectionIcon(String id) {
  switch (id) {
    case 'project_tree':
      return Icons.folder_copy_outlined;
    case 'components':
      return Icons.widgets_outlined;
    case 'outline':
      return Icons.account_tree_outlined;
    case 'inspector':
      return Icons.tune_outlined;
    default:
      return Icons.view_agenda_outlined;
  }
}

String _hideConditionLabel(BuildContext context, String when) {
  switch (when) {
    case 'noFxml':
      return context.tr('No FXML is open');
    case 'noDocument':
      return context.tr('No document is open');
    case 'aiFullScreen':
      return context.tr('AI chat is full screen');
    case 'always':
      return context.tr('Always');
    case 'never':
      return context.tr('Never');
    default:
      return when;
  }
}

/// One editable row of the "Hide conditions" editor: which section, which
/// condition, whether it is enabled, and a delete button.
class _HideRuleCard extends StatelessWidget {
  const _HideRuleCard({
    required this.rule,
    required this.onChanged,
    required this.onDelete,
  });

  final SectionHideRule rule;
  final ValueChanged<SectionHideRule> onChanged;
  final VoidCallback onDelete;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    return Container(
      decoration: BoxDecoration(
        color: theme.colorScheme.surfaceContainerHighest.withValues(alpha: 0.4),
        border: Border.all(color: theme.colorScheme.outlineVariant),
        borderRadius: BorderRadius.circular(10),
      ),
      padding: const EdgeInsets.fromLTRB(10, 4, 4, 8),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: <Widget>[
          Row(
            children: <Widget>[
              Icon(
                _hideSectionIcon(rule.section),
                size: 16,
                color: theme.colorScheme.primary,
              ),
              const SizedBox(width: 6),
              Expanded(
                child: DropdownButtonHideUnderline(
                  child: DropdownButton<String>(
                    isExpanded: true,
                    isDense: true,
                    value: rule.section,
                    items: <DropdownMenuItem<String>>[
                      for (final id in EditorController.projectSettingsSectionIds)
                        DropdownMenuItem<String>(
                          value: id,
                          child: Text(_hideSectionLabel(context, id)),
                        ),
                    ],
                    onChanged: (value) {
                      if (value != null) {
                        onChanged(rule.copyWith(section: value));
                      }
                    },
                  ),
                ),
              ),
              Tooltip(
                message: context.tr('Enable condition'),
                child: Switch(
                  value: rule.enabled,
                  onChanged: (value) => onChanged(rule.copyWith(enabled: value)),
                ),
              ),
              IconButton(
                tooltip: context.tr('Remove condition'),
                visualDensity: VisualDensity.compact,
                icon: const Icon(Icons.delete_outline, size: 18),
                onPressed: onDelete,
              ),
            ],
          ),
          Row(
            children: <Widget>[
              Text(
                '${context.tr('Hide if')}:',
                style: theme.textTheme.bodySmall,
              ),
              const SizedBox(width: 8),
              Expanded(
                child: DropdownButtonHideUnderline(
                  child: DropdownButton<String>(
                    isExpanded: true,
                    isDense: true,
                    value: rule.when,
                    items: <DropdownMenuItem<String>>[
                      for (final when in EditorController.sectionHideConditions)
                        DropdownMenuItem<String>(
                          value: when,
                          child: Text(_hideConditionLabel(context, when)),
                        ),
                    ],
                    onChanged: (value) {
                      if (value != null) {
                        onChanged(rule.copyWith(when: value));
                      }
                    },
                  ),
                ),
              ),
            ],
          ),
        ],
      ),
    );
  }
}

/// A section inside the dialog with a header and a card.
class _SectionCard extends StatelessWidget {
  const _SectionCard({
    required this.title,
    required this.icon,
    this.trailing,
    required this.child,
  });

  final String title;
  final IconData icon;
  final Widget? trailing;
  final Widget child;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    return Container(
      decoration: BoxDecoration(
        color: theme.colorScheme.surfaceContainerHighest,
        borderRadius: BorderRadius.circular(14),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: <Widget>[
          Padding(
            padding: const EdgeInsets.all(14),
            child: Row(
              children: <Widget>[
                Icon(icon, size: 18, color: theme.colorScheme.primary),
                const SizedBox(width: 8),
                Expanded(
                  child: Text(
                    title,
                    style: theme.textTheme.titleMedium?.copyWith(
                      fontWeight: FontWeight.w600,
                    ),
                  ),
                ),
                // ignore: use_null_aware_elements
                if (trailing != null) trailing!,
              ],
            ),
          ),
          const Divider(height: 1),
          Padding(
            padding: const EdgeInsets.all(14),
            child: child,
          ),
        ],
      ),
    );
  }
}

/// A single action button.
class _ActionButton extends StatelessWidget {
  const _ActionButton({
    required this.icon,
    required this.label,
    required this.onPressed,
  });

  final IconData icon;
  final String label;
  final VoidCallback? onPressed;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    return OutlinedButton.icon(
      onPressed: onPressed,
      icon: Icon(icon, size: 18),
      label: Text(label),
      style: OutlinedButton.styleFrom(
        minimumSize: const Size(100, 36),
        foregroundColor: theme.colorScheme.onSurface,
        side: BorderSide(
          color: theme.colorScheme.outlineVariant,
          width: 1,
        ),
        shape: RoundedRectangleBorder(
          borderRadius: BorderRadius.circular(8),
        ),
      ),
    );
  }
}

/// The bottom bar of a dialog with optional action buttons.
class _DialogFooter extends StatelessWidget {
  const _DialogFooter({
    this.actions = const <Widget>[],
    required this.onClose,
    this.showClose = true,
  });

  final List<Widget> actions;
  final VoidCallback onClose;
  final bool showClose;

  @override
  Widget build(BuildContext context) {
    return Container(
      padding: const EdgeInsets.all(14),
      decoration: BoxDecoration(
        color: Theme.of(context).colorScheme.surfaceContainerHighest,
        borderRadius: const BorderRadius.only(
          bottomLeft: Radius.circular(12),
          bottomRight: Radius.circular(12),
        ),
      ),
      child: Row(
        mainAxisAlignment: MainAxisAlignment.end,
        children: <Widget>[
          ...actions,
          if (actions.isNotEmpty) const SizedBox(width: 8),
          if (showClose)
            TextButton(
              onPressed: onClose,
              child: Text(context.tr('Close')),
            ),
        ],
      ),
    );
  }
}
