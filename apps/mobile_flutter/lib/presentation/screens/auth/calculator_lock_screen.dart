import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../../application/auth/auth_controller.dart';
import '../../../shared/errors/vault_exceptions.dart';
import 'calculator_engine.dart';

/// The lock screen in disguise: a working calculator. Typing the PIN and then
/// "=" unlocks. A wrong PIN just stays on screen as a number — nothing hints
/// that there is anything to unlock.
///
/// Holding "=" opens the regular PIN screen, so a problem here can never lock
/// the owner out.
class CalculatorLockScreen extends ConsumerStatefulWidget {
  const CalculatorLockScreen({required this.onUsePin, super.key});

  final VoidCallback onUsePin;

  /// Must match the length used when the PIN is created.
  static const pinLength = 6;

  @override
  ConsumerState<CalculatorLockScreen> createState() => _CalculatorLockScreenState();
}

class _CalculatorLockScreenState extends ConsumerState<CalculatorLockScreen> {
  final _engine = CalculatorEngine();
  bool _checking = false;

  static const _rows = [
    ['C', '⌫', '%', '÷'],
    ['7', '8', '9', '×'],
    ['4', '5', '6', '−'],
    ['1', '2', '3', '+'],
    ['0', '.', '='],
  ];

  Future<void> _press(String key) async {
    if (_checking) return;
    if (key == '=') {
      final candidate = _engine.plainNumber;
      if (candidate != null && candidate.length == CalculatorLockScreen.pinLength) {
        _checking = true;
        try {
          final opened = await ref.read(authControllerProvider.notifier).unlockWithPin(candidate);
          // The router replaces this screen.
          if (opened) return;
        } on KeyMaterialMissingException {
          // The PIN screen knows how to explain this.
          widget.onUsePin();
          return;
        } finally {
          _checking = false;
        }
      }
    }
    if (mounted) setState(() => _engine.press(key));
  }

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    return Scaffold(
      backgroundColor: Colors.black,
      body: SafeArea(
        child: Column(
          children: [
            Expanded(
              child: Container(
                alignment: Alignment.bottomRight,
                padding: const EdgeInsets.symmetric(horizontal: 24, vertical: 16),
                child: FittedBox(
                  fit: BoxFit.scaleDown,
                  alignment: Alignment.bottomRight,
                  child: Text(
                    _engine.display,
                    key: const ValueKey('calculator-display'),
                    maxLines: 1,
                    style: const TextStyle(color: Colors.white, fontSize: 64),
                  ),
                ),
              ),
            ),
            for (final row in _rows)
              Padding(
                padding: const EdgeInsets.symmetric(horizontal: 8),
                child: Row(
                  children: [
                    for (final key in row)
                      Expanded(
                        flex: key == '0' ? 2 : 1,
                        child: Padding(
                          padding: const EdgeInsets.all(4),
                          child: SizedBox(
                            height: 68,
                            child: FilledButton(
                              style: FilledButton.styleFrom(
                                padding: EdgeInsets.zero,
                                backgroundColor: key == '='
                                    ? scheme.primary
                                    : (CalculatorEngine.operators.contains(key)
                                          ? const Color(0xFF37474F)
                                          : const Color(0xFF1F1F1F)),
                                foregroundColor: key == '=' ? scheme.onPrimary : Colors.white,
                              ),
                              onPressed: () => _press(key),
                              onLongPress: key == '=' ? widget.onUsePin : null,
                              child: Text(key, style: const TextStyle(fontSize: 26)),
                            ),
                          ),
                        ),
                      ),
                  ],
                ),
              ),
            const SizedBox(height: 8),
          ],
        ),
      ),
    );
  }
}
