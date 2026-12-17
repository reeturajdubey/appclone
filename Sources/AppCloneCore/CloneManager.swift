import AppKit
import CryptoKit

public struct Finding {
  public enum Level: String { case ok, warning, problem }
  public let level: Level
  public let message: String
}

public struct CloneManager {
  public let paths: Paths
  public let registry: Registry
  let launcher: URL
  public let dock: Dock?
  let beforeRegistering: () throws -> Void
  let running: (String) -> Bool

  /// - launcher: the built AppCloneLauncher binary, copied into every clone.
  /// - dock: kept in step when clones are renamed or removed.
  public init(paths: Paths, launcher: URL, dock: Dock?) { self.init(paths: paths, launcher: launcher, dock: dock, beforeRegistering: {}) }

  /// - beforeRegistering: lets tests fail at the last step, to exercise the rollback.
  /// - running: lets tests act as if a clone with this bundle ID were running.
  init(paths: Paths, launcher: URL, dock: Dock? = nil, beforeRegistering: @escaping () throws -> Void = {}, running: @escaping (String) -> Bool = LaunchServices.isRunning) {
    self.running = running
    self.dock = dock
    self.beforeRegistering = beforeRegistering
    self.paths = paths
    self.launcher = launcher
    registry = Registry(file: paths.registryFile)
  }

  // MARK: Create

  public func source(for template: Template) -> URL? {
    let found = template.sourceBundleIds.lazy.compactMap { NSWorkspace.shared.urlForApplication(withBundleIdentifier: $0) }.first
    let listed = template.searchPaths.lazy.map { URL(fileURLWithPath: Placeholders(profile: "", slug: "", name: "", home: paths.home.path).expand($0)) }
    // Listed places first: LaunchServices may know about stray copies.
    return listed.first { FileManager.default.fileExists(atPath: $0.path) } ?? found
  }

  /// Which app to clone, and what to call it.
  /// - source: the app the user chose, if they did.
  public func resolve(_ template: Template, source given: URL?) throws -> (url: URL, name: String) {
    guard given != nil || !template.isGeneric else { throw AppCloneError("the \(template.id) template needs to know the app; pass --source /path/to/App.app") }
    guard let url = given ?? source(for: template) else { throw AppCloneError("\(template.displayName) isn't installed; pass --source /path/to/App.app") }
    guard template.isGeneric else { return (url, template.displayName) }
    let info = try InfoPlist.read(InfoPlist.url(in: url))
    return (url, info["CFBundleDisplayName"] as? String ?? info["CFBundleName"] as? String ?? url.deletingPathExtension().lastPathComponent)
  }

  public func create(template: Template, name: String, slug givenSlug: String?, icon: IconSpec, source givenSource: URL? = nil) throws -> CloneRecord {
    try locked { try createLocked(template: template, name: name.trimmingCharacters(in: .whitespacesAndNewlines), slug: givenSlug, icon: icon, source: givenSource) }
  }

  private func createLocked(template: Template, name: String, slug givenSlug: String?, icon: IconSpec, source givenSource: URL?) throws -> CloneRecord {
    let fm = FileManager.default
    let slug = try givenSlug ?? Naming.slug(from: name)
    try Naming.validate(slug: slug)
    guard try !registry.all().contains(where: { $0.slug == slug }) else { throw AppCloneError("a clone named \"\(slug)\" already exists") }
    let original = try Original(resolve(template, source: givenSource).url)
    let internalName = try original.check(name: name), app = paths.applications.appendingPathComponent("\(internalName).app")
    guard !fm.fileExists(atPath: app.path) else { throw AppCloneError("\(app.path) already exists") }
    try icon.check()
    let picture = try icon.image.map(Icon.normalized)
    let profile = paths.profile(slug)
    let record = try CloneRecord(
      slug: slug, name: name, template: template.id, bundleID: Naming.bundleID(source: original.bundleID, slug: slug), appPath: app.path, profilePath: profile.path,
      sourcePath: original.url.path, sourceVersion: original.version, createdAt: Date(), badge: icon.badge,
      badgeColor: icon.badge == nil ? nil : icon.color ?? IconSpec.defaultColor(slug: slug), hasPicture: picture != nil,
      productName: Profile.productName(at: profile) ?? internalName)

    let profileIsNew = !fm.fileExists(atPath: profile.path)
    var installed = false, linked = false
    do {
      try withStaging { staging in
        let work = try build(record, from: original, template: template, picture: picture, in: staging)
        linked = try makeShortLink(record, template)  // first, because the template's folders can be behind it
        try Profile.prepare(at: profile, template: template, values: placeholders(record), realHome: paths.home)
        try fm.moveItem(at: work, to: app)
        installed = true
        try savePicture(picture, slug: slug)
        try beforeRegistering()
        try Profile.save(productName: record.productName ?? internalName, at: profile)
        try registry.add(record)
      }
      LaunchServices.register(app)
      return record
    } catch {
      if installed { try? fm.removeItem(at: app) }
      if linked { removeShortLink(record) }
      if profileIsNew { try? fm.removeItem(at: profile) }
      if installed { try? savePicture(nil, slug: slug) }
      throw error
    }
  }

