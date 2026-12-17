import AppKit
import Foundation
import Testing

@testable import AppCloneCore

/// Refresh, rename, icons, Dock and login. Serialized: these sign bundles.
extension IntegrationTests {
  struct Setup {
    let t: TempDir, m: CloneManager, tpl: Template, source: URL, dock: Dock
  }
  func setUp2(inBuildFolder: Bool = false, scheme: String = "appclone-fixture", id: String = "test.vendor.fixture") throws -> Setup {
    let t = try TempDir(inBuildFolder: inBuildFolder), (base, tpl) = try setUp(t, scheme: scheme, id: id)
    let dock = Dock(domain: t.url.appendingPathComponent("dock").path, restart: {})  // a path, so no file is left in ~/Library/Preferences
    UserDefaults.standard.setPersistentDomain(["persistent-apps": [] as [Any]], forName: dock.domain)
    try write(String(decoding: JSONEncoder().encode(tpl), as: UTF8.self), to: base.paths.userTemplates.appendingPathComponent("fixture.json"))
    return Setup(t: t, m: CloneManager(paths: base.paths, launcher: base.launcher, dock: dock), tpl: tpl, source: URL(fileURLWithPath: tpl.searchPaths[0]), dock: dock)
  }
  func finish(_ s: Setup) {
    for r in (try? s.m.registry.all()) ?? [] { LaunchServices.unregister(URL(fileURLWithPath: r.appPath)) }
    UserDefaults.standard.removePersistentDomain(forName: s.dock.domain)
    s.t.remove()
  }
  func setVersion(_ v: String, of app: URL) throws {
    var p = try plist(InfoPlist.url(in: app)); p["CFBundleShortVersionString"] = v; try writePlist(p, to: InfoPlist.url(in: app))
  }
  func info(_ r: CloneRecord) throws -> [String: Any] { try plist(InfoPlist.url(in: URL(fileURLWithPath: r.appPath))) }
  func productName(_ r: CloneRecord) throws -> String? {
    let asar = try Data(contentsOf: URL(fileURLWithPath: r.appPath).appendingPathComponent("Contents/Resources/app.asar"))
    return (try JSONSerialization.jsonObject(with: readAsar(asar, "package.json").content) as? [String: Any])?["productName"] as? String
  }
  func icns(_ r: CloneRecord) -> URL { URL(fileURLWithPath: r.appPath).appendingPathComponent("Contents/Resources/appclone.icns") }

  func saveRegistry(_ records: [CloneRecord], _ s: Setup) throws {
    let encoder = JSONEncoder()
    encoder.dateEncodingStrategy = .iso8601
    try encoder.encode(records).write(to: s.m.paths.registryFile)
  }

  // MARK: refresh

  @Test func refreshTakesTheNewVersionAndKeepsTheData() throws {
    let s = try setUp2(); defer { finish(s) }
    var r = try s.m.create(template: s.tpl, name: "Fixture KD", slug: nil, icon: IconSpec(badge: "KD"))
    let old = Date(timeIntervalSince1970: 1_700_000_000)
    r.createdAt = old
    try saveRegistry([r], s)
    let mine = URL(fileURLWithPath: r.profilePath).appendingPathComponent("userData/mine"), badge = try pixel(icns(r), 0.43, 0.735)
    try write("keep", to: mine)
    try setVersion("2.0.0", of: s.source)

    let done = try #require(try s.m.refresh(r))
    #expect(done.record.sourceVersion == "2.0.0")
    #expect(done.oldVersion == "1.2.3")
    #expect(!done.keychainWillAsk)  // the starter program is the same file
    #expect(try info(r)["CFBundleShortVersionString"] as? String == "2.0.0")
    #expect(try info(r)["CFBundleIdentifier"] as? String == r.bundleID)
    let now = try pixel(icns(r), 0.43, 0.735)
    #expect(now == badge)
    #expect(try String(contentsOf: mine, encoding: .utf8) == "keep")
    #expect(try s.m.registry.record(r.slug).sourceVersion == "2.0.0")
    #expect(try s.m.registry.record(r.slug).createdAt == old)
    #expect(try FileManager.default.contentsOfDirectory(atPath: s.m.paths.applications.path) == ["Fixture KD.app"])
    #expect(try Signing.problem(with: URL(fileURLWithPath: r.appPath)) == nil)
  }

