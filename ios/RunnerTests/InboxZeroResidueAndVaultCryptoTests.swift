import CoreGraphics
import Foundation
import ImageIO
import UniformTypeIdentifiers
import XCTest
@testable import Runner

final class InboxZeroResidueAndVaultCryptoTests: XCTestCase {
  // MARK: - Shared Cross-Platform .piivault v1 KAT Vector (Identical to Android VaultKeystoreBridgeTest.kt)

  private let katPassphrase = "PiiVault!测试2026"
  private let katPlain = #"{"schema_version":1,"custom_words":["张三","Acme Corp"],"allowlist":["示例公司"]}"#
  private let katSaltB64 = "AAECAwQFBgcICQoLDA0ODw=="
  private let katIvB64 = "EBESExQVFhcYGRob"
  private let katCtB64 =
    "DusjF3fVWOrXezUPnF0//Yt/UWSqRSjEPsD1WAl4X0PIt7j1ZmxPAbO+qj+n7zAlc1Cvoq/waHyYKaKLf6BoxyZrJDoX6ExdD297tW4S/38mrMeKBuNbokPs2llGx4bfMbMoFGGeXg=="

  private func makeTinyValidPngData() -> Data {
    let cs = CGColorSpaceCreateDeviceRGB()
    let ctx = CGContext(
      data: nil,
      width: 16,
      height: 16,
      bitsPerComponent: 8,
      bytesPerRow: 16 * 4,
      space: cs,
      bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue
    )!
    ctx.setFillColor(CGColor(red: 1, green: 1, blue: 1, alpha: 1))
    ctx.fill(CGRect(x: 0, y: 0, width: 16, height: 16))
    let img = ctx.makeImage()!
    let out = NSMutableData()
    let dest = CGImageDestinationCreateWithData(out, UTType.png.identifier as CFString, 1, nil)!
    CGImageDestinationAddImage(dest, img, nil)
    XCTAssertTrue(CGImageDestinationFinalize(dest))
    return out as Data
  }

  private func makeKatEnvelope(
    format: String = "piivault",
    schemaVersion: Int = 1,
    kdf: String = "PBKDF2-HMAC-SHA256",
    iterations: Int = 600_000,
    saltB64: String? = nil,
    ivB64: String? = nil,
    ciphertextB64: String? = nil
  ) -> String {
    let dict: [String: Any] = [
      "format": format,
      "schema_version": schemaVersion,
      "kdf": kdf,
      "iterations": iterations,
      "salt_b64": saltB64 ?? katSaltB64,
      "iv_b64": ivB64 ?? katIvB64,
      "ciphertext_b64": ciphertextB64 ?? katCtB64,
    ]
    let data = try! JSONSerialization.data(withJSONObject: dict, options: [])
    return String(data: data, encoding: .utf8)!
  }

  private func assertAuthFailed(_ block: () throws -> Void) {
    do {
      try block()
      XCTFail("Expected PigeonError(ERR_VAULT_BACKUP_AUTH_FAILED)")
    } catch let err as PigeonError {
      XCTAssertEqual(err.code, "ERR_VAULT_BACKUP_AUTH_FAILED")
    } catch {
      XCTFail("Unexpected error type: \(error)")
    }
  }

  // MARK: - 1. Documents/Inbox Unconditional Unlink & Backup Exclusion

