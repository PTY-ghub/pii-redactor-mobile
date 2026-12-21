/// Zero-plaintext deterministic filename generator:
/// `TM_YYYYMMDD_HHMMSS.<ext>` (or `TM_YYYYMMDD_HHMMSS_01.<ext>` for batch/collision).
class FilenameGenerator {
  const FilenameGenerator._();

  static String generate({
    required DateTime timestamp,
    required String extension,
    int? batchIndex,
  }) {
    final String ext = extension.startsWith('.')
        ? extension.substring(1).toLowerCase()
        : extension.toLowerCase();
    final String y = timestamp.year.toString().padLeft(4, '0');
    final String mo = timestamp.month.toString().padLeft(2, '0');
    final String d = timestamp.day.toString().padLeft(2, '0');
    final String h = timestamp.hour.toString().padLeft(2, '0');
    final String mi = timestamp.minute.toString().padLeft(2, '0');
    final String s = timestamp.second.toString().padLeft(2, '0');

    final String suffix = batchIndex == null
        ? ''
        : '_${batchIndex.toString().padLeft(2, '0')}';
    return 'TM_$y$mo${d}_$h$mi$s$suffix.$ext';
  }

  /// Deterministic output extension mapping per design spec:
  /// - PDF -> pdf
  /// - PNG or long image (H > 4096) -> png
  /// - JPG/JPEG/HEIC/HEIF/BMP/WebP -> jpg
  static String outputExtension({
    required bool isPdf,
    required String sourceMimeType,
    required int imageHeight,
  }) {
    if (isPdf) return 'pdf';
    if (imageHeight > 4096 || sourceMimeType.toLowerCase().contains('png')) {
      return 'png';
    }
    return 'jpg';
  }
}
