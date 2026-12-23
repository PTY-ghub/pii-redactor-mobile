import Flutter
import Foundation
import Photos
import PhotosUI
import UIKit
import UniformTypeIdentifiers
import os

/// iOS Pigeon CoreHostApi implementation with dual-queue scheduling:
/// - Serial `mediaQueue` for decode, PDF render, burn-in, handle lifecycle, and Keychain.
/// - Swift Cooperative Pool (`Task.detached`) for Vision inference (in `VisionInferenceService`).
/// - System global concurrent queue for PBKDF2 `.piivault` backup derivation.
final class IosCoreBridgePlugin: NSObject, CoreHostApi, PHPickerViewControllerDelegate, UIDocumentPickerDelegate {
  static let vaultBackupMaxBytes = 2 * 1024 * 1024

  let registry = IosSourceRegistry()
  lazy var imageCodec = ImageIoCodecAndBurnIn(registry: registry)
  lazy var pdfRenderer = PdfPageRenderer(registry: registry, imageCodec: imageCodec)
  lazy var visionService = VisionInferenceService(registry: registry)
  let vaultBridge = VaultKeychainBridge()

  private let intakeApi: NativeIntakeFlutterApi
  private let mediaQueue = DispatchQueue(label: "io.piiredactor.mobile.media", qos: .userInitiated)
  private let pbkdf2Queue = DispatchQueue.global(qos: .userInitiated)

  private struct IntakeState {
    var isFlutterIntakeReady = false
    var pendingHandles: [Int64] = []
    var hasPendingClipboardPaste = false
  }
  private let intakeLock = OSAllocatedUnfairLock(initialState: IntakeState())

  private enum ActiveDocumentPickerMode {
    case media((Result<[Int64], Error>) -> Void)
    case vaultBackupRead((Result<String?, Error>) -> Void)
    case exportSave(String, (Result<String, Error>) -> Void)
  }

  private var pendingPhotoPickCompletion: ((Result<[Int64], Error>) -> Void)?
  private var activeDocPickerMode: ActiveDocumentPickerMode?

  init(intakeApi: NativeIntakeFlutterApi) {
    self.intakeApi = intakeApi
    super.init()
  }

  // MARK: - Sandbox Backup Exclusion

  static func excludeSandboxDirectoriesFromBackup() {
    let fm = FileManager.default
    var urls: [URL] = []
    if let docs = fm.urls(for: .documentDirectory, in: .userDomainMask).first {
      urls.append(docs)
    }
    if let appSup = fm.urls(for: .applicationSupportDirectory, in: .userDomainMask).first {
      try? fm.createDirectory(at: appSup, withIntermediateDirectories: true)
      urls.append(appSup)
    }
    if let caches = fm.urls(for: .cachesDirectory, in: .userDomainMask).first {
      urls.append(caches)
    }
    urls.append(fm.temporaryDirectory)

    for var u in urls {
      var values = URLResourceValues()
      values.isExcludedFromBackup = true
      try? u.setResourceValues(values)
    }
  }

  // MARK: - External URL, Clipboard & UIPasteControl Intake

  func handleIncomingExternalURL(_ url: URL, isColdLaunch: Bool) {
    if url.scheme?.lowercased() == "piiredactor" {
      if url.host?.lowercased() == "paste" {
        let shouldReadNow = intakeLock.withLock { st -> Bool in
          if !isColdLaunch && st.isFlutterIntakeReady {
            return true
          }
          st.hasPendingClipboardPaste = true
          return false
        }
        if shouldReadNow {
          DispatchQueue.main.async { [weak self] in
            self?.attemptActiveClipboardPasteAndPush()
          }
        }
      }
      return
    }

    guard url.isFileURL else { return }
    let inboxPath = IosSourceRegistry.documentsInboxURL().standardizedFileURL.path
    let urlPath = url.standardizedFileURL.path
    let isInboxFile = urlPath.hasPrefix(inboxPath)

    mediaQueue.async { [weak self] in
      guard let self = self else { return }
      do {
        let handle: Int64
        if isInboxFile {
          handle = try self.registry.registerInboxFileURL(url)
        } else {
          handle = try self.registry.registerPickedFileURL(url, requiresSecurityScope: true)
        }
        self.enqueueOrDeliverHandles([handle])
      } catch let err as PigeonError {
        self.notifyIntakeError(err.code)
      } catch {
        self.notifyIntakeError("ERR_MEDIA_CORRUPT")
      }
    }
  }

