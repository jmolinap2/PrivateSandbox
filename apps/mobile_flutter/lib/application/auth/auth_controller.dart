import 'dart:async';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:uuid/uuid.dart';

import '../../domain/entities/activity_event.dart';
import '../../domain/repositories/auth_repository.dart';
import '../providers.dart';
import 'lock_state.dart';

const _uuid = Uuid();

/// Drives the app's single lock gate: whether a PIN still needs to be
/// created, the vault is locked, or it has been unlocked for this session.
/// Interrupted-import cleanup runs right after every successful unlock, so
/// the gallery never shows a partially-imported file.
class AuthController extends Notifier<LockState> {
  @override
  LockState build() {
    Future.microtask(_checkInitialState);
    return LockState.checking;
  }

  Future<void> _checkInitialState() async {
    final hasPin = await ref.read(authRepositoryProvider).hasPin();
    state = hasPin ? LockState.locked : LockState.needsSetup;
  }

  Future<void> setupPin(String pin) async {
    await ref.read(authRepositoryProvider).setPin(pin);
    await ref.read(keyManagerProvider).getOrCreateMasterKey();
    await ref.read(recoveryUseCaseProvider).recoverInterruptedImports();
    state = LockState.unlocked;
  }

  /// True when [pin] opened something: the vault, or the decoy.
  Future<bool> unlockWithPin(String pin) async {
    switch (await ref.read(authRepositoryProvider).checkPin(pin)) {
      case PinCheck.correct:
        await _prepareVaultAfterAuthentication();
        state = LockState.unlocked;
        return true;
      case PinCheck.decoy:
        state = LockState.decoy;
        return true;
      case PinCheck.wrong:
      case PinCheck.throttled:
        unawaited(_photographIntruder());
        await _logAccessDenied('PIN incorrecto');
        return false;
    }
  }

  Future<void> _photographIntruder() async {
    try {
      // One mistype is normal; two in a row is worth a photo.
      final failures = await ref.read(authRepositoryProvider).getFailedPinAttempts();
      if (failures < 2) return;
      await ref.read(intruderPhotoServiceProvider).capture();
    } catch (_) {
      // Must never get in the way of the lock screen.
    }
  }

  Future<bool> unlockWithBiometrics() async {
    final authRepo = ref.read(authRepositoryProvider);
    if (!await authRepo.isBiometricEnabled() || !await authRepo.isBiometricAvailable()) {
      return false;
    }
    final ok = await authRepo.authenticateWithBiometrics();
    if (ok) {
      await _prepareVaultAfterAuthentication();
      state = LockState.unlocked;
    } else {
      await _logAccessDenied('Biometría fallida o cancelada');
    }
    return ok;
  }

  Future<void> _prepareVaultAfterAuthentication() async {
    final vaultRepository = ref.read(vaultRepositoryProvider);
    final keyManager = ref.read(keyManagerProvider);
    if (await vaultRepository.hasStoredFiles()) {
      await keyManager.getExistingMasterKey();
    } else {
      await keyManager.getOrCreateMasterKey();
    }
    await ref.read(recoveryUseCaseProvider).recoverInterruptedImports();
  }

  Future<void> _logAccessDenied(String reason) {
    return ref.read(activityRepositoryProvider).logEvent(ActivityEvent(
          id: _uuid.v4(),
          type: ActivityEventType.accessDenied,
          fileName: reason,
          timestamp: DateTime.now(),
          success: false,
        ));
  }

  void lock() {
    state = LockState.locked;
  }
}

final authControllerProvider = NotifierProvider<AuthController, LockState>(AuthController.new);
