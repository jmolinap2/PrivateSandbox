import 'dart:convert';

import 'package:cryptography/cryptography.dart';
import 'package:drift/native.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:mobile_flutter/domain/entities/vault_note.dart';
import 'package:mobile_flutter/infrastructure/database/app_database.dart';
import 'package:mobile_flutter/infrastructure/database/vault_note_repository_impl.dart';
import 'package:mobile_flutter/infrastructure/encryption/key_manager.dart';

/// Fixed in-memory master key: the real one needs Secure Storage and
/// path_provider, neither of which exist in a unit test.
class _FakeKeyManager extends KeyManager {
  _FakeKeyManager(this.bytes);

  final List<int> bytes;

  @override
  Future<SecretKey> getOrCreateMasterKey() async => SecretKey(bytes);
}

VaultNote _note(String id, {String title = 'Compras', String body = 'Leche y pan', bool pinned = false}) {
  final at = DateTime(2026, 12, 9, 10);
  return VaultNote(
    id: id,
    title: title,
    body: body,
    createdAt: at,
    updatedAt: at,
    isPinned: pinned,
  );
}

void main() {
  late AppDatabase database;
  late VaultNoteRepositoryImpl repository;

  setUp(() {
    database = AppDatabase.withExecutor(NativeDatabase.memory());
    repository = VaultNoteRepositoryImpl(database, _FakeKeyManager(List.filled(32, 7)));
  });

  tearDown(() => database.close());

  test('round-trips notes and never stores title or body in clear', () async {
    await repository.save(_note('n1', title: 'Clave del wifi', body: 'secreto-123'));

    final notes = await repository.watchNotes().first;
    expect(notes, hasLength(1));
    expect(notes.single.title, 'Clave del wifi');
    expect(notes.single.body, 'secreto-123');
    expect(notes.single.isReadable, isTrue);

    final rows = await database.customSelect('SELECT * FROM vault_notes').get();
    final raw = jsonEncode(rows.single.data);
    expect(raw, isNot(contains('Clave del wifi')));
    expect(raw, isNot(contains('secreto-123')));
  });

  test('orders pinned first and reflects updates and deletes', () async {
    await repository.save(_note('a', title: 'A'));
    await repository.save(_note('b', title: 'B', pinned: true));

    var notes = await repository.watchNotes().first;
    expect(notes.map((n) => n.id), ['b', 'a']);

    await repository.save(notes.last.copyWith(body: 'editada'));
    await repository.setPinned('b', false);
    await repository.delete('b');

    notes = await repository.watchNotes().first;
    expect(notes.map((n) => n.id), ['a']);
    expect(notes.single.body, 'editada');
  });

  test('a note sealed under another key is listed as unreadable', () async {
    await repository.save(_note('x'));
    final otherKey = VaultNoteRepositoryImpl(database, _FakeKeyManager(List.filled(32, 9)));

    final notes = await otherKey.watchNotes().first;
    expect(notes.single.isReadable, isFalse);
    expect(notes.single.title, isEmpty);
  });
}
