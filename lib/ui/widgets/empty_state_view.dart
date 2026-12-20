import 'package:flutter/material.dart';

import '../../editor/editor_controller.dart';
import '../../l10n/app_localizations.dart';
import '../../project/project.dart';
import 'ai_fix_panel.dart';
import 'color_picker_dialog.dart';
import 'project_icon_picker.dart';

/// One of the icons a project may pick for the "no file selected" empty area.
class EmptyStateIconOption {
  const EmptyStateIconOption(this.key, this.icon, this.label);

  final String key;
  final IconData icon;

  /// English phrase translated through [AppLocalizations.tr].
  final String label;
}

/// Icons offered in the empty-state appearance dialog.
const List<EmptyStateIconOption> emptyStateIconOptions = <EmptyStateIconOption>[
  EmptyStateIconOption('folder', Icons.folder_open_outlined, 'Folder'),
  EmptyStateIconOption('tab', Icons.tab_outlined, 'Tab'),
  EmptyStateIconOption('document', Icons.description_outlined, 'Document'),
  EmptyStateIconOption('code', Icons.code, 'Code'),
  EmptyStateIconOption('components', Icons.widgets_outlined, 'Components'),
  EmptyStateIconOption('design', Icons.design_services_outlined, 'Design'),
  EmptyStateIconOption('search', Icons.manage_search_outlined, 'Search'),
  EmptyStateIconOption('idea', Icons.lightbulb_outline, 'Idea'),
  EmptyStateIconOption('rocket', Icons.rocket_launch_outlined, 'Rocket'),
  EmptyStateIconOption('star', Icons.star_border, 'Star'),
  EmptyStateIconOption('layers', Icons.layers_outlined, 'Layers'),
  EmptyStateIconOption('ai', Icons.auto_awesome_outlined, 'AI'),
];

/// Returns the icon stored under [key], or [fallback] when the key is empty
/// or unknown.
IconData emptyStateIconFor(String? key, {required IconData fallback}) {
  final wanted = key?.trim() ?? '';
  if (wanted.isEmpty) return fallback;
  for (final option in emptyStateIconOptions) {
    if (option.key == wanted) return option.icon;
  }
  return fallback;
}

/// Renders a built-in icon key or a custom icon created in the icon studio.
Widget emptyStateIconWidget(
  String? key, {
  required IconData fallback,
  required double size,
  required Color color,
}) {
  final bytes = decodeCustomProjectIcon(key);
  if (bytes != null) {
    return ClipRRect(
      borderRadius: BorderRadius.circular(size * 0.22),
      child: Image.memory(
        bytes,
        width: size,
        height: size,
        fit: BoxFit.contain,
        gaplessPlayback: true,
        errorBuilder: (_, _, _) =>
            Icon(emptyStateIconFor(key, fallback: fallback), size: size, color: color),
      ),
    );
  }
  return Icon(
    emptyStateIconFor(key, fallback: fallback),
    size: size,
    color: color,
  );
}

/// Parses a `#RGB` / `#RRGGBB` color used by the empty-state settings.
Color? parseEmptyStateColor(String? value) {
  var hex = value?.trim() ?? '';
  if (hex.isEmpty) return null;
  if (hex.startsWith('#')) hex = hex.substring(1);
  if (hex.length == 3) {
    hex = hex.split('').map((c) => '$c$c').join();
  }
  if (hex.length != 6) return null;
  final parsed = int.tryParse(hex, radix: 16);
  if (parsed == null) return null;
  return Color(0xFF000000 | parsed);
}

/// The central "no file selected" area. Looks the same for a freshly opened
/// collaborative project and for a workspace with all tabs closed, but the
/// default icon and hint text follow the concrete state. A project can
/// customize the icon, hint text and colors via the "Change screen view"
/// button next to the AI chat action.
class ProjectEmptyState extends StatelessWidget {
  const ProjectEmptyState({
    super.key,
    required this.controller,
    required this.defaultIcon,
    required this.defaultTitle,
  });

