import CoreGraphics
import Foundation
import ImageIO
import UniformTypeIdentifiers
import os

/// Centralized iOS error helper producing PigeonError with optional integer OSStatus in details.
enum IosBridgeError {
  static func make(_ code: String, _ message: String, osStatus: Int32? = nil) -> PigeonError {
    if let status = osStatus {
      return PigeonError(code: code, message: message, details: Int(status))
    }
    return PigeonError(code: code, message: message, details: nil)
  }
}

/// Lock-screen-safe anonymous mapped file (FileProtectionType.completeUnlessOpen +
/// live read-only FileHandle + .alwaysMapped Data + immediately unlinked path).
final class AnonymousMappedBlob: @unchecked Sendable {
  let fileHandle: FileHandle
  let mappedData: Data
  let byteCount: Int

  init(writingFrom writer: (FileHandle) throws -> Int) throws {
    let tmpDir = FileManager.default.temporaryDirectory
    let fileURL = tmpDir.appendingPathComponent("pii_anon_\(UUID().uuidString).bin")

    guard FileManager.default.createFile(
      atPath: fileURL.path,
      contents: nil,
      attributes: [.protectionKey: FileProtectionType.completeUnlessOpen]
    ) else {
      throw IosBridgeError.make("ERR_MEDIA_CORRUPT", "Failed to create anonymous temp file")
    }

    do {
      let writeHandle = try FileHandle(forWritingTo: fileURL)
      let written: Int
      do {
        written = try writer(writeHandle)
        try writeHandle.synchronize()
        try writeHandle.close()
      } catch {
        try? writeHandle.close()
        throw error
      }

      // Open read-only FileHandle BEFORE unlinking so completeUnlessOpen keeps the file key live across lock/unlock.
      let readHandle = try FileHandle(forReadingFrom: fileURL)
      let mapped = try Data(contentsOf: fileURL, options: .alwaysMapped)
      unlink(fileURL.path)

      self.fileHandle = readHandle
      self.mappedData = mapped
      self.byteCount = written
    } catch {
      unlink(fileURL.path)
      throw error
    }
  }

  deinit {
    try? fileHandle.close()
  }
}

/// Single anonymous mapped RGBA8888 upright raster backing for long images (cropTop >= 0 || height > 4096).
final class MappedRasterBacking: @unchecked Sendable {
  let width: Int
  let height: Int
  let bytesPerRow: Int
  let blob: AnonymousMappedBlob

  init(width: Int, height: Int, bytesPerRow: Int, blob: AnonymousMappedBlob) {
    self.width = width
    self.height = height
    self.bytesPerRow = bytesPerRow
    self.blob = blob
  }
}

enum SourcePayload: @unchecked Sendable {
  case memory(Data)
  case mapped(AnonymousMappedBlob)

  var data: Data {
    switch self {
    case .memory(let d): return d
    case .mapped(let blob): return blob.mappedData
    }
  }

  var byteCount: Int {
    switch self {
    case .memory(let d): return d.count
    case .mapped(let blob): return blob.byteCount
    }
  }
}

final class SourceEntry: @unchecked Sendable {
  let handle: Int64
  let mimeType: String
  let isPdf: Bool
  let payload: SourcePayload
  var header: MediaHeaderDto?
  var rasterBacking: MappedRasterBacking?

  init(handle: Int64, mimeType: String, isPdf: Bool, payload: SourcePayload) {
    self.handle = handle
    self.mimeType = mimeType
    self.isPdf = isPdf
    self.payload = payload
  }
}

/// Thread-safe source & frame registry enforcing zero Inbox residue, lock-screen-safe
/// anonymous mapping, 5 hard intake quotas, and single-active/LRU long-image raster cache.
final class IosSourceRegistry: @unchecked Sendable {
  static let maxFileBytes = 50 * 1024 * 1024
  static let maxMemoryPipeBytes = 25 * 1024 * 1024
  static let maxImagePixels = 64_000_000
  static let maxLongEdgePx = 32_000
  static let maxPdfPages = 30
  static let cacheGraceSeconds: TimeInterval = 5 * 60
  static let cacheMaxSessions = 5
  static let cacheMaxBytes: Int64 = 100 * 1024 * 1024

