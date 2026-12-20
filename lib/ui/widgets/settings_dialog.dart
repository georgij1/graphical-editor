import 'package:file_picker/file_picker.dart';
import 'package:flutter/material.dart';

import '../../build_info.dart';
import '../../editor/editor_controller.dart';
import '../../l10n/app_localizations.dart';
import 'project_icon_picker.dart';
import '../../build_history.dart';
import '../../l10n/custom_language.dart';
import 'user_avatar.dart';

/// Opens the application settings dialog.
Future<void> showSettingsDialog(
  BuildContext context, {
  required EditorController controller,
}) {
  return showDialog<void>(
    context: context,
    builder: (_) => SettingsDialog(controller: controller),
  );
}

/// Application settings: appearance and language. The dialog is the natural
/// place for further preferences.
class SettingsDialog extends StatefulWidget {
  const SettingsDialog({super.key, required this.controller});

  final EditorController controller;

  @override
  State<SettingsDialog> createState() => _SettingsDialogState();
}

class _SettingsDialogState extends State<SettingsDialog> {
  late final TextEditingController _email;
  final TextEditingController _current = TextEditingController();
  final TextEditingController _next = TextEditingController();
  final TextEditingController _confirm = TextEditingController();
  bool _busy = false;
  String? _passwordError;

  EditorController get controller => widget.controller;

  @override
  void initState() {
    super.initState();
    _email = TextEditingController(text: controller.userEmail ?? '');
  }

  @override
  void dispose() {
    _email.dispose();
    _current.dispose();
    _next.dispose();
    _confirm.dispose();
    super.dispose();
  }

  Future<void> _run(Future<bool> Function() action) async {
    setState(() {
      _busy = true;
      _passwordError = null;
    });
    await action();
    if (mounted) setState(() => _busy = false);
  }

  Future<void> _saveEmail() async {
    await _run(() async {
      final ok = await controller.updateEmail(_email.text);
      if (ok && mounted) _email.text = controller.userEmail ?? '';
      return ok;
    });
  }

  Future<void> _savePassword() async {
    if (_next.text != _confirm.text) {
      setState(() => _passwordError = context.tr('Passwords do not match.'));
      return;
    }
    if (_next.text.length < 6) {
      setState(() => _passwordError =
          context.tr('Password must be at least 6 characters.'));
      return;
    }
    await _run(() async {
      final ok = await controller.changePassword(_current.text, _next.text);
      if (!mounted) return false;
      if (ok) {
        _current.clear();
        _next.clear();
        _confirm.clear();
        return true;
      }
      setState(() =>
          _passwordError = controller.profileMessage ?? 'Server error.');
      return false;
    });
  }

  Future<void> _pickPicture() async {
    final result = await FilePicker.platform.pickFiles(type: FileType.image, withData: true);
    final bytes = result?.files.single.bytes;
    if (bytes == null) return;
    await _run(() => controller.uploadAvatar(bytes, mimeType: _mimeOf(result!.files.single.name)));
  }

  String _mimeOf(String name) {
    final lower = name.toLowerCase();
    if (lower.endsWith('.png')) return 'image/png';
    if (lower.endsWith('.gif')) return 'image/gif';
    if (lower.endsWith('.webp')) return 'image/webp';
    if (lower.endsWith('.svg')) return 'image/svg+xml';
    return 'image/jpeg';
  }

