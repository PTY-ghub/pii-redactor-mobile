import CommonCrypto
import CryptoKit
import Foundation
import LocalAuthentication
import Security

/// Pure `.piivault` v1 cross-platform backup codec (PBKDF2-HMAC-SHA256 600,000 iterations +
/// AES-256-GCM + AAD "piivault:v1", explicit `ciphertext || 16B tag`, NO `.combined`).
enum PiiVaultBackupCrypto {
  static let format = "piivault"
  static let schemaVersion = 1
  static let kdfName = "PBKDF2-HMAC-SHA256"
  static let iterations = 600_000
  static let saltBytes = 16
  static let ivBytes = 12
  static let tagBytes = 16
  static let keyBytes = 32
  static let aadData = Data("piivault:v1".utf8)

  static func seal(
    plainJson: String,
    passphrase: String,
    saltOverride: Data? = nil,
    ivOverride: Data? = nil
  ) throws -> String {
    guard !passphrase.isEmpty else {
      throw IosBridgeError.make("ERR_VAULT_BACKUP_AUTH_FAILED", "Passphrase is empty")
    }
    let salt = try saltOverride ?? randomBytes(count: saltBytes)
    let iv = try ivOverride ?? randomBytes(count: ivBytes)
    guard salt.count == saltBytes, iv.count == ivBytes else {
      throw IosBridgeError.make("ERR_VAULT_BACKUP_AUTH_FAILED", "Invalid salt or IV length")
    }

    var derived = try deriveKey(passphrase: passphrase, salt: salt, iterations: iterations)
    defer { derived.resetBytes(in: 0..<derived.count) }

    do {
      let key = SymmetricKey(data: derived)
      let nonce = try AES.GCM.Nonce(data: iv)
      let sealed = try AES.GCM.seal(
        Data(plainJson.utf8),
        using: key,
        nonce: nonce,
        authenticating: aadData
      )
      // Explicitly concatenate ciphertext + 16-byte GCM tag (NEVER use .combined which prepends nonce).
      var ctAndTag = Data(capacity: sealed.ciphertext.count + sealed.tag.count)
      ctAndTag.append(sealed.ciphertext)
      ctAndTag.append(sealed.tag)

      let dict: [String: Any] = [
        "format": format,
        "schema_version": schemaVersion,
        "kdf": kdfName,
        "iterations": iterations,
        "salt_b64": salt.base64EncodedString(),
        "iv_b64": iv.base64EncodedString(),
        "ciphertext_b64": ctAndTag.base64EncodedString(),
      ]
      let jsonData = try JSONSerialization.data(withJSONObject: dict, options: [])
      guard let jsonStr = String(data: jsonData, encoding: .utf8) else {
        throw IosBridgeError.make("ERR_VAULT_BACKUP_AUTH_FAILED", "Failed to encode backup envelope")
      }
      return jsonStr
    } catch let err as PigeonError {
      throw err
    } catch {
      throw IosBridgeError.make("ERR_VAULT_BACKUP_AUTH_FAILED", "Vault backup sealing failed")
    }
  }

