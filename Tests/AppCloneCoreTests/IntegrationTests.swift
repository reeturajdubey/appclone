import CoreServices
import AppKit
import Foundation
import Testing

@testable import AppCloneCore

func handler(_ scheme: String) -> String? { URLSchemes.defaultHandlerBundleID(for: scheme) }

func waitFor(_ seconds: Double, _ ok: () -> Bool) -> Bool {
  let end = Date().addingTimeInterval(seconds)
  while Date() < end { if ok() { return true }; usleep(100_000) }
  return ok()
}

/// Serialized: these sign bundles and register them with LaunchServices.
@Suite(.serialized) struct IntegrationTests {
  func setUp(_ t: TempDir, scheme: String = "appclone-fixture", id: String = "test.vendor.fixture") throws -> (CloneManager, Template) {
    let src = try makeFixtureApp(at: t.url.appendingPathComponent("Fixture.app"), id: id, scheme: scheme)
    return (CloneManager(paths: try paths(in: t), launcher: builtProduct("AppCloneLauncher")), fixtureTemplate(src, scheme: scheme))
  }
  func cleanUp(_ t: TempDir, _ apps: [String]) {
    for a in apps { LaunchServices.unregister(URL(fileURLWithPath: a)) }
    t.remove()
  }

  @Test func cloneRunsTheRealBinaryWithItsOwnIdentity() throws {
    let t = try TempDir()
    let (m, tpl) = try setUp(t)
    let source = URL(fileURLWithPath: tpl.searchPaths[0]), sourceInfo = try Data(contentsOf: source.appendingPathComponent("Contents/Info.plist"))
    let r = try m.create(template: tpl, name: "Fixture KD", slug: nil, badge: nil)
    defer { cleanUp(t, [r.appPath]) }
    let app = URL(fileURLWithPath: r.appPath)
    #expect(r.slug == "fixture-kd")
    #expect(app.lastPathComponent == "Fixture KD.app")

    // Started the way macOS starts it: by its CFBundleExecutable.
    let out = t.url.appendingPathComponent("out.txt")
    let p = Process()
    p.executableURL = app.appendingPathComponent("Contents/MacOS/Fixture")
    p.arguments = ["--out=\(out.path)", "deep link"]
    try p.run(); p.waitUntilExit()
    #expect(p.terminationStatus == 0)
    let lines = try String(contentsOf: out, encoding: .utf8).split(separator: "\n").map(String.init)
    #expect(lines.contains("pid=\(p.processIdentifier)"))  // exec, not spawn
    #expect(lines.contains("bundle=test.vendor.fixture.appclone.fixture-kd"))
    #expect(lines.contains("HOME=\(r.profilePath)/home"))
    #expect(lines.filter { $0.hasPrefix("arg=") }.dropFirst() == ["arg=--user-data-dir=\(r.profilePath)/userData", "arg=--out=\(out.path)", "arg=deep link"])

    #expect(try Shell.run("/usr/bin/codesign", ["--verify", "--deep", "--strict", app.path]).status == 0)
    #expect(try Data(contentsOf: source.appendingPathComponent("Contents/Info.plist")) == sourceInfo)
    #expect(try m.registry.record("fixture-kd").sourceVersion == "1.2.3")
  }

