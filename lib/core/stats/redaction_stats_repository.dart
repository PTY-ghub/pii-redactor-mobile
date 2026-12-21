import 'dart:convert';
import 'dart:io';

import '../../bridge/native_bridge.dart';
import '../runtime_paths.dart';
import '../types.dart';

/// Strict zero-plaintext aggregate counters stored locally in noBackupFilesDir.
/// NEVER stores filenames, raw text, URIs, hashes, or per-document timestamps.
class RedactionStats {
  const RedactionStats({
    this.redactedDocs = 0,
    this.redactedPages = 0,
    this.totalMasks = 0,
    this.bySource = const <String, int>{},
  });

  static const RedactionStats empty = RedactionStats();

  final int redactedDocs;
  final int redactedPages;
  final int totalMasks;
  final Map<String, int> bySource;

  Map<String, dynamic> toJson() => <String, dynamic>{
    'schema_version': 1,
    'redacted_docs': redactedDocs,
    'redacted_pages': redactedPages,
    'total_masks': totalMasks,
    'by_source': bySource,
  };

  static RedactionStats fromJson(Map<String, dynamic> map) {
    final Map<String, int> sources = <String, int>{};
    final dynamic rawSources = map['by_source'];
    if (rawSources is Map) {
      for (final MapEntry<dynamic, dynamic> e in rawSources.entries) {
        final String key = e.key.toString();
        final int val = (e.value is num) ? (e.value as num).toInt() : 0;
        if (val > 0) sources[key] = val;
      }
    }
    return RedactionStats(
      redactedDocs: (map['redacted_docs'] as num?)?.toInt() ?? 0,
      redactedPages: (map['redacted_pages'] as num?)?.toInt() ?? 0,
      totalMasks: (map['total_masks'] as num?)?.toInt() ?? 0,
      bySource: sources,
    );
  }
}

class RedactionStatsRepository {
  RedactionStatsRepository(this._bridge);

  final NativeHostBridge _bridge;

  Future<File> _statsFile() async {
    final RuntimePaths paths = await _bridge.getRuntimePaths();
    return File('${paths.dataDir}/stats.json');
  }

  Future<RedactionStats> load() async {
    try {
      final File file = await _statsFile();
      if (!await file.exists()) return RedactionStats.empty;
      final Map<String, dynamic> map =
          jsonDecode(await file.readAsString()) as Map<String, dynamic>;
      return RedactionStats.fromJson(map);
    } catch (_) {
      return RedactionStats.empty;
    }
  }

  Future<RedactionStats> recordExport({
    required int docsCount,
    required int pagesCount,
    required Map<MaskSource, int> maskCountsBySource,
  }) async {
    if (docsCount <= 0) return load();
    final RedactionStats current = await load();
    final Map<String, int> merged = Map<String, int>.from(current.bySource);
    int addedMasks = 0;
    for (final MapEntry<MaskSource, int> e in maskCountsBySource.entries) {
      if (e.value <= 0) continue;
      addedMasks += e.value;
      merged[e.key.name] = (merged[e.key.name] ?? 0) + e.value;
    }
    final RedactionStats next = RedactionStats(
      redactedDocs: current.redactedDocs + docsCount,
      redactedPages: current.redactedPages + pagesCount,
      totalMasks: current.totalMasks + addedMasks,
      bySource: merged,
    );
    await _writeAtomic(next);
    return next;
  }

  Future<RedactionStats> reset() async {
    await _writeAtomic(RedactionStats.empty);
    return RedactionStats.empty;
  }

  Future<void> _writeAtomic(RedactionStats stats) async {
    try {
      final File file = await _statsFile();
      await file.parent.create(recursive: true);
      final File tmp = File('${file.path}.tmp');
      await tmp.writeAsString(jsonEncode(stats.toJson()), flush: true);
      if (await file.exists()) {
        await file.delete();
      }
      await tmp.rename(file.path);
    } catch (_) {}
  }
}