  func testDocumentsInboxUnconditionalUnlinkForValidZeroAndOversizeFiles() throws {
    let fm = FileManager.default
    let inboxDir = IosSourceRegistry.documentsInboxURL()
    try fm.createDirectory(at: inboxDir, withIntermediateDirectories: true)
    // Clean any pre-existing inbox items.
    if let existing = try? fm.contentsOfDirectory(at: inboxDir, includingPropertiesForKeys: nil) {
      for u in existing { try? fm.removeItem(at: u) }
    }

    let registry = IosSourceRegistry()
    let codec = ImageIoCodecAndBurnIn(registry: registry)

    // A. Valid PNG file in Documents/Inbox
    let validURL = inboxDir.appendingPathComponent("valid_\(UUID().uuidString).png")
    try makeTinyValidPngData().write(to: validURL)
    let handle = try registry.registerInboxFileURL(validURL)
    XCTAssertFalse(fm.fileExists(atPath: validURL.path), "Valid inbox file must be unlinked immediately")
    let entry = try registry.sourceEntry(for: handle)
    let header = try codec.probeImageHeader(entry: entry)
    XCTAssertEqual(header.width, 16)
    XCTAssertEqual(header.height, 16)
    registry.disposeSourceHandle(handle)

    // B. 0-byte file in Documents/Inbox -> ERR_MEDIA_CORRUPT AND unlinked
    let zeroURL = inboxDir.appendingPathComponent("zero_\(UUID().uuidString).png")
    try Data().write(to: zeroURL)
    do {
      _ = try registry.registerInboxFileURL(zeroURL)
      XCTFail("Expected ERR_MEDIA_CORRUPT for 0-byte file")
    } catch let err as PigeonError {
      XCTAssertEqual(err.code, "ERR_MEDIA_CORRUPT")
    }
    XCTAssertFalse(fm.fileExists(atPath: zeroURL.path), "0-byte inbox file must still be unlinked")

    // C. > 50 MB file in Documents/Inbox -> ERR_FILE_TOO_LARGE AND unlinked
    let bigURL = inboxDir.appendingPathComponent("oversize_\(UUID().uuidString).bin")
    fm.createFile(atPath: bigURL.path, contents: nil)
    let bigFH = try FileHandle(forWritingTo: bigURL)
    try bigFH.truncate(atOffset: UInt64(IosSourceRegistry.maxFileBytes + 4096))
    try bigFH.close()
    do {
      _ = try registry.registerInboxFileURL(bigURL)
      XCTFail("Expected ERR_FILE_TOO_LARGE for >50 MB file")
    } catch let err as PigeonError {
      XCTAssertEqual(err.code, "ERR_FILE_TOO_LARGE")
    }
    XCTAssertFalse(fm.fileExists(atPath: bigURL.path), ">50 MB inbox file must still be unlinked")
    XCTAssertEqual(IosSourceRegistry.countInboxRemainingFiles(), 0)
  }

  func testSandboxDirectoriesExcludedFromBackup() throws {
    IosCoreBridgePlugin.excludeSandboxDirectoriesFromBackup()
    let fm = FileManager.default
    let docs = fm.urls(for: .documentDirectory, in: .userDomainMask).first!
    let vals = try docs.resourceValues(forKeys: [.isExcludedFromBackupKey])
    XCTAssertEqual(vals.isExcludedFromBackup, true)
  }

  // MARK: - 2. ProvisioningProfileInspector

  private func makeSyntheticMobileProvision(
    creation: Date,
    expiration: Date,
    provisionsAllDevices: Bool? = nil
  ) -> Data {
    var dict: [String: Any] = [
      "CreationDate": creation,
      "ExpirationDate": expiration,
    ]
    if let all = provisionsAllDevices {
      dict["ProvisionsAllDevices"] = all
    }
    let plistXml = try! PropertyListSerialization.data(fromPropertyList: dict, format: .xml, options: 0)
    var cms = Data([0x30, 0x82, 0x01, 0x02, 0x06, 0x09]) // synthetic CMS header
    cms.append(plistXml)
    cms.append(Data([0x31, 0x00, 0x00])) // synthetic CMS trailer
    return cms
  }

  func testProvisioningProfileInspectorCoversFreePaidEnterpriseAndCorrupt() throws {
    let now = Date(timeIntervalSince1970: 1_700_000_000)

    // 7-day free personal profile (4.5 days remaining -> floor = 4)
    let freeRaw = makeSyntheticMobileProvision(
      creation: now.addingTimeInterval(-2.5 * 86400),
      expiration: now.addingTimeInterval(4.5 * 86400)
    )
    let freeStatus = try XCTUnwrap(ProvisioningProfileInspector.inspect(rawProfileData: freeRaw, now: now))
    XCTAssertTrue(freeStatus.isFreePersonalProfile)
    XCTAssertEqual(freeStatus.remainingDays, 4)

    // 365-day paid developer profile
    let paidRaw = makeSyntheticMobileProvision(
      creation: now.addingTimeInterval(-10 * 86400),
      expiration: now.addingTimeInterval(355 * 86400)
    )
    let paidStatus = try XCTUnwrap(ProvisioningProfileInspector.inspect(rawProfileData: paidRaw, now: now))
    XCTAssertFalse(paidStatus.isFreePersonalProfile)
    XCTAssertEqual(paidStatus.remainingDays, 355)

    // Enterprise profile (<= 8 days validity BUT ProvisionsAllDevices == true)
    let entRaw = makeSyntheticMobileProvision(
      creation: now,
      expiration: now.addingTimeInterval(5 * 86400),
      provisionsAllDevices: true
    )
    let entStatus = try XCTUnwrap(ProvisioningProfileInspector.inspect(rawProfileData: entRaw, now: now))
    XCTAssertFalse(entStatus.isFreePersonalProfile)

    // Truncated / malformed profile -> nil
    XCTAssertNil(ProvisioningProfileInspector.inspect(rawProfileData: Data("<plist><dict>".utf8), now: now))
  }