  final EditorController controller;
  final IconData defaultIcon;
  final String defaultTitle;

  @override
  Widget build(BuildContext context) {
    final project = controller.currentProject;
    final customTitle = project?.emptyStateTitle?.trim() ?? '';
    final title = customTitle.isEmpty ? defaultTitle : customTitle;
    final background = parseEmptyStateColor(project?.emptyStateBackground);
    final foreground = parseEmptyStateColor(project?.emptyStateForeground);
    final theme = Theme.of(context);
    final iconColor = foreground ?? theme.colorScheme.onSurfaceVariant;
    final titleColor = foreground ?? theme.colorScheme.onSurface;

    final content = Column(
      mainAxisSize: MainAxisSize.min,
      children: <Widget>[
        emptyStateIconWidget(
          project?.emptyStateIcon,
          fallback: defaultIcon,
          size: 56,
          color: iconColor,
        ),
        const SizedBox(height: 12),
        Text(
          title,
          style: theme.textTheme.titleMedium?.copyWith(color: titleColor),
          textAlign: TextAlign.center,
        ),
        const SizedBox(height: 20),
        if (project?.emptyStateAiChatOpen ?? false) ...<Widget>[
          ConstrainedBox(
            constraints: const BoxConstraints(maxWidth: 520),
            child: SizedBox(
              width: double.infinity,
              height: 340,
              child: Container(
                clipBehavior: Clip.antiAlias,
                decoration: BoxDecoration(
                  borderRadius: BorderRadius.circular(12),
                  border: Border.all(color: theme.colorScheme.outlineVariant),
                ),
                child: AiChatPanel(
                  controller: controller,
                  onClose: () => controller.openAiChatPanel(fullScreen: true),
                  compact: true,
                  onExpand: () => controller.openAiChatPanel(fullScreen: true),
                ),
              ),
            ),
          ),
          const SizedBox(height: 16),
        ] else ...<Widget>[
          FilledButton.icon(
            onPressed: () =>
                controller.openAiChatPanel(fullScreen: true, newChat: true),
            icon: const Icon(Icons.auto_awesome_outlined, size: 20),
            label: Text(context.tr('Open AI chat')),
          ),
          const SizedBox(height: 12),
        ],
        OutlinedButton.icon(
          onPressed: project == null
              ? null
              : () => showEmptyStateDialog(
                    context,
                    controller: controller,
                    project: project,
                    defaultIcon: defaultIcon,
                    defaultTitle: defaultTitle,
                  ),
          icon: const Icon(Icons.palette_outlined, size: 20),
          label: Text(context.tr('Change screen view')),
        ),
      ],
    );

    return ColoredBox(
      color: background ?? Colors.transparent,
      child: LayoutBuilder(
        builder: (context, constraints) {
          final minHeight = constraints.maxHeight.isFinite
              ? (constraints.maxHeight - 48).clamp(0.0, double.infinity)
              : 0.0;
          return SingleChildScrollView(
            padding: const EdgeInsets.all(24),
            child: ConstrainedBox(
              constraints: BoxConstraints(minHeight: minHeight),
              child: Center(child: content),
            ),
          );
        },
      ),
    );
  }
}

/// Opens the dialog that customizes the empty editor area of [project].
Future<void> showEmptyStateDialog(
  BuildContext context, {
  required EditorController controller,
  required Project project,
  required IconData defaultIcon,
  required String defaultTitle,
}) {
  return showDialog<void>(
    context: context,
    builder: (_) => _EmptyStateDialog(
      controller: controller,
      project: project,
      defaultIcon: defaultIcon,
      defaultTitle: defaultTitle,
    ),
  );
}

class _EmptyStateDialog extends StatefulWidget {
  const _EmptyStateDialog({
    required this.controller,
    required this.project,
    required this.defaultIcon,
    required this.defaultTitle,
  });

  final EditorController controller;
  final Project project;
  final IconData defaultIcon;
  final String defaultTitle;

  @override
  State<_EmptyStateDialog> createState() => _EmptyStateDialogState();
}

