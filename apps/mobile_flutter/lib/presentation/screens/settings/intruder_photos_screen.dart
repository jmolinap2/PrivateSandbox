import 'dart:typed_data';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:intl/intl.dart';

import '../../../application/privacy/intruder_photo_service.dart';
import '../../../application/providers.dart';
import '../../widgets/empty_state.dart';

/// Photos taken after wrong PIN attempts.
class IntruderPhotosScreen extends ConsumerStatefulWidget {
  const IntruderPhotosScreen({super.key});

  @override
  ConsumerState<IntruderPhotosScreen> createState() => _IntruderPhotosScreenState();
}

class _IntruderPhotosScreenState extends ConsumerState<IntruderPhotosScreen> {
  late final IntruderPhotoService _service;
  List<IntruderPhoto>? _photos;

  @override
  void initState() {
    super.initState();
    _service = ref.read(intruderPhotoServiceProvider);
    _reload();
  }

  Future<void> _reload() async {
    final photos = await _service.list();
    if (mounted) setState(() => _photos = photos);
  }

  Future<void> _deleteAll() async {
    await _service.deleteAll();
    await _reload();
  }

  @override
  Widget build(BuildContext context) {
    final photos = _photos;
    return Scaffold(
      appBar: AppBar(
        title: const Text('Fotos de intrusos'),
        actions: [
          if (photos != null && photos.isNotEmpty)
            IconButton(
              tooltip: 'Borrar todas',
              icon: const Icon(Icons.delete_sweep_outlined),
              onPressed: _deleteAll,
            ),
        ],
      ),
      body: photos == null
          ? const Center(child: CircularProgressIndicator())
          : photos.isEmpty
          ? const EmptyState(
              icon: Icons.no_photography_outlined,
              title: 'Sin fotos',
              subtitle: 'Aparecerán aquí si alguien falla tu PIN dos veces seguidas.',
            )
          : ListView.builder(
              padding: const EdgeInsets.all(12),
              itemCount: photos.length,
              itemBuilder: (context, index) => _PhotoCard(
                key: ValueKey(photos[index].file.path),
                photo: photos[index],
                service: _service,
                onDelete: () async {
                  await _service.delete(photos[index]);
                  await _reload();
                },
              ),
            ),
    );
  }
}

class _PhotoCard extends StatefulWidget {
  const _PhotoCard({
    required this.photo,
    required this.service,
    required this.onDelete,
    super.key,
  });

  final IntruderPhoto photo;
  final IntruderPhotoService service;
  final VoidCallback onDelete;

  @override
  State<_PhotoCard> createState() => _PhotoCardState();
}

class _PhotoCardState extends State<_PhotoCard> {
  late final Future<Uint8List?> _bytes = widget.service.load(widget.photo);

  @override
  Widget build(BuildContext context) {
    return Card(
      clipBehavior: Clip.antiAlias,
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          FutureBuilder<Uint8List?>(
            future: _bytes,
            builder: (context, snapshot) {
              final bytes = snapshot.data;
              if (bytes != null) {
                return Image.memory(bytes, height: 320, fit: BoxFit.contain);
              }
              return SizedBox(
                height: 120,
                child: Center(
                  child: snapshot.connectionState == ConnectionState.done
                      ? const Text('No se pudo abrir la foto')
                      : const CircularProgressIndicator(),
                ),
              );
            },
          ),
          ListTile(
            title: Text(DateFormat('d MMM y, HH:mm', 'es').format(widget.photo.takenAt)),
            trailing: IconButton(
              tooltip: 'Borrar',
              icon: const Icon(Icons.delete_outline),
              onPressed: widget.onDelete,
            ),
          ),
        ],
      ),
    );
  }
}
