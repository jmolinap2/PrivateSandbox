/// A note in the private notebook. [title] and [body] are only ever stored
/// encrypted; everything else is non-sensitive ordering/display metadata.
class VaultNote {
  final String id;
  final String title;
  final String body;
  final DateTime createdAt;
  final DateTime updatedAt;
  final bool isPinned;

  /// Index into the notebook's card palette (0 = default surface colour).
  final int colorIndex;

  /// False when the stored ciphertext couldn't be decrypted (e.g. damaged
  /// row). Such notes are listed so the user knows they exist, but can only
  /// be deleted.
  final bool isReadable;

  const VaultNote({
    required this.id,
    required this.title,
    required this.body,
    required this.createdAt,
    required this.updatedAt,
    this.isPinned = false,
    this.colorIndex = 0,
    this.isReadable = true,
  });

  bool get isEmpty => title.trim().isEmpty && body.trim().isEmpty;

  VaultNote copyWith({
    String? title,
    String? body,
    DateTime? updatedAt,
    bool? isPinned,
    int? colorIndex,
  }) {
    return VaultNote(
      id: id,
      title: title ?? this.title,
      body: body ?? this.body,
      createdAt: createdAt,
      updatedAt: updatedAt ?? this.updatedAt,
      isPinned: isPinned ?? this.isPinned,
      colorIndex: colorIndex ?? this.colorIndex,
      isReadable: isReadable,
    );
  }
}
