import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../../application/providers.dart';
import '../../widgets/numeric_keypad.dart';
import '../../widgets/pin_dots.dart';

/// Creates, replaces or removes the decoy PIN.
class DecoyPinScreen extends ConsumerStatefulWidget {
  const DecoyPinScreen({super.key});

  @override
  ConsumerState<DecoyPinScreen> createState() => _DecoyPinScreenState();
}

class _DecoyPinScreenState extends ConsumerState<DecoyPinScreen> {
  static const _pinLength = 6;
  String _first = '';
  String _current = '';
  String? _error;
  bool _exists = false;
  bool _saving = false;

  @override
  void initState() {
    super.initState();
    ref.read(authRepositoryProvider).hasDecoyPin().then((value) {
      if (mounted) setState(() => _exists = value);
    });
  }

  void _onDigit(String digit) {
    if (_saving || _current.length >= _pinLength) return;
    setState(() {
      _current += digit;
      _error = null;
    });
    if (_current.length == _pinLength) _handleComplete();
  }

  void _onBackspace() {
    if (_current.isEmpty) return;
    setState(() => _current = _current.substring(0, _current.length - 1));
  }

  Future<void> _handleComplete() async {
    if (_first.isEmpty) {
      setState(() {
        _first = _current;
        _current = '';
      });
      return;
    }
    if (_current != _first) {
      _restart('Los PIN no coinciden.');
      return;
    }
    setState(() => _saving = true);
    final saved = await ref.read(authRepositoryProvider).setDecoyPin(_current);
    if (!mounted) return;
    if (!saved) {
      _restart('Debe ser distinto de tu PIN real.');
      return;
    }
    final messenger = ScaffoldMessenger.of(context);
    Navigator.of(context).pop();
    messenger.showSnackBar(const SnackBar(content: Text('PIN señuelo guardado.')));
  }

  void _restart(String error) {
    setState(() {
      _error = error;
      _first = '';
      _current = '';
      _saving = false;
    });
  }

  Future<void> _remove() async {
    await ref.read(authRepositoryProvider).removeDecoyPin();
    if (!mounted) return;
    final messenger = ScaffoldMessenger.of(context);
    Navigator.of(context).pop();
    messenger.showSnackBar(const SnackBar(content: Text('PIN señuelo eliminado.')));
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    return Scaffold(
      appBar: AppBar(title: const Text('PIN señuelo')),
      body: SafeArea(
        child: Padding(
          padding: const EdgeInsets.symmetric(horizontal: 24, vertical: 16),
          child: Column(
            children: [
              Text(
                'Si alguien te obliga a abrir la app, este PIN muestra una bóveda vacía. '
                'La huella sigue abriendo la bóveda real.',
                textAlign: TextAlign.center,
                style: theme.textTheme.bodySmall?.copyWith(color: theme.colorScheme.outline),
              ),
              const SizedBox(height: 16),
              Text(
                _first.isEmpty
                    ? (_exists ? 'Escribe un nuevo PIN señuelo' : 'Crea tu PIN señuelo')
                    : 'Repítelo para confirmar',
                style: theme.textTheme.titleMedium,
              ),
              const SizedBox(height: 16),
              PinDots(length: _pinLength, filled: _current.length),
              if (_error != null) ...[
                const SizedBox(height: 12),
                Text(_error!, style: TextStyle(color: theme.colorScheme.error)),
              ],
              if (_exists)
                TextButton(onPressed: _remove, child: const Text('Quitar PIN señuelo')),
              const Spacer(),
              NumericKeypad(onDigit: _onDigit, onBackspace: _onBackspace),
            ],
          ),
        ),
      ),
    );
  }
}