class _EmptyStateDialogState extends State<_EmptyStateDialog> {
  late String? _icon = widget.project.emptyStateIcon;
  late String? _background = widget.project.emptyStateBackground;
  late String? _foreground = widget.project.emptyStateForeground;
  late bool _aiChatOpen = widget.project.emptyStateAiChatOpen;
  late final List<String> _customIcons = <String>[
    ...widget.project.emptyStateCustomIcons,
    if (isCustomProjectIcon(widget.project.emptyStateIcon) &&
        !widget.project.emptyStateCustomIcons
            .contains(widget.project.emptyStateIcon))
      widget.project.emptyStateIcon!,
  ];
  late final TextEditingController _titleController =
      TextEditingController(text: widget.project.emptyStateTitle ?? '');

  @override
  void dispose() {
    _titleController.dispose();
    super.dispose();
  }

  Future<void> _pickColor({required bool background}) async {
    final current = background ? _background : _foreground;
    final picked = await showFxColorPicker(
      context,
      initial: current ?? (background ? '#FFFFFF' : '#000000'),
    );
    if (picked == null || !mounted) return;
    setState(() {
      if (background) {
        _background = picked;
      } else {
        _foreground = picked;
      }
    });
  }

  void _reset() {
    setState(() {
      _icon = null;
      _background = null;
      _foreground = null;
      _aiChatOpen = false;
      _titleController.clear();
    });
  }

  bool get _hasCustomIcon => isCustomProjectIcon(_icon);

  Future<void> _openIconStudio() async {
    final initial = (_hasCustomIcon || kProjectIcons.containsKey(_icon))
        ? _icon
        : null;
    final dataUrl = await showIconStudioDialog(context, initialIcon: initial);
    if (dataUrl == null || !mounted) return;
    widget.controller.addProjectEmptyStateCustomIcon(widget.project, dataUrl);
    setState(() {
      if (!_customIcons.contains(dataUrl)) _customIcons.add(dataUrl);
      _icon = dataUrl;
    });
  }

