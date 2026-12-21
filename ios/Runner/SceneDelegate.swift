import Flutter
import UIKit

class SceneDelegate: FlutterSceneDelegate {
  private var privacyCoverWindow: UIWindow?
  static var isSystemAuthDialogInFlight: Bool = false

  override func sceneWillResignActive(_ scene: UIScene) {
    super.sceneWillResignActive(scene)
    guard !SceneDelegate.isSystemAuthDialogInFlight,
          let windowScene = scene as? UIWindowScene,
          privacyCoverWindow == nil else {
      return
    }
    let cover = UIWindow(windowScene: windowScene)
    cover.windowLevel = .statusBar + 1
    let vc = UIViewController()
    vc.view.backgroundColor = UIColor(
      red: 246.0 / 255.0,
      green: 244.0 / 255.0,
      blue: 239.0 / 255.0,
      alpha: 1.0
    )
    let label = UILabel()
    label.text = "PII Redactor"
    label.font = UIFont.systemFont(ofSize: 22, weight: .semibold)
    label.textColor = UIColor(red: 0.14, green: 0.15, blue: 0.16, alpha: 1.0)
    label.translatesAutoresizingMaskIntoConstraints = false
    vc.view.addSubview(label)
    NSLayoutConstraint.activate([
      label.centerXAnchor.constraint(equalTo: vc.view.centerXAnchor),
      label.centerYAnchor.constraint(equalTo: vc.view.centerYAnchor),
    ])
    cover.rootViewController = vc
    cover.isHidden = false
    privacyCoverWindow = cover
  }

  override func sceneDidBecomeActive(_ scene: UIScene) {
    super.sceneDidBecomeActive(scene)
    privacyCoverWindow?.isHidden = true
    privacyCoverWindow = nil
  }

  static func topViewController() -> UIViewController? {
    let activeScene = UIApplication.shared.connectedScenes
      .compactMap { $0 as? UIWindowScene }
      .first { $0.activationState == .foregroundActive }
      ?? UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first
    guard let root = activeScene?.windows.first(where: { $0.isKeyWindow })?.rootViewController
      ?? activeScene?.windows.first?.rootViewController else {
      return nil
    }
    var top = root
    while let presented = top.presentedViewController {
      top = presented
    }
    return top
  }
}