  @Test func launchGivesTheURLSchemeBack() throws {
    let t = try TempDir(inBuildFolder: true), tag = UUID().uuidString.prefix(8).lowercased()
    let scheme = "appclonetest\(tag)", id = "test.vendor.f\(tag)"
    let (m, tpl) = try setUp(t, scheme: scheme, id: id)
    let source = tpl.searchPaths[0]
    LaunchServices.register(URL(fileURLWithPath: source))
    let r = try m.create(template: tpl, name: "Fixture KD", slug: nil, badge: nil)
    defer { cleanUp(t, [r.appPath, source]) }
    #expect(URLSchemes.setDefaultHandler(bundleID: id, for: scheme))
    #expect(handler(scheme) == id)

    let out = t.url.appendingPathComponent("out.txt"), p = Process()
    p.executableURL = URL(fileURLWithPath: r.appPath).appendingPathComponent("Contents/MacOS/Fixture")
    p.arguments = ["--claim=\(scheme)", "--stay=6", "--out=\(out.path)"]
    try p.run()
    #expect(waitFor(5) { FileManager.default.fileExists(atPath: out.path) })  // written after the claim
    #expect(try String(contentsOf: out, encoding: .utf8).contains("claimed=test.vendor.f\(tag).appclone.fixture-kd"))
    #expect(waitFor(5) { handler(scheme) == id }, "handler is still \(handler(scheme) ?? "nil")")
    p.waitUntilExit()
  }

  @Test func failedCreateLeavesNothingBehind() throws {
    let t = try TempDir(); defer { t.remove() }
    let (m, tpl) = try setUp(t)
    let tooLong = String(repeating: "x", count: 200)
    #expect(throws: AppCloneError.self) { try m.create(template: tpl, name: tooLong, slug: "kd", badge: nil) }
    #expect(try FileManager.default.contentsOfDirectory(atPath: m.paths.applications.path).isEmpty)
    #expect(!FileManager.default.fileExists(atPath: m.paths.profile("kd").path))
    #expect(try m.registry.all().isEmpty)
  }

  /// Every file under an app, with its contents.
  func snapshot(_ app: URL) throws -> [String: Data] {
    var out: [String: Data] = [:]
    for case let f as String in FileManager.default.enumerator(atPath: app.path)! { out[f] = (try? Data(contentsOf: app.appendingPathComponent(f))) ?? Data() }
    return out
  }

  @Test func symlinkedSourceIsCopiedAndTheOriginalStaysUntouched() throws {
    let t = try TempDir()
    let (m, tpl) = try setUp(t)
    let real = URL(fileURLWithPath: tpl.searchPaths[0]), link = t.url.appendingPathComponent("Link.app"), before = try snapshot(real)
    try FileManager.default.createSymbolicLink(at: link, withDestinationURL: real)
    #expect(throws: AppCloneError.self) { try m.create(template: tpl, name: String(repeating: "x", count: 200), slug: "kd", badge: nil, source: link) }
    #expect(try snapshot(real) == before)
    let r = try m.create(template: tpl, name: "Fixture KD", slug: nil, badge: nil, source: link)
    defer { cleanUp(t, [r.appPath]) }
    #expect(try snapshot(real) == before)
    #expect(r.sourcePath == real.path)
    #expect(try FileManager.default.attributesOfItem(atPath: r.appPath)[.type] as? FileAttributeType == .typeDirectory)
  }

  @Test func lateFailureRemovesTheNewAppAndProfile() throws {
    let t = try TempDir(); defer { t.remove() }
    let (m, tpl) = try setUp(t)
    let late = CloneManager(paths: m.paths, launcher: m.launcher, beforeRegistering: { throw AppCloneError("late") })
    #expect(throws: AppCloneError.self) { try late.create(template: tpl, name: "Fixture KD", slug: nil, badge: nil) }
    #expect(try FileManager.default.contentsOfDirectory(atPath: m.paths.applications.path).isEmpty)
    #expect(!FileManager.default.fileExists(atPath: m.paths.profile("fixture-kd").path))
  }

  @Test func lateFailureKeepsAProfileThatWasAlreadyThere() throws {
    let t = try TempDir(); defer { t.remove() }
    let (m, tpl) = try setUp(t)
    let marker = m.paths.profile("fixture-kd").appendingPathComponent("userData/mine")
    try write("keep", to: marker)
    let late = CloneManager(paths: m.paths, launcher: m.launcher, beforeRegistering: { throw AppCloneError("late") })
    #expect(throws: AppCloneError.self) { try late.create(template: tpl, name: "Fixture KD", slug: nil, badge: nil) }
    #expect(try String(contentsOf: marker, encoding: .utf8) == "keep")
  }

