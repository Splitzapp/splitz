import Flutter
import UIKit

/// Covers the window while the scene is not active, so the snapshot iOS
/// keeps for the app switcher shows no bill, amount or address, and while
/// the screen is recorded, mirrored or shared (`UIScreen.isCaptured`), so
/// the capture shows none either. Driven by notifications rather than
/// overriding UIWindowSceneDelegate methods, which FlutterSceneDelegate
/// implements for its own lifecycle forwarding.
class SceneDelegate: FlutterSceneDelegate {
  private var cover: UIView?
  private var observers: [NSObjectProtocol] = []
  private var inactive = false

  override init() {
    super.init()
    let center = NotificationCenter.default
    observers.append(
      center.addObserver(forName: UIScene.willDeactivateNotification, object: nil, queue: .main) {
        [weak self] _ in
        self?.inactive = true
        self?.update()
      })
    observers.append(
      center.addObserver(forName: UIScene.didActivateNotification, object: nil, queue: .main) {
        [weak self] _ in
        self?.inactive = false
        self?.update()
      })
    observers.append(
      center.addObserver(forName: UIScreen.capturedDidChangeNotification, object: nil, queue: .main) {
        [weak self] _ in self?.update()
      })
  }

  deinit {
    observers.forEach(NotificationCenter.default.removeObserver)
  }

  /// Whether the screen this window is on is being recorded, mirrored or
  /// shared.
  private var captured: Bool {
    window?.windowScene?.screen.isCaptured ?? false
  }

  private func update() {
    let capturing = captured
    if inactive || capturing {
      showCover(saying: capturing ? "Splitz is hidden while the screen is recorded or shared." : nil)
    } else {
      hideCover()
    }
  }

  private func showCover(saying words: String?) {
    guard let window = window else { return }
    let view = cover ?? UIView(frame: window.bounds)
    view.autoresizingMask = [.flexibleWidth, .flexibleHeight]
    view.backgroundColor = .systemBackground
    view.subviews.forEach { $0.removeFromSuperview() }
    if let words = words {
      let label = UILabel()
      label.text = words
      label.numberOfLines = 0
      label.textAlignment = .center
      label.textColor = .secondaryLabel
      label.font = .preferredFont(forTextStyle: .body)
      label.translatesAutoresizingMaskIntoConstraints = false
      view.addSubview(label)
      NSLayoutConstraint.activate([
        label.centerYAnchor.constraint(equalTo: view.centerYAnchor),
        label.leadingAnchor.constraint(equalTo: view.leadingAnchor, constant: 32),
        label.trailingAnchor.constraint(equalTo: view.trailingAnchor, constant: -32),
      ])
    }
    if cover == nil {
      window.addSubview(view)
      cover = view
    }
    window.bringSubviewToFront(view)
  }

  private func hideCover() {
    cover?.removeFromSuperview()
    cover = nil
  }
}
