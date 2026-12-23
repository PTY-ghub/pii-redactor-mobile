import Flutter
import UIKit
import UniformTypeIdentifiers

/// Registers `io.piiredactor.mobile/paste_control` hosting an unclipped, unscaled,
/// unshadowed `UIPasteControl` so iOS grants prompt-free clipboard image paste.
final class IosPasteControlFactory: NSObject, FlutterPlatformViewFactory {
  private weak var plugin: IosCoreBridgePlugin?

  init(plugin: IosCoreBridgePlugin) {
    self.plugin = plugin
    super.init()
  }

  func create(
    withFrame frame: CGRect,
    viewIdentifier viewId: Int64,
    arguments args: Any?
  ) -> FlutterPlatformView {
    return IosPastePlatformView(frame: frame, plugin: plugin)
  }

  func createArgsCodec() -> FlutterMessageCodec & NSObjectProtocol {
    return FlutterStandardMessageCodec.sharedInstance()
  }
}

private final class IosPastePlatformView: NSObject, FlutterPlatformView {
  private let containerView: PasteControlHostView

  init(frame: CGRect, plugin: IosCoreBridgePlugin?) {
    self.containerView = PasteControlHostView(frame: frame, plugin: plugin)
    super.init()
  }

  func view() -> UIView {
    return containerView
  }
}

private final class PasteControlHostView: UIView {
  private weak var plugin: IosCoreBridgePlugin?
  private let pasteControl: UIPasteControl

  init(frame: CGRect, plugin: IosCoreBridgePlugin?) {
    self.plugin = plugin
    let config = UIPasteControl.Configuration()
    config.displayMode = .iconAndLabel
    config.cornerStyle = .medium
    // Clear Liquid Glass inkPrimary (#0F172A) background with pure white foreground.
    config.baseBackgroundColor = UIColor(red: 15.0 / 255.0, green: 23.0 / 255.0, blue: 42.0 / 255.0, alpha: 1.0)
    config.baseForegroundColor = UIColor.white
    self.pasteControl = UIPasteControl(configuration: config)
    super.init(frame: frame)

    // Strictly no clipping, no shadow, no transform so iOS anti-clickjacking validation passes.
    backgroundColor = .clear
    clipsToBounds = false
    layer.masksToBounds = false

    pasteConfiguration = UIPasteConfiguration(acceptableTypeIdentifiers: [UTType.image.identifier])
    pasteControl.target = self
    pasteControl.translatesAutoresizingMaskIntoConstraints = false
    addSubview(pasteControl)

    NSLayoutConstraint.activate([
      pasteControl.leadingAnchor.constraint(equalTo: leadingAnchor),
      pasteControl.trailingAnchor.constraint(equalTo: trailingAnchor),
      pasteControl.topAnchor.constraint(equalTo: topAnchor),
      pasteControl.bottomAnchor.constraint(equalTo: bottomAnchor),
    ])
  }

  required init?(coder: NSCoder) {
    fatalError("init(coder:) not supported")
  }

  override func canPaste(_ itemProviders: [NSItemProvider]) -> Bool {
    return itemProviders.contains { $0.hasItemConformingToTypeIdentifier(UTType.image.identifier) }
  }

  override func paste(itemProviders: [NSItemProvider]) {
    guard let plugin = plugin else { return }
    guard let provider = itemProviders.first(where: { $0.hasItemConformingToTypeIdentifier(UTType.image.identifier) }) else {
      plugin.notifyIntakeError("ERR_CLIPBOARD_EMPTY_OR_DENIED")
      return
    }
    plugin.ingestImageItemProvider(provider)
  }
}
