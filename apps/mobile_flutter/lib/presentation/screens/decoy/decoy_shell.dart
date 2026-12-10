import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../../application/auth/auth_controller.dart';
import '../../widgets/empty_state.dart';

/// What the decoy PIN opens: something that looks like a brand-new vault.
///
/// It deliberately reads no repository or database at all, so no mistake here
/// can ever show real content.
class DecoyShell extends ConsumerStatefulWidget {
  const DecoyShell({super.key});

  @override
  ConsumerState<DecoyShell> createState() => _DecoyShellState();
}

class _DecoyShellState extends ConsumerState<DecoyShell> {
  int _tab = 0;

  static const _titles = ['PrivateSandbox', 'Biblioteca', 'Libreta', 'Actividad', 'Ajustes'];

  void _lock() => ref.read(authControllerProvider.notifier).lock();

  Widget _body() {
    switch (_tab) {
      case 0:
        return const EmptyState(
          icon: Icons.lock_outline,
          title: 'Tu bóveda está vacía',
          subtitle: 'Importa fotos, videos, audio, PDF o cualquier archivo para guardarlo cifrado.',
        );
      case 1:
        return const EmptyState(
          icon: Icons.folder_open_outlined,
          title: 'Sin archivos',
          subtitle: 'Todavía no hay archivos aquí.',
        );
      case 2:
        return const EmptyState(
          icon: Icons.menu_book_outlined,
          title: 'Tu libreta está vacía',
          subtitle: 'Escribe notas privadas: se guardan cifradas dentro de la bóveda.',
        );
      case 3:
        return const EmptyState(
          icon: Icons.history,
          title: 'Sin actividad',
          subtitle: 'Aquí aparecerá lo que hagas en la bóveda.',
        );
      default:
        return ListView(
          children: [
            ListTile(
              leading: const Icon(Icons.lock_outline),
              title: const Text('Bloquear ahora'),
              onTap: _lock,
            ),
          ],
        );
    }
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      appBar: AppBar(
        title: Text(_titles[_tab]),
        actions: [IconButton(icon: const Icon(Icons.lock_outline), onPressed: _lock)],
      ),
      body: _body(),
      bottomNavigationBar: NavigationBar(
        selectedIndex: _tab,
        onDestinationSelected: (index) => setState(() => _tab = index),
        destinations: const [
          NavigationDestination(icon: Icon(Icons.home_outlined), selectedIcon: Icon(Icons.home), label: 'Inicio'),
          NavigationDestination(icon: Icon(Icons.folder_outlined), selectedIcon: Icon(Icons.folder), label: 'Biblioteca'),
          NavigationDestination(icon: Icon(Icons.menu_book_outlined), selectedIcon: Icon(Icons.menu_book), label: 'Libreta'),
          NavigationDestination(icon: Icon(Icons.history_outlined), selectedIcon: Icon(Icons.history), label: 'Actividad'),
          NavigationDestination(icon: Icon(Icons.settings_outlined), selectedIcon: Icon(Icons.settings), label: 'Ajustes'),
        ],
      ),
    );
  }
}
