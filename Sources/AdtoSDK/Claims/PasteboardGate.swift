import Foundation

/// A link on the pasteboard that says which tap led to the install.
struct CopiedLink: Sendable, Equatable {
  var url: String
  /// The pasteboard's change count from before the link was read. Nil when the phone
  /// did not tell it, and then the link stays on the pasteboard.
  var changeCount: Int?
}

/// Reads the pasteboard and clears it, from jobs. Each call of the phone is a read of its
/// own, so that after a no the next one does not begin.
enum PasteboardGate {
  static let maxLength = 2_048

  /// The text of a link, whatever link it is. iOS may ask the user first, so this
  /// can take as long as the user does.
  static func read(_ line: AdtoLine, generation: Int) async -> CopiedLink? {
    let device = line.seams.device
    // iOS asks nothing for this. Without a link there is no reason to ask.
    guard await line.read(generation: generation, { await device.pasteboardHasLink() }) == true else { return nil }
    // Counted before the read: what the user copies while the question is open is
    // not what was read, and has to stay.
    let changeCount = await line.read(generation: generation) { await device.pasteboardChangeCount() }
    let url = await line.read(generation: generation) { await device.readPasteboardLink() }
    return url.map { CopiedLink(url: $0, changeCount: changeCount) }
  }

  /// Whether the server can do something with it. A link without a tap or a name is
  /// one that the user copied to send to somebody. A text that goes on after the link
  /// is private.
  static func accepts(_ url: String, _ parser: UrlParser) -> Bool {
    guard url.utf16.count <= maxLength, !url.contains(where: \.isWhitespace), let parts = UrlParts(url),
      !LinkFilter.isSensitive(parts), parser.name(parts) != nil
    else { return false }
    return url.range(of: #"[?&](adto_click|adto_l)=[^&#]"#, options: .regularExpression) != nil
  }

  /// Empties the pasteboard, unless something was copied since `link` was read.
  static func clear(_ link: CopiedLink, _ line: AdtoLine, generation: Int) async {
    let device = line.seams.device
    let changeCount = await line.read(generation: generation) { await device.pasteboardChangeCount() }
    guard let changeCount, changeCount == link.changeCount else { return }
    _ = await line.read(generation: generation) { await device.clearPasteboard() }
  }
}
