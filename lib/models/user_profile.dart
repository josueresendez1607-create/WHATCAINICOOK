class UserProfile {
  const UserProfile({
    this.name = '',
  });

  final String name;

  static const empty = UserProfile();

  UserProfile copyWith({
    String? name,
  }) {
    return UserProfile(
      name: name ?? this.name,
    );
  }

  Map<String, Object?> toMap() => {
    'name': name,
  };

  factory UserProfile.fromMap(Map<String, Object?> map) {
    return UserProfile(
      name: map['name'] as String? ?? '',
    );
  }
}

class HistoryEntry {
  const HistoryEntry({
    this.id,
    required this.kind,
    required this.value,
    this.recipeId,
    required this.createdAt,
  });

  final int? id;
  final String kind;
  final String value;
  final String? recipeId;
  final DateTime createdAt;

  Map<String, Object?> toMap() => {
    'id': id,
    'kind': kind,
    'value': value,
    'recipe_id': recipeId,
    'created_at': createdAt.millisecondsSinceEpoch,
  };

  factory HistoryEntry.fromMap(Map<String, Object?> map) {
    final raw = map['created_at'];
    return HistoryEntry(
      id: map['id'] as int?,
      kind: map['kind'] as String? ?? 'busqueda',
      value: map['value'] as String? ?? '',
      recipeId: map['recipe_id'] as String?,
      createdAt: raw is int
          ? DateTime.fromMillisecondsSinceEpoch(raw)
          : DateTime.now(),
    );
  }
}

class FavoriteRecipe {
  const FavoriteRecipe({
    required this.recipeId,
    required this.title,
    required this.sourceName,
    required this.sourceUrl,
    this.imageUrl,
    required this.createdAt,
  });

  final String recipeId;
  final String title;
  final String sourceName;
  final String sourceUrl;
  final String? imageUrl;
  final DateTime createdAt;

  Map<String, Object?> toMap() => {
    'recipe_id': recipeId,
    'title': title,
    'source_name': sourceName,
    'source_url': sourceUrl,
    'image_url': imageUrl,
    'created_at': createdAt.millisecondsSinceEpoch,
  };

  factory FavoriteRecipe.fromMap(Map<String, Object?> map) {
    final raw = map['created_at'];
    return FavoriteRecipe(
      recipeId: map['recipe_id'] as String? ?? '',
      title: map['title'] as String? ?? '',
      sourceName: map['source_name'] as String? ?? '',
      sourceUrl: map['source_url'] as String? ?? '',
      imageUrl: map['image_url'] as String?,
      createdAt: raw is int
          ? DateTime.fromMillisecondsSinceEpoch(raw)
          : DateTime.now(),
    );
  }
}
