import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../../application/providers.dart';
import '../../../infrastructure/platform/isolated_space_channel.dart';
import '../../widgets/empty_state.dart';
import 'app_icon.dart';

/// Lists the apps installed on the phone; pops with the one to clone.
class AppPickerScreen extends ConsumerStatefulWidget {
  const AppPickerScreen({required this.alreadyCloned, super.key});

  /// Package names that already have a clone.
  final Set<String> alreadyCloned;

  @override
  ConsumerState<AppPickerScreen> createState() => _AppPickerScreenState();
}

class _AppPickerScreenState extends ConsumerState<AppPickerScreen> {
  late final Future<List<IsolatedApp>> _apps;
  String _query = '';

  @override
  void initState() {
    super.initState();
    _apps = ref.read(isolatedSpaceChannelProvider).listPersonalApps();
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      appBar: AppBar(title: const Text('Elige una app')),
      body: SafeArea(
        top: false,
        child: Column(
          children: [
            Padding(
              padding: const EdgeInsets.fromLTRB(16, 8, 16, 8),
              child: TextField(
                decoration: const InputDecoration(
                  hintText: 'Buscar app…',
                  prefixIcon: Icon(Icons.search),
                  isDense: true,
                  border: OutlineInputBorder(),
                ),
                onChanged: (value) =>
                    setState(() => _query = value.trim().toLowerCase()),
              ),
            ),
            Expanded(
              child: FutureBuilder<List<IsolatedApp>>(
                future: _apps,
                builder: (context, snapshot) {
                  if (snapshot.hasError) {
                    return EmptyState(
                      icon: Icons.error_outline,
                      title: 'No se pudieron listar las apps',
                      subtitle: '${snapshot.error}',
                    );
                  }
                  final apps = snapshot.data;
                  if (apps == null) {
                    return const Center(child: CircularProgressIndicator());
                  }
                  final visible = apps
                      .where((a) => a.label.toLowerCase().contains(_query))
                      .toList();
                  if (visible.isEmpty) {
                    return const EmptyState(
                      icon: Icons.search_off,
                      title: 'Sin resultados',
                      subtitle: 'Ninguna app coincide con la búsqueda.',
                    );
                  }
                  return ListView.builder(
                    itemCount: visible.length,
                    itemBuilder: (context, index) {
                      final app = visible[index];
                      final cloned = widget.alreadyCloned.contains(app.packageName);
                      return ListTile(
                        leading: AppIcon(app: app, size: 40),
                        title: Text(app.label),
                        subtitle: cloned ? const Text('Ya está clonada') : null,
                        enabled: !cloned,
                        onTap: () => Navigator.of(context).pop(app),
                      );
                    },
                  );
                },
              ),
            ),
          ],
        ),
      ),
    );
  }
}
