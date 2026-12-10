import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../../application/providers.dart';
import '../../../infrastructure/platform/isolated_space_channel.dart';
import '../../widgets/empty_state.dart';
import '../../widgets/vault_thumbnail.dart';
import 'app_icon.dart';
import 'app_picker_screen.dart';

/// "Apps aisladas": second copies of installed apps, living in a separate
/// Android profile with their own accounts and data.
class IsolatedAppsScreen extends ConsumerStatefulWidget {
  const IsolatedAppsScreen({super.key});

  @override
  ConsumerState<IsolatedAppsScreen> createState() => _IsolatedAppsScreenState();
}

class _IsolatedAppsScreenState extends ConsumerState<IsolatedAppsScreen>
    with WidgetsBindingObserver {
  late final IsolatedSpaceChannel _channel;
  IsolatedSpaceStatus? _status;
  List<IsolatedApp> _clones = const [];
  String? _loadError;
  bool _busy = false;

  @override
  void initState() {
    super.initState();
    _channel = ref.read(isolatedSpaceChannelProvider);
    WidgetsBinding.instance.addObserver(this);
    _refresh();
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    super.dispose();
  }

  // Installing, uninstalling and creating the space all happen in system
  // screens, so re-read the state whenever we come back.
  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state == AppLifecycleState.resumed) _refresh();
  }

  Future<void> _refresh() async {
    try {
      final status = await _channel.status();
      final clones = status.hasSpace
          ? await _channel.listClones()
          : const <IsolatedApp>[];
      if (!mounted) return;
      setState(() {
        _status = status;
        _clones = clones;
        _loadError = null;
      });
    } on IsolatedSpaceException catch (e) {
      if (mounted) setState(() => _loadError = e.message);
    }
  }

  /// Runs one operation with a progress bar, reporting failures. A `false`
  /// result means the user cancelled, which needs no message.
  Future<void> _run(Future<bool> Function() action, {String? success}) async {
    if (_busy) return;
    setState(() => _busy = true);
    String? message;
    try {
      if (await action()) message = success;
    } on IsolatedSpaceException catch (e) {
      message = 'No se pudo completar: ${e.message}';
    }
    if (!mounted) return;
    setState(() => _busy = false);
    if (message != null) {
      ScaffoldMessenger.of(context)
          .showSnackBar(SnackBar(content: Text(message)));
    }
    await _refresh();
  }

  Future<void> _importApp() async {
    final source = await showModalBottomSheet<_ImportSource>(
      context: context,
      builder: (context) => SafeArea(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            ListTile(
              leading: const Icon(Icons.apps),
              title: const Text('Desde mis apps instaladas'),
              subtitle: const Text('Crea un clon de una app que ya tienes'),
              onTap: () => Navigator.of(context).pop(_ImportSource.installed),
            ),
            ListTile(
              leading: const Icon(Icons.android),
              title: const Text('Desde un archivo APK'),
              subtitle: const Text('Se instala solo dentro del espacio aislado'),
              onTap: () => Navigator.of(context).pop(_ImportSource.apk),
            ),
          ],
        ),
      ),
    );
    if (source == null || !mounted) return;

    switch (source) {
      case _ImportSource.installed:
        final app = await Navigator.of(context).push<IsolatedApp>(
          MaterialPageRoute(
            builder: (_) => AppPickerScreen(
              alreadyCloned: {for (final c in _clones) c.packageName},
            ),
          ),
        );
        if (app == null || !mounted) return;
        await _run(
          () => _channel.cloneApp(app.packageName),
          success: '${app.label} ya está en el espacio aislado.',
        );
      case _ImportSource.apk:
        await _run(
          _channel.importApk,
          success: 'Aplicación instalada en el espacio aislado.',
        );
    }
  }

  Future<void> _open(IsolatedApp app) =>
      _run(() => _channel.launchClone(app.packageName));

  bool get _hiddenMode => _status?.hiddenMode ?? true;

  Future<void> _showActions(IsolatedApp app) async {
    final action = await showModalBottomSheet<_CloneAction>(
      context: context,
      builder: (context) => SafeArea(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            ListTile(
              leading: AppIcon(app: app, size: 36),
              title: Text(app.label),
              subtitle: Text(
                app.frozen && !_hiddenMode ? 'Congelada' : 'Clon aislado',
              ),
            ),
            const Divider(height: 1),
            ListTile(
              leading: const Icon(Icons.open_in_new),
              title: const Text('Abrir'),
              onTap: () => Navigator.of(context).pop(_CloneAction.open),
            ),
            // In hidden mode every clone is already frozen when not in use.
            if (!_hiddenMode)
              ListTile(
                leading: Icon(
                  app.frozen ? Icons.wb_sunny_outlined : Icons.ac_unit,
                ),
                title: Text(app.frozen ? 'Descongelar' : 'Congelar'),
                subtitle: Text(
                  app.frozen
                      ? 'Vuelve a aparecer y recibir notificaciones'
                      : 'La oculta y detiene hasta que la descongeles',
                ),
                onTap: () => Navigator.of(context).pop(_CloneAction.freeze),
              ),
            ListTile(
              leading: Icon(
                Icons.delete_outline,
                color: Theme.of(context).colorScheme.error,
              ),
              title: const Text('Quitar clon'),
              subtitle: const Text('Tu app normal no se toca'),
              onTap: () => Navigator.of(context).pop(_CloneAction.remove),
            ),
          ],
        ),
      ),
    );
    if (action == null || !mounted) return;
    switch (action) {
      case _CloneAction.open:
        await _open(app);
      case _CloneAction.freeze:
        await _run(() => _channel.setFrozen([app.packageName], !app.frozen));
      case _CloneAction.remove:
        // Android shows its own uninstall confirmation.
        await _run(() => _channel.removeClone(app.packageName));
    }
  }

  @override
  Widget build(BuildContext context) {
    final status = _status;
    final active = [
      for (final c in _clones)
        if (!c.frozen) c.packageName,
    ];
    return Scaffold(
      appBar: AppBar(
        title: const Text('Apps aisladas'),
        actions: [
          if (!_hiddenMode && active.isNotEmpty)
            IconButton(
              tooltip: 'Congelar todas',
              icon: const Icon(Icons.ac_unit),
              onPressed: _busy
                  ? null
                  : () => _run(
                      () => _channel.setFrozen(active, true),
                      success: 'Todas las apps aisladas quedaron congeladas.',
                    ),
            ),
        ],
        bottom: _busy
            ? const PreferredSize(
                preferredSize: Size.fromHeight(3),
                child: LinearProgressIndicator(minHeight: 3),
              )
            : null,
      ),
      body: _buildBody(status),
      floatingActionButton: status?.hasSpace == true
          ? FloatingActionButton.extended(
              onPressed: _busy ? null : _importApp,
              icon: const Icon(Icons.add),
              label: const Text('Importar aplicación'),
            )
          : null,
    );
  }

  Widget _buildBody(IsolatedSpaceStatus? status) {
    if (_loadError != null) {
      return Center(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            EmptyState(
              icon: Icons.error_outline,
              title: 'No se pudo leer el espacio aislado',
              subtitle: _loadError!,
            ),
            OutlinedButton(onPressed: _refresh, child: const Text('Reintentar')),
          ],
        ),
      );
    }
    if (status == null) {
      return const Center(child: CircularProgressIndicator());
    }
    if (!status.supported) {
      return const EmptyState(
        icon: Icons.block,
        title: 'No disponible en este teléfono',
        subtitle: 'Se necesita Android 9 o superior con soporte para perfiles de trabajo.',
      );
    }
    if (!status.hasSpace) {
      return _SetupView(
        canCreate: status.canCreate,
        busy: _busy,
        onCreate: () => _run(_channel.createSpace),
      );
    }
    return Column(
      children: [
        SwitchListTile(
          secondary: const Icon(Icons.visibility_off_outlined),
          title: const Text('Modo oculto'),
          subtitle: Text(
            status.hiddenMode
                ? 'Las apps solo aparecen al abrirlas desde aquí. Ocultas no envían notificaciones.'
                : 'Las apps se ven en el teléfono, también fuera de PrivateSandbox.',
          ),
          value: status.hiddenMode,
          onChanged: _busy
              ? null
              : (value) => _run(() => _channel.setHiddenMode(value)),
        ),
        const Divider(height: 1),
        Expanded(child: _buildClones(status.hiddenMode)),
      ],
    );
  }

  Widget _buildClones(bool hiddenMode) {
    if (_clones.isEmpty) {
      return const EmptyState(
        icon: Icons.apps_outlined,
        title: 'Todavía no hay apps aisladas',
        subtitle:
            'Toca "Importar aplicación" para tener, por ejemplo, un segundo WhatsApp con otra cuenta.',
      );
    }
    return CustomScrollView(
      slivers: [
        SliverPadding(
          padding: const EdgeInsets.all(12),
          sliver: SliverGrid.builder(
            gridDelegate: const SliverGridDelegateWithMaxCrossAxisExtent(
              maxCrossAxisExtent: 110,
              mainAxisSpacing: 12,
              crossAxisSpacing: 8,
              childAspectRatio: 0.82,
            ),
            itemCount: _clones.length,
            itemBuilder: (context, index) {
              final app = _clones[index];
              return AnimatedTileEntrance(
                index: index,
                child: _CloneTile(
                  app: app,
                  showFrozen: !hiddenMode && app.frozen,
                  onTap: () => _open(app),
                  onLongPress: () => _showActions(app),
                ),
              );
            },
          ),
        ),
        SliverToBoxAdapter(
          child: Padding(
            padding: const EdgeInsets.fromLTRB(24, 8, 24, 96),
            child: Text(
              hiddenMode
                  ? 'Mantén presionada una app para quitarla.'
                  : 'Mantén presionada una app para congelarla o quitarla.',
              textAlign: TextAlign.center,
              style: Theme.of(context).textTheme.bodySmall?.copyWith(
                color: Theme.of(context).colorScheme.outline,
              ),
            ),
          ),
        ),
      ],
    );
  }
}

