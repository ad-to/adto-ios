import Foundation
import Network

/// The network in use. The raw values are the ones every AdTo SDK sends.
enum ConnectionType: String, Sendable {
  case cellular
  case wifi
  case ethernet
  /// Not called `none`: in an optional that name means nil.
  case offline = "none"
}

extension ConnectionType {
  /// Nil for a network of another kind. Cellular is first, as in the Flutter SDK.
  init?(isConnected: Bool, uses: (NWInterface.InterfaceType) -> Bool) {
    if !isConnected {
      self = .offline
    } else if uses(.cellular) {
      self = .cellular
    } else if uses(.wifi) {
      self = .wifi
    } else if uses(.wiredEthernet) {
      self = .ethernet
    } else {
      return nil
    }
  }

  /// The first answer of the system, or nil after `limit` seconds without one.
  static func current(limit: TimeInterval = 1) async -> ConnectionType? {
    let monitor = NWPathMonitor()
    defer { monitor.cancel() }
    return await firstAnswer { answer in
      let queue = DispatchQueue(label: "app.adto.sdk.connection")
      monitor.pathUpdateHandler = { path in
        answer.give(ConnectionType(isConnected: path.status == .satisfied, uses: path.usesInterfaceType))
      }
      monitor.start(queue: queue)
      queue.asyncAfter(deadline: .now() + limit) { answer.give(nil) }
    }
  }
}
