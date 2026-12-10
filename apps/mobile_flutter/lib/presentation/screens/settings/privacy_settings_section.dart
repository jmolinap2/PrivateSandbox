import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../../application/providers.dart';
import 'decoy_pin_screen.dart';
import 'intruder_photos_screen.dart';

/// Settings for the calculator disguise, the decoy PIN and intruder photos.
class PrivacySettingsSection extends ConsumerStatefulWidget {
  const PrivacySettingsSection({super.key});

  @override
  ConsumerState<PrivacySettingsSection> createState() => _PrivacySettingsSectionState();
}

class _PrivacySettingsSectionState extends ConsumerState<PrivacySettingsSection> {
  bool _disguise = false;
  bool _hasDecoy = false;
  bool _intruderPhoto = false;
  int _photoCount = 0;

  @override
  void initState() {
    super.initState();
    _load();
  }

  Future<void> _load() async {
    final settings = ref.read(privacySettingsProvider);
    final disguise = await settings.isDisguiseEnabled();
    final intruderPhoto = await settings.isIntruderPhotoEnabled();
    final hasDecoy = await ref.read(authRepositoryProvider).hasDecoyPin();
    final photos = await ref.read(intruderPhotoServiceProvider).list();
    if (!mounted) return;
    setState(() {
      _disguise = disguise;
      _intruderPhoto = intruderPhoto;
      _hasDecoy = hasDecoy;
      _photoCount = photos.length;
    });
  }

  void _say(String message) {
    ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text(message)));
  }

  Future<void> _setDisguise(bool enabled) async {
    if (enabled) {
      final confirmed = await showDialog<bool>(
        context: context,
        builder: (context) => AlertDialog(
          title: const Text('Disfrazar como calculadora'),
          content: const Text(
            'El icono pasará a llamarse "Calculadora".\n\n'
            'Para entrar: escribe tu PIN y toca =\n\n'
            'Si algo falla: mantén presionado = para ver la pantalla de PIN normal.\n\n'
            'La app puede cerrarse al cambiar el icono.',
          ),
          actions: [
            TextButton(
              onPressed: () => Navigator.of(context).pop(false),
              child: const Text('Cancelar'),
            ),
            FilledButton(
              onPressed: () => Navigator.of(context).pop(true),
              child: const Text('Activar'),
            ),
          ],
        ),
      );
      if (confirmed != true || !mounted) return;
    }
    final settings = ref.read(privacySettingsProvider);
    // Saved before touching the icon, because that may close the app: the lock
    // screen and the icon must not end up disagreeing.
    await settings.setDisguiseEnabled(enabled);
    final applied = await ref.read(privacyChannelProvider).setDisguise(enabled);
    if (!applied) await settings.setDisguiseEnabled(!enabled);
    if (!mounted) return;
    ref.invalidate(disguiseEnabledProvider);
    if (!applied) _say('No se pudo cambiar el icono.');
    await _load();
  }

  Future<void> _setIntruderPhoto(bool enabled) async {
    if (enabled && !await ref.read(privacyChannelProvider).requestCameraPermission()) {
      if (mounted) _say('Se necesita el permiso de cámara.');
      return;
    }
    if (!mounted) return;
    await ref.read(privacySettingsProvider).setIntruderPhotoEnabled(enabled);
    await _load();
  }

  Future<void> _open(Widget screen) async {
    await Navigator.of(context).push(MaterialPageRoute(builder: (_) => screen));
    if (mounted) await _load();
  }

  @override
  Widget build(BuildContext context) {
    return Column(
      children: [
        SwitchListTile(
          secondary: const Icon(Icons.calculate_outlined),
          title: const Text('Disfraz de calculadora'),
          subtitle: Text(
            _disguise
                ? 'Para entrar: escribe tu PIN y toca ='
                : 'La app se verá y funcionará como una calculadora',
          ),
          value: _disguise,
          onChanged: _setDisguise,
        ),
        ListTile(
          leading: const Icon(Icons.theater_comedy_outlined),
          title: const Text('PIN señuelo'),
          subtitle: Text(_hasDecoy ? 'Activado' : 'Un segundo PIN que abre una bóveda vacía'),
          onTap: () => _open(const DecoyPinScreen()),
        ),
        SwitchListTile(
          secondary: const Icon(Icons.photo_camera_front_outlined),
          title: const Text('Foto al intruso'),
          subtitle: const Text('Usa la cámara frontal si fallan el PIN dos veces'),
          value: _intruderPhoto,
          onChanged: _setIntruderPhoto,
        ),
        if (_intruderPhoto || _photoCount > 0)
          ListTile(
            leading: const Icon(Icons.collections_outlined),
            title: const Text('Fotos de intrusos'),
            subtitle: Text(_photoCount == 0 ? 'Ninguna' : '$_photoCount guardadas'),
            onTap: () => _open(const IntruderPhotosScreen()),
          ),
      ],
    );
  }
}