enum _ImportSource { installed, apk }

enum _CloneAction { open, freeze, remove }

class _CloneTile extends StatelessWidget {
  const _CloneTile({
    required this.app,
    required this.showFrozen,
    required this.onTap,
    required this.onLongPress,
  });

  final IsolatedApp app;
  final bool showFrozen;
  final VoidCallback onTap;
  final VoidCallback onLongPress;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    return InkWell(
      borderRadius: BorderRadius.circular(16),
      onTap: onTap,
      onLongPress: onLongPress,
      child: Padding(
        padding: const EdgeInsets.symmetric(vertical: 8, horizontal: 4),
        child: Column(
          children: [
            Stack(
              clipBehavior: Clip.none,
              children: [
                Opacity(
                  opacity: showFrozen ? 0.4 : 1,
                  child: AppIcon(app: app, size: 56),
                ),
                if (showFrozen)
                  Positioned(
                    right: -4,
                    bottom: -4,
                    child: CircleAvatar(
                      radius: 11,
                      backgroundColor: theme.colorScheme.surface,
                      child: const Icon(
                        Icons.ac_unit,
                        size: 14,
                        color: Color(0xFF60A5FA),
                      ),
                    ),
                  ),
              ],
            ),
            const SizedBox(height: 8),
            Text(
              app.label,
              maxLines: 2,
              overflow: TextOverflow.ellipsis,
              textAlign: TextAlign.center,
              style: theme.textTheme.bodySmall,
            ),
          ],
        ),
      ),
    );
  }
}

