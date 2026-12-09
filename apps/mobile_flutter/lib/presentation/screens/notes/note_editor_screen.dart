import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:intl/intl.dart';
import 'package:uuid/uuid.dart';

import '../../../application/providers.dart';
import '../../../domain/entities/vault_note.dart';
import '../../../domain/repositories/vault_note_repository.dart';
import 'note_palette.dart';
import 'notes_screen.dart';

/// Writes/edits one note. Saves automatically (debounced while typing, and
/// again when leaving), so there's no "save" button to forget. A note left
/// completely empty is discarded.
class NoteEditorScreen extends ConsumerStatefulWidget {
  /// Null to start a new note.
  final VaultNote? note;

  const NoteEditorScreen({super.key, this.note});

  @override
  ConsumerState<NoteEditorScreen> createState() => _NoteEditorScreenState();
}

class _NoteEditorScreenState extends ConsumerState<NoteEditorScreen> {
  static const _autosaveDelay = Duration(milliseconds: 800);

  late final VaultNoteRepository _repository;
  late final TextEditingController _title;
  late final TextEditingController _body;
  late VaultNote _note;

  /// Whether a row for this note exists in the database.
  late bool _persisted;
  bool _dirty = false;
  bool _deleted = false;
  bool _disposing = false;
  Timer? _autosave;

  /// Serialises writes so an older autosave can never land after a newer one.
  Future<void> _writes = Future.value();

  @override
  void initState() {
    super.initState();
    _repository = ref.read(vaultNoteRepositoryProvider);
    final now = DateTime.now();
    _note = widget.note ??
        VaultNote(id: const Uuid().v4(), title: '', body: '', createdAt: now, updatedAt: now);
    _persisted = widget.note != null;
    _title = TextEditingController(text: _note.title)..addListener(_onEdited);
    _body = TextEditingController(text: _note.body)..addListener(_onEdited);
  }

  @override
  void dispose() {
    _disposing = true;
    _autosave?.cancel();
    // Leaving via system back, the app locking, etc.: flush whatever is
    // pending. The repository was captured in initState, so this doesn't
    // depend on the (already disposed) widget ref.
    _flush();
    _title.dispose();
    _body.dispose();
    super.dispose();
  }

  void _onEdited() {
    if (_title.text == _note.title && _body.text == _note.body) return;
    _dirty = true;
    _autosave?.cancel();
    _autosave = Timer(_autosaveDelay, _flush);
  }

  void _flush() {
    if (_deleted) return;
    final current = _note.copyWith(title: _title.text, body: _body.text);
    if (current.isEmpty) {
      if (_persisted) {
        _persisted = false;
        _enqueue(() => _repository.delete(current.id));
      }
      return;
    }
    if (!_dirty) return;
    _dirty = false;
    _note = current.copyWith(updatedAt: DateTime.now());
    final toSave = _note;
    _persisted = true;
    _enqueue(() => _repository.save(toSave));
    if (mounted && !_disposing) setState(() {});
  }

  void _enqueue(Future<void> Function() write) {
    _writes = _writes.then((_) => write()).catchError((Object _) {
      // Surface nothing from dispose-time writes; while visible, the next
      // edit retries with the full current content anyway.
    });
  }

  void _togglePinned() {
    setState(() {
      _note = _note.copyWith(isPinned: !_note.isPinned);
      _dirty = true;
    });
    _flush();
  }