  Future<void> _deleteAccount() async {
    final confirm = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: Text(context.tr('Delete account')),
        content: Text(context.tr('Are you sure you want to delete your account? This action cannot be undone.')),
        actions: <Widget>[
          TextButton(onPressed: () => Navigator.of(ctx).pop(false), child: Text(context.tr('Cancel'))),
          FilledButton(
            style: FilledButton.styleFrom(backgroundColor: Theme.of(ctx).colorScheme.error, foregroundColor: Theme.of(ctx).colorScheme.onError),
            onPressed: () => Navigator.of(ctx).pop(true),
            child: Text(context.tr('Delete')),
          ),
        ],
      ),
    );
    if (confirm != true || !mounted) return;
    setState(() { _busy = true; _passwordError = null; });
    final ok = await controller.deleteAccount();
    if (!mounted) return;
    setState(() => _busy = false);
    if (ok) Navigator.of(context).pop();
  }

  /// A language is always listed in its own spelling.
  static const List<(String, String)> _languages = <(String, String)>[
    ('en', 'English'),
    ('ru', 'Русский'),
  ];

  static const List<(String, String, IconData)> _themes =
      <(String, String, IconData)>[
    ('system', 'brightness_auto', Icons.brightness_auto),
    ('light', 'Light', Icons.light_mode_outlined),
    ('dark', 'Dark', Icons.dark_mode_outlined),
  ];

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    return AlertDialog(
      title: Row(
        children: <Widget>[
          const Icon(Icons.settings_outlined),
          const SizedBox(width: 10),
          Text(context.tr('Settings')),
        ],
      ),
      content: SizedBox(
        width: 400,
        child: ListenableBuilder(
          listenable: controller,
          builder: (context, _) {
            return SingleChildScrollView(
              child: Column(
                mainAxisSize: MainAxisSize.min,
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: <Widget>[
                  _SectionHeader(
                    title: context.tr('Profile'),
                    subtitle: context.tr('Account, avatar and password.'),
                  ),
                  Row(
                    children: <Widget>[
                      UserAvatar(dataUrl: controller.avatarDataUrl, email: controller.userEmail, radius: 30),
                      const SizedBox(width: 12),
                      Expanded(
                        child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: <Widget>[
                          OutlinedButton.icon(onPressed: _busy ? null : _pickPicture, icon: const Icon(Icons.photo_camera_outlined, size: 18), label: Text(context.tr('Choose picture'))),
                          if ((controller.avatarDataUrl ?? '').trim().isNotEmpty)
                            TextButton.icon(onPressed: _busy ? null : () => _run(controller.removeAvatar), icon: const Icon(Icons.delete_outline, size: 18), label: Text(context.tr('Remove picture'))),
                        ]),
                      ),
                    ],
                  ),
                  const SizedBox(height: 8),
                  TextField(
                    controller: _email,
                    enabled: !_busy,
                    keyboardType: TextInputType.emailAddress,
                    decoration: InputDecoration(labelText: context.tr('Email'), border: const OutlineInputBorder(), isDense: true),
                  ),
                  const SizedBox(height: 8),
                  Align(alignment: Alignment.centerRight, child: FilledButton(onPressed: _busy ? null : _saveEmail, child: Text(context.tr('Save')))),
                  const SizedBox(height: 8),
                  Text(context.tr('Password'), style: theme.textTheme.titleSmall),
                  const SizedBox(height: 8),
                  TextField(controller: _current, enabled: !_busy, obscureText: true, decoration: InputDecoration(labelText: context.tr('Current password'), border: const OutlineInputBorder(), isDense: true)),
                  const SizedBox(height: 8),
                  TextField(controller: _next, enabled: !_busy, obscureText: true, decoration: InputDecoration(labelText: context.tr('New password'), border: const OutlineInputBorder(), isDense: true)),
                  const SizedBox(height: 8),
                  TextField(controller: _confirm, enabled: !_busy, obscureText: true, decoration: InputDecoration(labelText: context.tr('Confirm password'), border: const OutlineInputBorder(), isDense: true)),
                  if (_passwordError != null) ...[
                    const SizedBox(height: 8),
                    Text(_passwordError!, style: TextStyle(color: theme.colorScheme.error, fontSize: 12)),
                  ],
                  const SizedBox(height: 8),
                  Align(alignment: Alignment.centerRight, child: FilledButton(onPressed: _busy ? null : _savePassword, child: Text(context.tr('Change password')))),
                  if (controller.profileMessage != null) ...[
                    const SizedBox(height: 8),
                    Text(context.tr(controller.profileMessage!), style: theme.textTheme.bodySmall?.copyWith(color: controller.profileError ? theme.colorScheme.error : theme.colorScheme.primary), maxLines: 2),
                  ],
                  const SizedBox(height: 8),
                  OutlinedButton.icon(
                    style: OutlinedButton.styleFrom(foregroundColor: theme.colorScheme.error, side: BorderSide(color: theme.colorScheme.error)),
                    onPressed: _busy ? null : _deleteAccount,
                    icon: const Icon(Icons.delete_forever_outlined, size: 18),
                    label: Text(context.tr('Delete account')),
                  ),
                  const Divider(height: 28),
                  _SectionHeader(
                    title: context.tr('Theme'),
                    subtitle: context.tr('Theme of the editor interface.'),
                  ),
                  for (final (value, label, icon) in _themes)
                    _OptionTile(
                      icon: icon,
                      label: label == 'brightness_auto'
                          ? context.tr('System default')
                          : context.tr(label),
                      selected: controller.themeSetting == value,
                      onTap: () => controller.setTheme(value),
                    ),
                  const SizedBox(height: 16),
                  _SectionHeader(
                    title: context.tr('Interface language'),
                    subtitle: context.tr('Language of the editor interface.'),
                  ),
                  for (final (code, label) in _languages)
                    _OptionTile(
                      icon: Icons.translate,
                      label: label,
                      selected: controller.languageCode == code,
                      onTap: () => controller.setLanguage(code),
                    ),
                  for (final lang in controller.customLanguages)
                    ListTile(
                      dense: true,
                      leading: Icon(Icons.translate, color: controller.languageCode == lang.id ? theme.colorScheme.primary : null),
                      title: Text(lang.name),
                      subtitle: Text(lang.isPublic ? context.tr('Public language') : context.tr('Private language')),
                      trailing: Row(
                        mainAxisSize: MainAxisSize.min,
                        children: [
                          if (controller.languageCode == lang.id)
                            Icon(Icons.check, color: theme.colorScheme.primary),
                          if (controller.canManageCustomLanguage(lang))
                            IconButton(
                              tooltip: context.tr('Edit'),
                              icon: const Icon(Icons.edit_outlined, size: 18),
                              onPressed: () => _openLanguageEditor(context, controller, existing: lang),
                            ),
                        ],
                      ),
                      onTap: () => controller.setLanguage(lang.id),
                    ),
                  const SizedBox(height: 8),
                  OutlinedButton.icon(
                    onPressed: () => _openLanguageEditor(context, controller),
                    icon: const Icon(Icons.add),
                    label: Text(context.tr('Add custom language')),
                  ),
                  const SizedBox(height: 16),
                  _SectionHeader(
                    title: context.tr('Home icon'),
                    subtitle: context.tr('Icon shown on the home screen and in the editor header.'),
                  ),
                  Row(
                    children: <Widget>[
                      Container(
                        width: 44,
                        height: 44,
                        decoration: BoxDecoration(
                          borderRadius: BorderRadius.circular(10),
                          color: theme.colorScheme.surfaceContainerHighest,
                          border: Border.all(color: theme.colorScheme.outlineVariant),
                        ),
                        alignment: Alignment.center,
                        child: controller.homeIcon != null
                            ? projectIconWidget(controller.homeIcon, size: 28, color: theme.colorScheme.primary)
                            : Icon(Icons.account_tree_outlined, size: 28, color: theme.colorScheme.primary),
                      ),
                      const SizedBox(width: 12),
                      OutlinedButton.icon(
                        onPressed: () async {
                          final selected = await showIconPickerDialog(
                            context,
                            currentIcon: controller.homeIcon,
                          );
                          if (selected != null) {
                            controller.setHomeIcon(selected);
                          }
                        },
                        icon: const Icon(Icons.edit_outlined, size: 18),
                        label: Text(context.tr('Change icon')),
                      ),
                    ],
                  ),
                  const SizedBox(height: 16),
                  InkWell(
                    borderRadius: BorderRadius.circular(8),
                    onTap: () => _showBuildHistoryDialog(context),
                    child: Padding(
                      padding: const EdgeInsets.symmetric(vertical: 6, horizontal: 4),
                      child: Row(
                        children: [
                          Icon(Icons.history, size: 16, color: theme.colorScheme.onSurfaceVariant),
                          const SizedBox(width: 8),
                          Expanded(
                            child: Text(
                              '${context.tr('Build info')} $buildId',
                              style: theme.textTheme.bodySmall?.copyWith(
                                color: theme.colorScheme.onSurfaceVariant,
                              ),
                            ),
                          ),
                          Icon(Icons.chevron_right, size: 16, color: theme.colorScheme.onSurfaceVariant),
                        ],
                      ),
                    ),
                  ),
                ],
              ),
            );
          },
        ),
      ),
      actions: <Widget>[
        TextButton(
          onPressed: () => Navigator.of(context).pop(),
          child: Text(context.tr('Close')),
        ),
      ],
    );
  }
}