  private struct State {
    var nextSourceId: Int64 = 1
    var nextFrameId: Int64 = 1
    var sources: [Int64: SourceEntry] = [:]
    var frames: [Int64: CGImage] = [:]
    var activeRasterSourceHandle: Int64?
  }

  private let lock = OSAllocatedUnfairLock(initialState: State())

  // MARK: - Intake Registration

  /// Registers raw in-memory image/PDF bytes (e.g., UIPasteControl or UIPasteboard).
  func registerData(_ data: Data, mimeHint: String? = nil) throws -> Int64 {
    if data.isEmpty {
      throw IosBridgeError.make("ERR_MEDIA_CORRUPT", "Input media is 0 bytes")
    }
    if data.count > Self.maxFileBytes {
      throw IosBridgeError.make("ERR_FILE_TOO_LARGE", "Input media exceeds 50 MB limit")
    }

    let payload: SourcePayload
    if data.count <= Self.maxMemoryPipeBytes {
      payload = .memory(data)
    } else {
      let blob = try AnonymousMappedBlob { writeHandle in
        try writeHandle.write(contentsOf: data)
        return data.count
      }
      payload = .mapped(blob)
    }
    let detected = Self.detectMimeAndPdf(headBytes: data.prefix(16), hint: mimeHint)
    return storeSource(mimeType: detected.mime, isPdf: detected.isPdf, payload: payload)
  }

  /// Registers a file coming from Documents/Inbox/ ("Open In..."):
  /// ALWAYS opens read-only FileHandle and UNCONDITIONALLY unlinks the path FIRST,
  /// then enforces 0-byte and >50 MB limits.
  func registerInboxFileURL(_ url: URL) throws -> Int64 {
    let path = url.path
    let readHandle: FileHandle
    do {
      readHandle = try FileHandle(forReadingFrom: url)
    } catch {
      unlink(path)
      throw IosBridgeError.make("ERR_MEDIA_CORRUPT", "Unable to open inbox file")
    }
    // Unconditional immediate unlink regardless of size/validity.
    unlink(path)
    defer { try? readHandle.close() }

    return try ingestFromOpenFileHandle(readHandle, mimeHint: Self.mimeHint(for: url))
  }

  /// Registers a file from UIDocumentPicker (asCopy = false) or PHPicker temporary file:
  /// manages SecurityScope, rejects offline iCloud (.notDownloaded), and coordinates read.
  func registerPickedFileURL(_ url: URL, requiresSecurityScope: Bool) throws -> Int64 {
    let accessed = requiresSecurityScope ? url.startAccessingSecurityScopedResource() : false
    defer {
      if accessed {
        url.stopAccessingSecurityScopedResource()
      }
    }

    // Check offline iCloud placeholder status BEFORE triggering download or read.
    if let values = try? url.resourceValues(forKeys: [.ubiquitousItemDownloadingStatusKey]),
       let status = values.ubiquitousItemDownloadingStatus,
       status == .notDownloaded {
      throw IosBridgeError.make("ERR_ICLOUD_NOT_DOWNLOADED", "Offline iCloud file not downloaded")
    }

    var coordError: NSError?
    var resultHandle: Int64?
    var innerError: Error?

    let coordinator = NSFileCoordinator(filePresenter: nil)
    coordinator.coordinate(readingItemAt: url, options: .withoutChanges, error: &coordError) { coordURL in
      do {
        if let vals = try? coordURL.resourceValues(forKeys: [.ubiquitousItemDownloadingStatusKey]),
           let st = vals.ubiquitousItemDownloadingStatus,
           st == .notDownloaded {
          throw IosBridgeError.make("ERR_ICLOUD_NOT_DOWNLOADED", "Offline iCloud file not downloaded")
        }
        let fh = try FileHandle(forReadingFrom: coordURL)
        defer { try? fh.close() }
        resultHandle = try self.ingestFromOpenFileHandle(fh, mimeHint: Self.mimeHint(for: coordURL))
      } catch {
        innerError = error
      }
    }

    if let err = innerError {
      throw err
    }
    if let err = coordError {
      throw IosBridgeError.make("ERR_MEDIA_CORRUPT", "File coordination failed", osStatus: Int32(err.code))
    }
    guard let handle = resultHandle else {
      throw IosBridgeError.make("ERR_MEDIA_CORRUPT", "Failed to read selected file")
    }
    return handle
  }