  func flushPendingClipboardPasteIfActive() {
    let shouldFlush = intakeLock.withLock { st -> Bool in
      guard st.isFlutterIntakeReady && st.hasPendingClipboardPaste else { return false }
      st.hasPendingClipboardPaste = false
      return true
    }
    guard shouldFlush else { return }
    DispatchQueue.main.async { [weak self] in
      self?.attemptActiveClipboardPasteAndPush()
    }
  }

  private func attemptActiveClipboardPasteAndPush() {
    guard UIApplication.shared.applicationState == .active else {
      intakeLock.withLock { $0.hasPendingClipboardPaste = true }
      return
    }
    guard let data = readClipboardImageDataOnMainThread() else {
      notifyIntakeError("ERR_CLIPBOARD_EMPTY_OR_DENIED")
      return
    }
    mediaQueue.async { [weak self] in
      guard let self = self else { return }
      do {
        let handle = try self.registry.registerData(data, mimeHint: "image/png")
        self.enqueueOrDeliverHandles([handle])
      } catch let err as PigeonError {
        self.notifyIntakeError(err.code)
      } catch {
        self.notifyIntakeError("ERR_CLIPBOARD_EMPTY_OR_DENIED")
      }
    }
  }

  func ingestImageItemProvider(_ provider: NSItemProvider) {
    provider.loadDataRepresentation(forTypeIdentifier: UTType.image.identifier) { [weak self] data, _ in
      guard let self = self else { return }
      guard let imgData = data, !imgData.isEmpty else {
        self.notifyIntakeError("ERR_CLIPBOARD_EMPTY_OR_DENIED")
        return
      }
      self.mediaQueue.async {
        do {
          let handle = try self.registry.registerData(imgData, mimeHint: "image/png")
          self.enqueueOrDeliverHandles([handle])
        } catch let err as PigeonError {
          self.notifyIntakeError(err.code)
        } catch {
          self.notifyIntakeError("ERR_MEDIA_CORRUPT")
        }
      }
    }
  }

  func notifyIntakeError(_ errorCode: String) {
    let ready = intakeLock.withLock { $0.isFlutterIntakeReady }
    guard ready else { return }
    DispatchQueue.main.async { [weak self] in
      self?.intakeApi.onIntakeError(errorCode: errorCode) { _ in }
    }
  }

  private func enqueueOrDeliverHandles(_ handles: [Int64]) {
    guard !handles.isEmpty else { return }
    let deliverNow = intakeLock.withLock { st -> Bool in
      if st.isFlutterIntakeReady {
        return true
      }
      st.pendingHandles.append(contentsOf: handles)
      return false
    }
    if deliverNow {
      DispatchQueue.main.async { [weak self] in
        self?.intakeApi.onIncomingIntakeHandles(sourceHandles: handles) { _ in }
      }
    }
  }

  private func readClipboardImageDataOnMainThread() -> Data? {
    let pb = UIPasteboard.general
    if let data = pb.data(forPasteboardType: UTType.png.identifier), !data.isEmpty {
      return data
    }
    if let data = pb.data(forPasteboardType: UTType.jpeg.identifier), !data.isEmpty {
      return data
    }
    if let data = pb.data(forPasteboardType: UTType.heic.identifier), !data.isEmpty {
      return data
    }
    if let data = pb.data(forPasteboardType: UTType.image.identifier), !data.isEmpty {
      return data
    }
    if let img = pb.image, let png = img.pngData(), !png.isEmpty {
      return png
    }
    return nil
  }

  // MARK: - Helper Dispatch

  private func runMedia<T>(
    completion: @escaping (Result<T, Error>) -> Void,
    block: @escaping () throws -> T
  ) {
    mediaQueue.async {
      let result: Result<T, Error>
      do {
        result = .success(try block())
      } catch let err as PigeonError {
        result = .failure(err)
      } catch {
        result = .failure(IosBridgeError.make("ERR_UNKNOWN_NATIVE", "Native media error"))
      }
      DispatchQueue.main.async {
        completion(result)
      }
    }
  }

  // MARK: - CoreHostApi Implementation

  func getRuntimePaths(completion: @escaping (Result<RuntimePathsDto, Error>) -> Void) {
    runMedia(completion: completion) {
      RuntimePathsDto(
        modelsDir: "",
        dataDir: IosSourceRegistry.appDataRootURL().path,
        cacheDir: IosSourceRegistry.appCacheRootURL().path
      )
    }
  }