  @Test func refreshSkipsAnUpToDateCloneUnlessForced() throws {
    let s = try setUp2(); defer { finish(s) }
    let r = try s.m.create(template: s.tpl, name: "Fixture KD", slug: nil, badge: nil)
    #expect(try s.m.refresh(r) == nil)
    #expect(try s.m.refresh(r, force: true) != nil)
  }

  @Test func refreshSaysWhenTheKeychainWillAsk() throws {
    let s = try setUp2(); defer { finish(s) }
    let r = try s.m.create(template: s.tpl, name: "Fixture KD", slug: nil, badge: nil)
    let exe = s.source.appendingPathComponent("Contents/MacOS/Fixture")
    try FileManager.default.removeItem(at: exe)
    try FileManager.default.copyItem(at: builtProduct("AppCloneLauncher"), to: exe)
    #expect(try s.m.refresh(r, force: true)?.keychainWillAsk == true)
  }

  @Test func failedRefreshLeavesTheOldCloneWorking() throws {
    let s = try setUp2(); defer { finish(s) }
    let r = try s.m.create(template: s.tpl, name: "Fixture KD", slug: nil, badge: nil)
    let before = try snapshot(URL(fileURLWithPath: r.appPath))
    try setVersion("2.0.0", of: s.source)
    let late = CloneManager(paths: s.m.paths, launcher: s.m.launcher, dock: s.dock, beforeRegistering: { throw AppCloneError("late") })
    #expect(throws: AppCloneError.self) { try late.refresh(r) }
    #expect(throws: AppCloneError.self) { try late.rename(r, to: "Other") }
    #expect(try snapshot(URL(fileURLWithPath: r.appPath)) == before)
    #expect(try s.m.registry.record(r.slug).sourceVersion == "1.2.3")
    #expect(FileManager.default.fileExists(atPath: r.profilePath))
    #expect(try FileManager.default.contentsOfDirectory(atPath: s.m.paths.applications.path) == ["Fixture KD.app"])
  }

  @Test func failedIconChangeKeepsTheOldPicture() throws {
    let s = try setUp2(); defer { finish(s) }
    let file = s.t.url.appendingPathComponent("mine.png")
    try image(.blue, at: file)
    let r = try s.m.create(template: s.tpl, name: "Fixture KD", slug: nil, icon: IconSpec(image: file))
    let before = try Data(contentsOf: s.m.paths.icon(r.slug))
    let late = CloneManager(paths: s.m.paths, launcher: s.m.launcher, beforeRegistering: { throw AppCloneError("late") })
    try image(.red, at: file)
    for spec in [IconSpec(), IconSpec(image: file)] {
      #expect(throws: AppCloneError.self) { try late.setIcon(r, spec) }
      #expect(try Data(contentsOf: s.m.paths.icon(r.slug)) == before)
    }
  }

  @Test func aRunningCloneIsNeverReplaced() throws {
    let s = try setUp2(); defer { finish(s) }
    let r = try s.m.create(template: s.tpl, name: "Fixture KD", slug: nil, badge: nil)
    let before = try snapshot(URL(fileURLWithPath: r.appPath))
    var checks = 0
    // Running from the start, or opened while the new app was being built.
    for startsAt in [1, 2] {
      checks = 0
      let m = CloneManager(paths: s.m.paths, launcher: s.m.launcher, running: { _ in checks += 1; return checks >= startsAt })
      #expect(throws: AppCloneError.self, "\(startsAt)") { try m.refresh(r, force: true) }
      #expect(try snapshot(URL(fileURLWithPath: r.appPath)) == before)
    }
  }

