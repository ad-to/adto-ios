import SwiftUI

#if DEBUG
@testable import AdtoSDK
#else
import AdtoSDK
#endif

/// The app that the device tests run in. Without an app the simulator has no
/// Keychain, no pasteboard and no Documents folder to test with. The release
/// build shows what the package leaves in an app.
///
/// It starts the SDK in each of the ways an app can, one after the other, so
/// the build proves that all of them compile. It is not a sample of how to use
/// the SDK: an app starts it once.
@main
struct TestApp: App {
  @UIApplicationDelegateAdaptor private var appDelegate: AppDelegate

  #if DEBUG
  /// What the SDK sees when an app starts it as early as SwiftUI allows.
  @MainActor static private(set) var launchInfoInInit: LaunchInfo?
  #endif

  init() {
    #if DEBUG
    Self.launchInfoInInit = SystemDevice().launchInfo()
    #endif
    Adto.shared.initialize(Start.config)
  }

  var body: some Scene {
    WindowGroup {
      Text("AdTo device tests")
        .onOpenURL { Adto.shared.receive($0) }
    }
  }
}