  /// The app a clone is made from, checked to be usable.
  private struct Original {
    let url: URL
    let info: [String: Any]
    let bundleID, executable, name, version: String

    init(_ given: URL) throws {
      // Resolve links: copying a link and then editing "the copy" would edit the original app.
      url = given.resolvingSymlinksInPath()
      guard !url.path.contains("/AppTranslocation/"), !url.path.hasPrefix("/Volumes/") else {
        throw AppCloneError("\(url.path) is on a disk image; move the app to /Applications first")
      }
      info = try InfoPlist.read(InfoPlist.url(in: url))
      guard let id = info["CFBundleIdentifier"] as? String, let exe = info["CFBundleExecutable"] as? String, let n = info["CFBundleName"] as? String
      else { throw AppCloneError("\(url.path) has an incomplete Info.plist") }
      (bundleID, executable, name) = (id, exe, n)
      guard info["AppCloneMetadata"] == nil else { throw AppCloneError("\(url.path) is itself a clone; use the original app") }
      version = info["CFBundleShortVersionString"] as? String ?? "?"
    }

    /// Without those that belong to the user's browser, mail app or Finder.
    var urlSchemes: [String] {
      let all = (info["CFBundleURLTypes"] as? [[String: Any]] ?? []).flatMap { $0["CFBundleURLSchemes"] as? [String] ?? [] }
      var seen: Set = ["http", "https", "mailto", "file", "ftp"]
      return all.map { $0.lowercased() }.filter { seen.insert($0).inserted }
    }

    /// Returns the name as used for files.
    func check(name new: String) throws -> String {
      let internalName = try Naming.internalName(for: new)
      for taken in [name, info["CFBundleDisplayName"] as? String, url.deletingPathExtension().lastPathComponent] {
        guard taken?.caseInsensitiveCompare(internalName) != .orderedSame else { throw AppCloneError("\"\(new)\" is the original app's own name; choose another") }
      }
      return internalName
    }
  }

  private func placeholders(_ r: CloneRecord) -> Placeholders { Placeholders(profile: r.profilePath, slug: r.slug, name: r.name, home: paths.home.path) }

