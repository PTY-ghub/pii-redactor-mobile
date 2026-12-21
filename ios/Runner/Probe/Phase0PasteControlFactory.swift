import Flutter
import UIKit
import UniformTypeIdentifiers

final class Phase0PasteControlFactory: NSObject, FlutterPlatformViewFactory {
  func create(
    withFrame frame: CGRect,
    viewIdentifier viewId: Int64,
    arguments args: Any?
  ) -> FlutterPlatformView {
    return Phase0PastePlatformView(frame: frame)
  }
}

final class Phase0PastePlatformView: NSObject, FlutterPlatformView {
  private let containerView: Phase0PasteHostView

  init(frame: CGRect) {
    self.containerView = Phase0PasteHostView(frame: frame)
    super.init()
  }

  func view() -> UIView {
    return containerView
  }
}

final class Phase0PasteHostView: UIView {
  private let pasteControl: UIPasteControl

  override init(frame: CGRect) {
    let config = UIPasteControl.Configuration()
    config.displayMode = .iconAndLabel
    config.cornerStyle = .medium
    config.baseBackgroundColor = UIColor(red: 0.14, green: 0.15, blue: 0.16, alpha: 1.0)
    config.baseForegroundColor = UIColor(red: 0.965, green: 0.957, blue: 0.937, alpha: 1.0)
    self.pasteControl = UIPasteControl(configuration: config)
    super.init(frame: frame)

    backgroundColor = .clear
    clipsToBounds = false
    pasteControl.translatesAutoresizingMaskIntoConstraints = false
    pasteConfiguration = UIPasteConfiguration(acceptableTypeIdentifiers: [
      UTType.image.identifier,
      UTType.png.identifier,
      UTType.jpeg.identifier,
    ])
    pasteControl.target = self
    addSubview(pasteControl)

    NSLayoutConstraint.activate([
      pasteControl.leadingAnchor.constraint(equalTo: leadingAnchor),
      pasteControl.trailingAnchor.constraint(equalTo: trailingAnchor),
      pasteControl.topAnchor.constraint(equalTo: topAnchor),
      pasteControl.bottomAnchor.constraint(equalTo: bottomAnchor),
    ])
  }

  required init?(coder: NSCoder) {
    fatalError("init(coder:) has not been implemented")
  }

  override func canPaste(_ itemProviders: [NSItemProvider]) -> Bool {
    return itemProviders.contains { provider in
      provider.hasItemConformingToTypeIdentifier(UTType.image.identifier)
    }
  }

  override func paste(itemProviders: [NSItemProvider]) {
    guard let provider = itemProviders.first(where: {
      $0.hasItemConformingToTypeIdentifier(UTType.image.identifier)
    }) else {
      Phase0ProbeBridge.shared.emitPasteError("ERR_CLIPBOARD_EMPTY_OR_DENIED")
      return
    }

    provider.loadDataRepresentation(forTypeIdentifier: UTType.image.identifier) { data, error in
      if error != nil || data == nil || data!.isEmpty {
        Phase0ProbeBridge.shared.emitPasteError("ERR_CLIPBOARD_EMPTY_OR_DENIED")
        return
      }
      Phase0ProbeBridge.shared.handlePastedImageData(data!)
    }
  }
}