  private func ingestFromOpenFileHandle(_ readHandle: FileHandle, mimeHint: String?) throws -> Int64 {
    let chunkSize = 256 * 1024
    var headBytes = Data()
    var memBuffer = Data()
    var totalBytes = 0
    var overflowBlob: AnonymousMappedBlob?

    // Stream read with hard 50 MB ceiling; spill to completeUnlessOpen anonymous file if > 25 MB.
    var firstChunks: [Data] = []
    var spilled = false

    while true {
      let chunk: Data
      do {
        chunk = try readHandle.read(upToCount: chunkSize) ?? Data()
      } catch {
        throw IosBridgeError.make("ERR_MEDIA_CORRUPT", "Failed while reading media stream")
      }
      if chunk.isEmpty { break }

      if headBytes.count < 16 {
        headBytes.append(chunk.prefix(16 - headBytes.count))
      }
      totalBytes += chunk.count
      if totalBytes > Self.maxFileBytes {
        throw IosBridgeError.make("ERR_FILE_TOO_LARGE", "Input media exceeds 50 MB limit")
      }

      if !spilled && totalBytes <= Self.maxMemoryPipeBytes {
        memBuffer.append(chunk)
      } else {
        if !spilled {
          spilled = true
          firstChunks.append(memBuffer)
          memBuffer = Data()
        }
        firstChunks.append(chunk)
      }
    }

    if totalBytes == 0 {
      throw IosBridgeError.make("ERR_MEDIA_CORRUPT", "Input media is 0 bytes")
    }

    let payload: SourcePayload
    if !spilled {
      payload = .memory(memBuffer)
    } else {
      overflowBlob = try AnonymousMappedBlob { writeHandle in
        var written = 0
        for part in firstChunks {
          if !part.isEmpty {
            try writeHandle.write(contentsOf: part)
            written += part.count
          }
        }
        return written
      }
      firstChunks.removeAll()
      payload = .mapped(overflowBlob!)
    }

    let detected = Self.detectMimeAndPdf(headBytes: headBytes, hint: mimeHint)
    return storeSource(mimeType: detected.mime, isPdf: detected.isPdf, payload: payload)
  }

  private func storeSource(mimeType: String, isPdf: Bool, payload: SourcePayload) -> Int64 {
    return lock.withLock { state in
      let id = state.nextSourceId
      state.nextSourceId += 1
      state.sources[id] = SourceEntry(handle: id, mimeType: mimeType, isPdf: isPdf, payload: payload)
      return id
    }
  }

  // MARK: - Lookup & Lifecycle

  func sourceEntry(for handle: Int64) throws -> SourceEntry {
    guard let entry = lock.withLock({ $0.sources[handle] }) else {
      throw IosBridgeError.make("ERR_MEDIA_CORRUPT", "Invalid sourceHandle")
    }
    return entry
  }

  func setHeader(_ header: MediaHeaderDto, for handle: Int64) {
    lock.withLock { state in
      state.sources[handle]?.header = header
    }
  }