void _showBuildHistoryDialog(BuildContext context) {
  final historyFuture = loadBuildHistory();
  showDialog<void>(
    context: context,
    builder: (context) {
      var mode = 'git';
      return StatefulBuilder(
        builder: (context, setState) => AlertDialog(
          title: Row(
            children: [
              const Icon(Icons.account_tree_outlined),
              const SizedBox(width: 10),
              Expanded(child: Text(context.tr('App development history'))),
            ],
          ),
          content: SizedBox(
            width: 920,
            height: 600,
            child: FutureBuilder<List<BuildHistoryEntry>>(
              future: historyFuture,
              builder: (context, snapshot) {
                if (snapshot.connectionState != ConnectionState.done) {
                  return const Center(child: CircularProgressIndicator());
                }
                final items = snapshot.data ?? const <BuildHistoryEntry>[];
                if (items.isEmpty) {
                  return Center(child: Text(context.tr('No build history available.')));
                }
                return _GitVersionTree(entries: items);
              },
            ),
          ),
          actions: [
            TextButton(onPressed: () => Navigator.of(context).pop(), child: Text(context.tr('Close'))),
          ],
        ),
      );
    },
  );
}

class _DevVersion {
  _DevVersion({required this.index, required this.label, required this.dateRange, required this.entries});
  final int index;
  final String label;
  final String dateRange;
  final List<BuildHistoryEntry> entries;
}