  void _save() {
    widget.controller.setProjectEmptyStateAppearance(
      widget.project,
      icon: _icon,
      title: _titleController.text,
      background: _background,
      foreground: _foreground,
      customIcons: _customIcons,
      aiChatOpen: _aiChatOpen,
    );
    Navigator.of(context).pop();
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final l10n = AppLocalizations.of(context);
    final savedIcons = <String>[
      for (final dataUrl in _customIcons)
        if (decodeCustomProjectIcon(dataUrl) != null) dataUrl,
    ];
    return AlertDialog(
      title: Text(l10n.tr('Change screen view')),
      content: SizedBox(
        width: 540,
        child: SingleChildScrollView(
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: <Widget>[
              Text(
                l10n.tr(
                  'Customize the icon, hint text and colors shown in the empty editor area.',
                ),
                style: theme.textTheme.bodySmall,
              ),
              const SizedBox(height: 12),
              _EmptyStatePreview(
                icon: _icon,
                defaultIcon: widget.defaultIcon,
                title: _titleController.text.trim().isEmpty
                    ? widget.defaultTitle
                    : _titleController.text.trim(),
                background: _background,
                foreground: _foreground,
                aiChatOpen: _aiChatOpen,
              ),
              const SizedBox(height: 16),
              Text(l10n.tr('Icon'), style: theme.textTheme.labelLarge),
              const SizedBox(height: 8),
              Wrap(
                spacing: 8,
                runSpacing: 8,
                crossAxisAlignment: WrapCrossAlignment.center,
                children: <Widget>[
                  ChoiceChip(
                    label: Text(l10n.tr('Default')),
                    selected: _icon == null,
                    onSelected: (_) => setState(() => _icon = null),
                  ),
                  for (final option in emptyStateIconOptions)
                    ChoiceChip(
                      avatar: Icon(option.icon, size: 18),
                      label: Text(l10n.tr(option.label)),
                      selected: _icon == option.key,
                      showCheckmark: false,
                      onSelected: (_) => setState(() => _icon = option.key),
                    ),
                  Tooltip(
                    message: l10n.tr(
                      _hasCustomIcon ? 'Edit current icon' : 'Create icon',
                    ),
                    child: OutlinedButton.icon(
                      onPressed: _openIconStudio,
                      icon: const Icon(Icons.brush_outlined, size: 18),
                      label: Text(l10n.tr('Icon studio')),
                    ),
                  ),
                ],
              ),
              if (savedIcons.isNotEmpty) ...<Widget>[
                const SizedBox(height: 12),
                Text(
                  l10n.tr('Saved icons'),
                  style: theme.textTheme.labelMedium?.copyWith(
                    color: theme.colorScheme.onSurfaceVariant,
                  ),
                ),
                const SizedBox(height: 8),
                Wrap(
                  spacing: 8,
                  runSpacing: 8,
                  children: <Widget>[
                    for (final dataUrl in savedIcons)
                      Tooltip(
                        message: l10n.tr('Custom icon'),
                        child: InkWell(
                          borderRadius: BorderRadius.circular(8),
                          onTap: () => setState(() => _icon = dataUrl),
                          child: Container(
                            width: 44,
                            height: 44,
                            padding: const EdgeInsets.all(3),
                            decoration: BoxDecoration(
                              borderRadius: BorderRadius.circular(8),
                              color: _icon == dataUrl
                                  ? theme.colorScheme.primaryContainer
                                  : null,
                              border: Border.all(
                                color: _icon == dataUrl
                                    ? theme.colorScheme.primary
                                    : theme.colorScheme.outlineVariant,
                                width: _icon == dataUrl ? 2 : 1,
                              ),
                            ),
                            child: ClipRRect(
                              borderRadius: BorderRadius.circular(5),
                              child: Image.memory(
                                decodeCustomProjectIcon(dataUrl)!,
                                fit: BoxFit.cover,
                                gaplessPlayback: true,
                              ),
                            ),
                          ),
                        ),
                      ),
                  ],
                ),
              ],
              SwitchListTile(
                contentPadding: EdgeInsets.zero,
                title: Text(l10n.tr('Show AI chat right away')),
                subtitle: Text(
                  l10n.tr(
                    'Show the chat window instead of the button in the empty editor area.',
                  ),
                ),
                value: _aiChatOpen,
                onChanged: (value) => setState(() => _aiChatOpen = value),
              ),
              const SizedBox(height: 8),
              TextField(
                controller: _titleController,
                decoration: InputDecoration(
                  labelText: l10n.tr('Hint text'),
                  hintText: widget.defaultTitle,
                  border: const OutlineInputBorder(),
                  isDense: true,
                ),
                onChanged: (_) => setState(() {}),
              ),
              const SizedBox(height: 16),
              _ColorSettingRow(
                label: l10n.tr('Background color'),
                value: _background,
                onPick: () => _pickColor(background: true),
                onClear: () => setState(() => _background = null),
              ),
              const SizedBox(height: 8),
              _ColorSettingRow(
                label: l10n.tr('Text and icon color'),
                value: _foreground,
                onPick: () => _pickColor(background: false),
                onClear: () => setState(() => _foreground = null),
              ),
            ],
          ),
        ),
      ),
      actions: <Widget>[
        TextButton(
          onPressed: _reset,
          child: Text(l10n.tr('Reset appearance')),
        ),
        TextButton(
          onPressed: () => Navigator.of(context).pop(),
          child: Text(l10n.tr('Cancel')),
        ),
        FilledButton(
          onPressed: _save,
          child: Text(l10n.tr('Done')),
        ),
      ],
    );
  }
}

class _ColorSettingRow extends StatelessWidget {
  const _ColorSettingRow({
    required this.label,
    required this.value,
    required this.onPick,
    required this.onClear,
  });

