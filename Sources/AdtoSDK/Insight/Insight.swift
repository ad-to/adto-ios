/// What the app can ask the SDK about: the attribution of its install, and what is
/// set up wrongly.
final class Insight: InsightSlot {
  private unowned let core: Core
  private let isReleaseBuild: Bool

  init(_ core: Core, isReleaseBuild: Bool = Insight.isReleaseBuild) {
    self.core = core
    self.isReleaseBuild = isReleaseBuild
  }

  /// Xcode builds a package with the configuration of the app it is in.
  static var isReleaseBuild: Bool {
    #if DEBUG
    false
    #else
    true
    #endif
  }

  /// The answer of this process counts whatever the user said since. Without one the
  /// server is asked, which `AttributionRead` does only while collection is on.
  func attribution(_ reply: Reply<AdtoInstall?>) {
    if let install = core.lastInstall {
      reply.give(.success(install))
      return
    }
    let generation = core.generation
    core.start { line in
      reply.give(await AttributionRead(line: line, generation: generation).run())
    }
  }

  /// Sends nothing: it compares with the settings that the SDK has. So it needs no
  /// consent and no screen.
  func diagnostics(_ answer: Answer<AdtoDiagnostics>) {
    let check = Diagnostics(core, isReleaseBuild: isReleaseBuild)
    core.start { line in
      let warnings = await check.warnings(line.seams)
      line.seams.log.debug("Diagnostics: \(check.state), \(warnings.count) warnings")
      answer.give(AdtoDiagnostics(startErrors: [], warnings: warnings))
    }
  }
}
