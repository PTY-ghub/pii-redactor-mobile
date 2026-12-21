import CoreGraphics
import Darwin.Mach
import Flutter
import Foundation
import ImageIO
import PhotosUI
import Security
import UIKit
import os

final class Phase0ProbeBridge: NSObject, PHPickerViewControllerDelegate {
  static let shared = Phase0ProbeBridge()

  private var channel: FlutterMethodChannel?
  private var pendingPickerResult: FlutterResult?
  private let mediaQueue = DispatchQueue(label: "io.piiredactor.mobile.phase0.media", qos: .userInitiated)

  // Held open to test completeUnlessOpen + .alwaysMapped across 30s lock/unlock (Probe 3).
  private let mappedLock = OSAllocatedUnfairLock<(fileHandle: FileHandle, data: Data, width: Int, height: Int)?>(initialState: nil)

  func register(with messenger: FlutterBinaryMessenger) {
    let ch = FlutterMethodChannel(
      name: "io.piiredactor.mobile/phase0_probe",
      binaryMessenger: messenger
    )
    ch.setMethodCallHandler { [weak self] call, result in
      self?.handle(call: call, result: result)
    }
    self.channel = ch
  }

  private func handle(call: FlutterMethodCall, result: @escaping FlutterResult) {
    switch call.method {
    case "getProbeStatus":
      mediaQueue.async {
        let payload = self.collectProbeStatus()
        DispatchQueue.main.async { result(payload) }
      }
    case "pickPhotoAndRunVision":
      DispatchQueue.main.async {
        self.presentPhotoPicker(result: result)
      }
    case "runSyntheticLongImageStress":
      mediaQueue.async {
        self.runSyntheticLongImageStress(result: result)
      }
    case "verifyMappedRasterAfterLock":
      mediaQueue.async {
        let payload = self.verifyMappedRasterAfterLock()
        DispatchQueue.main.async { result(payload) }
      }
    default:
      result(FlutterMethodNotImplemented)
    }
  }

  func emitPasteError(_ code: String) {
    DispatchQueue.main.async { [weak self] in
      self?.channel?.invokeMethod("onPasteProbeError", arguments: ["errorCode": code])
    }
  }

  func handlePastedImageData(_ data: Data) {
    mediaQueue.async {
      let telemetry = self.decodeAndRunVision(data: data, sourceTag: "paste_control")
      DispatchQueue.main.async { [weak self] in
        self?.channel?.invokeMethod("onPasteProbeResult", arguments: telemetry)
      }
    }
  }

  private func presentPhotoPicker(result: @escaping FlutterResult) {
    guard let topVC = SceneDelegate.topViewController() else {
      result(FlutterError(code: "NO_VC", message: "No active view controller", details: nil))
      return
    }
    pendingPickerResult = result
    var config = PHPickerConfiguration(photoLibrary: .shared())
    config.selectionLimit = 1
    config.filter = .images
    let picker = PHPickerViewController(configuration: config)
    picker.delegate = self
    topVC.present(picker, animated: true)
  }

  func picker(_ picker: PHPickerViewController, didFinishPicking results: [PHPickerResult]) {
    picker.dismiss(animated: true)
    guard let callback = pendingPickerResult else { return }
    pendingPickerResult = nil

    guard let item = results.first else {
      callback(["cancelled": true])
      return
    }
    let provider = item.itemProvider
    guard provider.hasItemConformingToTypeIdentifier("public.image") else {
      callback(FlutterError(code: "ERR_MEDIA_CORRUPT", message: "Not an image", details: nil))
      return
    }

    provider.loadDataRepresentation(forTypeIdentifier: "public.image") { [weak self] data, error in
      guard let self = self, error == nil, let data = data, !data.isEmpty else {
        DispatchQueue.main.async {
          callback(FlutterError(code: "ERR_MEDIA_CORRUPT", message: "Failed to read image", details: nil))
        }
        return
      }
      self.mediaQueue.async {
        let telemetry = self.decodeAndRunVision(data: data, sourceTag: "phpicker")
        DispatchQueue.main.async { callback(telemetry) }
      }
    }
  }

