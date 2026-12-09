import '../entities/vault_note.dart';

abstract interface class VaultNoteRepository {
  /// Emits every note, pinned first, then most recently edited first.
  Stream<List<VaultNote>> watchNotes();

  /// Inserts or replaces [note], re-encrypting its title and body.
  Future<void> save(VaultNote note);

  Future<void> setPinned(String id, bool isPinned);

  /// Permanently deletes the note (SQLite runs with `secure_delete`, so the
  /// ciphertext doesn't linger in free pages either).
  Future<void> delete(String id);
}