/// First-run explanation, shown while the space doesn't exist yet.
class _SetupView extends StatelessWidget {
  const _SetupView({
    required this.canCreate,
    required this.busy,
    required this.onCreate,
  });

  final bool canCreate;
  final bool busy;
  final VoidCallback onCreate;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    return ListView(
      padding: const EdgeInsets.all(24),
      children: [
        Icon(Icons.workspaces_outline, size: 72, color: theme.colorScheme.primary),
        const SizedBox(height: 16),
        Text(
          'Dos cuentas, un solo teléfono',
          textAlign: TextAlign.center,
          style: theme.textTheme.titleLarge,
        ),
        const SizedBox(height: 24),
        const _Point(
          icon: Icons.copy_all_outlined,
          text: 'Clona WhatsApp, Facebook u otra app y usa una cuenta distinta en la copia.',
        ),
        const _Point(
          icon: Icons.shield_outlined,
          text: 'Cada copia tiene sus propios datos. La original no se toca.',
        ),
        const _Point(
          icon: Icons.visibility_off_outlined,
          text: 'Quedan ocultas en el teléfono: solo se abren desde PrivateSandbox.',
        ),
        const _Point(
          icon: Icons.info_outline,
          text:
              'Android lo crea como un "perfil de trabajo", que seguirá figurando en los Ajustes del teléfono.',
        ),
        const SizedBox(height: 24),
        FilledButton.icon(
          onPressed: canCreate && !busy ? onCreate : null,
          icon: const Icon(Icons.add),
          label: const Text('Crear espacio aislado'),
        ),
        if (!canCreate) ...[
          const SizedBox(height: 12),
          Text(
            'Android no permite crearlo ahora. Suele pasar si el teléfono ya tiene '
            'un perfil de trabajo (de una empresa u otra app como Shelter o Island).',
            textAlign: TextAlign.center,
            style: theme.textTheme.bodySmall?.copyWith(color: theme.colorScheme.error),
          ),
        ],
      ],
    );
  }
}

class _Point extends StatelessWidget {
  const _Point({required this.icon, required this.text});

  final IconData icon;
  final String text;

  @override
  Widget build(BuildContext context) {
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 8),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Icon(icon, size: 22, color: Theme.of(context).colorScheme.primary),
          const SizedBox(width: 14),
          Expanded(child: Text(text)),
        ],
      ),
    );
  }
}