class _GitVersionTree extends StatelessWidget {
  const _GitVersionTree({required this.entries});
  final List<BuildHistoryEntry> entries;

  static List<_DevVersion> _group(List<BuildHistoryEntry> entries) {
    if (entries.isEmpty) return const <_DevVersion>[];
    // entries are newest-first. Group by month to form readable "versions".
    final buckets = <String, List<BuildHistoryEntry>>{};
    final order = <String>[];
    for (final e in entries) {
      final key = e.date.length >= 7 ? e.date.substring(0, 7) : (e.date.isEmpty ? 'unknown' : e.date);
      if (!buckets.containsKey(key)) {
        buckets[key] = <BuildHistoryEntry>[];
        order.add(key);
      }
      buckets[key]!.add(e);
    }
    // order is newest-first by appearance; make versions oldest->newest numbering stable by reversing for labels
    final total = order.length;
    final result = <_DevVersion>[];
    for (var i = 0; i < order.length; i++) {
      final key = order[i];
      final items = buckets[key]!;
      final newest = items.first.date;
      final oldest = items.last.date;
      final range = newest == oldest ? newest : '$oldest — $newest';
      final versionNum = total - i; // newest month gets highest version
      result.add(_DevVersion(index: versionNum, label: 'v0.$versionNum', dateRange: range, entries: items));
    }
    return result;
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final versions = _group(entries);
    final laneCount = 1; // single mainline for grouped view
    return ListView.builder(
      itemCount: versions.length,
      itemBuilder: (context, index) {
        final v = versions[index];
        final isLast = index == versions.length - 1;
        final title = _versionTitle(context, v);
        final subtitle = '${v.dateRange} · ${v.entries.length} ${_changesWord(context, v.entries.length)}';
        return Padding(
          padding: const EdgeInsets.symmetric(vertical: 2),
          child: InkWell(
            borderRadius: BorderRadius.circular(10),
            onTap: () => _showVersionDetails(context, v),
            child: Row(
              crossAxisAlignment: CrossAxisAlignment.center,
              children: [
                SizedBox(
                  width: 42,
                  height: 68,
                  child: CustomPaint(
                    painter: _VersionGraphPainter(
                      color: theme.colorScheme.primary,
                      muted: theme.colorScheme.outlineVariant,
                      isFirst: index == 0,
                      isLast: isLast,
                      highlight: index == 0,
                    ),
                  ),
                ),
                const SizedBox(width: 8),
                Expanded(
                  child: Container(
                    padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 10),
                    decoration: BoxDecoration(
                      color: index == 0
                          ? theme.colorScheme.primaryContainer.withValues(alpha: 0.35)
                          : theme.colorScheme.surfaceContainerLow,
                      borderRadius: BorderRadius.circular(10),
                      border: Border.all(
                        color: index == 0 ? theme.colorScheme.primary.withValues(alpha: 0.35) : theme.colorScheme.outlineVariant.withValues(alpha: 0.6),
                      ),
                    ),
                    child: Row(
                      children: [
                        Container(
                          padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 4),
                          decoration: BoxDecoration(
                            color: theme.colorScheme.primary.withValues(alpha: 0.12),
                            borderRadius: BorderRadius.circular(999),
                          ),
                          child: Text(v.label, style: TextStyle(color: theme.colorScheme.primary, fontWeight: FontWeight.w700, fontSize: 12)),
                        ),
                        const SizedBox(width: 10),
                        Expanded(
                          child: Column(
                            crossAxisAlignment: CrossAxisAlignment.start,
                            children: [
                              Row(children: [
                                Expanded(child: Text(title, maxLines: 1, overflow: TextOverflow.ellipsis, style: const TextStyle(fontWeight: FontWeight.w600))),
                                if (index == 0)
                                  Container(
                                    margin: const EdgeInsets.only(left: 8),
                                    padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 2),
                                    decoration: BoxDecoration(color: theme.colorScheme.primary, borderRadius: BorderRadius.circular(999)),
                                    child: Text(context.tr('Current'), style: TextStyle(color: theme.colorScheme.onPrimary, fontSize: 10, fontWeight: FontWeight.w600)),
                                  ),
                              ]),
                              const SizedBox(height: 2),
                              Text(subtitle, style: theme.textTheme.bodySmall?.copyWith(color: theme.colorScheme.onSurfaceVariant), maxLines: 1, overflow: TextOverflow.ellipsis),
                            ],
                          ),
                        ),
                        const SizedBox(width: 8),
                        Icon(Icons.chevron_right, color: theme.colorScheme.onSurfaceVariant),
                      ],
                    ),
                  ),
                ),
              ],
            ),
          ),
        );
      },
    );
  }

  static String _versionTitle(BuildContext context, _DevVersion v) {
    // Make a human title from dominant commit themes, not raw git commits.
    final titles = v.entries.map((e) => e.title.toLowerCase()).toList();
    int countWhere(bool Function(String) f) => titles.where(f).length;
    final fixes = countWhere((t) => t.startsWith('fix') || t.contains('fix'));
    final feats = countWhere((t) => t.startsWith('feat') || t.contains('add'));
    final ui = countWhere((t) => t.contains('ui') || t.contains('dialog') || t.contains('panel') || t.contains('tree') || t.contains('settings'));
    final build = countWhere((t) => t.contains('build') || t.contains('export') || t.contains('windows') || t.contains('kiosk') || t.contains('launcher'));
    final ai = countWhere((t) => t.contains('ai') || t.contains('chat'));
    final parts = <String>[];
    if (build > 0) parts.add(context.tr('Build and export'));
    if (ui > 0) parts.add(context.tr('UI improvements'));
    if (ai > 0) parts.add(context.tr('AI features'));
    if (feats > fixes && parts.isEmpty) parts.add(context.tr('New features'));
    if (fixes > 0 && parts.length < 2) parts.add(context.tr('Stability fixes'));
    if (parts.isEmpty) parts.add(context.tr('Project updates'));
    return parts.take(2).join(' · ');
  }

  static String _changesWord(BuildContext context, int n) {
    // simple RU/EN fallback via existing keys isn't present; keep neutral
    return context.tr('changes');
  }

  static void _showVersionDetails(BuildContext context, _DevVersion v) {
    final theme = Theme.of(context);
    showDialog<void>(
      context: context,
      builder: (context) => AlertDialog(
        title: Text('${v.label} — ${_versionTitle(context, v)}'),
        content: SizedBox(
          width: 560,
          height: 420,
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text(v.dateRange, style: theme.textTheme.bodySmall?.copyWith(color: theme.colorScheme.onSurfaceVariant)),
              const SizedBox(height: 12),
              Text(context.tr('What changed in this version'), style: theme.textTheme.titleSmall),
              const SizedBox(height: 8),
              Expanded(
                child: ListView.separated(
                  itemCount: v.entries.length,
                  separatorBuilder: (_, __) => const Divider(height: 1),
                  itemBuilder: (context, i) {
                    final e = v.entries[i];
                    return ListTile(
                      dense: true,
                      contentPadding: EdgeInsets.zero,
                      leading: Icon(_iconFor(e.title), size: 18, color: theme.colorScheme.primary),
                      title: Text(_prettyTitle(e.title), maxLines: 2, overflow: TextOverflow.ellipsis),
                      subtitle: Text(e.date, style: theme.textTheme.bodySmall),
                    );
                  },
                ),
              ),
            ],
          ),
        ),
        actions: [
          TextButton(onPressed: () => Navigator.of(context).pop(), child: Text(context.tr('Close'))),
        ],
      ),
    );
  }

  static IconData _iconFor(String title) {
    final t = title.toLowerCase();
    if (t.startsWith('fix') || t.contains('fix')) return Icons.build_circle_outlined;
    if (t.startsWith('feat') || t.contains('add')) return Icons.auto_awesome_outlined;
    if (t.contains('remove') || t.contains('delete')) return Icons.remove_circle_outline;
    return Icons.commit;
  }

  static String _prettyTitle(String raw) {
    var t = raw.trim();
    // remove conventional prefix like "feat: " / "fix: "
    final idx = t.indexOf(':');
    if (idx > 0 && idx <= 12) {
      final prefix = t.substring(0, idx).toLowerCase();
      const known = {'feat','fix','chore','refactor','docs','style','test','build','ci','perf'};
      if (known.contains(prefix)) t = t.substring(idx + 1).trim();
    }
    if (t.isEmpty) return raw;
    return t[0].toUpperCase() + t.substring(1);
  }
}

