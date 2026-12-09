import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:intl/intl.dart';

import '../../../application/providers.dart';
import '../../../domain/entities/vault_note.dart';
import '../../widgets/empty_state.dart';
import '../../widgets/vault_thumbnail.dart';
import 'note_editor_screen.dart';
import 'note_palette.dart';

/// "Libreta": private notes stored encrypted inside the vault.
class NotesScreen extends ConsumerStatefulWidget {
  const NotesScreen({super.key});

  @override
  ConsumerState<NotesScreen> createState() => _NotesScreenState();
}

class _NotesScreenState extends ConsumerState<NotesScreen> {
  final _searchController = TextEditingController();
  String _query = '';

  @override
  void dispose() {
    _searchController.dispose();
    super.dispose();
  }

  void _open(VaultNote? note) {
    Navigator.of(context).push(
      MaterialPageRoute(builder: (_) => NoteEditorScreen(note: note)),
    );
  }

  bool _matches(VaultNote note) {
    if (_query.isEmpty) return true;
    final q = _query.toLowerCase();
    return note.title.toLowerCase().contains(q) || note.body.toLowerCase().contains(q);
  }

  Future<void> _showActions(VaultNote note) async {
    final repository = ref.read(vaultNoteRepositoryProvider);
    final action = await showModalBottomSheet<String>(
      context: context,
      builder: (context) => SafeArea(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            if (note.isReadable)
              ListTile(
                leading: Icon(note.isPinned ? Icons.push_pin_outlined : Icons.push_pin),
                title: Text(note.isPinned ? 'Desfijar' : 'Fijar arriba'),
                onTap: () => Navigator.of(context).pop('pin'),
              ),
            ListTile(
              leading: Icon(Icons.delete_outline, color: Theme.of(context).colorScheme.error),
              title: const Text('Eliminar nota'),
              onTap: () => Navigator.of(context).pop('delete'),
            ),
          ],
        ),
      ),
    );
    if (!mounted) return;
    switch (action) {
      case 'pin':
        await repository.setPinned(note.id, !note.isPinned);
      case 'delete':
        if (await confirmDeleteNote(context)) await repository.delete(note.id);
    }
  }

  @override
  Widget build(BuildContext context) {
    final notesAsync = ref.watch(vaultNotesStreamProvider);
    return Scaffold(
      appBar: AppBar(title: const Text('Libreta')),
      body: Column(
        children: [
          Padding(
            padding: const EdgeInsets.fromLTRB(16, 8, 16, 8),
            child: TextField(
              controller: _searchController,
              decoration: InputDecoration(
                hintText: 'Buscar en tus notas…',
                prefixIcon: const Icon(Icons.search),
                isDense: true,
                border: const OutlineInputBorder(),
                suffixIcon: _query.isEmpty
                    ? null
                    : IconButton(
                        tooltip: 'Limpiar',
                        icon: const Icon(Icons.close),
                        onPressed: () {
                          _searchController.clear();
                          setState(() => _query = '');
                        },
                      ),
              ),
              onChanged: (value) => setState(() => _query = value.trim()),
            ),
          ),
          Expanded(
            child: notesAsync.when(
              loading: () => const Center(child: CircularProgressIndicator()),
              error: (error, _) => Center(child: Text('No se pudieron abrir las notas: $error')),
              data: (notes) {
                if (notes.isEmpty) {
                  return const EmptyState(
                    icon: Icons.menu_book_outlined,
                    title: 'Tu libreta está vacía',
                    subtitle: 'Escribe notas privadas: se guardan cifradas dentro de la bóveda.',
                  );
                }
                final visible = notes.where(_matches).toList();
                if (visible.isEmpty) {
                  return const EmptyState(
                    icon: Icons.search_off,
                    title: 'Sin resultados',
                    subtitle: 'Ninguna nota coincide con la búsqueda.',
                  );
                }
                final pinned = visible.where((n) => n.isPinned).toList();
                final others = visible.where((n) => !n.isPinned).toList();
                return CustomScrollView(
                  slivers: [
                    if (pinned.isNotEmpty) ...[
                      const _SectionHeader('Fijadas'),
                      _NotesGrid(
                        notes: pinned,
                        firstIndex: 0,
                        onTap: _open,
                        onLongPress: _showActions,
                      ),
                    ],
                    if (others.isNotEmpty) ...[
                      if (pinned.isNotEmpty) const _SectionHeader('Otras'),
                      _NotesGrid(
                        notes: others,
                        firstIndex: pinned.length,
                        onTap: _open,
                        onLongPress: _showActions,
                      ),
                    ],
                    const SliverToBoxAdapter(child: SizedBox(height: 96)),
                  ],
                );
              },
            ),
          ),
        ],
      ),
      floatingActionButton: FloatingActionButton.extended(
        heroTag: 'notes-fab',
        onPressed: () => _open(null),
        icon: const Icon(Icons.edit_note),
        label: const Text('Nueva nota'),
      ),
    );
  }
}

