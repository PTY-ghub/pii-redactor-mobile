import 'dart:convert';
import 'dart:io';

import '../../bridge/native_bridge.dart';
import '../policy_constants.dart';
import '../runtime_paths.dart';
import '../types.dart';

enum VaultImportMode { merge, replace }

class VaultData {
  const VaultData({required this.customWords, required this.allowlist});

  static const VaultData empty = VaultData(
    customWords: <String>[],
    allowlist: <String>[],
  );

  final List<String> customWords;
  final List<String> allowlist;
}

/// Hardware-backed encrypted private wordlist & allowlist repository,
/// plus cross-platform `.piivault` v1 passphrase-encrypted backup/restore.
/// Fail-Closed: throws [RedactionException(ErrorCode.errVaultDecryptFailed)]
/// if vault.enc exists and cannot be decrypted or parsed.
class VaultRepository {
  VaultRepository(this._bridge);

  final NativeHostBridge _bridge;

  /// Splits batch input on \n , ， ; ； 、 while preserving inner spaces
  /// (e.g. "John Doe, 张三；李四").
  static List<String> parseBatchInput(String raw, {required int minLen}) {
    final List<String> parts = raw.split(RegExp(r'[\n,，;；、]+'));
    final Set<String> seen = <String>{};
    final List<String> out = <String>[];
    for (final String p in parts) {
      final String trimmed = p.trim();
      if (trimmed.length >= minLen && seen.add(trimmed)) {
        out.add(trimmed);
      }
    }
    return out;
  }

  static VaultData _parseVaultJson(
    String jsonStr, {
    required ErrorCode onError,
  }) {
    try {
      final Object? raw = jsonDecode(jsonStr);
      if (raw is! Map<String, dynamic>) {
        throw RedactionException(onError);
      }
      if (raw['schema_version'] != 1) {
        throw RedactionException(onError);
      }
      final Object? rawCustom = raw['custom_words'];
      final Object? rawAllow = raw['allowlist'];
      if (rawCustom is! List<dynamic> || rawAllow is! List<dynamic>) {
        throw RedactionException(onError);
      }
      final List<String> custom = rawCustom
          .map((dynamic e) => e.toString().trim())
          .where((String s) => s.length >= PolicyConstants.customWordMinLen)
          .toSet()
          .toList(growable: false);
      final List<String> allow = rawAllow
          .map((dynamic e) => e.toString().trim())
          .where((String s) => s.length >= PolicyConstants.allowlistMinLen)
          .toSet()
          .toList(growable: false);
      return VaultData(customWords: custom, allowlist: allow);
    } on RedactionException {
      rethrow;
    } catch (_) {
      throw RedactionException(onError);
    }
  }

  static String _encodeVaultJson(VaultData data) {
    final List<String> cleanCustom = data.customWords
        .map((String w) => w.trim())
        .where((String w) => w.length >= PolicyConstants.customWordMinLen)
        .toSet()
        .toList(growable: false);
    final List<String> cleanAllow = data.allowlist
        .map((String w) => w.trim())
        .where((String w) => w.length >= PolicyConstants.allowlistMinLen)
        .toSet()
        .toList(growable: false);

    return jsonEncode(<String, dynamic>{
      'schema_version': 1,
      'custom_words': cleanCustom,
      'allowlist': cleanAllow,
    });
  }

  Future<VaultData> load() async {
    final String? jsonStr = await _bridge.loadEncryptedVaultJson();
    if (jsonStr == null) {
      return VaultData.empty;
    }
    return _parseVaultJson(jsonStr, onError: ErrorCode.errVaultDecryptFailed);
  }

  Future<VaultData> save(VaultData data) async {
    final List<String> cleanCustom = data.customWords
        .map((String w) => w.trim())
        .where((String w) => w.length >= PolicyConstants.customWordMinLen)
        .toSet()
        .toList(growable: false);
    final List<String> cleanAllow = data.allowlist
        .map((String w) => w.trim())
        .where((String w) => w.length >= PolicyConstants.allowlistMinLen)
        .toSet()
        .toList(growable: false);

    final String payload = jsonEncode(<String, dynamic>{
      'schema_version': 1,
      'custom_words': cleanCustom,
      'allowlist': cleanAllow,
    });
    await _bridge.saveEncryptedVaultJson(payload);
    return VaultData(customWords: cleanCustom, allowlist: cleanAllow);
  }

