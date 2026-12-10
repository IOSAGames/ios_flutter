import 'dart:async';
import 'dart:io';

// POSIX file locks belong to the process, so queue concurrent calls in the
// same CLI isolate before opening the cross-process lock.
final _pending = <String, Future<void>>{};

Future<T> withPlatformBuildLock<T>(
  Directory root,
  Future<T> Function() work,
) async {
  final lockFile = File.fromUri(
    root.absolute.uri.resolve('build/.platform.lock'),
  );
  final key = root.resolveSymbolicLinksSync();
  final turn = Completer<void>();
  final previous = _pending[key];
  _pending[key] = turn.future;
  try {
    if (previous != null) await previous;
    await lockFile.parent.create(recursive: true);
    final handle = await lockFile.open(mode: FileMode.append);
    try {
      await handle.lock(FileLock.blockingExclusive);
      return await work();
    } finally {
      await handle.close();
    }
  } finally {
    if (identical(_pending[key], turn.future)) _pending.remove(key);
    turn.complete();
  }
}

/// Prepare replacements alongside their targets so each rename is atomic.
/// The caller holds the project lock from reading inputs until this returns.
void writePlatformFiles(Map<File, List<int>> files) {
  final staged = <({File target, Directory temp, File next, File? backup})>[];
  var committed = 0;
  final keep = <Directory>{};
  try {
    for (final entry in files.entries) {
      final target = entry.key;
      final exists = target.existsSync();
      if (exists && _sameBytes(target.readAsBytesSync(), entry.value)) continue;
      target.parent.createSync(recursive: true);
      final temp = target.parent.createTempSync('.platform-write-');
      final next = File.fromUri(temp.uri.resolve('new'));
      final backup = exists ? File.fromUri(temp.uri.resolve('original')) : null;
      staged.add((target: target, temp: temp, next: next, backup: backup));
      if (backup != null) {
        target.copySync(backup.path);
        // Keep the existing file's permissions on the replacement.
        target.copySync(next.path);
      }
      next.writeAsBytesSync(entry.value, flush: true);
    }
    for (final file in staged) {
      file.next.renameSync(file.target.path);
      committed++;
    }
  } catch (_) {
    for (final file in staged.take(committed).toList().reversed) {
      try {
        if (file.backup case final backup?) {
          backup.renameSync(file.target.path);
        } else {
          file.target.deleteSync();
        }
      } on FileSystemException {
        // Keep the original available if the filesystem also rejects recovery.
        keep.add(file.temp);
        stderr.writeln(
          'Could not restore ${file.target.path}. Recovery files: ${file.temp.path}',
        );
      }
    }
    rethrow;
  } finally {
    for (final file in staged) {
      if (keep.contains(file.temp)) continue;
      try {
        file.temp.deleteSync(recursive: true);
      } on FileSystemException {
        stderr.writeln(
          'Could not remove temporary directory ${file.temp.path}',
        );
      }
    }
  }
}

bool _sameBytes(List<int> left, List<int> right) {
  if (left.length != right.length) return false;
  for (var i = 0; i < left.length; i++) {
    if (left[i] != right[i]) return false;
  }
  return true;
}
