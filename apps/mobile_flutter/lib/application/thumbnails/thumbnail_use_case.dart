import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:cryptography/cryptography.dart';
import 'package:path/path.dart' as p;

import '../../domain/entities/file_category.dart';
import '../../infrastructure/encryption/key_manager.dart';
import '../../infrastructure/encryption/stream_cipher.dart';
import '../../infrastructure/platform/original_location_channel.dart';
import '../../infrastructure/storage/vault_paths.dart';
import '../../infrastructure/thumbnails/thumbnail_generator.dart';
import '../../shared/utils/random_bytes.dart';

class GeneratedThumbnail {
  final String fileName;
  final String noncePrefixBase64;

  const GeneratedThumbnail({
    required this.fileName,
    required this.noncePrefixBase64,
  });
}

/// Bridges raw JPEG preview bytes — [ThumbnailGenerator] for images,
/// [OriginalLocationChannel.generateVideoThumbnail] (native
/// `MediaMetadataRetriever`) for videos — with the vault's streaming cipher,
/// so thumbnails are stored encrypted like everything else — never in a
/// public/plaintext location.
class ThumbnailUseCase {
  final KeyManager _keyManager;
  final OriginalLocationChannel _originalLocationChannel;

  ThumbnailUseCase(this._keyManager, this._originalLocationChannel);

  /// Best-effort: returns null if the category has no thumbnail support or
  /// generation fails for any reason. Never throws — a missing thumbnail
  /// just means the UI falls back to a category icon.
  Future<GeneratedThumbnail?> generateAndStore({
    required File sourceFile,
    required FileCategory category,
    required String id,
    required SecretKey masterKey,
    required Uint8List fileSalt,
  }) async {
    final bytes = switch (category) {
      FileCategory.image => await ThumbnailGenerator.generate(
        source: sourceFile,
        category: category,
      ),
      FileCategory.video =>
        await _originalLocationChannel.generateVideoThumbnail(sourceFile.path),
      _ => null,
    };
    if (category == FileCategory.video) {
      // Best effort and independent of the static thumbnail: a video whose
      // frames can't be sampled still gets its single cover frame.
      await generateVideoPreview(
        sourcePath: sourceFile.path,
        fileId: id,
        masterKey: masterKey,
        fileSalt: fileSalt,
      );
    }
    if (bytes == null) return null;

    final tempDir = await VaultPaths.tempPlaybackDir();
    final tempPlain = File(p.join(tempDir.path, '$id.thumb.tmp'));
    File? encryptedOutput;
    try {
      await tempPlain.writeAsBytes(bytes);

      final thumbKey = await _keyManager.deriveThumbnailKey(
        masterKey,
        fileSalt,
      );
      final noncePrefix = randomBytes(8);
      final blobsDir = await VaultPaths.vaultBlobsDir();
      final fileName = '$id.thumb.bin';
      final outputFile = File(p.join(blobsDir.path, fileName));
      encryptedOutput = outputFile;

      await StreamCipher.encryptFile(
        input: tempPlain,
        output: outputFile,
        fileKey: thumbKey,
        noncePrefix: noncePrefix,
      );

      return GeneratedThumbnail(
        fileName: fileName,
        noncePrefixBase64: base64Encode(noncePrefix),
      );
    } catch (_) {
      if (encryptedOutput != null && await encryptedOutput.exists()) {
        try {
          await encryptedOutput.delete();
        } on FileSystemException {
          // Recovery's canonical-thumbnail scan retries this cleanup.
        }
      }
      return null;
    } finally {
      if (await tempPlain.exists()) {
        await tempPlain.delete();
      }
    }
  }

  Future<Uint8List?> loadDecrypted({
    required String fileSaltBase64,
    required String thumbnailFileName,
    required String thumbnailNoncePrefixBase64,
  }) async {
    try {
      final blobsDir = await VaultPaths.vaultBlobsDir();
      final thumbFile = File(p.join(blobsDir.path, thumbnailFileName));
      if (!await thumbFile.exists()) return null;

      final masterKey = await _keyManager.getOrCreateMasterKey();
      final thumbKey = await _keyManager.deriveThumbnailKey(
        masterKey,
        base64Decode(fileSaltBase64),
      );
      // Thumbnails are always well under one chunk (1 MiB), so the plain
      // size is just the encrypted length minus the single 16-byte MAC.
      final plainSize = await thumbFile.length() - 16;
      if (plainSize <= 0) return null;

      final bytes = BytesBuilder(copy: false);
      await for (final chunk in StreamCipher.decryptStream(
        input: thumbFile,
        fileKey: thumbKey,
        noncePrefix: base64Decode(thumbnailNoncePrefixBase64),
        plainFileSize: plainSize,
      )) {
        bytes.add(chunk);
      }
      return bytes.toBytes();
    } catch (_) {
      return null;
    }
  }