  /// Exports current vault as a passphrase-encrypted `.piivault` v1 file under
  /// `cacheDir/exports/vault_<epochMs>/vault_backup_YYYYMMDD_HHMMSS.piivault`.
  Future<String> exportBackupFile(String passphrase, {DateTime? now}) async {
    if (passphrase.length < PolicyConstants.vaultBackupMinPassphraseLen) {
      throw const RedactionException(ErrorCode.errVaultBackupAuthFailed);
    }
    final VaultData current = await load();
    final String plainJson = _encodeVaultJson(current);
    final String envelopeJson = await _bridge.sealVaultBackup(
      plainJson,
      passphrase,
    );

    final DateTime ts = now ?? DateTime.now();
    final RuntimePaths paths = await _bridge.getRuntimePaths();
    final Directory outDir = Directory(
      '${paths.cacheDir}/exports/vault_${ts.millisecondsSinceEpoch}',
    );
    await outDir.create(recursive: true);

    String two(int n) => n.toString().padLeft(2, '0');
    final String stamp =
        '${ts.year}${two(ts.month)}${two(ts.day)}_'
        '${two(ts.hour)}${two(ts.minute)}${two(ts.second)}';
    final File target = File('${outDir.path}/vault_backup_$stamp.piivault');
    final File tmp = File('${target.path}.tmp');
    try {
      await tmp.writeAsString(envelopeJson, encoding: utf8, flush: true);
      await tmp.rename(target.path);
      return target.path;
    } catch (_) {
      if (await tmp.exists()) {
        try {
          await tmp.delete();
        } catch (_) {}
      }
      throw const RedactionException(ErrorCode.errExportWriteFailed);
    }
  }

  /// Opens the native document picker for a `.piivault` v1 backup file,
  /// decrypts with [passphrase], and applies [mode] (`merge` or `replace`).
  /// Returns `null` if the user cancels the picker.
  /// Fail-Closed: any crypto/schema error throws `ERR_VAULT_BACKUP_AUTH_FAILED`
  /// without modifying the existing local vault.
  Future<VaultData?> importBackupFromPicker(
    String passphrase, {
    required VaultImportMode mode,
  }) async {
    if (passphrase.length < PolicyConstants.vaultBackupMinPassphraseLen) {
      throw const RedactionException(ErrorCode.errVaultBackupAuthFailed);
    }
    final String? envelopeJson = await _bridge.pickAndReadVaultBackupEnvelope();
    if (envelopeJson == null) {
      return null;
    }
    final String plainJson = await _bridge.openVaultBackup(
      envelopeJson,
      passphrase,
    );
    final VaultData incoming = _parseVaultJson(
      plainJson,
      onError: ErrorCode.errVaultBackupAuthFailed,
    );

    if (mode == VaultImportMode.replace) {
      return save(incoming);
    }

    // Merge mode: union with allowlist taking precedence on conflicts.
    final VaultData current = await load();
    final List<String> mergedAllow = <String>{
      ...current.allowlist,
      ...incoming.allowlist,
    }.toList(growable: false);
    final Set<String> allowLower = mergedAllow
        .map((String w) => w.toLowerCase())
        .toSet();
    final List<String> mergedCustom =
        <String>{...current.customWords, ...incoming.customWords}
            .where((String w) => !allowLower.contains(w.toLowerCase()))
            .toList(growable: false);

    return save(VaultData(customWords: mergedCustom, allowlist: mergedAllow));
  }

  Future<VaultData> addCustomWordsBatch(String rawInput) async {
    final VaultData current = await load();
    final List<String> incoming = parseBatchInput(
      rawInput,
      minLen: PolicyConstants.customWordMinLen,
    );
    return save(
      VaultData(
        customWords: <String>[...current.customWords, ...incoming],
        allowlist: current.allowlist,
      ),
    );
  }

  Future<VaultData> addAllowlistBatch(String rawInput) async {
    final VaultData current = await load();
    final List<String> incoming = parseBatchInput(
      rawInput,
      minLen: PolicyConstants.allowlistMinLen,
    );
    return save(
      VaultData(
        customWords: current.customWords,
        allowlist: <String>[...current.allowlist, ...incoming],
      ),
    );
  }

  Future<VaultData> removeCustomWord(String word) async {
    final VaultData current = await load();
    return save(
      VaultData(
        customWords: current.customWords
            .where((String w) => w != word)
            .toList(growable: false),
        allowlist: current.allowlist,
      ),
    );
  }

  Future<VaultData> removeAllowlistWord(String word) async {
    final VaultData current = await load();
    return save(
      VaultData(
        customWords: current.customWords,
        allowlist: current.allowlist
            .where((String w) => w != word)
            .toList(growable: false),
      ),
    );
  }

  /// Atomically removes multiple custom words in a single encrypted write.
  Future<VaultData> removeCustomWordsBatch(Set<String> words) async {
    if (words.isEmpty) return load();
    final VaultData current = await load();
    return save(
      VaultData(
        customWords: current.customWords
            .where((String w) => !words.contains(w))
            .toList(growable: false),
        allowlist: current.allowlist,
      ),
    );
  }

  /// Atomically removes multiple allowlist entries in a single encrypted write.
  Future<VaultData> removeAllowlistBatch(Set<String> words) async {
    if (words.isEmpty) return load();
    final VaultData current = await load();
    return save(
      VaultData(
        customWords: current.customWords,
        allowlist: current.allowlist
            .where((String w) => !words.contains(w))
            .toList(growable: false),
      ),
    );
  }

  Future<void> resetVault() => _bridge.resetEncryptedVault();
}
