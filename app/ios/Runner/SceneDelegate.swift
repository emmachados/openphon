import Flutter
import UIKit

class SceneDelegate: FlutterSceneDelegate {

}

/// Keeps the app bars clear of the window buttons that iPadOS 26 draws over a
/// resized window; Flutter does not report them.
class MainViewController: FlutterViewController {
  override func viewDidLayoutSubviews() {
    #if compiler(>=6.2)
      if #available(iOS 26.0, *), traitCollection.userInterfaceIdiom == .pad,
        let window = view.window {
        let clear = window.edgeInsets(for: .safeArea(cornerAdaptation: .vertical)).top
        let top = max(0, clear - window.safeAreaInsets.top)
        if additionalSafeAreaInsets.top != top { additionalSafeAreaInsets.top = top }
      }
    #endif
    super.viewDidLayoutSubviews()
  }
}