  func pickMediaSources(
    allowMultiple: Bool,
    kind: MediaPickKind,
    completion: @escaping (Result<[Int64], Error>) -> Void
  ) {
    DispatchQueue.main.async { [weak self] in
      guard let self = self, let presenter = SceneDelegate.topViewController() else {
        completion(.success([]))
        return
      }

      if kind == .photos {
        self.pendingPhotoPickCompletion?(.success([]))
        self.pendingPhotoPickCompletion = completion
        var config = PHPickerConfiguration(photoLibrary: .shared())
        config.filter = .images
        config.selectionLimit = allowMultiple ? 9 : 1
        config.preferredAssetRepresentationMode = .current
        let picker = PHPickerViewController(configuration: config)
        picker.delegate = self
        presenter.present(picker, animated: true)
      } else {
        self.cancelActiveDocPickerIfNeeded()
        self.activeDocPickerMode = .media(completion)
        let types: [UTType] = (kind == .documents) ? [.pdf, .image] : [.image, .pdf]
        let picker = UIDocumentPickerViewController(forOpeningContentTypes: types, asCopy: false)
        picker.allowsMultipleSelection = allowMultiple
        picker.delegate = self
        presenter.present(picker, animated: true)
      }
    }
  }

  func consumePendingIntakeHandles(completion: @escaping (Result<[Int64], Error>) -> Void) {
    let snapshot = intakeLock.withLock { st -> (handles: [Int64], pastePending: Bool) in
      st.isFlutterIntakeReady = true
      let drained = st.pendingHandles
      st.pendingHandles.removeAll()
      let paste = st.hasPendingClipboardPaste
      st.hasPendingClipboardPaste = false
      return (drained, paste)
    }

    if !snapshot.pastePending {
      DispatchQueue.main.async {
        completion(.success(snapshot.handles))
      }
      return
    }

    DispatchQueue.main.async { [weak self] in
      guard let self = self else {
        completion(.success(snapshot.handles))
        return
      }
      guard UIApplication.shared.applicationState == .active else {
        self.intakeLock.withLock { $0.hasPendingClipboardPaste = true }
        completion(.success(snapshot.handles))
        return
      }
      guard let clipData = self.readClipboardImageDataOnMainThread() else {
        // Report clipboard error without dropping valid file handles.
        self.notifyIntakeError("ERR_CLIPBOARD_EMPTY_OR_DENIED")
        completion(.success(snapshot.handles))
        return
      }
      self.mediaQueue.async {
        var combined = snapshot.handles
        do {
          let h = try self.registry.registerData(clipData, mimeHint: "image/png")
          combined.append(h)
        } catch let err as PigeonError {
          self.notifyIntakeError(err.code)
        } catch {
          self.notifyIntakeError("ERR_CLIPBOARD_EMPTY_OR_DENIED")
        }
        DispatchQueue.main.async {
          completion(.success(combined))
        }
      }
    }
  }

  func importImageFromClipboard(completion: @escaping (Result<Int64?, Error>) -> Void) {
    DispatchQueue.main.async { [weak self] in
      guard let self = self else {
        completion(.success(nil))
        return
      }
      guard let data = self.readClipboardImageDataOnMainThread() else {
        completion(.success(nil))
        return
      }
      self.runMedia(completion: completion) {
        try self.registry.registerData(data, mimeHint: "image/png")
      }
    }
  }

  func capturePaperDocumentInMemory(completion: @escaping (Result<Int64?, Error>) -> Void) {
    DispatchQueue.main.async {
      completion(.success(nil))
    }
  }

  func authenticateForVaultReveal(reason: String, completion: @escaping (Result<Bool, Error>) -> Void) {
    vaultBridge.authenticateForVaultReveal(reason: reason) { ok in
      completion(.success(ok))
    }
  }

  func probeMediaHeader(sourceHandle: Int64, completion: @escaping (Result<MediaHeaderDto, Error>) -> Void) {
    runMedia(completion: completion) {
      let entry = try self.registry.sourceEntry(for: sourceHandle)
      if entry.isPdf {
        return try self.pdfRenderer.probePdfHeader(entry: entry)
      }
      return try self.imageCodec.probeImageHeader(entry: entry)
    }
  }

