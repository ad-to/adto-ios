import Foundation

/// The files of this repository. The Mac and the simulator can both read them
/// where they are, so they are not copied into the test bundle.
enum Repository {
  static let root: URL = {
    // HostTests reaches this file through a symlink.
    var url = URL(fileURLWithPath: #filePath).resolvingSymlinksInPath()
    for _ in 0..<3 { url.deleteLastPathComponent() }
    return url
  }()

  static func data(_ path: String) throws -> Data {
    try Data(contentsOf: root.appendingPathComponent(path))
  }

  static func text(_ path: String) throws -> String {
    String(decoding: try data(path), as: UTF8.self)
  }
}