  Future<void> _pickColor() async {
    final chosen = await showModalBottomSheet<int>(
      context: context,
      builder: (context) => SafeArea(
        child: Padding(
          padding: const EdgeInsets.fromLTRB(16, 16, 16, 24),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text('Color de la nota', style: Theme.of(context).textTheme.titleMedium),
              const SizedBox(height: 16),
              Wrap(
                spacing: 12,
                runSpacing: 12,
                children: [
                  for (var i = 0; i < notePaletteColors.length; i++)
                    _ColorDot(
                      color: noteBackground(context, i),
                      accent: notePaletteColors[i],
                      selected: i == _note.colorIndex,
                      onTap: () => Navigator.of(context).pop(i),
                    ),
                ],
              ),
            ],
          ),
        ),
      ),
    );
    if (chosen == null || chosen == _note.colorIndex) return;
    setState(() {
      _note = _note.copyWith(colorIndex: chosen);
      _dirty = true;
    });
    _flush();
  }

  Future<void> _delete() async {
    if (!await confirmDeleteNote(context)) return;
    _autosave?.cancel();
    _deleted = true;
    if (_persisted) _enqueue(() => _repository.delete(_note.id));
    if (mounted) Navigator.of(context).pop();
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final background = noteBackground(context, _note.colorIndex);
    final edited = DateFormat('d MMM y, HH:mm', 'es').format(_note.updatedAt);
    return Scaffold(
      backgroundColor: background,
      appBar: AppBar(
        backgroundColor: background,
        actions: [
          IconButton(
            tooltip: _note.isPinned ? 'Desfijar' : 'Fijar arriba',
            icon: Icon(_note.isPinned ? Icons.push_pin : Icons.push_pin_outlined),
            onPressed: _togglePinned,
          ),
          IconButton(
            tooltip: 'Color',
            icon: const Icon(Icons.palette_outlined),
            onPressed: _pickColor,
          ),
          IconButton(
            tooltip: 'Eliminar',
            icon: const Icon(Icons.delete_outline),
            onPressed: _delete,
          ),
        ],
      ),
      body: SafeArea(
        top: false,
        child: Column(
          children: [
            Padding(
              padding: const EdgeInsets.fromLTRB(20, 4, 20, 0),
              child: TextField(
                controller: _title,
                textCapitalization: TextCapitalization.sentences,
                textInputAction: TextInputAction.next,
                maxLines: null,
                style: theme.textTheme.headlineSmall?.copyWith(fontWeight: FontWeight.w600),
                decoration: const InputDecoration(
                  hintText: 'Título',
                  border: InputBorder.none,
                ),
              ),
            ),
            Expanded(
              child: Padding(
                padding: const EdgeInsets.symmetric(horizontal: 20),
                child: TextField(
                  controller: _body,
                  autofocus: widget.note == null,
                  textCapitalization: TextCapitalization.sentences,
                  keyboardType: TextInputType.multiline,
                  maxLines: null,
                  expands: true,
                  textAlignVertical: TextAlignVertical.top,
                  style: theme.textTheme.bodyLarge?.copyWith(height: 1.45),
                  decoration: const InputDecoration(
                    hintText: 'Escribe tu nota…',
                    border: InputBorder.none,
                  ),
                ),
              ),
            ),
            Padding(
              padding: const EdgeInsets.fromLTRB(20, 6, 20, 10),
              child: Row(
                children: [
                  Icon(Icons.lock_outline, size: 14, color: theme.colorScheme.outline),
                  const SizedBox(width: 6),
                  Expanded(
                    child: Text(
                      _persisted ? 'Cifrada · Editada $edited' : 'Se guarda cifrada automáticamente',
                      style: theme.textTheme.labelSmall?.copyWith(color: theme.colorScheme.outline),
                    ),
                  ),
                ],
              ),
            ),
          ],
        ),
      ),
    );
  }
}

class _ColorDot extends StatelessWidget {
  const _ColorDot({
    required this.color,
    required this.accent,
    required this.selected,
    required this.onTap,
  });

  final Color color;
  final Color? accent;
  final bool selected;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    return InkResponse(
      onTap: onTap,
      radius: 28,
      child: AnimatedContainer(
        duration: const Duration(milliseconds: 150),
        width: 44,
        height: 44,
        decoration: BoxDecoration(
          color: color,
          shape: BoxShape.circle,
          border: Border.all(
            color: selected ? scheme.primary : (accent ?? scheme.outline).withValues(alpha: 0.6),
            width: selected ? 3 : 1.5,
          ),
        ),
        child: accent == null
            ? Icon(Icons.format_color_reset_outlined, size: 18, color: scheme.outline)
            : (selected ? Icon(Icons.check, size: 20, color: scheme.onSurface) : null),
      ),
    );
  }
}
