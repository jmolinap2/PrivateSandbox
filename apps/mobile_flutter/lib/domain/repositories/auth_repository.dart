import '../entities/auto_lock_timeout.dart';

/// Outcome of a PIN typed on the lock screen.
enum PinCheck {
  /// The real PIN: open the vault.
  correct,

  /// The decoy PIN: show an empty vault.
  decoy,

  wrong,

  /// Too many recent failures; the PIN wasn't even checked.
  throttled,
}

abstract interface class AuthRepository {
  Future<bool> hasPin();
  Future<void> setPin(String pin);
  Future<bool> verifyPin(String pin);
  Future<Duration?> getPinRetryDelay();
  Future<PinCheck> checkPin(String pin);

  /// Wrong PINs in a row since the last successful unlock.
  Future<int> getFailedPinAttempts();

  Future<bool> hasDecoyPin();
  Future<bool> isDecoyPin(String pin);

  /// Returns false, storing nothing, if [pin] is the real PIN.
  Future<bool> setDecoyPin(String pin);
  Future<void> removeDecoyPin();

  Future<bool> isBiometricAvailable();
  Future<bool> isBiometricEnabled();
  Future<void> setBiometricEnabled(bool enabled);
  Future<bool> authenticateWithBiometrics();

  Future<AutoLockTimeout> getAutoLockTimeout();
  Future<void> setAutoLockTimeout(AutoLockTimeout value);
}