  func disposeSourceHandle(sourceHandle: Int64, completion: @escaping (Result<Void, Error>) -> Void) {
    runMedia(completion: completion) {
      self.registry.disposeSourceHandle(sourceHandle)
    }
  }

  func decodeInferenceFrame(
    sourceHandle: Int64,
    spec: FrameDecodeSpecDto,
    completion: @escaping (Result<FrameInfoDto, Error>) -> Void
  ) {
    runMedia(completion: completion) {
      let entry = try self.registry.sourceEntry(for: sourceHandle)
      let cgImage: CGImage
      if entry.isPdf {
        cgImage = try self.pdfRenderer.decodePdfPageImage(
          entry: entry,
          pageIndex: Int(spec.pageIndex),
          maxLongEdge: Int(spec.maxLongEdge)
        )
      } else {
        cgImage = try self.imageCodec.decodeImageFrame(entry: entry, spec: spec)
      }
      return self.registry.registerFrame(cgImage)
    }
  }

  func extractFrameProxyRgb(
    frameHandle: Int64,
    maxWidth: Int64,
    completion: @escaping (Result<ProxyRgbDto?, Error>) -> Void
  ) {
    runMedia(completion: completion) {
      guard let img = self.registry.frameImage(for: frameHandle) else {
        return nil
      }
      return self.imageCodec.extractProxyRgb(from: img, maxWidth: Int(maxWidth))
    }
  }

  func releaseFrame(frameHandle: Int64, completion: @escaping (Result<Void, Error>) -> Void) {
    runMedia(completion: completion) {
      self.registry.releaseFrame(frameHandle)
    }
  }

  func decodePreviewTile(
    sourceHandle: Int64,
    spec: FrameDecodeSpecDto,
    completion: @escaping (Result<FlutterStandardTypedData, Error>) -> Void
  ) {
    runMedia(completion: completion) {
      let entry = try self.registry.sourceEntry(for: sourceHandle)
      let jpeg: Data
      if entry.isPdf {
        jpeg = try self.pdfRenderer.decodePdfPreviewJpeg(
          entry: entry,
          pageIndex: Int(spec.pageIndex),
          maxLongEdge: Int(spec.maxLongEdge)
        )
      } else {
        jpeg = try self.imageCodec.decodeImagePreviewJpeg(entry: entry, spec: spec)
      }
      return FlutterStandardTypedData(bytes: jpeg)
    }
  }

  func commitImageBurnIn(
    sourceHandle: Int64,
    masks: [NormalizedBoxDto],
    outPath: String,
    maxLongEdge: Int64,
    jpegQuality: Int64,
    asPng: Bool,
    completion: @escaping (Result<Void, Error>) -> Void
  ) {
    runMedia(completion: completion) {
      let entry = try self.registry.sourceEntry(for: sourceHandle)
      try self.imageCodec.commitImageBurnIn(
        entry: entry,
        masks: masks,
        outPath: outPath,
        maxLongEdge: Int(maxLongEdge),
        jpegQuality: Int(jpegQuality),
        asPng: asPng
      )
    }
  }

  func renderBurnedTileRgb(
    sourceHandle: Int64,
    cropTop: Int64,
    cropHeight: Int64,
    masks: [NormalizedBoxDto],
    completion: @escaping (Result<FlutterStandardTypedData, Error>) -> Void
  ) {
    runMedia(completion: completion) {
      let entry = try self.registry.sourceEntry(for: sourceHandle)
      let rgb = try self.imageCodec.renderBurnedTileRgb(
        entry: entry,
        cropTop: Int(cropTop),
        cropHeight: Int(cropHeight),
        masks: masks
      )
      return FlutterStandardTypedData(bytes: rgb)
    }
  }

  func renderPdfPageJpegWithMasks(
    sourceHandle: Int64,
    pageIndex: Int64,
    masks: [NormalizedBoxDto],
    maxDpi: Int64,
    jpegQuality: Int64,
    completion: @escaping (Result<PageJpegResultDto, Error>) -> Void
  ) {
    runMedia(completion: completion) {
      let entry = try self.registry.sourceEntry(for: sourceHandle)
      return try self.pdfRenderer.renderPdfPageJpegWithMasks(
        entry: entry,
        pageIndex: Int(pageIndex),
        masks: masks,
        maxDpi: Int(maxDpi),
        jpegQuality: Int(jpegQuality)
      )
    }
  }