  // --- Animated video previews -------------------------------------------
  //
  // Stored as one AES-GCM sealed file per video under `vault_previews/`:
  // nonce(12) || ciphertext || mac(16), with the file id as associated data
  // so a preview can't be swapped onto another file. The plaintext packs the
  // frames as: u8 count, then per frame a u32 big-endian length + JPEG bytes.
  // It is a cache — never referenced by SQLite or backups, so any failure
  // just means the tile shows its static thumbnail.

  static const _previewFrameCount = 6;
  static final _previewCipher = AesGcm.with256bits();
  static final _previewHkdf = Hkdf(hmac: Hmac.sha256(), outputLength: 32);

  Future<SecretKey> _derivePreviewKey(SecretKey masterKey, List<int> fileSalt) {
    return _previewHkdf.deriveKey(
      secretKey: masterKey,
      nonce: fileSalt,
      info: utf8.encode('private-sandbox-vault-video-preview-key-v1'),
    );
  }

  static bool _isSafeId(String id) => RegExp(r'^[A-Za-z0-9-]{8,64}$').hasMatch(id);

  Future<File?> _previewFile(String fileId) async {
    if (!_isSafeId(fileId)) return null;
    final dir = await VaultPaths.videoPreviewsDir();
    return File(p.join(dir.path, '$fileId.preview.bin'));
  }

  /// Samples frames from the plaintext video at [sourcePath] and stores them
  /// encrypted. Returns whether a preview was written. Never throws.
  Future<bool> generateVideoPreview({
    required String sourcePath,
    required String fileId,
    required SecretKey masterKey,
    required List<int> fileSalt,
  }) async {
    File? target;
    File? pending;
    try {
      target = await _previewFile(fileId);
      if (target == null) return false;
      final frames = await _originalLocationChannel.generateVideoPreviewFrames(
        sourcePath,
        count: _previewFrameCount,
      );
      if (frames.length < 2) return false;

      final packed = BytesBuilder(copy: false)..addByte(frames.length);
      for (final frame in frames) {
        final length = ByteData(4)..setUint32(0, frame.length);
        packed
          ..add(length.buffer.asUint8List())
          ..add(frame);
      }
      final key = await _derivePreviewKey(masterKey, fileSalt);
      final box = await _previewCipher.encrypt(
        packed.toBytes(),
        secretKey: key,
        nonce: randomBytes(12),
        aad: utf8.encode(fileId),
      );
      pending = File('${target.path}.tmp');
      await pending.writeAsBytes(box.concatenation(), flush: true);
      await pending.rename(target.path);
      return true;
    } catch (_) {
      try {
        if (pending != null && await pending.exists()) await pending.delete();
      } on FileSystemException {
        // A stray .tmp is harmless; it's overwritten on the next attempt.
      }
      return false;
    }
  }

  /// Generates the preview for an already-imported video from a decrypted
  /// temp copy (e.g. while it's open in the player), unless one exists.
  Future<bool> ensureVideoPreview({
    required String fileId,
    required String fileSaltBase64,
    required String plaintextPath,
  }) async {
    try {
      final target = await _previewFile(fileId);
      if (target == null || await target.exists()) return false;
      final masterKey = await _keyManager.getOrCreateMasterKey();
      return generateVideoPreview(
        sourcePath: plaintextPath,
        fileId: fileId,
        masterKey: masterKey,
        fileSalt: base64Decode(fileSaltBase64),
      );
    } catch (_) {
      return false;
    }
  }

  /// Decrypted preview frames, or null when there is no (valid) preview.
  Future<List<Uint8List>?> loadVideoPreview({
    required String fileId,
    required String fileSaltBase64,
  }) async {
    try {
      final file = await _previewFile(fileId);
      if (file == null || !await file.exists()) return null;
      final sealed = await file.readAsBytes();
      if (sealed.length < 12 + 16 + 1) return null;
      final masterKey = await _keyManager.getOrCreateMasterKey();
      final key = await _derivePreviewKey(masterKey, base64Decode(fileSaltBase64));
      final plain = await _previewCipher.decrypt(
        SecretBox.fromConcatenation(sealed, nonceLength: 12, macLength: 16),
        secretKey: key,
        aad: utf8.encode(fileId),
      );
      final data = ByteData.sublistView(Uint8List.fromList(plain));
      final count = data.getUint8(0);
      var offset = 1;
      final frames = <Uint8List>[];
      for (var i = 0; i < count; i++) {
        if (offset + 4 > data.lengthInBytes) return null;
        final length = data.getUint32(offset);
        offset += 4;
        if (offset + length > data.lengthInBytes) return null;
        frames.add(Uint8List.sublistView(data, offset, offset + length));
        offset += length;
      }
      return frames.length < 2 ? null : frames;
    } catch (_) {
      // Wrong key after a vault restore, truncated cache file, etc.
      return null;
    }
  }
}
