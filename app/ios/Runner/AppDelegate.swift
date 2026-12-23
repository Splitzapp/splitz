import Flutter
import UIKit

@main
@objc class AppDelegate: FlutterAppDelegate, FlutterImplicitEngineDelegate {
  /// The engine holds scene delegates weakly (`addSceneDelegate`); this
  /// keeps the return-link handler alive for the life of the app.
  private var returnLinks: ReturnLinks?

  override func application(
    _ application: UIApplication,
    didFinishLaunchingWithOptions launchOptions: [UIApplication.LaunchOptionsKey: Any]?
  ) -> Bool {
    return super.application(application, didFinishLaunchingWithOptions: launchOptions)
  }

  func didInitializeImplicitFlutterEngine(_ engineBridge: FlutterImplicitEngineBridge) {
    GeneratedPluginRegistrant.register(with: engineBridge.pluginRegistry)
    if let registrar = engineBridge.pluginRegistry.registrar(forPlugin: "WalletHandoff") {
      let channel = WalletHandoff.register(messenger: registrar.messenger())
      let links = ReturnLinks(channel: channel)
      returnLinks = links
      registrar.addSceneDelegate(links)
    }
    if let registrar = engineBridge.pluginRegistry.registrar(forPlugin: "Storage") {
      Storage.register(messenger: registrar.messenger())
    }
    if let registrar = engineBridge.pluginRegistry.registrar(forPlugin: "SensitiveClipboard") {
      SensitiveClipboard.register(messenger: registrar.messenger())
    }
  }
}

/// Same-device pairing (zeconnect CONNECT §2.1): opens a wallet's
/// https link, with the offer in the fragment, only as a Universal Link, so
/// iOS never hands it to Safari. A `false` completion means no installed app
/// claimed the link.
enum WalletHandoff {
  @discardableResult
  static func register(messenger: FlutterBinaryMessenger) -> FlutterMethodChannel {
    let channel = FlutterMethodChannel(name: "app.splitz/wallet_handoff", binaryMessenger: messenger)
    channel.setMethodCallHandler { call, result in
      if call.method == "launchReturn" {
        result(ReturnLinks.takeLaunchLink())
        return
      }
      guard call.method == "openLink" else {
        result(FlutterMethodNotImplemented)
        return
      }
      guard let args = call.arguments as? [String: Any],
        let link = args["link"] as? String,
        let url = URL(string: link), url.scheme == "https"
      else {
        result(FlutterError(code: "bad_args", message: "an https link is required", details: nil))
        return
      }
      UIApplication.shared.open(url, options: [.universalLinksOnly: true]) { opened in
        result(opened ? "opened" : "notInstalled")
      }
    }
    return channel
  }
}

/// Universal Links this app claims (Runner.entitlements, applinks:splitz.fyi):
/// a wallet on this phone opens the return link of CONNECT §2.2 to wake this
/// app or to hand back its answer. The link is passed to Dart whole, as
/// `returnLink`, which decides what it is; any other link is not this app's.
/// A link that launches the app is kept until Dart asks for it
/// (`launchReturn`): no pairing outlives the process, and the person is told
/// of an approval this app is not waiting for.
final class ReturnLinks: NSObject, FlutterSceneLifeCycleDelegate {
  static let host = "splitz.fyi"
  static let path = "/zeconnect/return"

  private let channel: FlutterMethodChannel

  init(channel: FlutterMethodChannel) {
    self.channel = channel
  }

  private static var launchLink: String?

  static func takeLaunchLink() -> String? {
    defer { launchLink = nil }
    return launchLink
  }

  /// The return link in [userActivity], or nil when it is any other.
  private static func link(in userActivity: NSUserActivity) -> String? {
    guard userActivity.activityType == NSUserActivityTypeBrowsingWeb,
      let url = userActivity.webpageURL,
      url.scheme == "https", url.host == host, url.path == path
    else { return nil }
    return url.absoluteString
  }

  func scene(
    _ scene: UIScene, willConnectTo session: UISceneSession,
    options connectionOptions: UIScene.ConnectionOptions?
  ) -> Bool {
    guard let link = connectionOptions?.userActivities.lazy.compactMap(ReturnLinks.link(in:)).first
    else { return false }
    ReturnLinks.launchLink = link
    return true
  }

  func scene(_ scene: UIScene, continue userActivity: NSUserActivity) -> Bool {
    guard let link = ReturnLinks.link(in: userActivity) else { return false }
    channel.invokeMethod("returnLink", arguments: link)
    return true
  }
}

/// `excludeFromBackup` marks a directory inside the app's container
/// excluded from backup (isExcludedFromBackup) and answers the flag as read
/// back; `backupExcluded` answers the flag and sets nothing.
enum Storage {
  static func register(messenger: FlutterBinaryMessenger) {
    let channel = FlutterMethodChannel(name: "app.splitz/storage", binaryMessenger: messenger)
    channel.setMethodCallHandler { call, result in
      guard call.method == "excludeFromBackup" || call.method == "backupExcluded" else {
        result(FlutterMethodNotImplemented)
        return
      }
      guard let args = call.arguments as? [String: Any],
        let path = args["path"] as? String, path.hasPrefix("/")
      else {
        result(FlutterError(code: "bad_args", message: "an absolute path is required", details: nil))
        return
      }
      var url = URL(fileURLWithPath: path, isDirectory: true)
      do {
        if call.method == "excludeFromBackup" {
          var values = URLResourceValues()
          values.isExcludedFromBackup = true
          try url.setResourceValues(values)
        }
        url.removeAllCachedResourceValues()
        let read = try url.resourceValues(forKeys: [.isExcludedFromBackupKey])
        result(read.isExcludedFromBackup == true)
      } catch {
        result(FlutterError(code: "failed", message: error.localizedDescription, details: nil))
      }
    }
  }
}

/// `copySensitive` copies `text` to the general pasteboard local-only, so
/// Universal Clipboard does not carry it to the person's other devices, and
/// expiring after `seconds`.
enum SensitiveClipboard {
  static func register(messenger: FlutterBinaryMessenger) {
    let channel = FlutterMethodChannel(name: "app.splitz/clipboard", binaryMessenger: messenger)
    channel.setMethodCallHandler { call, result in
      guard call.method == "copySensitive" else {
        result(FlutterMethodNotImplemented)
        return
      }
      guard let args = call.arguments as? [String: Any],
        let text = args["text"] as? String,
        let seconds = args["seconds"] as? Int, seconds > 0
      else {
        result(FlutterError(code: "bad_args", message: "text and seconds > 0 are required", details: nil))
        return
      }
      UIPasteboard.general.setItems(
        [["public.utf8-plain-text": text]],
        options: [
          .localOnly: true,
          .expirationDate: Date().addingTimeInterval(TimeInterval(seconds)),
        ])
      result(nil)
    }
  }
}
