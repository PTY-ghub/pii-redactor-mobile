import Flutter
import UIKit

@main
@objc class AppDelegate: FlutterAppDelegate, FlutterImplicitEngineDelegate {
  override func application(
    _ application: UIApplication,
    didFinishLaunchingWithOptions launchOptions: [UIApplication.LaunchOptionsKey: Any]?
  ) -> Bool {
    excludeSandboxFromBackup()
    return super.application(application, didFinishLaunchingWithOptions: launchOptions)
  }

  func didInitializeImplicitFlutterEngine(_ engineBridge: FlutterImplicitEngineBridge) {
    GeneratedPluginRegistrant.register(with: engineBridge.pluginRegistry)
    let messenger = engineBridge.applicationRegistrar.messenger()
    Phase0ProbeBridge.shared.register(with: messenger)
    engineBridge.applicationRegistrar.register(
      Phase0PasteControlFactory(),
      withId: "io.piiredactor.mobile/paste_control"
    )
  }

  private func excludeSandboxFromBackup() {
    let fm = FileManager.default
    var urls: [URL] = [
      fm.temporaryDirectory,
    ]
    for dir in [
      FileManager.SearchPathDirectory.documentDirectory,
      .applicationSupportDirectory,
      .cachesDirectory,
    ] {
      if let url = fm.urls(for: dir, in: .userDomainMask).first {
        try? fm.createDirectory(at: url, withIntermediateDirectories: true)
        urls.append(url)
      }
    }
    for var url in urls {
      var values = URLResourceValues()
      values.isExcludedFromBackup = true
      try? url.setResourceValues(values)
    }
  }
}