  private func decodeAndRunVision(data: Data, sourceTag: String) -> [String: Any] {
    let memBefore = currentPhysFootprintMB()
    var peakMem = memBefore

    let cgImage: CGImage? = autoreleasepool {
      guard let source = CGImageSourceCreateWithData(data as CFData, nil) else { return nil }
      let options: [CFString: Any] = [
        kCGImageSourceCreateThumbnailFromImageAlways: true,
        kCGImageSourceCreateThumbnailWithTransform: true,
        kCGImageSourceThumbnailMaxPixelSize: 2240,
        kCGImageSourceShouldCacheImmediately: true,
      ]
      return CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary)
    }

    peakMem = max(peakMem, currentPhysFootprintMB())
    guard let image = cgImage else {
      return ["errorCode": "ERR_MEDIA_CORRUPT", "source": sourceTag]
    }

    let sem = DispatchSemaphore(value: 0)
    var visionResult: Phase0VisionResult?
    var visionErr: String?

    Task.detached(priority: .userInitiated) {
      do {
        visionResult = try await Phase0VisionService.shared.detect(cgImage: image, forceFast: false)
      } catch {
        visionErr = String(describing: error)
      }
      sem.signal()
    }
    sem.wait()

    peakMem = max(peakMem, currentPhysFootprintMB())
    guard let vr = visionResult else {
      return [
        "errorCode": "ERR_VISION_INFERENCE_FAILED",
        "detail": visionErr ?? "unknown",
        "source": sourceTag,
      ]
    }

    let imgW = Double(image.width)
    let imgH = Double(image.height)
    let headerConfs = vr.tokens
      .filter { ($0.y0 + $0.y1) * 0.5 < imgH * 0.15 }
      .map { $0.confidence }
      .sorted()
    let allConfs = vr.tokens.map { $0.confidence }.sorted()

    // Heuristic: wide line (>55% width) containing >= 2 colons or >= 2 large internal char gaps.
    var multiColCandidates = 0
    for token in vr.tokens {
      let widthRatio = (token.x1 - token.x0) / max(1.0, imgW)
      if widthRatio > 0.55 {
        let colonCount = token.text.filter { $0 == ":" || $0 == "：" }.count
        if colonCount >= 2 {
          multiColCandidates += 1
        }
      }
    }

