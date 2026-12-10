import 'package:flutter/services.dart';

/// Dart side of `PrivacyBridge.kt`: the launcher disguise and the camera.
/// Failures come back as false/null; none of this may break the lock screen.
class PrivacyChannel {
  static const _channel = MethodChannel('privatesandbox.app/privacy');

  /// Switches the launcher icon and name between PrivateSandbox and a
  /// calculator. Some launchers close the app while doing it.
  Future<bool> setDisguise(bool enabled) async {
    try {
      return await _channel.invokeMethod<bool>('setDisguise', {'enabled': enabled}) ?? false;
    } on PlatformException {
      return false;
    } on MissingPluginException {
      return false;
    }
  }

  Future<bool> requestCameraPermission() async {
    try {
      return await _channel.invokeMethod<bool>('requestCameraPermission') ?? false;
    } on PlatformException {
      return false;
    } on MissingPluginException {
      return false;
    }
  }

  /// A JPEG from the front camera, without showing a preview. Null if there is
  /// no permission or the camera can't be used.
  Future<Uint8List?> captureIntruderPhoto() async {
    try {
      return await _channel.invokeMethod<Uint8List>('captureIntruderPhoto');
    } on PlatformException {
      return null;
    } on MissingPluginException {
      return null;
    }
  }
}