  @Test func simultaneousCreatesDontDamageEachOther() async throws {
    let t = try TempDir()
    let (m, tpl) = try setUp(t)
    defer { cleanUp(t, ["A", "B", "C"].map { m.paths.applications.appendingPathComponent("Fixture \($0).app").path }) }
    // Three different clones plus three tries at one slug.
    let made = await withTaskGroup(of: Bool.self) { g in
      for n in ["A", "B", "C"] { g.addTask { (try? m.create(template: tpl, name: "Fixture \(n)", slug: nil, badge: nil)) != nil } }
      for n in ["X", "Y", "Z"] { g.addTask { (try? m.create(template: tpl, name: "Same \(n)", slug: "same", badge: nil)) != nil } }
      return await g.reduce(0) { $0 + ($1 ? 1 : 0) }
    }
    #expect(made == 4)
    let all = try m.registry.all()
    #expect(all.map(\.slug) == ["fixture-a", "fixture-b", "fixture-c", "same"])
    for r in all {
      #expect(FileManager.default.fileExists(atPath: r.profilePath), "\(r.slug) lost its profile")
      LaunchServices.unregister(URL(fileURLWithPath: r.appPath))
    }
  }

  @Test(arguments: ["Fixture", "fixture", " Fixture "]) func originalsOwnNameIsRejected(name: String) throws {
    let t = try TempDir(); defer { t.remove() }
    let (m, tpl) = try setUp(t)
    #expect(throws: AppCloneError.self) { try m.create(template: tpl, name: name, slug: "kd", badge: nil) }
  }

  @Test func slashInTheNameStaysInTheDisplayNameOnly() throws {
    let t = try TempDir()
    let (m, tpl) = try setUp(t)
    let r = try m.create(template: tpl, name: "Client A/B", slug: nil, badge: nil)
    defer { cleanUp(t, [r.appPath]) }
    let app = URL(fileURLWithPath: r.appPath), p = try plist(app.appendingPathComponent("Contents/Info.plist"))
    #expect(app.lastPathComponent == "Client A-B.app")
    #expect(p["CFBundleDisplayName"] as? String == "Client A/B")
    #expect(p["CFBundleName"] as? String == "Client A-B")
    #expect(FileManager.default.fileExists(atPath: app.appendingPathComponent("Contents/Frameworks/Client A-B Helper.app").path))
  }

  @Test(arguments: ["test.vendor.fixture", "x/../../../y.appclone.fixture-kd", "other.appclone.fixture-kd"])
  func removeRefusesAnEditedBundleID(id: String) throws {
    let t = try TempDir()
    let (m, tpl) = try setUp(t)
    var r = try m.create(template: tpl, name: "Fixture KD", slug: nil, badge: nil)
    defer { cleanUp(t, [r.appPath]) }
    r.bundleID = id
    #expect(throws: AppCloneError.self) { try m.removalPlan(r, keepData: false) }
    #expect(throws: AppCloneError.self) { try m.remove(r, keepData: false, discard: { _ in Issue.record("must not delete") }) }
  }

