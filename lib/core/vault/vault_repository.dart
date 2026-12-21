import 'dart:convert';

import '../../bridge/native_bridge.dart';
import '../policy_constants.dart';
import '../types.dart';

class VaultData {
  const VaultData({required this.customWords, required this.allowlist});

  static const VaultData empty = VaultData(
    customWords: <String>[],
    allowlist: <String>[],
  );

  final List<String> customWords;
  final List<String> allowlist;
}

/// Hardware-backed encrypted private wordlist & allowlist repository.
/// Delegates AES-256-GCM + AndroidKeyStore wrapping to [NativeHostBridge].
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

  Future<VaultData> load() async {
    final String? jsonStr = await _bridge.loadEncryptedVaultJson();
    if (jsonStr == null) {
      return VaultData.empty;
    }
    try {
      final Map<String, dynamic> decoded =
          jsonDecode(jsonStr) as Map<String, dynamic>;
      if (decoded['schema_version'] != 1) {
        throw const RedactionException(ErrorCode.errVaultDecryptFailed);
      }
      final List<String> custom =
          (decoded['custom_words'] as List<dynamic>? ?? const <dynamic>[])
              .map((e) => e.toString().trim())
              .where((s) => s.length >= PolicyConstants.customWordMinLen)
              .toSet()
              .toList(growable: false);
      final List<String> allow =
          (decoded['allowlist'] as List<dynamic>? ?? const <dynamic>[])
              .map((e) => e.toString().trim())
              .where((s) => s.length >= PolicyConstants.allowlistMinLen)
              .toSet()
              .toList(growable: false);
      return VaultData(customWords: custom, allowlist: allow);
    } on RedactionException {
      rethrow;
    } catch (_) {
      throw const RedactionException(ErrorCode.errVaultDecryptFailed);
    }
  }

  Future<VaultData> save(VaultData data) async {
    final List<String> cleanCustom = data.customWords
        .map((w) => w.trim())
        .where((w) => w.length >= PolicyConstants.customWordMinLen)
        .toSet()
        .toList(growable: false);
    final List<String> cleanAllow = data.allowlist
        .map((w) => w.trim())
        .where((w) => w.length >= PolicyConstants.allowlistMinLen)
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
            .where((w) => w != word)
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
            .where((w) => w != word)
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
            .where((w) => !words.contains(w))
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
            .where((w) => !words.contains(w))
            .toList(growable: false),
      ),
    );
  }

  Future<void> resetVault() => _bridge.resetEncryptedVault();
}