class _VersionGraphPainter extends CustomPainter {
  _VersionGraphPainter({required this.color, required this.muted, required this.isFirst, required this.isLast, required this.highlight});
  final Color color;
  final Color muted;
  final bool isFirst;
  final bool isLast;
  final bool highlight;

  @override
  void paint(Canvas canvas, Size size) {
    final x = size.width / 2;
    final cy = size.height / 2;
    final line = Paint()
      ..color = muted
      ..strokeWidth = 2.5
      ..style = PaintingStyle.stroke;
    if (!isFirst) {
      canvas.drawLine(Offset(x, 0), Offset(x, cy - 10), line);
    }
    if (!isLast) {
      canvas.drawLine(Offset(x, cy + 10), Offset(x, size.height), line);
    }
    final nodePaint = Paint()..color = highlight ? color : color.withValues(alpha: 0.75);
    canvas.drawCircle(Offset(x, cy), 9, nodePaint);
    canvas.drawCircle(Offset(x, cy), 4, Paint()..color = Colors.white);
    if (highlight) {
      canvas.drawCircle(Offset(x, cy), 13, Paint()..color = color.withValues(alpha: 0.12));
    }
  }

  @override
  bool shouldRepaint(covariant _VersionGraphPainter oldDelegate) {
    return oldDelegate.color != color || oldDelegate.isFirst != isFirst || oldDelegate.isLast != isLast || oldDelegate.highlight != highlight;
  }
}