  /// A hidden folder beside the clones, so putting an app in place is one rename.
  private func withStaging<T>(_ body: (URL) throws -> T) throws -> T {
    let staging = paths.applications.appendingPathComponent(".appclone-\(UUID().uuidString)")
    try FileManager.default.createDirectory(at: staging, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: staging) }
    return try body(staging)
  }

  private func linkExists(_ link: URL) -> Bool { (try? FileManager.default.attributesOfItem(atPath: link.path)) != nil }

  /// Returns true if it made the link.
  @discardableResult
  private func makeShortLink(_ r: CloneRecord, _ template: Template) throws -> Bool {
    let link = paths.shortLink(r.slug), fm = FileManager.default
    guard template.usesShortLink, (try? fm.destinationOfSymbolicLink(atPath: link.path)) != r.profilePath else { return false }
    guard !linkExists(link) else { throw AppCloneError("\(link.path) is in the way of a link the clone needs. It may hold data the clone saved there, so move it somewhere safe, then try again") }
    try fm.createDirectory(at: link.deletingLastPathComponent(), withIntermediateDirectories: true)
    try fm.createSymbolicLink(atPath: link.path, withDestinationPath: r.profilePath)
    return true
  }

  /// Only if it's the clone's.
  private func removeShortLink(_ r: CloneRecord) {
    let link = paths.shortLink(r.slug), fm = FileManager.default
    guard (try? fm.destinationOfSymbolicLink(atPath: link.path)) == r.profilePath else { return }
    try? fm.removeItem(at: link)
    rmdir(link.deletingLastPathComponent().path)  // does nothing unless it's empty
  }

  /// Something other than the clone's link in the link's place. If the link was lost, the
  /// app may have made a folder there and saved data in it, so nothing here deletes it.
  public func strayData(_ r: CloneRecord) -> URL? {
    let link = paths.shortLink(r.slug)
    return linkExists(link) && (try? FileManager.default.destinationOfSymbolicLink(atPath: link.path)) != r.profilePath ? link : nil
  }

  private func savePicture(_ data: Data?, slug: String) throws {
    let file = paths.icon(slug), fm = FileManager.default
    if let data {
      try fm.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
      try data.write(to: file, options: .atomic)
    } else if fm.fileExists(atPath: file.path) {
      try fm.removeItem(at: file)
    }
  }

  /// Makes the finished, signed app for a record inside `staging`.
  private func build(_ r: CloneRecord, from original: Original, template: Template, picture: Data?, in staging: URL) throws -> URL {
    let fm = FileManager.default, source = original.url, values = placeholders(r)
    let internalName = try original.check(name: r.name)
    let work = staging.appendingPathComponent("\(internalName).app")
    try fm.copyItem(at: source, to: work)  // an APFS clone: takes no extra space
    let contents = work.appendingPathComponent("Contents"), macOS = contents.appendingPathComponent("MacOS")
    for dir in [work, contents, macOS] {
      guard try fm.attributesOfItem(atPath: dir.path)[.type] as? FileAttributeType == .typeDirectory else { throw AppCloneError("\(source.path) is not a normal app bundle: \(dir.lastPathComponent) is a link") }
    }
    let entitlements = Entitlements.forClone(try Entitlements.read(from: source), strip: template.stripEntitlements)

    let profileFile = contents.appendingPathComponent("embedded.provisionprofile")
    if fm.fileExists(atPath: profileFile.path) { try fm.removeItem(at: profileFile) }  // tied to the vendor's team
    // Background agents have the vendor's own label, so macOS would mix them up with the original's.
    for d in ["LaunchAgents", "LaunchDaemons"] {
      let dir = contents.appendingPathComponent("Library/\(d)")
      if fm.fileExists(atPath: dir.path) { try fm.removeItem(at: dir) }
    }
    let real = "\(original.executable).appclone-real"
    try fm.moveItem(at: macOS.appendingPathComponent(original.executable), to: macOS.appendingPathComponent(real))
    try fm.copyItem(at: launcher, to: macOS.appendingPathComponent(original.executable))
    var config: [String: Any] = try ["realExecutable": real, "args": template.args.map(values.expand), "runsAsNode": Fuses.runsAsNode(work),
      "env": template.env.mapValues(values.expand),
      "urlSchemes": template.urlSchemes == ["*"] ? original.urlSchemes : template.urlSchemes, "originalBundleID": original.bundleID, "loginLock": paths.loginLock.path, "launcher": launcherHash()]
    if template.usesShortLink { config["shortLink"] = paths.shortLink(r.slug).path; config["profile"] = r.profilePath }
    try InfoPlist.write(config, to: Self.launchConfig(in: work))

    let hasIcon = r.badge != nil || picture != nil
    if hasIcon {
      let badge = try r.badge.map { (text: $0, color: try Icon.color(r.badgeColor ?? IconSpec.defaultColor(slug: r.slug))) }
      try Icon.write(app: source, picture: picture, badge: badge, to: Self.iconFile(in: work))
    }
    try Helpers.rename(in: work, from: original.name, to: internalName, bundleID: r.bundleID)
    try InfoPlist.write(
      InfoPlist.rewrite(
        original.info, name: r.name, internalName: internalName, bundleID: r.bundleID, iconFile: hasIcon ? "appclone.icns" : nil,
        metadata: ["slug": r.slug, "template": r.template, "sourcePath": source.path, "sourceVersion": original.version]),
      to: InfoPlist.url(in: work))
    try ProductName.set(r.productName ?? internalName, in: work)
    _ = try Shell.run("/usr/bin/xattr", ["-dr", "com.apple.quarantine", work.path])
    try Signing.signAdHoc(work, entitlements: entitlements)
    return work
  }

  private static func launchConfig(in app: URL) -> URL { app.appendingPathComponent("Contents/Resources/appclone-launch.plist") }
  private static func iconFile(in app: URL) -> URL { app.appendingPathComponent("Contents/Resources/appclone.icns") }

  // MARK: Change

  public struct Rebuilt {
    public let record: CloneRecord
    public let oldVersion: String
    /// macOS ties keychain access to the exact starter program. If that changed, it
    /// asks once more when the clone is next opened.
    public let keychainWillAsk: Bool
    /// The clone is fine, but its Dock tile couldn't be updated.
    public var dockProblem: String?
  }

  /// Makes the clone again from the original as it is now. The clone's data stays as it is.
  /// Returns nil if it's up to date already.
  @discardableResult
  public func refresh(_ r: CloneRecord, force: Bool = false) throws -> Rebuilt? {
    try locked {
      let now = try registry.record(r.slug)
      if !force, currentSourceVersion(now) == now.sourceVersion, try hasCurrentLauncher(now) { return nil }
      return try rebuild(now) { _ in }
    }
  }

  /// Changes the name macOS shows. The slug, the data and the sign-in stay.
  public func rename(_ r: CloneRecord, to name: String) throws -> Rebuilt {
    try locked { try rebuild(registry.record(r.slug)) { $0.name = name.trimmingCharacters(in: .whitespacesAndNewlines) } }
  }

  /// - keepImage: keep a picture chosen earlier, and change only the badge.
  @discardableResult
  public func setIcon(_ r: CloneRecord, _ icon: IconSpec, keepImage: Bool = false) throws -> Rebuilt {
    try icon.check()
    let picture = try icon.image.map(Icon.normalized)
    return try locked {
      try rebuild(registry.record(r.slug), picture: keepImage && picture == nil ? .keep : .set(picture)) {
        $0.badge = icon.badge
        $0.badgeColor = icon.badge == nil ? nil : icon.color ?? $0.badgeColor ?? IconSpec.defaultColor(slug: r.slug)
      }
    }
  }

  private enum Picture { case keep, set(Data?) }

  private func launcherHash() throws -> String { SHA256.hash(data: try Data(contentsOf: launcher)).map { String(format: "%02x", $0) }.joined() }

  /// False if the app is missing, or was made by another version of AppClone.
  func hasCurrentLauncher(_ r: CloneRecord) throws -> Bool {
    guard let config = try? InfoPlist.read(Self.launchConfig(in: URL(fileURLWithPath: r.appPath))) else { return false }
    return try config["launcher"] as? String == launcherHash()
  }

  /// Call this with the lock held, and with a record read since then: the clone may have
  /// been changed or removed while this process waited.
  private func rebuild(_ old: CloneRecord, picture change: Picture = .keep, _ edit: (inout CloneRecord) -> Void) throws -> Rebuilt {
    let fm = FileManager.default, oldApp = URL(fileURLWithPath: old.appPath), hadApp = fm.fileExists(atPath: old.appPath)
    try checkOwnership(old)
    guard !isRunning(old) else { throw AppCloneError("\(old.name) is running; quit it first") }
    guard fm.fileExists(atPath: old.sourcePath) else { throw AppCloneError("the original app is missing: \(old.sourcePath)") }
    let template = try TemplateStore(userDirectory: paths.userTemplates).template(old.template)
    let original = try Original(URL(fileURLWithPath: old.sourcePath))
    guard old.bundleID == Naming.bundleID(source: original.bundleID, slug: old.slug) else { throw AppCloneError("\(old.sourcePath) is not the app \(old.name) was made from") }

    var new = old
    new.productName = try old.productName ?? Naming.internalName(for: old.name)
    if old.badge == nil, old.hasPicture == nil, fm.fileExists(atPath: Self.iconFile(in: oldApp).path) {  // made by Phase 1, which didn't record it
      new.badge = Naming.defaultBadge(for: old.name, app: template.displayName)
      new.badgeColor = IconSpec.palette[0]
    }
    edit(&new)
    new.sourceVersion = original.version
    let hadPicture = old.hasPicture == true, oldPicture = hadPicture ? try? Data(contentsOf: paths.icon(old.slug)) : nil
    let picture: Data?
    switch change {
    case .set(let p): picture = p
    case .keep where hadPicture && oldPicture == nil:
      throw AppCloneError("the picture for \(old.name)'s icon can't be read: \(paths.icon(old.slug).path)\nChoose another with `appclone icon \(old.slug) --icon <file>`, or use `appclone icon \(old.slug) --reset`")
    case .keep: picture = oldPicture
    }
    new.hasPicture = picture != nil
    let internalName = try original.check(name: new.name)
    let app = internalName == oldApp.deletingPathExtension().lastPathComponent ? oldApp : paths.applications.appendingPathComponent("\(internalName).app")
    let onlyCase = hadApp && app.path.caseInsensitiveCompare(oldApp.path) == .orderedSame
    guard onlyCase || !fm.fileExists(atPath: app.path) else { throw AppCloneError("\(app.path) already exists") }
    new.appPath = app.path

    let asks = try withStaging { staging -> Bool in
      let work = try build(new, from: original, template: template, picture: picture, in: staging)
      let asks = try !hadApp || starterHash(work) != starterHash(oldApp)
      try makeShortLink(new, template)
      try Profile.prepare(at: URL(fileURLWithPath: new.profilePath), template: template, values: placeholders(new), realHome: paths.home)
      let aside = staging.appendingPathComponent("previous.app")
      var movedOld = false, installed = false
      do {
        guard !isRunning(old) else { throw AppCloneError("\(old.name) was opened meanwhile; quit it, then try again") }
        if hadApp { try fm.moveItem(at: oldApp, to: aside); movedOld = true }
        try fm.moveItem(at: work, to: app)
        installed = true
        try savePicture(picture, slug: new.slug)
        try beforeRegistering()
        try Profile.save(productName: new.productName ?? internalName, at: URL(fileURLWithPath: new.profilePath))
        try registry.replace(new)
      } catch {
        if installed { try? fm.removeItem(at: app) }
        if movedOld { try? fm.moveItem(at: aside, to: oldApp) }
        if installed, oldPicture != nil || !hadPicture { try? savePicture(oldPicture, slug: new.slug) }
        throw error
      }
      return asks
    }
    if app.path != oldApp.path { LaunchServices.unregister(oldApp) }
    LaunchServices.register(app)
    var done = Rebuilt(record: new, oldVersion: old.sourceVersion, keychainWillAsk: asks)
    if app.path != oldApp.path { do { try dock?.replace(oldApp, with: app) } catch { done.dockProblem = "\(error)" } }
    return done
  }

  private func starterHash(_ app: URL) throws -> String? {
    guard let real = try InfoPlist.read(Self.launchConfig(in: app))["realExecutable"] as? String else { return nil }
    return try Signing.codeHash(app.appendingPathComponent("Contents/MacOS/\(real)"))
  }

  /// The kinds of link the clone can open, such as claude://.
  public func urlSchemes(of r: CloneRecord) -> [String] {
    (try? InfoPlist.read(Self.launchConfig(in: URL(fileURLWithPath: r.appPath))))?["urlSchemes"] as? [String] ?? []
  }

  /// The name of the clone's item in the login keychain.
  public func keychainItem(_ r: CloneRecord) -> String {
    if let fixed = (try? TemplateStore(userDirectory: paths.userTemplates).template(r.template))?.keychainItem { return fixed }
    return "\(r.productName ?? URL(fileURLWithPath: r.appPath).deletingPathExtension().lastPathComponent) Safe Storage"
  }

  /// True if another clone needs the same item.
  public func sharesKeychainItem(_ r: CloneRecord) -> Bool {
    let item = keychainItem(r)
    return ((try? registry.all()) ?? []).contains { $0.slug != r.slug && keychainItem($0) == item }
  }

  /// Sends the app's links to this clone until the session ends.
  public func beginLogin(_ r: CloneRecord) throws -> LoginSession {
    try checkOwnership(r)
    guard FileManager.default.fileExists(atPath: r.appPath) else { throw AppCloneError("\(r.appPath) is missing") }
    let config = try InfoPlist.read(Self.launchConfig(in: URL(fileURLWithPath: r.appPath)))
    guard config["loginLock"] as? String == paths.loginLock.path else {
      throw AppCloneError("\(r.name) was made by an older AppClone, and would give the links back too early; quit it and refresh it first (`appclone refresh \(r.slug)`)")
    }
    let schemes = urlSchemes(of: r)
    guard !schemes.isEmpty else { throw AppCloneError("\(r.name) doesn't use links to sign in; sign in as usual") }
    return try LoginSession(lockFile: paths.loginLock, launcher: launcher, clone: r.bundleID, original: String(r.bundleID.dropLast(".appclone.\(r.slug)".count)), schemes: schemes)
  }

  // MARK: Use

  public func launch(_ r: CloneRecord) throws {
    guard FileManager.default.fileExists(atPath: r.appPath) else { throw AppCloneError("\(r.appPath) is missing") }
    let usesLink = try? InfoPlist.read(Self.launchConfig(in: URL(fileURLWithPath: r.appPath)))["shortLink"] != nil
    if usesLink == true, let stray = strayData(r) { throw AppCloneError(Self.strayAdvice(r, stray)) }
    // `open` passes the environment on, and with this variable some apps wouldn't start.
    try Shell.check("/usr/bin/env", ["-u", "ELECTRON_RUN_AS_NODE", "/usr/bin/open", r.appPath])
  }

  private static func strayAdvice(_ r: CloneRecord, _ stray: URL) -> String {
    "\(stray.path) should be a link to \(r.profilePath), but something else is there. It may hold newer data from \(r.name), so quit the clone and move it somewhere safe. The link comes back at the next launch"
  }

  public func isRunning(_ r: CloneRecord) -> Bool { running(r.bundleID) }

  /// The source app's version now, or nil if it's gone.
  public func currentSourceVersion(_ r: CloneRecord) -> String? {
    (try? InfoPlist.read(InfoPlist.url(in: URL(fileURLWithPath: r.sourcePath))))?["CFBundleShortVersionString"] as? String
  }

  public func doctor(_ r: CloneRecord) throws -> [Finding] {
    let fm = FileManager.default, app = URL(fileURLWithPath: r.appPath)
    var out: [Finding] = []
    func add(_ level: Finding.Level, _ message: String) { out.append(Finding(level: level, message: message)) }

    if !fm.fileExists(atPath: r.appPath) {
      add(.problem, "the app is missing: \(r.appPath)")
    } else {
      if let p = try Signing.problem(with: app) { add(.problem, "the signature is not valid, so it may not launch: \(p)") } else { add(.ok, "signature is valid") }
      if try Shell.run("/usr/bin/xattr", ["-p", "com.apple.quarantine", r.appPath]).status == 0 { add(.warning, "the app is quarantined") }
    }
    if fm.fileExists(atPath: r.profilePath) { add(.ok, "profile is present") } else { add(.problem, "the profile is missing: \(r.profilePath)") }
    switch currentSourceVersion(r) {
    case nil: add(.warning, "the original app is missing: \(r.sourcePath)")
    case r.sourceVersion?: add(.ok, "up to date with the original (\(r.sourceVersion))")
    case let v?: add(.warning, "stale: cloned from \(r.sourceVersion), the original is now \(v); run `appclone refresh \(r.slug)`")
    }
    if fm.fileExists(atPath: r.appPath), try !hasCurrentLauncher(r) { add(.warning, "made by another version of AppClone; run `appclone refresh \(r.slug)`") }
    if let template = try? TemplateStore(userDirectory: paths.userTemplates).template(r.template) {
      for scheme in urlSchemes(of: r) where URLSchemes.defaultHandlerBundleID(for: scheme) == r.bundleID {
        add(.warning, "\(scheme):// links open in this clone instead of the original")
      }
      if template.usesShortLink {
        if let stray = strayData(r) { add(.problem, Self.strayAdvice(r, stray)) }
        else if !linkExists(paths.shortLink(r.slug)) { add(.warning, "the link \(paths.shortLink(r.slug).path) is missing; it comes back at the next launch") }
      }
      for p in template.knownSharedPaths { add(.warning, "shared with the original: \(p)") }
    }
    return out
  }

  // MARK: Remove

  /// What `remove` would discard. Throws if the record doesn't describe a clone made here.
  public func removalPlan(_ r: CloneRecord, keepData: Bool) throws -> [URL] {
    try checkOwnership(r)
    let prefs = paths.home.appendingPathComponent("Library/Preferences/\(r.bundleID).plist")
    let all = [URL(fileURLWithPath: r.appPath)] + (keepData ? [] : [URL(fileURLWithPath: r.profilePath), prefs, paths.icon(r.slug)])
    return all.filter { FileManager.default.fileExists(atPath: $0.path) }
  }

  /// The registry is an editable file, so check what it points at before removing anything.
  private func checkOwnership(_ r: CloneRecord) throws {
    try Naming.validate(slug: r.slug)
    guard r.profilePath == paths.profile(r.slug).path else { throw AppCloneError("refusing: \(r.profilePath) is not this clone's profile folder") }
    guard r.bundleID.hasSuffix(".appclone.\(r.slug)"), !r.bundleID.contains("/") else { throw AppCloneError("refusing: \(r.bundleID) is not this clone's bundle ID") }
    if FileManager.default.fileExists(atPath: r.appPath) {
      let info = try InfoPlist.read(InfoPlist.url(in: URL(fileURLWithPath: r.appPath)))
      guard (info["AppCloneMetadata"] as? [String: String])?["slug"] == r.slug, info["CFBundleIdentifier"] as? String == r.bundleID else {
        throw AppCloneError("refusing: \(r.appPath) is not the clone \"\(r.slug)\"")
      }
    }
  }

  /// Returns what went wrong if only the Dock tile couldn't be removed.
  /// - r: the clone as the user saw it when they agreed. If it has changed since, this throws.
  /// - discard: what to do with each item. Moves to the Trash by default.
  @discardableResult
  public func remove(_ r: CloneRecord, keepData: Bool, force: Bool = false, discard: (URL) throws -> Void = { _ = try trash($0) }) throws -> String? {
    try locked {
      let items = try removalPlan(r, keepData: keepData), now = try registry.record(r.slug)
      guard now.appPath == r.appPath, now.bundleID == r.bundleID, Int(now.createdAt.timeIntervalSince1970) == Int(r.createdAt.timeIntervalSince1970) else { throw AppCloneError("\(r.name) was changed meanwhile; try again") }
      guard force || !isRunning(r) else { throw AppCloneError("\(r.name) is running; quit it first") }
      let app = URL(fileURLWithPath: r.appPath)
      LaunchServices.unregister(app)
      for item in items { try discard(item) }
      try registry.remove(r.slug)
      if !keepData || !isRunning(r) { removeShortLink(r) }  // with --force, the app can still be saving through it
      do { try dock?.remove(app) } catch { return "\(error)" }
      return nil
    }
  }

  /// Moves to the Trash. macOS follows an app there and would keep offering it for its
  /// links, so it's unregistered at both places. macOS can add it back a moment later, so this
  /// repeats until it has been gone for half a second, or 5 s have passed.
  @discardableResult
  public static func trash(_ item: URL) throws -> URL? {
    var moved: NSURL?
    try FileManager.default.trashItem(at: item, resultingItemURL: &moved)
    if let moved = moved as URL?, let id = Bundle(url: moved)?.bundleIdentifier, moved.pathExtension == "app" {
      var quiet = 0
      for _ in 0..<50 where quiet < 5 {
        let places = [item.standardizedFileURL.path, moved.standardizedFileURL.path]
        let known = NSWorkspace.shared.urlsForApplications(withBundleIdentifier: id).filter { places.contains($0.standardizedFileURL.path) }
        known.forEach(LaunchServices.unregister)
        quiet = known.isEmpty ? quiet + 1 : 0
        usleep(100_000)
      }
    }
    return moved as URL?
  }

  /// One change at a time, across processes. The lock goes away with the process.
  private func locked<T>(_ body: () throws -> T) throws -> T {
    try FileManager.default.createDirectory(at: paths.support, withIntermediateDirectories: true)
    let fd = open(paths.lockFile.path, O_CREAT | O_RDWR | O_CLOEXEC, 0o600)
    guard fd >= 0 else { throw AppCloneError("can't open \(paths.lockFile.path): \(String(cString: strerror(errno)))") }
    defer { close(fd) }
    while flock(fd, LOCK_EX) != 0 { guard errno == EINTR else { throw AppCloneError("can't lock \(paths.lockFile.path)") } }
    return try body()
  }
}