  static func open(envelopeJson: String, passphrase: String) throws -> String {
    guard !passphrase.isEmpty else {
      throw IosBridgeError.make("ERR_VAULT_BACKUP_AUTH_FAILED", "Passphrase is empty")
    }
    guard let data = envelopeJson.data(using: .utf8),
          let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else {
      throw IosBridgeError.make("ERR_VAULT_BACKUP_AUTH_FAILED", "Malformed backup JSON")
    }

    // Strict pre-KDF schema and length validation.
    guard (obj["format"] as? String) == format,
          let ver = obj["schema_version"] as? Int, ver == schemaVersion,
          (obj["kdf"] as? String) == kdfName,
          let iters = obj["iterations"] as? Int, iters == iterations,
          let saltB64 = obj["salt_b64"] as? String,
          let ivB64 = obj["iv_b64"] as? String,
          let ctB64 = obj["ciphertext_b64"] as? String,
          let salt = Data(base64Encoded: saltB64),
          let iv = Data(base64Encoded: ivB64),
          let ctAndTag = Data(base64Encoded: ctB64),
          salt.count == saltBytes,
          iv.count == ivBytes,
          ctAndTag.count >= tagBytes else {
      throw IosBridgeError.make("ERR_VAULT_BACKUP_AUTH_FAILED", "Invalid backup envelope schema")
    }

    var derived = try deriveKey(passphrase: passphrase, salt: salt, iterations: iters)
    defer { derived.resetBytes(in: 0..<derived.count) }

    do {
      let key = SymmetricKey(data: derived)
      let nonce = try AES.GCM.Nonce(data: iv)
      let splitIdx = ctAndTag.count - tagBytes
      let ciphertext = ctAndTag.prefix(splitIdx)
      let tag = ctAndTag.suffix(tagBytes)
      let box = try AES.GCM.SealedBox(nonce: nonce, ciphertext: ciphertext, tag: tag)
      let plainData = try AES.GCM.open(box, using: key, authenticating: aadData)
      guard let plainStr = String(data: plainData, encoding: .utf8) else {
        throw IosBridgeError.make("ERR_VAULT_BACKUP_AUTH_FAILED", "Backup plaintext is not UTF-8")
      }
      return plainStr
    } catch let err as PigeonError {
      throw err
    } catch {
      throw IosBridgeError.make("ERR_VAULT_BACKUP_AUTH_FAILED", "Vault backup authentication failed")
    }
  }

  private static func deriveKey(passphrase: String, salt: Data, iterations: Int) throws -> Data {
    let pwBytes = Array(passphrase.utf8)
    var derived = Data(count: keyBytes)
    let status: Int32 = derived.withUnsafeMutableBytes { derivedPtr in
      salt.withUnsafeBytes { saltPtr in
        CCKeyDerivationPBKDF(
          CCPBKDFAlgorithm(kCCPBKDF2),
          pwBytes.withUnsafeBufferPointer { $0.baseAddress?.withMemoryRebound(to: Int8.self, capacity: pwBytes.count) { $0 } },
          pwBytes.count,
          saltPtr.bindMemory(to: UInt8.self).baseAddress,
          salt.count,
          CCPseudoRandomAlgorithm(kCCPRFHmacAlgSHA256),
          UInt32(iterations),
          derivedPtr.bindMemory(to: UInt8.self).baseAddress,
          keyBytes
        )
      }
    }
    guard status == kCCSuccess else {
      throw IosBridgeError.make("ERR_VAULT_BACKUP_AUTH_FAILED", "PBKDF2 derivation failed", osStatus: status)
    }
    return derived
  }

  private static func randomBytes(count: Int) throws -> Data {
    var data = Data(count: count)
    let status = data.withUnsafeMutableBytes { ptr in
      SecRandomCopyBytes(kSecRandomDefault, count, ptr.baseAddress!)
    }
    guard status == errSecSuccess else {
      throw IosBridgeError.make("ERR_VAULT_BACKUP_AUTH_FAILED", "SecRandomCopyBytes failed", osStatus: status)
    }
    return data
  }
}

/// Hardware-backed local Keychain KEK (NO kSecAttrAccessGroup to survive SideStore re-signing)
/// + CryptoKit AES-256-GCM storage for `ApplicationSupport/pii_redactor/vault.enc` + LAContext unlock.
final class VaultKeychainBridge {
  private static let keychainService = "io.piiredactor.mobile.vault"
  private static let keychainAccount = "pii_vault_kek_v1"
  private static let vaultFilename = "vault.enc"

  private func vaultFileURL() -> URL {
    return IosSourceRegistry.appDataRootURL().appendingPathComponent(Self.vaultFilename)
  }

