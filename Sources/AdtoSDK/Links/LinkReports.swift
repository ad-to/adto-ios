/// An AdTo link with what its address names.
struct NamedLink: Sendable, Equatable {
  let arrival: LinkArrival
  var name: LinkName
}

/// What the server is told and asked about a link. `LinkPipeline` calls it on the
/// line, and only while collection is on and the link may be reported.
protocol LinkReports: AnyObject {
  /// Reports that the link opened the app, and returns at once: no link waits for
  /// a report. For a link from inside the app that is an open and no click.
  ///
  /// This is also the place to save it as the last open (`setLastOpen`), so that an
  /// event right after the link names it, and to take that back when the server
  /// says that the link is not live.
  ///
  /// A link whose account had to be looked up can come after a newer one. The
  /// arrival number tells.
  func report(_ link: NamedLink, generation: Int)

  /// Asks where the link leads. An opt-out cancels the job, and after `timeoutMs`
  /// nobody waits for it.
  func resolution(of name: LinkName, timeoutMs: Int64, generation: Int) -> Job<AdtoLinkResolution?>
}

/// Until the reports are built: tells the server nothing and asks it nothing.
final class NoLinkReports: LinkReports {
  func report(_ link: NamedLink, generation: Int) {}
  func resolution(of name: LinkName, timeoutMs: Int64, generation: Int) -> Job<AdtoLinkResolution?> { { nil } }
}
