import 'dart:io';

/// Writes [content] to [target] atomically using a sibling `.tmp` file.
///
/// On POSIX (Android/iOS), `tmp.rename(target.path)` atomically replaces the
/// destination without a delete-before-rename gap. On Windows host test
/// environments where renaming over an existing file can throw
/// [FileSystemException], falls back to deleting the existing target first.
Future<void> writeFileAtomic(File target, String content) async {
  await target.parent.create(recursive: true);
  final File tmp = File('${target.path}.tmp');
  await tmp.writeAsString(content, flush: true);
  try {
    await tmp.rename(target.path);
  } on FileSystemException {
    if (await target.exists()) {
      await target.delete();
    }
    await tmp.rename(target.path);
  }
}