  /// Stores or replaces the single-active long-image raster backing (evicting any other source's raster).
  func setRasterBacking(_ backing: MappedRasterBacking, for handle: Int64) {
    lock.withLock { state in
      if let prev = state.activeRasterSourceHandle, prev != handle {
        state.sources[prev]?.rasterBacking = nil
      }
      state.sources[handle]?.rasterBacking = backing
      state.activeRasterSourceHandle = handle
    }
  }

  func rasterBacking(for handle: Int64) -> MappedRasterBacking? {
    return lock.withLock { $0.sources[handle]?.rasterBacking }
  }

  func disposeSourceHandle(_ handle: Int64) {
    lock.withLock { state in
      state.sources.removeValue(forKey: handle)
      if state.activeRasterSourceHandle == handle {
        state.activeRasterSourceHandle = nil
      }
    }
  }

  func registerFrame(_ image: CGImage) -> FrameInfoDto {
    let handle = lock.withLock { state -> Int64 in
      let id = state.nextFrameId
      state.nextFrameId += 1
      state.frames[id] = image
      return id
    }
    return FrameInfoDto(
      frameHandle: handle,
      width: Int64(image.width),
      height: Int64(image.height)
    )
  }

  func frameImage(for frameHandle: Int64) -> CGImage? {
    return lock.withLock { $0.frames[frameHandle] }
  }

  func releaseFrame(_ frameHandle: Int64) {
    lock.withLock { state in
      state.frames.removeValue(forKey: frameHandle)
    }
  }

  // MARK: - Cache & Inbox Sweeping