Future<bool> confirmDeleteNote(BuildContext context) async {
  final confirmed = await showDialog<bool>(
    context: context,
    builder: (context) => AlertDialog(
      title: const Text('Eliminar nota'),
      content: const Text('La nota se borrará para siempre. Esta acción no se puede deshacer.'),
      actions: [
        TextButton(onPressed: () => Navigator.of(context).pop(false), child: const Text('Cancelar')),
        FilledButton(
          style: FilledButton.styleFrom(backgroundColor: Theme.of(context).colorScheme.error),
          onPressed: () => Navigator.of(context).pop(true),
          child: const Text('Eliminar'),
        ),
      ],
    ),
  );
  return confirmed == true;
}

class _SectionHeader extends StatelessWidget {
  const _SectionHeader(this.label);

  final String label;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    return SliverToBoxAdapter(
      child: Padding(
        padding: const EdgeInsets.fromLTRB(20, 12, 20, 4),
        child: Text(
          label.toUpperCase(),
          style: theme.textTheme.labelMedium?.copyWith(
            color: theme.colorScheme.outline,
            letterSpacing: 1.2,
          ),
        ),
      ),
    );
  }
}

class _NotesGrid extends StatelessWidget {
  const _NotesGrid({
    required this.notes,
    required this.firstIndex,
    required this.onTap,
    required this.onLongPress,
  });

  final List<VaultNote> notes;
  final int firstIndex;
  final ValueChanged<VaultNote> onTap;
  final ValueChanged<VaultNote> onLongPress;

  @override
  Widget build(BuildContext context) {
    return SliverPadding(
      padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 4),
      sliver: SliverGrid.builder(
        gridDelegate: const SliverGridDelegateWithMaxCrossAxisExtent(
          maxCrossAxisExtent: 260,
          mainAxisSpacing: 10,
          crossAxisSpacing: 10,
          childAspectRatio: 0.9,
        ),
        itemCount: notes.length,
        itemBuilder: (context, i) {
          final note = notes[i];
          return AnimatedTileEntrance(
            index: firstIndex + i,
            child: _NoteCard(
              note: note,
              onTap: note.isReadable ? () => onTap(note) : () => onLongPress(note),
              onLongPress: () => onLongPress(note),
            ),
          );
        },
      ),
    );
  }
}

class _NoteCard extends StatelessWidget {
  const _NoteCard({required this.note, required this.onTap, required this.onLongPress});

  final VaultNote note;
  final VoidCallback onTap;
  final VoidCallback onLongPress;

  String _dateLabel(DateTime date) {
    final now = DateTime.now();
    final isToday = date.year == now.year && date.month == now.month && date.day == now.day;
    return isToday ? DateFormat('HH:mm', 'es').format(date) : DateFormat('d MMM y', 'es').format(date);
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final title = note.title.trim();
    final body = note.body.trim();
    return Material(
      color: noteBackground(context, note.colorIndex),
      borderRadius: BorderRadius.circular(16),
      clipBehavior: Clip.antiAlias,
      child: InkWell(
        onTap: onTap,
        onLongPress: onLongPress,
        child: Padding(
          padding: const EdgeInsets.all(14),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Row(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Expanded(
                    child: Text(
                      !note.isReadable
                          ? 'Nota ilegible'
                          : (title.isEmpty ? 'Sin título' : title),
                      maxLines: 2,
                      overflow: TextOverflow.ellipsis,
                      style: theme.textTheme.titleSmall?.copyWith(
                        fontWeight: FontWeight.w600,
                        color: title.isEmpty || !note.isReadable ? theme.colorScheme.outline : null,
                      ),
                    ),
                  ),
                  if (note.isPinned) Icon(Icons.push_pin, size: 16, color: theme.colorScheme.primary),
                ],
              ),
              const SizedBox(height: 6),
              Expanded(
                child: Text(
                  note.isReadable ? body : 'No se pudo descifrar. Mantén presionado para eliminarla.',
                  overflow: TextOverflow.fade,
                  style: theme.textTheme.bodySmall?.copyWith(
                    color: theme.colorScheme.onSurfaceVariant,
                    height: 1.35,
                  ),
                ),
              ),
              const SizedBox(height: 6),
              Row(
                children: [
                  Icon(Icons.lock_outline, size: 12, color: theme.colorScheme.outline),
                  const SizedBox(width: 4),
                  Text(
                    _dateLabel(note.updatedAt),
                    style: theme.textTheme.labelSmall?.copyWith(color: theme.colorScheme.outline),
                  ),
                ],
              ),
            ],
          ),
        ),
      ),
    );
  }
}
