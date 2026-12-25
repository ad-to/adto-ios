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

  /// Sends nothing, so it needs no consent and no screen: it compares with the settings
  /// that the SDK has. When a request for them is on its way it waits for that.
  func diagnostics(_ answer: Answer<AdtoDiagnostics>) {
    let settings = core.serverSettings.runningRequest()
    core.start { [isReleaseBuild] line in
      let device = line.seams.device
      let bundleID = await line.seams.within(Diagnostics.appInfoWaitMs) { await device.appInfo()?.bundleID }
      // Its time runs since the call, so the wait before adds nothing to it.
      await settings()
      let check = await line.run { Diagnostics($0.core, isReleaseBuild: isReleaseBuild) }
      let warnings = check.warnings(bundleID: bundleID, urlSchemes: device.urlSchemes())
      line.seams.log.debug("Diagnostics: \(check.state), \(warnings.count) warnings")
      answer.give(AdtoDiagnostics(startErrors: [], warnings: warnings))
    }
  }
}