  static func appCacheRootURL() -> URL {
    let caches = FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask).first!
    let dir = caches.appendingPathComponent("pii_redactor", isDirectory: true)
    try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
    return dir
  }

  static func appDataRootURL() -> URL {
    let appSup = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first!
    let dir = appSup.appendingPathComponent("pii_redactor", isDirectory: true)
    try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
    return dir
  }

  static func documentsInboxURL() -> URL {
    let docs = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask).first!
    return docs.appendingPathComponent("Inbox", isDirectory: true)
  }

  static func countInboxRemainingFiles() -> Int64 {
    let inbox = documentsInboxURL()
    guard let items = try? FileManager.default.contentsOfDirectory(
      at: inbox,
      includingPropertiesForKeys: [.isRegularFileKey],
      options: [.skipsHiddenFiles]
    ) else {
      return 0
    }
    return Int64(items.count)
  }

  func sweepExpiredCache(activeSessionId: String?, forceAll: Bool) -> CacheStatsDto {
    let fm = FileManager.default
    let now = Date()

    // 1. Clean any stray files left in Documents/Inbox/ older than grace period (or immediately when forceAll).
    let inbox = Self.documentsInboxURL()
    if let inboxItems = try? fm.contentsOfDirectory(
      at: inbox,
      includingPropertiesForKeys: [.contentModificationDateKey],
      options: []
    ) {
      for item in inboxItems {
        let mdate = (try? item.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate) ?? .distantPast
        if forceAll || now.timeIntervalSince(mdate) >= Self.cacheGraceSeconds {
          try? fm.removeItem(at: item)
        }
      }
    }

    // 2. Clean expired temporary files in tmp/ (never touch active unlinked blobs which have no path).
    let tmpDir = fm.temporaryDirectory
    if let tmpItems = try? fm.contentsOfDirectory(
      at: tmpDir,
      includingPropertiesForKeys: [.contentModificationDateKey],
      options: []
    ) {
      for item in tmpItems where item.lastPathComponent.hasPrefix("pii_") {
        let mdate = (try? item.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate) ?? .distantPast
        if forceAll || now.timeIntervalSince(mdate) >= Self.cacheGraceSeconds {
          try? fm.removeItem(at: item)
        }
      }
    }

    // 3. Sweep Caches/pii_redactor/exports/ with 5-minute grace period, ring buffer & 100 MB budget.
    let exportsDir = Self.appCacheRootURL().appendingPathComponent("exports", isDirectory: true)
    var totalFiles: Int64 = 0
    var totalBytes: Int64 = 0

    if let subdirs = try? fm.contentsOfDirectory(
      at: exportsDir,
      includingPropertiesForKeys: [.isDirectoryKey, .contentModificationDateKey],
      options: [.skipsHiddenFiles]
    ) {
      let dirs = subdirs
        .filter { (try? $0.resourceValues(forKeys: [.isDirectoryKey]).isDirectory) == true }
        .sorted { lhs, rhs in
          let ld = (try? lhs.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate) ?? .distantPast
          let rd = (try? rhs.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate) ?? .distantPast
          return ld > rd
        }

      var keptSessions = 0
      for dir in dirs {
        let isActive = (activeSessionId != nil && !activeSessionId!.isEmpty && dir.lastPathComponent == activeSessionId)
        let children = (try? fm.contentsOfDirectory(at: dir, includingPropertiesForKeys: [.fileSizeKey], options: [])) ?? []
        let hasTmp = children.contains { $0.lastPathComponent.hasSuffix(".tmp") }
        let dirSize = children.reduce(Int64(0)) { acc, u in
          acc + Int64((try? u.resourceValues(forKeys: [.fileSizeKey]).fileSize) ?? 0)
        }
        let dirFiles = Int64(children.count)

        if !forceAll && (isActive || hasTmp) {
          totalBytes += dirSize
          totalFiles += dirFiles
          keptSessions += 1
          continue
        }

        let mdate = (try? dir.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate) ?? .distantPast
        let age = now.timeIntervalSince(mdate)
        let shouldDelete = forceAll ||
          (age >= Self.cacheGraceSeconds &&
            (keptSessions >= Self.cacheMaxSessions || totalBytes + dirSize > Self.cacheMaxBytes))
        if shouldDelete {
          try? fm.removeItem(at: dir)
        } else {
          totalBytes += dirSize
          totalFiles += dirFiles
          keptSessions += 1
        }
      }
    }

    return CacheStatsDto(
      fileCount: totalFiles,
      totalBytes: totalBytes,
      inboxRemainingCount: Self.countInboxRemainingFiles()
    )
  }

  // MARK: - MIME Detection Helpers

  private static func mimeHint(for url: URL) -> String? {
    if let ut = UTType(filenameExtension: url.pathExtension) {
      return ut.preferredMIMEType
    }
    return nil
  }

  private static func detectMimeAndPdf(headBytes: Data, hint: String?) -> (mime: String, isPdf: Bool) {
    let bytes = [UInt8](headBytes)
    if bytes.count >= 4 && bytes[0] == 0x25 && bytes[1] == 0x50 && bytes[2] == 0x44 && bytes[3] == 0x46 {
      return ("application/pdf", true)
    }
    if bytes.count >= 8 && bytes[0] == 0x89 && bytes[1] == 0x50 && bytes[2] == 0x4E && bytes[3] == 0x47 {
      return ("image/png", false)
    }
    if bytes.count >= 3 && bytes[0] == 0xFF && bytes[1] == 0xD8 && bytes[2] == 0xFF {
      return ("image/jpeg", false)
    }
    if bytes.count >= 4 && bytes[0] == 0x47 && bytes[1] == 0x49 && bytes[2] == 0x46 && bytes[3] == 0x38 {
      return ("image/gif", false)
    }
    if bytes.count >= 12 && bytes[0] == 0x52 && bytes[1] == 0x49 && bytes[2] == 0x46 && bytes[3] == 0x46 &&
       bytes[8] == 0x57 && bytes[9] == 0x45 && bytes[10] == 0x42 && bytes[11] == 0x50 {
      return ("image/webp", false)
    }
    if bytes.count >= 12 && bytes[4] == 0x66 && bytes[5] == 0x74 && bytes[6] == 0x79 && bytes[7] == 0x70 {
      return ("image/heic", false)
    }
    if let h = hint, !h.isEmpty {
      return (h, h == "application/pdf")
    }
    return ("application/octet-stream", false)
  }
}
