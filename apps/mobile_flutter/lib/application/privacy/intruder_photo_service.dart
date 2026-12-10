import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:cryptography/cryptography.dart';
import 'package:path/path.dart' as p;

import '../../infrastructure/encryption/key_manager.dart';
import '../../infrastructure/platform/privacy_channel.dart';
import '../../infrastructure/settings/privacy_settings.dart';
import '../../infrastructure/storage/vault_paths.dart';
import '../../shared/utils/random_bytes.dart';

class IntruderPhoto {
  const IntruderPhoto({required this.file, required this.takenAt});

  final File file;
  final DateTime takenAt;
}

/// Photos of whoever keeps typing a wrong PIN. Stored AES-GCM encrypted with a
/// key derived from the vault master key; only the newest [maxPhotos] are kept.
class IntruderPhotoService {
  IntruderPhotoService(this._channel, this._settings, this._keyManager);

  final PrivacyChannel _channel;
  final PrivacySettings _settings;
  final KeyManager _keyManager;

  static const maxPhotos = 30;
  static const _minimumGap = Duration(seconds: 8);
  static final _cipher = AesGcm.with256bits();
  static final _hkdf = Hkdf(hmac: Hmac.sha256(), outputLength: 32);

  DateTime? _lastCapture;

  /// Takes and stores one photo, if the feature is on.
  Future<void> capture() async {
    if (!await _settings.isIntruderPhotoEnabled()) return;
    final now = DateTime.now();
    final last = _lastCapture;
    if (last != null && now.difference(last) < _minimumGap) return;
    _lastCapture = now;

    final jpeg = await _channel.captureIntruderPhoto();
    if (jpeg == null || jpeg.isEmpty) return;
    final box = await _cipher.encrypt(jpeg, secretKey: await _key(), nonce: randomBytes(12));
    final dir = await VaultPaths.intruderPhotosDir();
    await File(p.join(dir.path, '${now.millisecondsSinceEpoch}.bin'))
        .writeAsBytes(box.concatenation(), flush: true);

    final photos = await list();
    for (final old in photos.skip(maxPhotos)) {
      await delete(old);
    }
  }

  /// Newest first.
  Future<List<IntruderPhoto>> list() async {
    final dir = await VaultPaths.intruderPhotosDir();
    final photos = <IntruderPhoto>[];
    await for (final entity in dir.list(followLinks: false)) {
      if (entity is! File) continue;
      final millis = int.tryParse(p.basenameWithoutExtension(entity.path));
      if (millis == null) continue;
      photos.add(
        IntruderPhoto(file: entity, takenAt: DateTime.fromMillisecondsSinceEpoch(millis)),
      );
    }
    photos.sort((a, b) => b.takenAt.compareTo(a.takenAt));
    return photos;
  }

  Future<Uint8List?> load(IntruderPhoto photo) async {
    try {
      final plain = await _cipher.decrypt(
        SecretBox.fromConcatenation(await photo.file.readAsBytes(), nonceLength: 12, macLength: 16),
        secretKey: await _key(),
      );
      return Uint8List.fromList(plain);
    } catch (_) {
      return null;
    }
  }

  Future<void> delete(IntruderPhoto photo) async {
    if (await photo.file.exists()) await photo.file.delete();
  }

  Future<void> deleteAll() async {
    for (final photo in await list()) {
      await delete(photo);
    }
  }

  Future<SecretKey> _key() async {
    return _hkdf.deriveKey(
      secretKey: await _keyManager.getOrCreateMasterKey(),
      nonce: utf8.encode('intruder-photos'),
      info: utf8.encode('private-sandbox-intruder-photo-key-v1'),
    );
  }
}
