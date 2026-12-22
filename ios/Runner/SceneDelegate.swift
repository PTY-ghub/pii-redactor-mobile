import Flutter
import UIKit

final class SceneDelegate: FlutterSceneDelegate {
  private static weak var activeDelegate: SceneDelegate?
  private static var pendingColdURLs: [URL] = []
  private static weak var attachedPlugin: IosCoreBridgePlugin?

  /// Suppresses the privacy cover window while an in-app LAContext or PHPhotoLibrary
  /// system prompt is active so the screen does not flicker.
  static var isSystemAuthDialogInFlight: Bool = false

  private var privacyCoverWindow: UIWindow?

  static func attachCorePlugin(_ plugin: IosCoreBridgePlugin) {
    attachedPlugin = plugin
    if !pendingColdURLs.isEmpty {
      let urls = pendingColdURLs
      pendingColdURLs.removeAll()
      for url in urls {
        plugin.handleIncomingExternalURL(url, isColdLaunch: true)
      }
    }
  }

  static func topViewController() -> UIViewController? {
    let scene = activeDelegate?.window?.windowScene
      ?? (UIApplication.shared.connectedScenes.first { $0.activationState == .foregroundActive } as? UIWindowScene)
      ?? (UIApplication.shared.connectedScenes.first as? UIWindowScene)
    guard let root = scene?.windows.first(where: { $0.isKeyWindow })?.rootViewController
      ?? scene?.windows.first?.rootViewController else {
      return nil
    }
    var current = root
    while let presented = current.presentedViewController {
      current = presented
    }
    return current
  }

  static func popoverAnchorView() -> UIView? {
    return topViewController()?.view
  }

  override func scene(
    _ scene: UIScene,
    willConnectTo session: UISceneSession,
    options connectionOptions: UIScene.ConnectionOptions
  ) {
    super.scene(scene, willConnectTo: session, options: connectionOptions)
    SceneDelegate.activeDelegate = self

    let urls = connectionOptions.urlContexts.map { $0.url }
    if !urls.isEmpty {
      if let plugin = SceneDelegate.attachedPlugin {
        for url in urls {
          plugin.handleIncomingExternalURL(url, isColdLaunch: true)
        }
      } else {
        SceneDelegate.pendingColdURLs.append(contentsOf: urls)
      }
    }
  }

  override func scene(_ scene: UIScene, openURLContexts URLContexts: Set<UIOpenURLContext>) {
    super.scene(scene, openURLContexts: URLContexts)
    SceneDelegate.activeDelegate = self
    for ctx in URLContexts {
      if let plugin = SceneDelegate.attachedPlugin {
        plugin.handleIncomingExternalURL(ctx.url, isColdLaunch: false)
      } else {
        SceneDelegate.pendingColdURLs.append(ctx.url)
      }
    }
  }

  override func sceneWillResignActive(_ scene: UIScene) {
    super.sceneWillResignActive(scene)
    guard !SceneDelegate.isSystemAuthDialogInFlight else { return }
    guard let windowScene = scene as? UIWindowScene else { return }
    showPrivacyCover(in: windowScene)
  }

  override func sceneDidBecomeActive(_ scene: UIScene) {
    super.sceneDidBecomeActive(scene)
    SceneDelegate.activeDelegate = self
    hidePrivacyCover()
    SceneDelegate.attachedPlugin?.flushPendingClipboardPasteIfActive()
  }

  private func showPrivacyCover(in windowScene: UIWindowScene) {
    guard privacyCoverWindow == nil else { return }
    let cover = UIWindow(windowScene: windowScene)
    cover.windowLevel = .statusBar + 1
    let vc = UIViewController()
    // Warm Mineral #F6F4EF privacy cover with zero content leakage.
    vc.view.backgroundColor = UIColor(red: 246.0 / 255.0, green: 244.0 / 255.0, blue: 239.0 / 255.0, alpha: 1.0)
    let label = UILabel()
    label.text = "PII Redactor"
    label.font = UIFont.systemFont(ofSize: 18, weight: .semibold)
    label.textColor = UIColor(red: 28.0 / 255.0, green: 27.0 / 255.0, blue: 24.0 / 255.0, alpha: 0.7)
    label.translatesAutoresizingMaskIntoConstraints = false
    vc.view.addSubview(label)
    NSLayoutConstraint.activate([
      label.centerXAnchor.constraint(equalTo: vc.view.centerXAnchor),
      label.centerYAnchor.constraint(equalTo: vc.view.centerYAnchor),
    ])
    cover.rootViewController = vc
    cover.isHidden = false
    self.privacyCoverWindow = cover
  }

  private func hidePrivacyCover() {
    privacyCoverWindow?.isHidden = true
    privacyCoverWindow = nil
  }
}
