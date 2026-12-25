import Foundation

/// Tells the line when the user sees the app. iOS also starts apps that nobody
/// looks at, for a push or ahead of time, and those must not count as opened.
protocol AppStarts: Sendable {
  /// Called once, by the call that starts the SDK, on that call's thread, and
  /// after the start is in the line's queue.
  func observe(_ line: AdtoLine)
}

#if canImport(UIKit)
import UIKit

struct SystemAppStarts: AppStarts {
  func observe(_ line: AdtoLine) {
    let center = NotificationCenter.default
    // The observers stay for as long as the app runs, like the SDK. No queue:
    // the block runs inside the notification, so no other event comes between.
    center.addObserver(forName: UIScene.didActivateNotification, object: nil, queue: nil) { [weak line] _ in
      line?.post { $0.core.screenShown() }
    }
    center.addObserver(forName: UIApplication.didBecomeActiveNotification, object: nil, queue: nil) { [weak line] _ in
      line?.post { $0.core.foreground() }
    }
    // For an app that starts the SDK late: its scene became active before. Not
    // looked up here, because in `init()` of a SwiftUI `App` there is no
    // application object yet.
    DispatchQueue.main.async { [weak line] in
      let scenes = SystemDevice.runningApp?.connectedScenes ?? []
      if scenes.contains(where: { $0.activationState == .foregroundActive }) {
        line?.post { $0.core.screenShown() }
      }
    }
  }
}
#endif