class _HistoryRow {
  _HistoryRow({required this.entry, required this.lane, required this.activeLanes, required this.parentLanes, required this.laneCount});
  final BuildHistoryEntry entry;
  final int lane;
  final List<int> activeLanes;
  final List<int> parentLanes;
  final int laneCount;
}

class _GitGraphPainter extends CustomPainter {
  _GitGraphPainter({required this.lane, required this.laneCount, required this.activeLanes, required this.parentLanes, required this.color, required this.muted});
  final int lane;
  final int laneCount;
  final List<int> activeLanes;
  final List<int> parentLanes;
  final Color color;
  final Color muted;

  @override
  void paint(Canvas canvas, Size size) {
    final paint = Paint()
      ..color = muted
      ..strokeWidth = 2
      ..style = PaintingStyle.stroke;
    final activePaint = Paint()
      ..color = color
      ..strokeWidth = 2
      ..style = PaintingStyle.stroke;
    double xFor(int l) => 10.0 + l * 18.0;
    final cy = size.height / 2;
    // vertical lines for active lanes
    for (final l in activeLanes) {
      final x = xFor(l);
      canvas.drawLine(Offset(x, 0), Offset(x, size.height), paint);
    }
    // connectors to parents (simple)
    for (final p in parentLanes) {
      final x1 = xFor(lane);
      final x2 = xFor(p);
      if (p == lane) {
        canvas.drawLine(Offset(x1, 0), Offset(x1, size.height), activePaint);
      } else {
        final path = Path()
          ..moveTo(x1, cy)
          ..cubicTo(x1, cy + 10, x2, cy + 10, x2, size.height);
        canvas.drawPath(path, activePaint);
      }
    }
    // node
    final nodeCenter = Offset(xFor(lane), cy);
    canvas.drawCircle(nodeCenter, 5, Paint()..color = color);
    canvas.drawCircle(nodeCenter, 2.5, Paint()..color = Colors.white);
  }

