import Foundation

/// Parses `embedded.mobileprovision` CMS binary by slicing `<plist` ... `</plist>`
/// to report remaining signing days and free personal profile status.
/// Silently returns `nil` when absent (e.g. Simulator) or malformed.
enum ProvisioningProfileInspector {
  static func inspectCurrentBundle(now: Date = Date()) -> ProvisioningStatusDto? {
    guard let url = Bundle.main.url(forResource: "embedded", withExtension: "mobileprovision"),
          let data = try? Data(contentsOf: url) else {
      return nil
    }
    return inspect(rawProfileData: data, now: now)
  }

  static func inspect(rawProfileData: Data, now: Date = Date()) -> ProvisioningStatusDto? {
    let startTag = Data("<plist".utf8)
    let endTag = Data("</plist>".utf8)
    guard let startRange = rawProfileData.range(of: startTag),
          let endRange = rawProfileData.range(of: endTag, in: startRange.lowerBound..<rawProfileData.endIndex) else {
      return nil
    }

    let plistSlice = rawProfileData.subdata(in: startRange.lowerBound..<endRange.upperBound)
    guard let plist = try? PropertyListSerialization.propertyList(
      from: plistSlice,
      options: [],
      format: nil
    ) as? [String: Any] else {
      return nil
    }

    guard let expirationDate = plist["ExpirationDate"] as? Date else {
      return nil
    }
    let creationDate = (plist["CreationDate"] as? Date) ?? now
    let provisionsAllDevices = (plist["ProvisionsAllDevices"] as? Bool) ?? false

    let validityDays = expirationDate.timeIntervalSince(creationDate) / 86400.0
    let isFreePersonal = (validityDays <= 8.0) && !provisionsAllDevices

    let remainingSeconds = expirationDate.timeIntervalSince(now)
    let remainingDays = max(0, Int64(floor(remainingSeconds / 86400.0)))
    let expirationEpochMs = Int64((expirationDate.timeIntervalSince1970 * 1000.0).rounded())

    return ProvisioningStatusDto(
      remainingDays: remainingDays,
      expirationEpochMs: expirationEpochMs,
      isFreePersonalProfile: isFreePersonal
    )
  }
}
