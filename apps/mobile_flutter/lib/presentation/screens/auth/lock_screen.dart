import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../../application/providers.dart';
import 'calculator_lock_screen.dart';
import 'pin_unlock_screen.dart';

/// Chooses between the PIN screen and its calculator disguise.
class LockScreen extends ConsumerStatefulWidget {
  const LockScreen({super.key});

  @override
  ConsumerState<LockScreen> createState() => _LockScreenState();
}

class _LockScreenState extends ConsumerState<LockScreen> {
  bool _usePin = false;

  @override
  Widget build(BuildContext context) {
    return ref
        .watch(disguiseEnabledProvider)
        .when(
          // Blank rather than a flash of the PIN screen, which would give
          // the disguise away.
          loading: () => const ColoredBox(color: Colors.black),
          error: (_, _) => const PinUnlockScreen(),
          data: (disguised) => disguised && !_usePin
              ? CalculatorLockScreen(onUsePin: () => setState(() => _usePin = true))
              : const PinUnlockScreen(),
        );
  }
}
