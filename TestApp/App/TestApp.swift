import SwiftUI

#if DEBUG
@testable import AdtoSDK
#else
import AdtoSDK
#endif

/// The app that the device tests run in. Without an app the simulator has no
/// Keychain, no pasteboard and no Documents folder to test with. The release
/// build shows what the package leaves in an app. It is not a sample of how to
/// use the SDK.
@main
struct TestApp: App {
  #if DEBUG
  /// What the SDK sees when an app starts it as early as SwiftUI allows.
  @MainActor static private(set) var launchInfoInInit: LaunchInfo?

  init() {
    Self.launchInfoInInit = SystemDevice().launchInfo()
  }
  #endif

  var body: some Scene {
    WindowGroup { Text("AdTo device tests") }
  }
}