  func loadEncryptedVaultJson(completion: @escaping (Result<String?, Error>) -> Void) {
    runMedia(completion: completion) {
      try self.vaultBridge.loadPlaintextJson()
    }
  }

  func saveEncryptedVaultJson(plainJson: String, completion: @escaping (Result<Void, Error>) -> Void) {
    runMedia(completion: completion) {
      try self.vaultBridge.savePlaintextJson(plainJson)
    }
  }

  func resetEncryptedVault(completion: @escaping (Result<Void, Error>) -> Void) {
    runMedia(completion: completion) {
      self.vaultBridge.resetVault()
    }
  }

  func sealVaultBackup(
    plainJson: String,
    passphrase: String,
    completion: @escaping (Result<String, Error>) -> Void
  ) {
    pbkdf2Queue.async {
      let res: Result<String, Error>
      do {
        res = .success(try PiiVaultBackupCrypto.seal(plainJson: plainJson, passphrase: passphrase))
      } catch let err as PigeonError {
        res = .failure(err)
      } catch {
        res = .failure(IosBridgeError.make("ERR_VAULT_BACKUP_AUTH_FAILED", "Seal backup failed"))
      }
      DispatchQueue.main.async { completion(res) }
    }
  }

  func openVaultBackup(
    envelopeJson: String,
    passphrase: String,
    completion: @escaping (Result<String, Error>) -> Void
  ) {
    pbkdf2Queue.async {
      let res: Result<String, Error>
      do {
        res = .success(try PiiVaultBackupCrypto.open(envelopeJson: envelopeJson, passphrase: passphrase))
      } catch let err as PigeonError {
        res = .failure(err)
      } catch {
        res = .failure(IosBridgeError.make("ERR_VAULT_BACKUP_AUTH_FAILED", "Open backup failed"))
      }
      DispatchQueue.main.async { completion(res) }
    }
  }

  func pickAndReadVaultBackupEnvelope(completion: @escaping (Result<String?, Error>) -> Void) {
    DispatchQueue.main.async { [weak self] in
      guard let self = self, let presenter = SceneDelegate.topViewController() else {
        completion(.success(nil))
        return
      }
      self.cancelActiveDocPickerIfNeeded()
      self.activeDocPickerMode = .vaultBackupRead(completion)
      // Use [.item] fallback so cross-platform .piivault files are never greyed out in Files app.
      let picker = UIDocumentPickerViewController(forOpeningContentTypes: [.item], asCopy: false)
      picker.allowsMultipleSelection = false
      picker.delegate = self
      presenter.present(picker, animated: true)
    }
  }

  func getProvisioningStatus(completion: @escaping (Result<ProvisioningStatusDto?, Error>) -> Void) {
    runMedia(completion: completion) {
      ProvisioningProfileInspector.inspectCurrentBundle()
    }
  }

  func shareExportFiles(
    paths: [String],
    mimeType: String,
    completion: @escaping (Result<Void, Error>) -> Void
  ) {
    DispatchQueue.main.async {
      guard let presenter = SceneDelegate.topViewController() else {
        completion(.failure(IosBridgeError.make("ERR_EXPORT_WRITE_FAILED", "No active view controller")))
        return
      }
      let urls = paths.map { URL(fileURLWithPath: $0) }
      let activityVC = UIActivityViewController(activityItems: urls, applicationActivities: nil)
      if let pop = activityVC.popoverPresentationController, let anchor = SceneDelegate.popoverAnchorView() {
        pop.sourceView = anchor
        pop.sourceRect = CGRect(x: anchor.bounds.midX, y: anchor.bounds.maxY - 60, width: 1, height: 1)
      }
      // NEVER delete exported files inside completionWithItemsHandler (AirDrop/WeChat may copy asynchronously);
      // 5-minute sweepExpiredCache handles cleanup safely.
      presenter.present(activityVC, animated: true) {
        completion(.success(()))
      }
    }
  }

  func copyImageSensitive(path: String, completion: @escaping (Result<Void, Error>) -> Void) {
    mediaQueue.async {
      do {
        let url = URL(fileURLWithPath: path)
        let data = try Data(contentsOf: url)
        let typeId = path.lowercased().hasSuffix(".png") ? UTType.png.identifier : UTType.jpeg.identifier
        let expiration = Date().addingTimeInterval(300)
        DispatchQueue.main.async {
          UIPasteboard.general.setItems(
            [[typeId: data]],
            options: [
              .localOnly: true,
              .expirationDate: expiration,
            ]
          )
          completion(.success(()))
        }
      } catch {
        DispatchQueue.main.async {
          completion(.failure(IosBridgeError.make("ERR_EXPORT_WRITE_FAILED", "Failed to copy image to clipboard")))
        }
      }
    }
  }

