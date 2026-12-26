import AdtoSDK
import SwiftUI

@main
struct SampleApp: App {
  @State private var sample: Sample

  init() {
    // As early as SwiftUI allows, so that a link that starts the app is not missed.
    let sample = Sample(settings: .fromInfoPlist)
    sample.start()
    _sample = State(initialValue: sample)
  }

  var body: some Scene {
    WindowGroup {
      SampleScreen(sample: sample)
        // Universal links and links with the app's own scheme.
        .onOpenURL { Adto.shared.receive($0) }
    }
  }
}