  @override
  bool shouldRepaint(covariant _GitGraphPainter oldDelegate) {
    return oldDelegate.lane != lane || oldDelegate.laneCount != laneCount || oldDelegate.activeLanes != activeLanes || oldDelegate.parentLanes != parentLanes || oldDelegate.color != color || oldDelegate.muted != muted;
  }
}

Future<void> _openLanguageEditor(BuildContext context, EditorController controller, {CustomLanguage? existing}) async {
  final nameCtrl = TextEditingController(text: existing?.name ?? '');
  final mappingCtrl = TextEditingController(
    text: existing == null
        ? ''
        : (existing.mapping.entries
            .where((e) => !e.key.startsWith('__'))
            .map((e) => '${e.key}=${e.value}')
            .join('\n')),
  );
  final sourceAlphabetCtrl = TextEditingController(text: existing?.mapping['__source_alphabet__'] ?? 'a,b,c,d,e,f,g,h,i,j,k,l,m,n,o,p,q,r,s,t,u,v,w,x,y,z');
  final targetAlphabetCtrl = TextEditingController(text: existing?.mapping['__alphabet__'] ?? '');
  bool isPublic = existing?.isPublic ?? false;
  final saved = await showDialog<bool>(
    context: context,
    builder: (context) => StatefulBuilder(
      builder: (context, setState) => AlertDialog(
        title: Text(context.tr(existing == null ? 'Add custom language' : 'Edit custom language')),
        content: SizedBox(
          width: 560,
          child: SingleChildScrollView(
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                TextField(
                  controller: nameCtrl,
                  decoration: InputDecoration(labelText: context.tr('Language name')),
                ),
                const SizedBox(height: 12),
                Text(context.tr('Custom alphabet (optional). Use comma-separated source and target letters to transliterate UI text.'),
                    style: Theme.of(context).textTheme.bodySmall),
                const SizedBox(height: 8),
                TextField(
                  controller: sourceAlphabetCtrl,
                  decoration: InputDecoration(labelText: context.tr('Source alphabet (comma-separated)')),
                ),
                const SizedBox(height: 8),
                TextField(
                  controller: targetAlphabetCtrl,
                  decoration: InputDecoration(labelText: context.tr('Your alphabet (comma-separated)')),
                ),
                const SizedBox(height: 12),
                TextField(
                  controller: mappingCtrl,
                  minLines: 6,
                  maxLines: 12,
                  decoration: InputDecoration(
                    labelText: context.tr('Phrase translations (optional)'),
                    hintText: 'Settings=...\nProjects=...',
                    alignLabelWithHint: true,
                  ),
                ),
                const SizedBox(height: 8),
                CheckboxListTile(
                  contentPadding: EdgeInsets.zero,
                  value: isPublic,
                  onChanged: (v) => setState(() => isPublic = v ?? false),
                  title: Text(context.tr('Publish for other users')),
                  subtitle: Text(context.tr('Public languages are visible to other users. Private languages are only for you.')),
                ),
              ],
            ),
          ),
        ),
        actions: [
          if (existing != null)
            TextButton(
              onPressed: () async {
                await controller.deleteCustomLanguage(existing.id);
                if (context.mounted) Navigator.of(context).pop(false);
              },
              child: Text(context.tr('Delete')),
            ),
          TextButton(onPressed: () => Navigator.of(context).pop(false), child: Text(context.tr('Cancel'))),
          FilledButton(onPressed: () => Navigator.of(context).pop(true), child: Text(context.tr('Save'))),
        ],
      ),
    ),
  );
  if (saved != true) return;
  final mapping = <String, String>{};
  for (final line in mappingCtrl.text.split('\n')) {
    final idx = line.indexOf('=');
    if (idx <= 0) continue;
    final key = line.substring(0, idx).trim();
    final value = line.substring(idx + 1).trim();
    if (key.isEmpty || value.isEmpty) continue;
    mapping[key] = value;
  }
  final src = sourceAlphabetCtrl.text.trim();
  final dst = targetAlphabetCtrl.text.trim();
  if (src.isNotEmpty && dst.isNotEmpty) {
    mapping['__source_alphabet__'] = src;
    mapping['__alphabet__'] = dst;
  }
  final lang = CustomLanguage(
    id: existing?.id ?? 'custom_${DateTime.now().millisecondsSinceEpoch}',
    name: nameCtrl.text.trim().isEmpty ? context.tr('Custom language') : nameCtrl.text.trim(),
    ownerEmail: existing?.ownerEmail ?? '',
    ownerId: existing?.ownerId ?? '',
    isPublic: isPublic,
    mapping: mapping,
  );
  final result = await controller.saveCustomLanguage(lang, publish: isPublic);
  if (result != null) {
    await controller.setLanguage(result.id);
  }
}

class _SectionHeader extends StatelessWidget {
  const _SectionHeader({required this.title, required this.subtitle});

  final String title;
  final String subtitle;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    return Padding(
      padding: const EdgeInsets.only(bottom: 8),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: <Widget>[
          Text(title, style: theme.textTheme.titleSmall),
          const SizedBox(height: 2),
          Text(
            subtitle,
            style: theme.textTheme.bodySmall?.copyWith(
              color: theme.colorScheme.onSurfaceVariant,
            ),
          ),
        ],
      ),
    );
  }
}

class _OptionTile extends StatelessWidget {
  const _OptionTile({
    required this.icon,
    required this.label,
    required this.selected,
    required this.onTap,
  });

  final IconData icon;
  final String label;
  final bool selected;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    return Card(
      margin: const EdgeInsets.only(bottom: 6),
      clipBehavior: Clip.antiAlias,
      color: selected
          ? theme.colorScheme.primaryContainer.withValues(alpha: 0.45)
          : null,
      child: ListTile(
        dense: true,
        leading: Icon(icon),
        title: Text(label),
        trailing: selected
            ? Icon(Icons.check, color: theme.colorScheme.primary)
            : null,
        onTap: onTap,
      ),
    );
  }
}