import Flutter
import UIKit

@main
@objc class AppDelegate: FlutterAppDelegate, FlutterImplicitEngineDelegate {
  override func application(
    _ application: UIApplication,
    didFinishLaunchingWithOptions launchOptions: [UIApplication.LaunchOptionsKey: Any]?
  ) -> Bool {
    return super.application(application, didFinishLaunchingWithOptions: launchOptions)
  }

  func didInitializeImplicitFlutterEngine(_ engineBridge: FlutterImplicitEngineBridge) {
    GeneratedPluginRegistrant.register(with: engineBridge.pluginRegistry)
    if let registrar = engineBridge.pluginRegistry.registrar(forPlugin: "WalletHandoff") {
      WalletHandoff.register(messenger: registrar.messenger())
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
  static func register(messenger: FlutterBinaryMessenger) {
    let channel = FlutterMethodChannel(name: "app.splitz/wallet_handoff", binaryMessenger: messenger)
    channel.setMethodCallHandler { call, result in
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
