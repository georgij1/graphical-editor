import 'dart:convert';

import 'package:http/http.dart' as http;

class BuildHistoryEntry {
  const BuildHistoryEntry({
    required this.commit,
    required this.date,
    required this.title,
    this.author = '',
    this.parents = const <String>[],
  });

  final String commit;
  final String date;
  final String title;
  final String author;
  final List<String> parents;

  factory BuildHistoryEntry.fromJson(Map<String, dynamic> json) {
    final rawParents = json['parents'];
    return BuildHistoryEntry(
      commit: (json['commit'] ?? '').toString(),
      date: (json['date'] ?? '').toString(),
      title: (json['title'] ?? '').toString(),
      author: (json['author'] ?? '').toString(),
      parents: rawParents is List ? rawParents.map((e) => e.toString()).where((e) => e.isNotEmpty).toList() : const <String>[],
    );
  }
}

Future<List<BuildHistoryEntry>> loadBuildHistory() async {
  try {
    final uri = Uri.base.resolve('build_history.json');
    final response = await http.get(uri).timeout(const Duration(seconds: 10));
    if (response.statusCode < 200 || response.statusCode >= 300) {
      return const <BuildHistoryEntry>[];
    }
    final decoded = jsonDecode(response.body);
    if (decoded is! List) return const <BuildHistoryEntry>[];
    return decoded
        .whereType<Map>()
        .map((e) => BuildHistoryEntry.fromJson(Map<String, dynamic>.from(e)))
        .where((e) => e.title.isNotEmpty || e.commit.isNotEmpty)
        .toList();
  } catch (_) {
    return const <BuildHistoryEntry>[];
  }
}