  /// `refresh --all` reads every record first, and another command can finish meanwhile.
  @Test func recordsReadEarlierDontUndoLaterChanges() throws {
    let s = try setUp2(); defer { finish(s) }
    let file = s.t.url.appendingPathComponent("mine.png")
    try image(.blue, at: file)
    let stale = try s.m.create(template: s.tpl, name: "Fixture KD", slug: nil, badge: nil)

    try s.m.setIcon(stale, IconSpec(image: file))
    _ = try s.m.refresh(stale, force: true)
    #expect(FileManager.default.fileExists(atPath: s.m.paths.icon(stale.slug).path))

    _ = try s.m.rename(stale, to: "New")
    let r = try #require(try s.m.refresh(stale, force: true)).record
    #expect(r.name == "New")
    #expect(try FileManager.default.contentsOfDirectory(atPath: s.m.paths.applications.path) == ["New.app"])
    // What was shown before asking is no longer what would go.
    #expect(throws: AppCloneError.self) { try s.m.remove(stale, keepData: false, discard: { try FileManager.default.removeItem(at: $0) }) }

    try s.m.remove(r, keepData: false, discard: { try FileManager.default.removeItem(at: $0) })
    #expect(throws: AppCloneError.self) { try s.m.refresh(stale, force: true) }
    #expect(try FileManager.default.contentsOfDirectory(atPath: s.m.paths.applications.path).isEmpty)
    #expect(!FileManager.default.fileExists(atPath: stale.profilePath))
  }

  /// A clone made by an older AppClone has that version's launcher in it.
  @Test func refreshAlsoReplacesAnOldLauncher() throws {
    let s = try setUp2(); defer { finish(s) }
    let r = try s.m.create(template: s.tpl, name: "Fixture KD", slug: nil, badge: nil)
    let config = URL(fileURLWithPath: r.appPath).appendingPathComponent("Contents/Resources/appclone-launch.plist")
    var p = try plist(config)
    (p["loginLock"], p["launcher"]) = (nil, nil)
    try writePlist(p, to: config)
    #expect { try s.m.beginLogin(r) } throws: { "\($0)".contains("appclone refresh") }  // its guard would take the links back
    #expect(try s.m.refresh(r) != nil)
    #expect(try s.m.refresh(r) == nil)
  }

  @Test func keptDataStaysReadableUnderANewName() throws {
    let s = try setUp2(); defer { finish(s) }
    let r = try s.m.create(template: s.tpl, name: "Fixture KD", slug: nil, badge: nil)
    let n = try s.m.rename(r, to: "Client").record
    try s.m.remove(n, keepData: true, discard: { try FileManager.default.removeItem(at: $0) })
    let again = try s.m.create(template: s.tpl, name: "Client", slug: "fixture-kd", badge: nil)
    #expect(try productName(again) == "Fixture KD")
    #expect(s.m.keychainItem(again) == "Fixture KD Safe Storage")
  }

  @Test func refreshWithoutTheOriginalKeepsTheClone() throws {
    let s = try setUp2(); defer { finish(s) }
    let r = try s.m.create(template: s.tpl, name: "Fixture KD", slug: nil, badge: nil)
    try FileManager.default.removeItem(at: s.source)
    #expect(throws: AppCloneError.self) { try s.m.refresh(r, force: true) }
    #expect(FileManager.default.fileExists(atPath: r.appPath))
  }

  @Test func refreshRefusesAnEditedAppPath() throws {
    let s = try setUp2(); defer { finish(s) }
    var r = try s.m.create(template: s.tpl, name: "Fixture KD", slug: nil, badge: nil)
    r.appPath = s.source.path
    try saveRegistry([r], s)
    let before = try snapshot(s.source)
    #expect(throws: AppCloneError.self) { try s.m.refresh(r, force: true) }
    #expect(try snapshot(s.source) == before)
  }

  // MARK: rename

  /// The keychain key is named after the product name, so that one has to stay.
  @Test func renameChangesTheNameAndKeepsTheSignIn() throws {
    let s = try setUp2(); defer { finish(s) }
    let r = try s.m.create(template: s.tpl, name: "Fixture KD", slug: nil, badge: nil)
    try s.dock.add(URL(fileURLWithPath: r.appPath))
    let n = try s.m.rename(r, to: "Fixture Client").record
    #expect(n.name == "Fixture Client" && n.slug == "fixture-kd" && n.bundleID == r.bundleID && n.profilePath == r.profilePath)
    #expect(try FileManager.default.contentsOfDirectory(atPath: s.m.paths.applications.path) == ["Fixture Client.app"])
    #expect(try info(n)["CFBundleDisplayName"] as? String == "Fixture Client")
    #expect(try productName(n) == "Fixture KD")
    #expect(s.dock.contains(URL(fileURLWithPath: n.appPath)) && !s.dock.contains(URL(fileURLWithPath: r.appPath)))
    // And it's still remembered by later refreshes.
    let again = try #require(try s.m.refresh(n, force: true)).record
    #expect(try productName(again) == "Fixture KD")
    #expect(s.m.keychainItem(again) == "Fixture KD Safe Storage")
  }