  func saveToPublicStorage(
    path: String,
    mimeType: String,
    completion: @escaping (Result<String, Error>) -> Void
  ) {
    let url = URL(fileURLWithPath: path)
    let filename = url.lastPathComponent

    if mimeType.hasPrefix("image/") {
      DispatchQueue.main.async {
        SceneDelegate.isSystemAuthDialogInFlight = true
        PHPhotoLibrary.requestAuthorization(for: .addOnly) { status in
          DispatchQueue.main.async {
            SceneDelegate.isSystemAuthDialogInFlight = false
          }
          guard status == .authorized || status == .limited else {
            DispatchQueue.main.async {
              completion(.failure(IosBridgeError.make("ERR_PHOTO_SAVE_DENIED", "Photo addOnly permission denied")))
            }
            return
          }
          PHPhotoLibrary.shared().performChanges({
            let req = PHAssetCreationRequest.forAsset()
            req.addResource(with: .photo, fileURL: url, options: nil)
          }) { ok, err in
            DispatchQueue.main.async {
              if ok {
                completion(.success(filename))
              } else {
                let code = (err as NSError?)?.code
                completion(.failure(IosBridgeError.make(
                  "ERR_EXPORT_WRITE_FAILED",
                  "Failed to save image to Photos",
                  osStatus: code.map { Int32($0) }
                )))
              }
            }
          }
        }
      }
      return
    }

    // Non-image files (application/pdf, application/octet-stream .piivault) export to Files app.
    DispatchQueue.main.async { [weak self] in
      guard let self = self, let presenter = SceneDelegate.topViewController() else {
        completion(.failure(IosBridgeError.make("ERR_EXPORT_WRITE_FAILED", "No active view controller")))
        return
      }
      self.cancelActiveDocPickerIfNeeded()
      self.activeDocPickerMode = .exportSave(filename, completion)
      let picker = UIDocumentPickerViewController(forExporting: [url], asCopy: true)
      picker.delegate = self
      presenter.present(picker, animated: true)
    }
  }

  func sweepExpiredCache(
    activeSessionId: String?,
    forceAll: Bool,
    completion: @escaping (Result<CacheStatsDto, Error>) -> Void
  ) {
    runMedia(completion: completion) {
      self.registry.sweepExpiredCache(activeSessionId: activeSessionId, forceAll: forceAll)
    }
  }

  // MARK: - PHPickerViewControllerDelegate

  func picker(_ picker: PHPickerViewController, didFinishPicking results: [PHPickerResult]) {
    picker.dismiss(animated: true)
    let cb = pendingPhotoPickCompletion
    pendingPhotoPickCompletion = nil
    guard let completion = cb else { return }

    if results.isEmpty {
      completion(.success([]))
      return
    }

    let group = DispatchGroup()
    let handleLock = OSAllocatedUnfairLock(initialState: [(Int, Int64)]())
    let errorLock = OSAllocatedUnfairLock(initialState: Optional<Error>.none)

    for (idx, item) in results.enumerated() {
      let provider = item.itemProvider
      guard provider.hasItemConformingToTypeIdentifier(UTType.image.identifier) else { continue }
      group.enter()
      provider.loadFileRepresentation(forTypeIdentifier: UTType.image.identifier) { [weak self] fileURL, err in
        defer { group.leave() }
        guard let self = self else { return }
        if let err = err {
          errorLock.withLock { if $0 == nil { $0 = err } }
          return
        }
        guard let srcURL = fileURL else { return }
        // Must synchronously copy/read before loadFileRepresentation callback returns.
        do {
          let handle = try self.registry.registerPickedFileURL(srcURL, requiresSecurityScope: false)
          handleLock.withLock { $0.append((idx, handle)) }
        } catch {
          errorLock.withLock { if $0 == nil { $0 = error } }
        }
      }
    }

    group.notify(queue: .main) {
      let sortedHandles = handleLock.withLock { pairs in
        pairs.sorted { $0.0 < $1.0 }.map { $0.1 }
      }
      if !sortedHandles.isEmpty {
        completion(.success(sortedHandles))
      } else if let err = errorLock.withLock({ $0 }) as? PigeonError {
        completion(.failure(err))
      } else {
        completion(.failure(IosBridgeError.make("ERR_MEDIA_CORRUPT", "Unable to load selected photos")))
      }
    }
  }