  final String label;
  final String? value;
  final VoidCallback onPick;
  final VoidCallback onClear;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final color = parseEmptyStateColor(value);
    return Wrap(
      spacing: 8,
      runSpacing: 8,
      crossAxisAlignment: WrapCrossAlignment.center,
      children: <Widget>[
        Text(label, style: theme.textTheme.bodyMedium),
        if (color != null)
          Container(
            width: 28,
            height: 28,
            decoration: BoxDecoration(
              color: color,
              borderRadius: BorderRadius.circular(6),
              border: Border.all(color: theme.colorScheme.outline),
            ),
          ),
        OutlinedButton.icon(
          onPressed: onPick,
          icon: const Icon(Icons.palette_outlined, size: 18),
          label: Text(context.tr('Choose color')),
        ),
        if (color != null)
          IconButton(
            tooltip: context.tr('Use default'),
            onPressed: onClear,
            icon: const Icon(Icons.restart_alt),
          ),
      ],
    );
  }
}

class _EmptyStatePreview extends StatelessWidget {
  const _EmptyStatePreview({
    required this.icon,
    required this.defaultIcon,
    required this.title,
    required this.background,
    required this.foreground,
    required this.aiChatOpen,
  });

  final String? icon;
  final IconData defaultIcon;
  final String title;
  final String? background;
  final String? foreground;
  final bool aiChatOpen;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final bg = parseEmptyStateColor(background) ?? theme.colorScheme.surface;
    final fg = parseEmptyStateColor(foreground);
    final iconColor = fg ?? theme.colorScheme.onSurfaceVariant;
    final titleColor = fg ?? theme.colorScheme.onSurface;
    return Container(
      height: 280,
      decoration: BoxDecoration(
        color: bg,
        borderRadius: BorderRadius.circular(10),
        border: Border.all(color: theme.colorScheme.outlineVariant),
      ),
      padding: const EdgeInsets.all(16),
      child: IgnorePointer(
        child: Center(
          child: SingleChildScrollView(
            child: Column(
              mainAxisSize: MainAxisSize.min,
              children: <Widget>[
                emptyStateIconWidget(
                  icon,
                  fallback: defaultIcon,
                  size: 44,
                  color: iconColor,
                ),
                const SizedBox(height: 10),
                Text(
                  title,
                  textAlign: TextAlign.center,
                  style: theme.textTheme.titleMedium?.copyWith(color: titleColor),
                ),
                const SizedBox(height: 16),
                if (aiChatOpen)
                  Container(
                    width: 280,
                    height: 86,
                    decoration: BoxDecoration(
                      color: theme.colorScheme.surfaceContainerHighest
                          .withValues(alpha: 0.35),
                      borderRadius: BorderRadius.circular(10),
                      border: Border.all(color: theme.colorScheme.outlineVariant),
                    ),
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.stretch,
                      children: <Widget>[
                        Padding(
                          padding: const EdgeInsets.symmetric(
                            horizontal: 8,
                            vertical: 4,
                          ),
                          child: Row(
                            children: <Widget>[
                              Icon(
                                Icons.chat_bubble_outline,
                                size: 12,
                                color: theme.colorScheme.onSurfaceVariant,
                              ),
                              const SizedBox(width: 4),
                              Text(
                                context.tr('AI chat'),
                                style: theme.textTheme.labelSmall,
                              ),
                            ],
                          ),
                        ),
                        Divider(
                          height: 1,
                          color: theme.colorScheme.outlineVariant,
                        ),
                        Expanded(
                          child: Center(
                            child: Text(
                              context.tr('Message AI...'),
                              style: theme.textTheme.bodySmall?.copyWith(
                                color: theme.colorScheme.onSurfaceVariant,
                              ),
                            ),
                          ),
                        ),
                      ],
                    ),
                  )
                else
                  FilledButton.icon(
                    onPressed: () {},
                    icon: const Icon(Icons.auto_awesome_outlined, size: 18),
                    label: Text(context.tr('Open AI chat')),
                  ),
                const SizedBox(height: 10),
                OutlinedButton.icon(
                  onPressed: () {},
                  icon: const Icon(Icons.palette_outlined, size: 18),
                  label: Text(context.tr('Change screen view')),
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }
}