  @Test func renameCanChangeOnlyTheCase() throws {
    let s = try setUp2(); defer { finish(s) }
    let r = try s.m.create(template: s.tpl, name: "Fixture kd", slug: nil, badge: nil)
    _ = try s.m.rename(r, to: "Fixture KD")
    #expect(try FileManager.default.contentsOfDirectory(atPath: s.m.paths.applications.path) == ["Fixture KD.app"])
  }

  @Test func renameNeverReplacesAnotherApp() throws {
    let s = try setUp2(); defer { finish(s) }
    let r = try s.m.create(template: s.tpl, name: "Fixture KD", slug: nil, badge: nil)
    let other = s.m.paths.applications.appendingPathComponent("Other.app/file")
    try write("theirs", to: other)
    for name in ["Other", "Fixture", ""] { #expect(throws: AppCloneError.self, "\(name)") { try s.m.rename(r, to: name) } }
    #expect(try String(contentsOf: other, encoding: .utf8) == "theirs")
    #expect(FileManager.default.fileExists(atPath: r.appPath))
  }

  @Test func renameSucceedsEvenIfTheDockDoesNot() throws {
    let s = try setUp2(); defer { finish(s) }
    let r = try s.m.create(template: s.tpl, name: "Fixture KD", slug: nil, badge: nil)
    try s.dock.add(URL(fileURLWithPath: r.appPath))
    let m = CloneManager(paths: s.m.paths, launcher: s.m.launcher, dock: Dock(domain: s.dock.domain, restart: { throw AppCloneError("no Dock") }))
    let n = try m.rename(r, to: "Other")
    #expect(n.dockProblem != nil)
    #expect(try s.m.registry.record(r.slug).name == "Other")
  }

  // MARK: icons

  @Test func lostPictureCanBeRepaired() throws {
    let s = try setUp2(); defer { finish(s) }
    let file = s.t.url.appendingPathComponent("mine.png")
    try image(.blue, at: file)
    let r = try s.m.create(template: s.tpl, name: "Fixture KD", slug: nil, icon: IconSpec(image: file))
    try FileManager.default.removeItem(at: s.m.paths.icon(r.slug))
    #expect { try s.m.refresh(r, force: true) } throws: { "\($0)".contains("appclone icon") }
    try s.m.setIcon(r, IconSpec())
    #expect(try s.m.refresh(r, force: true) != nil)
  }

  @Test func iconOptionsThatWouldBeIgnoredAreErrors() throws {
    let s = try setUp2(); defer { finish(s) }
    let r = try s.m.create(template: s.tpl, name: "Fixture KD", slug: nil, badge: "KD")
    #expect(throws: AppCloneError.self) { try s.m.setIcon(r, IconSpec(color: "#0000ff")) }
    #expect(throws: AppCloneError.self) { try s.m.create(template: s.tpl, name: "Two", slug: nil, icon: IconSpec(color: "#0000ff")) }
    #expect(try s.m.setIcon(r, IconSpec(badge: " ")).record.badge == nil)  // an empty badge means none
    #expect(!FileManager.default.fileExists(atPath: icns(r).path))
  }

  func image(_ color: NSColor, at url: URL) throws {
    let rep = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: 64, pixelsHigh: 64, bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0)!
    NSGraphicsContext.saveGraphicsState(); NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: rep)
    color.setFill(); NSRect(x: 0, y: 0, width: 64, height: 64).fill(); NSGraphicsContext.restoreGraphicsState()
    try rep.representation(using: .png, properties: [:])!.write(to: url)
  }
  /// Colour in the 1024 px image, as 0–255 values. x and y are fractions from the top left.
  func pixel(_ icns: URL, _ x: Double, _ y: Double) throws -> [Int] {
    let reps = try #require(NSImage(contentsOf: icns)).representations.compactMap { $0 as? NSBitmapImageRep }
    let big = try #require(reps.max { $0.pixelsWide < $1.pixelsWide })
    let c = try #require(big.colorAt(x: Int(x * Double(big.pixelsWide)), y: Int(y * Double(big.pixelsHigh)))?.usingColorSpace(.deviceRGB))
    return [c.redComponent, c.greenComponent, c.blueComponent].map { Int(($0 * 255).rounded()) }
  }

  @Test func customIconAndBadgeColourSurviveRefresh() throws {
    let s = try setUp2(); defer { finish(s) }
    let file = s.t.url.appendingPathComponent("mine.png")
    try image(NSColor(deviceRed: 0, green: 0, blue: 1, alpha: 1), at: file)
    var r = try s.m.create(template: s.tpl, name: "Fixture KD", slug: nil, icon: IconSpec(badge: "KD", color: "#00ff00", image: file))
    try FileManager.default.removeItem(at: file)  // the clone keeps its own copy
    for step in ["create", "refresh"] {
      #expect(try pixel(icns(r), 0.1, 0.1)[2] > 200, "\(step): background")
      let pill = try pixel(icns(r), 0.43, 0.735)
      #expect(pill[1] > 200 && pill[0] < 90 && pill[2] < 90, "\(step): badge \(pill)")
      r = try #require(try s.m.refresh(r, force: true)).record
    }
    // Changing only the badge keeps the picture; going back to the default drops both.
    r = try s.m.setIcon(r, IconSpec(badge: "X", color: "#ff0000"), keepImage: true).record
    #expect(try pixel(icns(r), 0.1, 0.1)[2] > 200)
    #expect(try pixel(icns(r), 0.43, 0.735)[0] > 200)
    #expect(try s.m.removalPlan(r, keepData: false).contains(s.m.paths.icon(r.slug)))
    r = try s.m.setIcon(r, IconSpec()).record
    #expect(!FileManager.default.fileExists(atPath: icns(r).path))
    #expect(!FileManager.default.fileExists(atPath: s.m.paths.icon(r.slug).path))
  }

  @Test func unusableIconsAreRejectedBeforeAnythingIsMade() throws {
    let s = try setUp2(); defer { finish(s) }
    let bad = s.t.url.appendingPathComponent("bad.png")
    try write("not an image", to: bad)
    for spec in [IconSpec(image: bad), IconSpec(image: s.t.url.appendingPathComponent("none.png")), IconSpec(badge: "KD", color: "reddish")] {
      #expect(throws: AppCloneError.self) { try s.m.create(template: s.tpl, name: "Fixture KD", slug: nil, icon: spec) }
    }
    #expect(try s.m.registry.all().isEmpty)
    #expect(!FileManager.default.fileExists(atPath: s.m.paths.profile("fixture-kd").path))
    #expect(!FileManager.default.fileExists(atPath: s.m.paths.icon("fixture-kd").path))
  }

  /// Made before icons were recorded: keeps the badge it has.
  @Test func cloneFromPhase1KeepsItsBadge() throws {
    let s = try setUp2(); defer { finish(s) }
    var r = try s.m.create(template: s.tpl, name: "Fixture KD", slug: nil, icon: IconSpec(badge: "KD", color: "#E11D48"))
    let badge = try pixel(icns(r), 0.43, 0.735)
    (r.badge, r.badgeColor, r.hasPicture, r.productName) = (nil, nil, nil, nil)
    try saveRegistry([r], s)
    let n = try #require(try s.m.refresh(s.m.registry.record(r.slug), force: true)).record
    #expect(try pixel(icns(n), 0.43, 0.735) == badge)
    #expect(n.badge == "KD")
    #expect(try productName(n) == "Fixture KD")
  }

  // MARK: Dock

  @Test func dockAddAndRemoveLeaveOtherTilesAlone() throws {
    let s = try setUp2(); defer { finish(s) }
    let other: [String: Any] = ["tile-type": "file-tile", "GUID": 7, "tile-data": ["file-label": "Other", "file-data": ["_CFURLString": "file:///Applications/Other.app/", "_CFURLStringType": 15]]]
    UserDefaults.standard.setPersistentDomain(["persistent-apps": [other], "tilesize": 48], forName: s.dock.domain)
    let app = URL(fileURLWithPath: "/tmp/Fixture ☕️ KD.app")
    #expect(try s.dock.add(app))
    #expect(try !s.dock.add(app))  // already there
    let saved = try #require(UserDefaults.standard.persistentDomain(forName: s.dock.domain))
    #expect((saved["persistent-apps"] as? [[String: Any]])?.count == 2)
    #expect(saved["tilesize"] as? Int == 48)
    #expect(s.dock.contains(app))
    #expect(try s.dock.remove(app))
    #expect(try !s.dock.remove(app))
    let left = try #require(UserDefaults.standard.persistentDomain(forName: s.dock.domain)?["persistent-apps"] as? [[String: Any]])
    #expect(left.count == 1 && left[0]["GUID"] as? Int == 7)
  }

  /// A Dock that restarted moments ago has unsaved changes, and writes its old list back
  /// when it quits.
  @Test func dockChangesSurviveADockThatWritesItsOldListBack() throws {
    let t = try TempDir(); defer { t.remove() }
    let domain = t.url.appendingPathComponent("dock").path, app = URL(fileURLWithPath: "/tmp/Fixture KD.app")
    defer { UserDefaults.standard.removePersistentDomain(forName: domain) }
    UserDefaults.standard.setPersistentDomain(["persistent-apps": [] as [Any]], forName: domain)
    let plain = Dock(domain: domain, restart: {})
    try plain.add(app)
    let old = UserDefaults.standard.persistentDomain(forName: domain)!
    var restarts = 0
    let dock = Dock(domain: domain, restart: {
      restarts += 1
      if restarts == 1 { UserDefaults.standard.setPersistentDomain(old, forName: domain) }
    })
    #expect(try dock.remove(app))
    #expect(!plain.contains(app))
    #expect(restarts == 2)
    let stubborn = Dock(domain: domain, restart: { UserDefaults.standard.setPersistentDomain([:], forName: domain) })
    #expect(throws: AppCloneError.self) { try stubborn.add(app) }  // says so instead of claiming success
  }

  @Test func dockListThatCantBeReadIsNeverReplaced() throws {
    let s = try setUp2(); defer { finish(s) }
    let app = URL(fileURLWithPath: "/tmp/Fixture KD.app")
    for odd in [["tilesize": 48], ["persistent-apps": "odd"]] as [[String: Any]] {
      UserDefaults.standard.setPersistentDomain(odd, forName: s.dock.domain)
      #expect(throws: AppCloneError.self) { try s.dock.add(app) }
      #expect(UserDefaults.standard.persistentDomain(forName: s.dock.domain)! as NSDictionary == odd as NSDictionary)
    }
    // One entry it doesn't know is kept.
    UserDefaults.standard.setPersistentDomain(["persistent-apps": ["odd", ["GUID": 7]] as [Any]], forName: s.dock.domain)
    try s.dock.add(app)
    let now = UserDefaults.standard.persistentDomain(forName: s.dock.domain)?["persistent-apps"] as? [Any]
    #expect(now?.count == 3 && now?[0] as? String == "odd")
  }

  @Test func renamingKeepsTheTilesPlaceInTheDock() throws {
    let s = try setUp2(); defer { finish(s) }
    let r = try s.m.create(template: s.tpl, name: "Fixture KD", slug: nil, badge: nil)
    let last = URL(fileURLWithPath: "/tmp/Last.app")
    try s.dock.add(URL(fileURLWithPath: r.appPath)); try s.dock.add(last)
    _ = try s.m.rename(r, to: "Other")
    let tiles = UserDefaults.standard.persistentDomain(forName: s.dock.domain)?["persistent-apps"] as? [[String: Any]]
    #expect(tiles?.map { ($0["tile-data"] as? [String: Any])?["file-label"] as? String } == ["Other", "Last"])
  }

  @Test func removingACloneUnpinsIt() throws {
    let s = try setUp2(); defer { finish(s) }
    let r = try s.m.create(template: s.tpl, name: "Fixture KD", slug: nil, badge: nil)
    try s.dock.add(URL(fileURLWithPath: r.appPath))
    try s.m.remove(r, keepData: false, discard: { try FileManager.default.removeItem(at: $0) })
    #expect(!s.dock.contains(URL(fileURLWithPath: r.appPath)))
  }

  // MARK: login

  @Test func loginRoutesLinksToTheCloneAndBackDespiteTheGuard() throws {
    let tag = UUID().uuidString.prefix(8).lowercased(), scheme = "appclonetest\(tag)", id = "test.vendor.f\(tag)"
    let s = try setUp2(inBuildFolder: true, scheme: scheme, id: id)
    defer { LaunchServices.unregister(s.source); finish(s) }
    LaunchServices.register(s.source)
    let r = try s.m.create(template: s.tpl, name: "Fixture KD", slug: nil, badge: nil)
    #expect(URLSchemes.setDefaultHandler(bundleID: id, for: scheme))

    // The running clone's guard would normally take the scheme away within a second.
    let p = Process()
    p.executableURL = URL(fileURLWithPath: r.appPath).appendingPathComponent("Contents/MacOS/Fixture")
    p.arguments = ["--stay=8", "--out=\(s.t.url.path)/out.txt"]
    try p.run()
    defer { p.terminate() }
    let login = try s.m.beginLogin(r)
    #expect(throws: AppCloneError.self) { try s.m.beginLogin(r) }  // one at a time
    for _ in 0..<25 {
      usleep(100_000)
      #expect(handler(scheme) == r.bundleID)  // checked before hold(), which would hide a guard that interferes
      login.hold()
    }
    login.end()
    #expect(handler(scheme) == id)
    // The guard works again afterwards.
    URLSchemes.setDefaultHandler(bundleID: r.bundleID, for: scheme)
    #expect(waitFor(3) { handler(scheme) == id })
  }

  /// Earlier logins leave a watcher for two seconds. It can decide to give the links back
  /// just before the next login starts, and do it just after.
  @Test func loginCanStartRightAfterAnother() throws {
    let tag = UUID().uuidString.prefix(8).lowercased(), scheme = "appclonetest\(tag)", id = "test.vendor.f\(tag)"
    let s = try setUp2(inBuildFolder: true, scheme: scheme, id: id)
    defer { LaunchServices.unregister(s.source); finish(s) }
    LaunchServices.register(s.source)
    let r = try s.m.create(template: s.tpl, name: "Fixture KD", slug: nil, badge: nil)
    for i in 0..<10 {
      let until = Date().addingTimeInterval(0.1)  // leftovers of earlier logins, taking the links back late
      let thieves = (0..<3).map { _ in Thread { while Date() < until { if handler(scheme) != id { URLSchemes.setDefaultHandler(bundleID: id, for: scheme) } } } }
      thieves.forEach { $0.start() }
      #expect(throws: Never.self, "\(i)") {
        let login = try s.m.beginLogin(r)
        #expect(waitFor(1) { thieves.allSatisfy(\.isFinished) })
        login.hold()
        #expect(waitFor(1) { handler(scheme) == r.bundleID })
        login.end()
      }
    }
    #expect(waitFor(1) { handler(scheme) == id })
  }

  @Test func loginGivesLinksToTheOriginalIfACloneHeldThem() throws {
    let tag = UUID().uuidString.prefix(8).lowercased(), scheme = "appclonetest\(tag)", id = "test.vendor.f\(tag)"
    let s = try setUp2(inBuildFolder: true, scheme: scheme, id: id)
    defer { LaunchServices.unregister(s.source); finish(s) }
    LaunchServices.register(s.source)
    let r = try s.m.create(template: s.tpl, name: "Fixture KD", slug: nil, badge: nil)
    URLSchemes.setDefaultHandler(bundleID: r.bundleID, for: scheme)
    try s.m.beginLogin(r).end()
    #expect(handler(scheme) == id)
  }
}