  @Test func trashedCloneIsForgottenByMacOS() throws {
    let t = try TempDir(inBuildFolder: true)
    let (m, tpl) = try setUp(t, id: "test.vendor.trash\(UUID().uuidString.prefix(8).lowercased())")
    let r = try m.create(template: tpl, name: "Fixture KD", slug: nil, badge: nil)
    defer { cleanUp(t, [r.appPath]) }
    let known = { NSWorkspace.shared.urlForApplication(withBundleIdentifier: r.bundleID) }
    #expect(known() != nil)
    let trashed = try #require(try CloneManager.trash(URL(fileURLWithPath: r.appPath)))
    defer { try? FileManager.default.removeItem(at: trashed) }  // this test's own fixture
    for _ in 0..<15 { #expect(known() == nil); usleep(100_000) }  // and it stays forgotten
  }

  @Test func existingAppIsNeverOverwritten() throws {
    let t = try TempDir(); defer { t.remove() }
    let (m, tpl) = try setUp(t)
    let there = m.paths.applications.appendingPathComponent("Fixture KD.app/keep")
    try write("mine", to: there)
    #expect(throws: AppCloneError.self) { try m.create(template: tpl, name: "Fixture KD", slug: nil, badge: nil) }
    #expect(try String(contentsOf: there, encoding: .utf8) == "mine")
  }

  @Test func badgeBecomesTheIcon() throws {
    let t = try TempDir()
    let (m, tpl) = try setUp(t)
    let r = try m.create(template: tpl, name: "Fixture KD", slug: nil, badge: "KD")
    defer { cleanUp(t, [r.appPath]) }
    let c = URL(fileURLWithPath: r.appPath).appendingPathComponent("Contents")
    #expect(try plist(c.appendingPathComponent("Info.plist"))["CFBundleIconFile"] as? String == "appclone.icns")
    #expect(try Data(contentsOf: c.appendingPathComponent("Resources/appclone.icns")).prefix(4) == Data("icns".utf8))
  }

  @Test func doctorFindsStaleAndBrokenClones() throws {
    let t = try TempDir()
    let (m, tpl) = try setUp(t)
    let r = try m.create(template: tpl, name: "Fixture KD", slug: nil, badge: nil)
    defer { cleanUp(t, [r.appPath]) }
    #expect(try m.doctor(r).filter { $0.level != .ok }.isEmpty)

    let info = URL(fileURLWithPath: r.sourcePath).appendingPathComponent("Contents/Info.plist")
    var p = try plist(info); p["CFBundleShortVersionString"] = "2.0"; try writePlist(p, to: info)
    #expect(try m.doctor(r).contains { $0.level == .warning && $0.message.contains("2.0") })

    try write("tampered", to: URL(fileURLWithPath: r.appPath).appendingPathComponent("Contents/Resources/x"))
    #expect(try m.doctor(r).contains { $0.level == .problem && $0.message.contains("signature") })

    try FileManager.default.removeItem(atPath: r.appPath)
    #expect(try m.doctor(r).contains { $0.level == .problem && $0.message.contains("missing") })
  }

  @Test func removeTakesTheAppAndProfileButNotLinkedFiles() throws {
    let t = try TempDir()
    let (m, tpl) = try setUp(t)
    let r = try m.create(template: tpl, name: "Fixture KD", slug: nil, badge: nil)
    defer { cleanUp(t, [r.appPath]) }
    var trashed: [String] = []
    let discard: (URL) throws -> Void = { trashed.append($0.path); try FileManager.default.removeItem(at: $0) }
    #expect(try m.removalPlan(r, keepData: true).map(\.path) == [r.appPath])
    try m.remove(r, keepData: false, discard: discard)
    #expect(trashed == [r.appPath, r.profilePath])
    #expect(FileManager.default.fileExists(atPath: m.paths.home.appendingPathComponent(".gitconfig").path))
    #expect(try m.registry.all().isEmpty)
  }

  @Test func removeRefusesPathsOutsideItsOwnFolders() throws {
    let t = try TempDir(); defer { t.remove() }
    let (m, tpl) = try setUp(t)
    var r = try m.create(template: tpl, name: "Fixture KD", slug: nil, badge: nil)
    LaunchServices.unregister(URL(fileURLWithPath: r.appPath))
    r.profilePath = m.paths.home.path
    #expect(throws: AppCloneError.self) { try m.remove(r, keepData: false, discard: { _ in Issue.record("must not delete") }) }
    r.profilePath = m.paths.profile(r.slug).path
    r.appPath = tpl.searchPaths[0]  // not a clone
    #expect(throws: AppCloneError.self) { try m.remove(r, keepData: false, discard: { _ in Issue.record("must not delete") }) }
  }
}
