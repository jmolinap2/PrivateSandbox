import 'dart:async';
import 'dart:convert';

import 'package:cryptography/cryptography.dart';

import '../../domain/entities/vault_note.dart';
import '../../domain/repositories/vault_note_repository.dart';
import '../../shared/utils/random_bytes.dart';
import '../encryption/key_manager.dart';
import 'app_database.dart';

/// Notebook storage in the vault's SQLite database (`vault_notes`, created
/// in [AppDatabase]'s `beforeOpen`), so notes travel with full-vault backups
/// automatically.
///
/// Title and body are sealed together with AES-256-GCM. Each save draws a
/// fresh random salt (HKDF-SHA256 from the master key → per-save note key)
/// and nonce, and binds the note id as associated data so a ciphertext can't
/// be moved onto another row. Only ordering metadata (dates, pinned, colour)
/// is stored in the clear.
class VaultNoteRepositoryImpl implements VaultNoteRepository {
  VaultNoteRepositoryImpl(this._db, this._keyManager);

  final AppDatabase _db;
  final KeyManager _keyManager;
  final _changes = StreamController<void>.broadcast();

  static final _cipher = AesGcm.with256bits();
  static final _hkdf = Hkdf(hmac: Hmac.sha256(), outputLength: 32);
  static const _keyInfo = 'private-sandbox-vault-note-key-v1';

  Future<SecretKey> _noteKey(SecretKey masterKey, List<int> salt) {
    return _hkdf.deriveKey(
      secretKey: masterKey,
      nonce: salt,
      info: utf8.encode(_keyInfo),
    );
  }

  @override
  Stream<List<VaultNote>> watchNotes() {
    late final StreamController<List<VaultNote>> controller;
    StreamSubscription<void>? changesSub;
    var generation = 0;

    Future<void> emit() async {
      final mine = ++generation;
      try {
        final notes = await _loadAll();
        // Drop results overtaken by a newer reload.
        if (mine == generation && !controller.isClosed) controller.add(notes);
      } catch (error, stack) {
        if (mine == generation && !controller.isClosed) {
          controller.addError(error, stack);
        }
      }
    }

    controller = StreamController<List<VaultNote>>(
      onListen: () {
        changesSub = _changes.stream.listen((_) => emit());
        emit();
      },
      onCancel: () async {
        await changesSub?.cancel();
      },
    );
    return controller.stream;
  }

  Future<List<VaultNote>> _loadAll() async {
    final rows = await _db
        .customSelect(
          'SELECT id, salt, payload, created_at, updated_at, is_pinned, color '
          'FROM vault_notes ORDER BY is_pinned DESC, updated_at DESC',
        )
        .get();
    if (rows.isEmpty) return const [];
    final masterKey = await _keyManager.getOrCreateMasterKey();
    final notes = <VaultNote>[];
    for (final row in rows) {
      final id = row.read<String>('id');
      final createdAt = DateTime.fromMillisecondsSinceEpoch(row.read<int>('created_at'));
      final updatedAt = DateTime.fromMillisecondsSinceEpoch(row.read<int>('updated_at'));
      final isPinned = row.read<int>('is_pinned') != 0;
      final colorIndex = row.read<int>('color');
      try {
        final key = await _noteKey(masterKey, base64Decode(row.read<String>('salt')));
        final plain = await _cipher.decrypt(
          SecretBox.fromConcatenation(
            base64Decode(row.read<String>('payload')),
            nonceLength: 12,
            macLength: 16,
          ),
          secretKey: key,
          aad: utf8.encode(id),
        );
        final json = jsonDecode(utf8.decode(plain)) as Map<String, dynamic>;
        notes.add(
          VaultNote(
            id: id,
            title: json['t'] as String? ?? '',
            body: json['b'] as String? ?? '',
            createdAt: createdAt,
            updatedAt: updatedAt,
            isPinned: isPinned,
            colorIndex: colorIndex,
          ),
        );
      } catch (_) {
        notes.add(
          VaultNote(
            id: id,
            title: '',
            body: '',
            createdAt: createdAt,
            updatedAt: updatedAt,
            isPinned: isPinned,
            colorIndex: colorIndex,
            isReadable: false,
          ),
        );
      }
    }
    return notes;
  }

  @override
  Future<void> save(VaultNote note) async {
    final masterKey = await _keyManager.getOrCreateMasterKey();
    final salt = randomBytes(16);
    final key = await _noteKey(masterKey, salt);
    final box = await _cipher.encrypt(
      utf8.encode(jsonEncode({'t': note.title, 'b': note.body})),
      secretKey: key,
      nonce: randomBytes(12),
      aad: utf8.encode(note.id),
    );
    await _db.customStatement(
      'INSERT INTO vault_notes '
      '(id, salt, payload, created_at, updated_at, is_pinned, color) '
      'VALUES (?, ?, ?, ?, ?, ?, ?) '
      'ON CONFLICT(id) DO UPDATE SET salt = excluded.salt, '
      'payload = excluded.payload, updated_at = excluded.updated_at, '
      'is_pinned = excluded.is_pinned, color = excluded.color',
      [
        note.id,
        base64Encode(salt),
        base64Encode(box.concatenation()),
        note.createdAt.millisecondsSinceEpoch,
        note.updatedAt.millisecondsSinceEpoch,
        note.isPinned ? 1 : 0,
        note.colorIndex,
      ],
    );
    _changes.add(null);
  }

  @override
  Future<void> setPinned(String id, bool isPinned) async {
    await _db.customStatement(
      'UPDATE vault_notes SET is_pinned = ? WHERE id = ?',
      [isPinned ? 1 : 0, id],
    );
    _changes.add(null);
  }

  @override
  Future<void> delete(String id) async {
    await _db.customStatement('DELETE FROM vault_notes WHERE id = ?', [id]);
    _changes.add(null);
  }
}
