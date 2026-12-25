import Flutter
import UIKit

class SceneDelegate: FlutterSceneDelegate {
  // A tap in the widget starts the app...
  override func scene(
    _ scene: UIScene,
    willConnectTo session: UISceneSession,
    options connectionOptions: UIScene.ConnectionOptions
  ) {
    LaunchRequests.shared.open(connectionOptions.urlContexts.map { $0.url })
    super.scene(scene, willConnectTo: session, options: connectionOptions)
  }

  // ...or finds it running.
  override func scene(_ scene: UIScene, openURLContexts URLContexts: Set<UIOpenURLContext>) {
    LaunchRequests.shared.open(URLContexts.map { $0.url })
    super.scene(scene, openURLContexts: URLContexts)
  }
}