  // MARK: - 3. Cross-Platform .piivault v1 KAT & Tamper Rejection

  func testPiiVaultCryptoMatchesCrossPlatformKatVectorAndRejectsTampering() throws {
    // 1. Decrypt shared KAT vector (identical to Python & Android VaultKeystoreBridgeTest.kt)
    let decrypted = try PiiVaultBackupCrypto.open(
      envelopeJson: makeKatEnvelope(),
      passphrase: katPassphrase
    )
    XCTAssertEqual(decrypted, katPlain)

    // 2. Seal with fixed salt & IV produces exact byte-for-byte ciphertext_b64
    let salt = Data(base64Encoded: katSaltB64)!
    let iv = Data(base64Encoded: katIvB64)!
    let sealed = try PiiVaultBackupCrypto.seal(
      plainJson: katPlain,
      passphrase: katPassphrase,
      saltOverride: salt,
      ivOverride: iv
    )
    let obj = try XCTUnwrap(JSONSerialization.jsonObject(with: Data(sealed.utf8)) as? [String: Any])
    XCTAssertEqual(obj["format"] as? String, "piivault")
    XCTAssertEqual(obj["schema_version"] as? Int, 1)
    XCTAssertEqual(obj["kdf"] as? String, "PBKDF2-HMAC-SHA256")
    XCTAssertEqual(obj["iterations"] as? Int, 600_000)
    XCTAssertEqual(obj["ciphertext_b64"] as? String, katCtB64)

    // 3. Random round-trip
    let rndSealed = try PiiVaultBackupCrypto.seal(plainJson: katPlain, passphrase: "RoundTrip#2026")
    let rndOpened = try PiiVaultBackupCrypto.open(envelopeJson: rndSealed, passphrase: "RoundTrip#2026")
    XCTAssertEqual(rndOpened, katPlain)

    // 4. Reject wrong passphrase, tampered body, tampered tag, and invalid iterations
    assertAuthFailed {
      _ = try PiiVaultBackupCrypto.open(envelopeJson: makeKatEnvelope(), passphrase: "WrongPassword!")
    }

    var ctBytes = Data(base64Encoded: katCtB64)!
    ctBytes[0] ^= 0xFF
    assertAuthFailed {
      _ = try PiiVaultBackupCrypto.open(
        envelopeJson: makeKatEnvelope(ciphertextB64: ctBytes.base64EncodedString()),
        passphrase: katPassphrase
      )
    }

    var tagTampered = Data(base64Encoded: katCtB64)!
    tagTampered[tagTampered.count - 1] ^= 0x01
    assertAuthFailed {
      _ = try PiiVaultBackupCrypto.open(
        envelopeJson: makeKatEnvelope(ciphertextB64: tagTampered.base64EncodedString()),
        passphrase: katPassphrase
      )
    }

    assertAuthFailed {
      _ = try PiiVaultBackupCrypto.open(envelopeJson: makeKatEnvelope(iterations: 1000), passphrase: katPassphrase)
    }
    assertAuthFailed {
      _ = try PiiVaultBackupCrypto.open(envelopeJson: makeKatEnvelope(iterations: 10_000_000), passphrase: katPassphrase)
    }
    assertAuthFailed {
      _ = try PiiVaultBackupCrypto.open(envelopeJson: makeKatEnvelope(format: "bad"), passphrase: katPassphrase)
    }
    assertAuthFailed {
      _ = try PiiVaultBackupCrypto.open(envelopeJson: makeKatEnvelope(schemaVersion: 2), passphrase: katPassphrase)
    }
  }
}