  private func loadOrCreateKek(createIfMissing: Bool) throws -> Data? {
    let query: [CFString: Any] = [
      kSecClass: kSecClassGenericPassword,
      kSecAttrService: Self.keychainService,
      kSecAttrAccount: Self.keychainAccount,
      kSecReturnData: true,
      kSecMatchLimit: kSecMatchLimitOne,
    ]
    var item: CFTypeRef?
    let status = SecItemCopyMatching(query as CFDictionary, &item)
    if status == errSecSuccess, let data = item as? Data, data.count == 32 {
      return data
    }
    if status == errSecItemNotFound {
      guard createIfMissing else { return nil }
      var newKey = Data(count: 32)
      let rndStatus = newKey.withUnsafeMutableBytes { ptr in
        SecRandomCopyBytes(kSecRandomDefault, 32, ptr.baseAddress!)
      }
      guard rndStatus == errSecSuccess else {
        throw IosBridgeError.make("ERR_VAULT_DECRYPT_FAILED", "Key generation failed", osStatus: rndStatus)
      }
      let addQuery: [CFString: Any] = [
        kSecClass: kSecClassGenericPassword,
        kSecAttrService: Self.keychainService,
        kSecAttrAccount: Self.keychainAccount,
        kSecAttrAccessible: kSecAttrAccessibleWhenUnlockedThisDeviceOnly,
        kSecValueData: newKey,
      ]
      let addStatus = SecItemAdd(addQuery as CFDictionary, nil)
      guard addStatus == errSecSuccess else {
        throw IosBridgeError.make("ERR_VAULT_DECRYPT_FAILED", "Keychain store failed", osStatus: addStatus)
      }
      return newKey
    }
    throw IosBridgeError.make("ERR_VAULT_DECRYPT_FAILED", "Keychain read failed", osStatus: status)
  }

  func loadPlaintextJson() throws -> String? {
    let url = vaultFileURL()
    guard FileManager.default.fileExists(atPath: url.path) else {
      return nil
    }
    guard var kek = try loadOrCreateKek(createIfMissing: false) else {
      throw IosBridgeError.make("ERR_VAULT_DECRYPT_FAILED", "Vault key missing", osStatus: errSecItemNotFound)
    }
    defer { kek.resetBytes(in: 0..<kek.count) }

    do {
      let raw = try Data(contentsOf: url)
      let box = try AES.GCM.SealedBox(combined: raw)
      let plain = try AES.GCM.open(box, using: SymmetricKey(data: kek))
      guard let str = String(data: plain, encoding: .utf8) else {
        throw IosBridgeError.make("ERR_VAULT_DECRYPT_FAILED", "Vault plaintext invalid UTF-8")
      }
      return str
    } catch let err as PigeonError {
      throw err
    } catch {
      throw IosBridgeError.make("ERR_VAULT_DECRYPT_FAILED", "Vault integrity check failed")
    }
  }

  func savePlaintextJson(_ plainJson: String) throws {
    guard var kek = try loadOrCreateKek(createIfMissing: true) else {
      throw IosBridgeError.make("ERR_VAULT_DECRYPT_FAILED", "Unable to provision vault key")
    }
    defer { kek.resetBytes(in: 0..<kek.count) }

    do {
      let sealed = try AES.GCM.seal(Data(plainJson.utf8), using: SymmetricKey(data: kek))
      guard let combined = sealed.combined else {
        throw IosBridgeError.make("ERR_EXPORT_WRITE_FAILED", "Failed to serialize encrypted vault")
      }
      let target = vaultFileURL()
      let tmp = target.appendingPathExtension("tmp")
      try combined.write(to: tmp, options: [.atomic, .completeFileProtectionUntilFirstUserAuthentication])
      if FileManager.default.fileExists(atPath: target.path) {
        try FileManager.default.removeItem(at: target)
      }
      try FileManager.default.moveItem(at: tmp, to: target)
    } catch let err as PigeonError {
      throw err
    } catch {
      throw IosBridgeError.make("ERR_EXPORT_WRITE_FAILED", "Vault write failed")
    }
  }

  func resetVault() {
    let url = vaultFileURL()
    try? FileManager.default.removeItem(at: url)
  }

  func authenticateForVaultReveal(reason: String, completion: @escaping (Bool) -> Void) {
    let ctx = LAContext()
    var authError: NSError?
    guard ctx.canEvaluatePolicy(.deviceOwnerAuthentication, error: &authError) else {
      // Device has no biometric or passcode configured; allow without blocking.
      completion(true)
      return
    }
    DispatchQueue.main.async {
      SceneDelegate.isSystemAuthDialogInFlight = true
      ctx.evaluatePolicy(.deviceOwnerAuthentication, localizedReason: reason) { success, _ in
        DispatchQueue.main.async {
          SceneDelegate.isSystemAuthDialogInFlight = false
          completion(success)
        }
      }
    }
  }
}
