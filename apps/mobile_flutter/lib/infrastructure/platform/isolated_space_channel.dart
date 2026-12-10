import 'package:flutter/services.dart';

/// What the phone allows regarding the isolated space (an Android work
/// profile owned by this app).
class IsolatedSpaceStatus {
  /// Android 9+ with work-profile support.
  final bool supported;

  /// The space already exists.
  final bool hasSpace;

  /// Android would let us create it now. False when, for instance, the phone
  /// already has another work profile.
  final bool canCreate;

  /// Clones stay hidden from the phone until opened from PrivateSandbox.
  final bool hiddenMode;

  const IsolatedSpaceStatus({
    required this.supported,
    required this.hasSpace,
    required this.canCreate,
    this.hiddenMode = true,
  });
}

/// An installed app — a personal one that can be cloned, or a clone.
class IsolatedApp {
  final String packageName;
  final String label;

  /// PNG bytes of the launcher icon.
  final Uint8List? icon;

  /// Frozen clones are hidden: no launcher icon, no background activity.
  final bool frozen;

  const IsolatedApp({
    required this.packageName,
    required this.label,
    this.icon,
    this.frozen = false,
  });
}

class IsolatedSpaceException implements Exception {
  final String message;

  const IsolatedSpaceException(this.message);

  @override
  String toString() => message;
}

/// Dart side of `IsolatedSpaceBridge.kt`.
///
/// Methods returning `bool` yield false when the user cancels a system dialog,
/// and throw [IsolatedSpaceException] when something actually failed.
class IsolatedSpaceChannel {
  static const _channel = MethodChannel('privatesandbox.app/isolated_space');

  Future<IsolatedSpaceStatus> status() async {
    try {
      final map = await _channel.invokeMapMethod<String, Object?>('status');
      return IsolatedSpaceStatus(
        supported: map?['supported'] == true,
        hasSpace: map?['hasSpace'] == true,
        canCreate: map?['canCreate'] == true,
        hiddenMode: map?['hiddenMode'] != false,
      );
    } on MissingPluginException {
      return const IsolatedSpaceStatus(
        supported: false,
        hasSpace: false,
        canCreate: false,
      );
    } on PlatformException catch (e) {
      throw IsolatedSpaceException(e.message ?? e.code);
    }
  }

  /// Opens Android's own "set up work profile" flow.
  Future<bool> createSpace() => _action('createSpace');

  Future<List<IsolatedApp>> listPersonalApps() => _apps('listPersonalApps');

  Future<List<IsolatedApp>> listClones() => _apps('listClones');

  /// Installs a copy of an app the user already has into the space.
  Future<bool> cloneApp(String packageName) =>
      _action('cloneApp', {'package': packageName});

  /// Lets the user pick an APK file and installs it only inside the space.
  Future<bool> importApk() => _action('importApk');

  /// Asks Android to uninstall the clone; the personal app is untouched.
  Future<bool> removeClone(String packageName) =>
      _action('removeClone', {'package': packageName});

  Future<bool> setFrozen(List<String> packageNames, bool frozen) =>
      _action('setFrozen', {'packages': packageNames, 'frozen': frozen});

  /// Opens a clone, making it visible first if it was hidden.
  Future<bool> launchClone(String packageName) =>
      _action('launchClone', {'package': packageName});

  /// While on, clones have no launcher icon and send no notifications; they
  /// are hidden again when the screen turns off or the user comes back.
  Future<bool> setHiddenMode(bool hidden) =>
      _action('setHiddenMode', {'hidden': hidden});

  Future<bool> _action(String method, [Map<String, Object?>? arguments]) async {
    try {
      return await _channel.invokeMethod<bool>(method, arguments) ?? false;
    } on PlatformException catch (e) {
      throw IsolatedSpaceException(e.message ?? e.code);
    }
  }

  Future<List<IsolatedApp>> _apps(String method) async {
    try {
      final list = await _channel.invokeListMethod<Object?>(method);
      return [
        for (final entry in list ?? const <Object?>[])
          if (entry is Map)
            IsolatedApp(
              packageName: entry['package'] as String,
              label: entry['label'] as String,
              icon: entry['icon'] as Uint8List?,
              frozen: entry['frozen'] == true,
            ),
      ];
    } on PlatformException catch (e) {
      throw IsolatedSpaceException(e.message ?? e.code);
    }
  }
}