  // MARK: - UIDocumentPickerDelegate

  private func cancelActiveDocPickerIfNeeded() {
    guard let prev = activeDocPickerMode else { return }
    activeDocPickerMode = nil
    switch prev {
    case .media(let cb):
      cb(.success([]))
    case .vaultBackupRead(let cb):
      cb(.success(nil))
    case .exportSave(_, let cb):
      cb(.failure(IosBridgeError.make("ERR_EXPORT_WRITE_FAILED", "Export cancelled")))
    }
  }

  func documentPickerWasCancelled(_ controller: UIDocumentPickerViewController) {
    guard let mode = activeDocPickerMode else { return }
    activeDocPickerMode = nil
    switch mode {
    case .media(let cb):
      cb(.success([]))
    case .vaultBackupRead(let cb):
      cb(.success(nil))
    case .exportSave(_, let cb):
      cb(.failure(IosBridgeError.make("ERR_EXPORT_WRITE_FAILED", "Export cancelled")))
    }
  }

  func documentPicker(_ controller: UIDocumentPickerViewController, didPickDocumentsAt urls: [URL]) {
    guard let mode = activeDocPickerMode else { return }
    activeDocPickerMode = nil

    switch mode {
    case .media(let cb):
      if urls.isEmpty {
        cb(.success([]))
        return
      }
      runMedia(completion: cb) {
        var handles: [Int64] = []
        var firstError: Error?
        for url in urls {
          do {
            handles.append(try self.registry.registerPickedFileURL(url, requiresSecurityScope: true))
          } catch {
            if firstError == nil { firstError = error }
          }
        }
        if handles.isEmpty, let err = firstError {
          throw err
        }
        return handles
      }

    case .vaultBackupRead(let cb):
      guard let url = urls.first else {
        cb(.success(nil))
        return
      }
      runMedia(completion: cb) {
        try self.readVaultBackupEnvelope(from: url)
      }

    case .exportSave(let filename, let cb):
      cb(.success(filename))
    }
  }

  private func readVaultBackupEnvelope(from url: URL) throws -> String {
    let accessed = url.startAccessingSecurityScopedResource()
    defer {
      if accessed {
        url.stopAccessingSecurityScopedResource()
      }
    }

    if let vals = try? url.resourceValues(forKeys: [.ubiquitousItemDownloadingStatusKey]),
       let st = vals.ubiquitousItemDownloadingStatus,
       st == .notDownloaded {
      throw IosBridgeError.make("ERR_ICLOUD_NOT_DOWNLOADED", "Offline iCloud backup not downloaded")
    }

    var coordErr: NSError?
    var outString: String?
    var innerErr: Error?

    let coordinator = NSFileCoordinator(filePresenter: nil)
    coordinator.coordinate(readingItemAt: url, options: .withoutChanges, error: &coordErr) { coordURL in
      do {
        let fh = try FileHandle(forReadingFrom: coordURL)
        defer { try? fh.close() }
        var buf = Data()
        while true {
          let chunk = try fh.read(upToCount: 64 * 1024) ?? Data()
          if chunk.isEmpty { break }
          if buf.count + chunk.count > Self.vaultBackupMaxBytes {
            throw IosBridgeError.make("ERR_FILE_TOO_LARGE", "Vault backup exceeds 2 MB limit")
          }
          buf.append(chunk)
        }
        guard let str = String(data: buf, encoding: .utf8) else {
          throw IosBridgeError.make("ERR_VAULT_BACKUP_AUTH_FAILED", "Vault backup is not valid UTF-8")
        }
        outString = str
      } catch {
        innerErr = error
      }
    }

    if let err = innerErr { throw err }
    if let err = coordErr {
      throw IosBridgeError.make("ERR_VAULT_BACKUP_AUTH_FAILED", "Failed to read backup", osStatus: Int32(err.code))
    }
    guard let s = outString else {
      throw IosBridgeError.make("ERR_VAULT_BACKUP_AUTH_FAILED", "Empty backup file")
    }
    return s
  }
}
