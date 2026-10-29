import 'dart:io';
import 'dart:typed_data';

import 'package:path/path.dart' as p;

/// Durable storage for queued image bytes so they survive app restarts.
abstract interface class PendingUploadFileStore {
  /// Writes [bytes] and returns the stored path.
  Future<String> save(String id, String extension, Uint8List bytes);

  /// Returns null when the file no longer exists.
  Future<Uint8List?> read(String path);

  Future<void> delete(String path);

  Future<void> deleteAll();

  /// Removes files that are not referenced by any queue row.
  Future<void> retainOnly(Set<String> paths);
}

class DiskPendingUploadFileStore implements PendingUploadFileStore {
  DiskPendingUploadFileStore(this._directory);

  final Future<Directory> Function() _directory;

  Future<Directory> _root() async {
    final root = Directory(
      p.join((await _directory()).path, 'pending_uploads'),
    );
    if (!await root.exists()) {
      await root.create(recursive: true);
    }
    return root;
  }

  @override
  Future<String> save(String id, String extension, Uint8List bytes) async {
    final root = await _root();
    final target = File(p.join(root.path, '$id.$extension'));
    final partial = File('${target.path}.part');
    await partial.writeAsBytes(bytes, flush: true);
    await partial.rename(target.path);
    return target.path;
  }

  @override
  Future<Uint8List?> read(String path) async {
    final file = File(path);
    return await file.exists() ? file.readAsBytes() : null;
  }

  @override
  Future<void> delete(String path) async {
    final file = File(path);
    if (await file.exists()) {
      await file.delete();
    }
  }

  @override
  Future<void> deleteAll() async {
    final root = Directory(
      p.join((await _directory()).path, 'pending_uploads'),
    );
    if (await root.exists()) {
      await root.delete(recursive: true);
    }
  }

  @override
  Future<void> retainOnly(Set<String> paths) async {
    final root = await _root();
    await for (final entity in root.list()) {
      if (entity is File && !paths.contains(entity.path)) {
        await entity.delete();
      }
    }
  }
}

class MemoryPendingUploadFileStore implements PendingUploadFileStore {
  final Map<String, Uint8List> files = {};

  @override
  Future<String> save(String id, String extension, Uint8List bytes) async {
    final path = 'memory://pending_uploads/$id.$extension';
    files[path] = Uint8List.fromList(bytes);
    return path;
  }

  @override
  Future<Uint8List?> read(String path) async => files[path];

  @override
  Future<void> delete(String path) async {
    files.remove(path);
  }

  @override
  Future<void> deleteAll() async {
    files.clear();
  }

  @override
  Future<void> retainOnly(Set<String> paths) async {
    files.removeWhere((path, _) => !paths.contains(path));
  }
}
