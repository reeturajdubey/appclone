import Foundation

/// What the command-line tool and the graphical app both show or decide.
extension CloneManager {
  /// For the real user. The launcher is built next to the running program.
  public static func standard() throws -> CloneManager {
    // Resolve links, so a symlink in PATH works.
    guard let exe = Bundle.main.executableURL?.resolvingSymlinksInPath() else { throw AppCloneError("can't find my own path") }
    let launcher = exe.deletingLastPathComponent().appendingPathComponent("AppCloneLauncher")
    guard FileManager.default.isExecutableFile(atPath: launcher.path) else { throw AppCloneError("AppCloneLauncher is missing from \(launcher.deletingLastPathComponent().path)") }
    // With APPCLONE_HOME set this is a test run, which must not touch the real Dock.
    let dock = ProcessInfo.processInfo.environment["APPCLONE_HOME"] == nil ? Dock.standard : nil
    return CloneManager(paths: .standard, launcher: launcher, dock: dock)
  }

  public var templates: TemplateStore { TemplateStore(userDirectory: paths.userTemplates) }

  /// The template made for an app, or else the generic one.
  public func template(forAppAt url: URL) throws -> Template {
    let id = try InfoPlist.read(InfoPlist.url(in: url.resolvingSymlinksInPath()))["CFBundleIdentifier"] as? String, all = try templates.all()
    return try all.first { $0.sourceBundleIds.contains(id ?? "") } ?? templates.template("generic-electron")
  }

  /// True if a removed clone left data that a new one with this slug would take over.
  public func hasKeptData(_ slug: String) -> Bool {
    (try? registry.all().contains { $0.slug == slug }) == false && (try? Naming.validate(slug: slug)) != nil && FileManager.default.fileExists(atPath: paths.profile(slug).path)
  }

  /// "Claude 2", or the next number that isn't taken, not even by data kept from a removed clone.
  public func freeName(for app: String) throws -> String {
    let taken = Set(try registry.all().map(\.slug))
    var n = 2
    while true {
      let name = "\(app) \(n)", file = paths.applications.appendingPathComponent(try Naming.bundleFileName(for: name))
      let slug = try Naming.slug(from: name)
      if !taken.contains(slug), !hasKeptData(slug), !FileManager.default.fileExists(atPath: file.path) { return name }
      n += 1
    }
  }

  public struct Status {
    /// The original's version now, or nil if it's gone.
    public let originalVersion: String?
    public let appMissing, running: Bool
    /// The original is a different version by now.
    public let stale: Bool
    /// Made by another version of AppClone.
    public let oldLauncher: Bool
    public var needsRefresh: Bool { originalVersion != nil && (stale || oldLauncher || appMissing) }
  }

  public func status(_ r: CloneRecord) -> Status {
    let now = currentSourceVersion(r), missing = !FileManager.default.fileExists(atPath: r.appPath)
    return Status(
      originalVersion: now, appMissing: missing, running: isRunning(r), stale: now != nil && now != r.sourceVersion,
      oldLauncher: !missing && (try? hasCurrentLauncher(r)) != true)
  }

  /// Returns false if it was in the Dock already.
  @discardableResult
  public func pin(_ r: CloneRecord) throws -> Bool {
    guard let dock else { throw AppCloneError("the Dock isn't available in a test run") }
    guard FileManager.default.fileExists(atPath: r.appPath) else { throw AppCloneError("\(r.appPath) is missing") }
    return try dock.add(URL(fileURLWithPath: r.appPath))
  }

  /// A PNG of the icon a clone would get.
  public func iconPreview(app: URL, icon: IconSpec, slug: String) throws -> Data { try Icon.preview(app: app, icon: icon, slug: slug) }
}

extension CloneManager.Rebuilt {
  /// What to expect at the next launch, if anything.
  public func keychainNotice(_ m: CloneManager) -> String? {
    keychainWillAsk ? "macOS will ask once for \"\(m.keychainItem(record))\" when you open \(record.name). Choose Always Allow, or the clone is signed out." : nil
  }
}
