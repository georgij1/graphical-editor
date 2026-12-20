import 'dart:convert';

class CustomLanguage {
  CustomLanguage({
    required this.id,
    required this.name,
    this.ownerEmail = '',
    this.ownerId = '',
    this.isPublic = false,
    Map<String, String>? mapping,
  }) : mapping = mapping ?? <String, String>{};

  final String id;
  String name;
  String ownerEmail;
  String ownerId;
  bool isPublic;
  Map<String, String> mapping;

  Map<String, dynamic> toJson() => <String, dynamic>{
        'id': id,
        'name': name,
        'ownerEmail': ownerEmail,
        'ownerId': ownerId,
        'isPublic': isPublic,
        'mapping': mapping,
      };

  factory CustomLanguage.fromJson(Map<String, dynamic> json) {
    final rawMap = json['mapping'];
    final mapping = <String, String>{};
    if (rawMap is Map) {
      for (final entry in rawMap.entries) {
        final k = entry.key?.toString() ?? '';
        final v = entry.value?.toString() ?? '';
        if (k.isEmpty) continue;
        mapping[k] = v;
      }
    }
    return CustomLanguage(
      id: json['id'] as String? ?? '',
      name: json['name'] as String? ?? '',
      ownerEmail: json['ownerEmail'] as String? ?? '',
      ownerId: json['ownerId'] as String? ?? '',
      isPublic: json['isPublic'] as bool? ?? false,
      mapping: mapping,
    );
  }

  CustomLanguage copy() => CustomLanguage(
        id: id,
        name: name,
        ownerEmail: ownerEmail,
        ownerId: ownerId,
        isPublic: isPublic,
        mapping: Map<String, String>.from(mapping),
      );
}
