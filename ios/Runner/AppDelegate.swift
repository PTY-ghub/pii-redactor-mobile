import Flutter
import UIKit

@main
@objc class AppDelegate: FlutterAppDelegate, FlutterImplicitEngineDelegate {
  private(set) var corePlugin: IosCoreBridgePlugin?

  override func application(
    _ application: UIApplication,
    didFinishLaunchingWithOptions launchOptions: [UIApplication.LaunchOptionsKey: Any]?
  ) -> Bool {
    IosCoreBridgePlugin.excludeSandboxDirectoriesFromBackup()
    return super.application(application, didFinishLaunchingWithOptions: launchOptions)
  }

  func didInitializeImplicitFlutterEngine(_ engineBridge: FlutterImplicitEngineBridge) {
    GeneratedPluginRegistrant.register(with: engineBridge.pluginRegistry)

    let messenger = engineBridge.applicationRegistrar.messenger()
    let intakeApi = NativeIntakeFlutterApi(binaryMessenger: messenger)
    let plugin = IosCoreBridgePlugin(intakeApi: intakeApi)
    self.corePlugin = plugin

    CoreHostApiSetup.setUp(binaryMessenger: messenger, api: plugin)
    VisionInferenceHostApiSetup.setUp(binaryMessenger: messenger, api: plugin.visionService)

    let pasteFactory = IosPasteControlFactory(plugin: plugin)
    engineBridge.applicationRegistrar.register(
      pasteFactory,
      withId: "io.piiredactor.mobile/paste_control"
    )

    SceneDelegate.attachCorePlugin(plugin)
  }
}
