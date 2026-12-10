import 'package:flutter_secure_storage/flutter_secure_storage.dart';

/// On/off switches for the privacy extras. Kept in secure storage like the
/// rest of the lock settings.
class PrivacySettings {
  const PrivacySettings(this._storage);

  final FlutterSecureStorage _storage;

  static const _disguiseKey = 'privacy_disguise_v1';
  static const _intruderPhotoKey = 'privacy_intruder_photo_v1';

  Future<bool> isDisguiseEnabled() async =>
      (await _storage.read(key: _disguiseKey)) == 'true';

  Future<void> setDisguiseEnabled(bool enabled) =>
      _storage.write(key: _disguiseKey, value: enabled.toString());

  Future<bool> isIntruderPhotoEnabled() async =>
      (await _storage.read(key: _intruderPhotoKey)) == 'true';

  Future<void> setIntruderPhotoEnabled(bool enabled) =>
      _storage.write(key: _intruderPhotoKey, value: enabled.toString());
}