    return [
      "source": sourceTag,
      "width": image.width,
      "height": image.height,
      "elapsedMs": vr.elapsedMs,
      "usedFastFallback": vr.usedFastFallback,
      "tokenCount": vr.tokens.count,
      "faceCount": vr.faceCount,
      "barcodeCount": vr.barcodeCount,
      "headerTokenCount": headerConfs.count,
      "headerConfMin": headerConfs.first ?? -1.0,
      "headerConfP10": percentile(headerConfs, 0.10),
      "headerConfP50": percentile(headerConfs, 0.50),
      "allConfP10": percentile(allConfs, 0.10),
      "multiColWideTokenCount": multiColCandidates,
      "physFootprintBeforeMB": round2(memBefore),
      "physFootprintPeakMB": round2(peakMem),
      "inFlightHungAccurateCount": Phase0VisionService.shared.inFlightHungAccurateCount,
    ]
  }

  private func runSyntheticLongImageStress(result: @escaping FlutterResult) {
    let width = 1290
    let height = 32000
    let bandHeight = 2048
    let overlap = 256
    let bytesPerRow = width * 4

    let memBefore = currentPhysFootprintMB()
    var peakMem = memBefore

    let tmpUrl = FileManager.default.temporaryDirectory
      .appendingPathComponent("phase0_raster_\(UUID().uuidString).raw")

    do {
      FileManager.default.createFile(
        atPath: tmpUrl.path,
        contents: nil,
        attributes: [.protectionKey: FileProtectionType.completeUnlessOpen]
      )
      let writeHandle = try FileHandle(forWritingTo: tmpUrl)
      let colorSpace = CGColorSpaceCreateDeviceRGB()

      var y = 0
      while y < height {
        let h = min(bandHeight, height - y)
        try autoreleasepool {
          guard let ctx = CGContext(
            data: nil,
            width: width,
            height: h,
            bitsPerComponent: 8,
            bytesPerRow: bytesPerRow,
            space: colorSpace,
            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
          ), let basePtr = ctx.data else {
            throw NSError(domain: "Phase0", code: 1)
          }
          ctx.setFillColor(red: 0.96, green: 0.95, blue: 0.93, alpha: 1.0)
          ctx.fill(CGRect(x: 0, y: 0, width: width, height: h))
          ctx.setFillColor(red: 0.12, green: 0.12, blue: 0.12, alpha: 1.0)
          ctx.fill(CGRect(x: 40, y: 40, width: 420, height: 28))
          let bandData = Data(bytesNoCopy: basePtr, count: bytesPerRow * h, deallocator: .none)
          try writeHandle.write(contentsOf: bandData)
        }
        peakMem = max(peakMem, currentPhysFootprintMB())
        y += h
      }
      try writeHandle.close()

      let readHandle = try FileHandle(forReadingFrom: tmpUrl)
      let mappedData = try Data(contentsOf: tmpUrl, options: .alwaysMapped)
      try? FileManager.default.removeItem(at: tmpUrl) // Immediate unlink!

      mappedLock.withLock {
        $0 = (fileHandle: readHandle, data: mappedData, width: width, height: height)
      }

      let memAfterWrite = currentPhysFootprintMB()
      peakMem = max(peakMem, memAfterWrite)

      let startNs = DispatchTime.now().uptimeNanoseconds
      var tileCount = 0
      var fastFallbackCount = 0
      var forceFast = false
      var tileTop = 0
      let step = bandHeight - overlap

      while tileTop < height {
        let tileH = min(bandHeight, height - tileTop)
        let offset = tileTop * bytesPerRow
        let sliceLen = tileH * bytesPerRow
        let subData = mappedData.subdata(in: offset..<(offset + sliceLen))

        let tileImage: CGImage? = autoreleasepool {
          guard let provider = CGDataProvider(data: subData as CFData) else { return nil }
          return CGImage(
            width: width,
            height: tileH,
            bitsPerComponent: 8,
            bitsPerPixel: 32,
            bytesPerRow: bytesPerRow,
            space: colorSpace,
            bitmapInfo: CGBitmapInfo(rawValue: CGImageAlphaInfo.premultipliedLast.rawValue),
            provider: provider,
            decode: nil,
            shouldInterpolate: false,
            intent: .defaultIntent
          )
        }

        if let cg = tileImage {
          let sem = DispatchSemaphore(value: 0)
          var vr: Phase0VisionResult?
          Task.detached(priority: .userInitiated) {
            vr = try? await Phase0VisionService.shared.detect(cgImage: cg, forceFast: forceFast)
            sem.signal()
          }
          sem.wait()
          if vr?.usedFastFallback == true {
            fastFallbackCount += 1
            forceFast = true
          }
          tileCount += 1
        }

        peakMem = max(peakMem, currentPhysFootprintMB())
        if tileTop + tileH >= height { break }
        tileTop += step
      }

      let elapsedMs = Int((DispatchTime.now().uptimeNanoseconds - startNs) / 1_000_000)
      let payload: [String: Any] = [
        "width": width,
        "height": height,
        "tileCount": tileCount,
        "fastFallbackCount": fastFallbackCount,
        "elapsedMs": elapsedMs,
        "physFootprintBeforeMB": round2(memBefore),
        "physFootprintAfterWriteMB": round2(memAfterWrite),
        "physFootprintPeakMB": round2(peakMem),
        "mappedAliveForLockTest": true,
      ]
      DispatchQueue.main.async { result(payload) }
    } catch {
      try? FileManager.default.removeItem(at: tmpUrl)
      DispatchQueue.main.async {
        result(FlutterError(code: "STRESS_FAILED", message: "Synthetic raster failed", details: nil))
      }
    }
  }

  private func verifyMappedRasterAfterLock() -> [String: Any] {
    return mappedLock.withLock { entry in
      guard let entry = entry else {
        return ["ok": false, "reason": "no_active_mapping_run_stress_first"]
      }
      let len = entry.data.count
      guard len > 4096 else {
        return ["ok": false, "reason": "empty_mapping"]
      }
      var checksum: UInt64 = 0
      let offsets = [0, len / 4, len / 2, (len * 3) / 4, len - 64]
      for off in offsets {
        checksum = checksum &+ UInt64(entry.data[off])
      }
      return [
        "ok": true,
        "mappedBytes": len,
        "sampleChecksum": Int(checksum),
        "physFootprintMB": round2(currentPhysFootprintMB()),
      ]
    }
  }

  private func collectProbeStatus() -> [String: Any] {
    let prov = inspectProvisioningProfile()
    let kc = probeKeychainNoAccessGroup()
    return [
      "osVersion": UIDevice.current.systemVersion,
      "deviceModel": UIDevice.current.model,
      "physFootprintMB": round2(currentPhysFootprintMB()),
      "provisioning": prov,
      "keychain": kc,
    ]
  }

  private func inspectProvisioningProfile() -> [String: Any] {
    guard let url = Bundle.main.url(forResource: "embedded", withExtension: "mobileprovision"),
          let raw = try? Data(contentsOf: url) else {
      return ["present": false]
    }
    let startTag = Data("<plist".utf8)
    let endTag = Data("</plist>".utf8)
    guard let startRange = raw.range(of: startTag),
          let endRange = raw.range(of: endTag, in: startRange.lowerBound..<raw.endIndex) else {
      return ["present": true, "parseOk": false]
    }
    let plistData = raw.subdata(in: startRange.lowerBound..<endRange.upperBound)
    guard let obj = try? PropertyListSerialization.propertyList(from: plistData, format: nil),
          let dict = obj as? [String: Any],
          let expDate = dict["ExpirationDate"] as? Date else {
      return ["present": true, "parseOk": false]
    }
    let createDate = dict["CreationDate"] as? Date
    let provisionsAll = (dict["ProvisionsAllDevices"] as? Bool) ?? false
    let totalDays = createDate.map { expDate.timeIntervalSince($0) / 86400.0 } ?? 7.0
    let remainingSec = expDate.timeIntervalSinceNow
    let remainingDays = Int(floor(remainingSec / 86400.0))
    let isFreePersonal = (!provisionsAll) && (totalDays <= 8.0)
    return [
      "present": true,
      "parseOk": true,
      "remainingDays": remainingDays,
      "expirationEpochMs": Int64(expDate.timeIntervalSince1970 * 1000.0),
      "isFreePersonalProfile": isFreePersonal,
    ]
  }

  private func probeKeychainNoAccessGroup() -> [String: Any] {
    let service = "io.piiredactor.mobile.phase0.probe"
    let account = "kek_probe_v1"

    let query: [String: Any] = [
      kSecClass as String: kSecClassGenericPassword,
      kSecAttrService as String: service,
      kSecAttrAccount as String: account,
      kSecReturnData as String: true,
      kSecMatchLimit as String: kSecMatchLimitOne,
    ]
    var item: CFTypeRef?
    let readStatus = SecItemCopyMatching(query as CFDictionary, &item)
    if readStatus == errSecSuccess, let data = item as? Data, let tag = String(data: data, encoding: .utf8) {
      return [
        "state": "READ_BACK_OK",
        "osStatus": Int(readStatus),
        "createdEpochSec": Int(tag) ?? 0,
      ]
    }
    if readStatus != errSecItemNotFound {
      return [
        "state": "READ_ERROR",
        "osStatus": Int(readStatus),
      ]
    }

    let nowSec = Int(Date().timeIntervalSince1970)
    let addQuery: [String: Any] = [
      kSecClass as String: kSecClassGenericPassword,
      kSecAttrService as String: service,
      kSecAttrAccount as String: account,
      kSecAttrAccessible as String: kSecAttrAccessibleWhenUnlockedThisDeviceOnly,
      kSecValueData as String: Data("\(nowSec)".utf8),
    ]
    let addStatus = SecItemAdd(addQuery as CFDictionary, nil)
    return [
      "state": addStatus == errSecSuccess ? "CREATED_NEW_OK" : "CREATE_ERROR",
      "osStatus": Int(addStatus),
      "createdEpochSec": nowSec,
    ]
  }

  private func currentPhysFootprintMB() -> Double {
    var info = task_vm_info_data_t()
    var count = mach_msg_type_number_t(MemoryLayout<task_vm_info_data_t>.size) / 4
    let kr = withUnsafeMutablePointer(to: &info) {
      $0.withMemoryRebound(to: integer_t.self, capacity: Int(count)) {
        task_info(mach_task_self_, task_flavor_t(TASK_VM_INFO), $0, &count)
      }
    }
    guard kr == KERN_SUCCESS else { return -1.0 }
    return Double(info.phys_footprint) / (1024.0 * 1024.0)
  }

  private func percentile(_ sorted: [Double], _ p: Double) -> Double {
    guard !sorted.isEmpty else { return -1.0 }
    let idx = min(sorted.count - 1, max(0, Int(Double(sorted.count - 1) * p)))
    return round2(sorted[idx])
  }

  private func round2(_ v: Double) -> Double {
    return (v * 100.0).rounded() / 100.0
  }
}
