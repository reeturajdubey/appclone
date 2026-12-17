import AppKit
import SwiftUI
import Testing

@testable import AppCloneApp
@testable import AppCloneCore

/// The graphical app, driven through its model. Serialized: these sign bundles.
@MainActor extension IntegrationTests {
  final class Shown { var messages: [AppModel.Message] = [] }

  func model(_ s: Setup, _ m: CloneManager? = nil) -> (AppModel, Shown) {
    let shown = Shown()
    return (AppModel(manager: m ?? s.m, present: { shown.messages.append($0) }), shown)
  }
  func fixtureDraft(_ model: AppModel) throws -> Draft {
    try model.draft(for: #require(model.apps.first { $0.template.id == "fixture" }))
  }

  @Test func modelCreatesACloneFromADraft() async throws {
    let s = try setUp2(); defer { finish(s) }
    let (model, shown) = model(s)
    var d = try fixtureDraft(model)
    #expect(d.name == "Fixture 2" && d.badge == "2")
    d.name = "Fixture Work"
    #expect(d.badge == "WOR")
    d.color = "#2563EB"
    d.pin = true
    #expect(await model.create(d))
    let c = try #require(model.clones.first)
    #expect(model.clones.count == 1 && shown.messages.isEmpty && model.busy == nil)
    #expect(c.record.name == "Fixture Work" && c.record.badge == "WOR" && c.record.badgeColor == "#2563EB")
    #expect(s.dock.contains(URL(fileURLWithPath: c.record.appPath)))
    #expect(try fixtureDraft(model).name == "Fixture 2")
  }

  @Test func draftBadgeFollowsTheNameUntilItsChosen() throws {
    let s = try setUp2(); defer { finish(s) }
    var d = try fixtureDraft(model(s).0)
    d.badge = "ME"
    d.name = "Fixture Work"
    #expect(d.badge == "ME")
    d.badge = ""
    #expect(d.icon.badge == nil && d.icon.color == nil)  // a colour without a badge is an error
    d = try fixtureDraft(model(s).0)
    d.picture = URL(fileURLWithPath: "/x.png")
    #expect(d.badge == "" && d.icon.image?.path == "/x.png")  // as in the command-line tool
  }

  @Test func failedCreateIsShownAndTheDraftKept() async throws {
    let s = try setUp2(); defer { finish(s) }
    let (model, shown) = model(s)
    var d = try fixtureDraft(model)
    d.name = "Fixture"
    #expect(await model.create(d) == false)
    #expect(shown.messages.count == 1 && shown.messages[0].text.contains("original app's own name"))
    #expect(model.clones.isEmpty && model.busy == nil)
  }

  /// The clone is there, so the window mustn't say that nothing was made.
  @Test func dockFailureAfterCreateStillCountsAsCreated() async throws {
    let s = try setUp2(); defer { finish(s) }
    let dock = Dock(domain: s.dock.domain, restart: { throw AppCloneError("no Dock") })
    let (model, shown) = model(s, CloneManager(paths: s.m.paths, launcher: s.m.launcher, dock: dock))
    var d = try fixtureDraft(model)
    d.pin = true
    #expect(await model.create(d))
    #expect(model.clones.count == 1 && shown.messages.count == 1 && shown.messages[0].text.contains("no Dock"))
  }

  @Test func staleClonesAreFoundAndRefreshed() async throws {
    let s = try setUp2(); defer { finish(s) }
    let (model, shown) = model(s)
    #expect(try await model.create(fixtureDraft(model)))
    #expect(model.stale.isEmpty)
    try setVersion("2.0", of: s.source)
    model.reload()
    #expect(model.stale.map(\.id) == ["fixture-2"])
    await model.refresh(model.stale.map(\.id))
    #expect(model.stale.isEmpty && model.clones[0].record.sourceVersion == "2.0" && shown.messages.isEmpty)
  }

  @Test func runningClonesArentRefreshedOrRemoved() async throws {
    let s = try setUp2(); defer { finish(s) }
    #expect(try await model(s).0.create(fixtureDraft(model(s).0)))
    try setVersion("2.0", of: s.source)
    let (model, shown) = model(s, CloneManager(paths: s.m.paths, launcher: s.m.launcher, running: { _ in true }))
    #expect(model.clones[0].status.running && model.stale.count == 1)
    await model.refresh(["fixture-2"])
    #expect(await model.remove(model.clones[0].record, keepData: false) == false)
    #expect(shown.messages.count == 2 && shown.messages.allSatisfy { $0.text.contains("quit it first") && !$0.text.contains("--force") })
    #expect(FileManager.default.fileExists(atPath: model.clones[0].record.appPath))
  }

  @Test func removeListsWhatGoesFirst() async throws {
    let s = try setUp2(); defer { finish(s) }
    let (model, shown) = model(s), fm = FileManager.default
    #expect(try await model.create(fixtureDraft(model)))
    let r = model.clones[0].record
    #expect(try model.removalPlan("fixture-2", keepData: false).map(\.path).contains(r.profilePath))
    #expect(try model.removalPlan("fixture-2", keepData: true).map(\.path) == [r.appPath])
    model.discard = { try fm.removeItem(at: $0) }  // not the real Trash
    #expect(await model.remove(r, keepData: true))
    #expect(model.clones.isEmpty && shown.messages.isEmpty)
    #expect(!fm.fileExists(atPath: r.appPath) && fm.fileExists(atPath: r.profilePath))
  }

  /// The user agreed to remove what they saw, not whatever has that ID by now.
  @Test func cloneChangedMeanwhileIsntRemoved() async throws {
    let s = try setUp2(); defer { finish(s) }
    let (model, shown) = model(s), fm = FileManager.default
    model.discard = { try fm.removeItem(at: $0) }
    #expect(try await model.create(fixtureDraft(model)))
    let seen = model.clones[0].record
    let renamed = try s.m.rename(seen, to: "Precious").record
    #expect(await model.remove(seen, keepData: false) == false)
    #expect(shown.messages.count == 1 && fm.fileExists(atPath: renamed.appPath) && fm.fileExists(atPath: renamed.profilePath))
    // Removed, then made again under the same name.
    try s.m.remove(renamed, keepData: false, discard: model.discard)
    var again = try s.m.create(template: s.tpl, name: "Fixture 2", slug: nil, badge: nil)
    again.createdAt = seen.createdAt.addingTimeInterval(60)
    try s.m.registry.replace(again)
    #expect(await model.remove(seen, keepData: false) == false)
    #expect(fm.fileExists(atPath: again.profilePath))
  }

  @Test func dockFailureAfterRemoveStillCountsAsRemoved() async throws {
    let s = try setUp2(); defer { finish(s) }
    var d = try fixtureDraft(model(s).0)
    d.pin = true
    #expect(await model(s).0.create(d))
    let dock = Dock(domain: s.dock.domain, restart: { throw AppCloneError("no Dock") })
    let (model, shown) = model(s, CloneManager(paths: s.m.paths, launcher: s.m.launcher, dock: dock))
    model.discard = { try FileManager.default.removeItem(at: $0) }
    #expect(await model.remove(model.clones[0].record, keepData: false))
    #expect(model.clones.isEmpty && shown.messages.count == 1 && shown.messages[0].text.contains("no Dock"))
  }

  @Test func keptDataIsntReusedUnnoticed() async throws {
    let s = try setUp2(); defer { finish(s) }
    let (model, _) = model(s)
    model.discard = { try FileManager.default.removeItem(at: $0) }
    var d = try fixtureDraft(model)
    #expect(!model.reusesData(d))
    #expect(await model.create(d))
    #expect(await model.remove(model.clones[0].record, keepData: true))
    #expect(try fixtureDraft(model).name == "Fixture 3")
    d.name = "Fixture 2"
    #expect(model.reusesData(d))
  }

  @Test func brokenTemplateDoesntHideTheClones() async throws {
    let s = try setUp2(); defer { finish(s) }
    #expect(try await model(s).0.create(fixtureDraft(model(s).0)))
    try write("oops", to: s.m.paths.userTemplates.appendingPathComponent("broken.json"))
    let (model, _) = model(s)
    #expect(model.clones.count == 1 && model.problem != nil)
  }

  @Test func refreshAllSaysWhichRunningClonesItLeft() async throws {
    let s = try setUp2(); defer { finish(s) }
    for _ in 0..<2 { #expect(try await model(s).0.create(fixtureDraft(model(s).0))) }
    try setVersion("2.0", of: s.source)
    let (model, shown) = model(s, CloneManager(paths: s.m.paths, launcher: s.m.launcher, running: { $0.hasSuffix(".fixture-3") }))
    #expect(model.canRefreshAny)
    await model.refresh(model.stale.map(\.id))
    #expect(model.stale.map(\.id) == ["fixture-3"] && !model.canRefreshAny)
    #expect(shown.messages.count == 1 && shown.messages[0].text.contains("Fixture 3") && !shown.messages[0].text.contains("Fixture 2"))
  }

  @Test func onlyOneThingIsDoneAtATime() async throws {
    let s = try setUp2(); defer { finish(s) }
    let (model, _) = model(s)
    var a = try fixtureDraft(model), b = a
    a.name = "Fixture A"; b.name = "Fixture B"
    async let first = model.create(a)
    while model.busy == nil { await Task.yield() }
    #expect(await model.create(b) == false)
    #expect(await first)
    #expect(model.clones.map(\.id) == ["fixture-a"] && model.busy == nil)
  }

  /// Clones are compared with the launcher's file, so both programs need the very same one.
  @Test func appHasTheSameLauncherAsTheTool() throws {
    let script = try String(contentsOf: URL(fileURLWithPath: #filePath).deletingLastPathComponent().appendingPathComponent("../../scripts/make_app.sh"), encoding: .utf8)
    #expect(!script.contains(#"codesign --force --sign - "$APP/Contents/MacOS/AppCloneLauncher""#))
    #expect(script.contains("cmp "))
  }

  @Test func unreadableRegistryIsShownAndNotTakenForEmpty() async throws {
    let s = try setUp2(); defer { finish(s) }
    let (model, _) = model(s)
    #expect(try await model.create(fixtureDraft(model)))
    try write("oops", to: s.m.paths.registryFile)
    model.reload()
    #expect(model.problem?.contains("registry") == true && model.clones.count == 1)
    try write("[]", to: s.m.paths.registryFile)
    model.reload()
    #expect(model.problem == nil && model.clones.isEmpty)
  }

  @Test func signInTakesTheLinksAndGivesThemBack() async throws {
    let tag = UUID().uuidString.prefix(8).lowercased(), scheme = "appclonetest\(tag)", id = "test.vendor.f\(tag)"
    let s = try setUp2(inBuildFolder: true, scheme: scheme, id: id)
    defer { LaunchServices.unregister(s.source); finish(s) }
    LaunchServices.register(s.source)
    let (model, shown) = model(s)
    #expect(try await model.create(fixtureDraft(model)))
    #expect(URLSchemes.setDefaultHandler(bundleID: id, for: scheme))
    await model.beginLogin("fixture-2")
    #expect(model.login?.slug == "fixture-2" && shown.messages.isEmpty, "\(shown.messages)")
    #expect(waitFor(5) { handler(scheme) == "\(id).appclone.fixture-2" })
    model.endLogin()
    #expect(model.login == nil && waitFor(5) { handler(scheme) == id })

    // Otherwise the removed clone would keep taking the links.
    model.discard = { try FileManager.default.removeItem(at: $0) }
    for byTool in [false, true] {
      await model.beginLogin("fixture-2")
      #expect(model.login != nil)
      let r = model.clones[0].record
      if byTool { try s.m.remove(r, keepData: false, force: true, discard: model.discard); model.reload() } else {
        for _ in 0..<50 where s.m.isRunning(r) { try await Task.sleep(nanoseconds: 100_000_000) }
        #expect(await model.remove(r, keepData: false), "\(shown.messages)")
      }
      #expect(model.login == nil && waitFor(5) { handler(scheme) == id })
      #expect(try await model.create(fixtureDraft(model)))
    }

    await model.beginLogin("fixture-2", timeout: 1)
    for _ in 0..<60 where model.login != nil { try await Task.sleep(nanoseconds: 100_000_000) }
    #expect(model.login == nil && waitFor(5) { handler(scheme) == id })
    #expect(shown.messages.count == 1)  // the user should know why it stopped
  }

  @Test func appChosenByHandUsesItsOwnTemplate() throws {
    let s = try setUp2(); defer { finish(s) }
    let (model, _) = model(s)
    #expect(try model.draft(forAppAt: s.source).template.id == "generic-electron")
    var tpl = s.tpl
    tpl.sourceBundleIds = ["test.vendor.fixture"]
    try write(String(decoding: JSONEncoder().encode(tpl), as: UTF8.self), to: s.m.paths.userTemplates.appendingPathComponent("fixture.json"))
    let d = try model.draft(forAppAt: s.source)
    #expect(d.template.id == "fixture" && d.source == s.source && d.name == "Fixture 2")
  }

  @Test func previewShowsTheBadge() throws {
    let s = try setUp2(); defer { finish(s) }
    func pixel(_ spec: IconSpec) throws -> NSColor {
      let rep = try #require(NSBitmapImageRep(data: s.m.iconPreview(app: s.source, icon: spec, slug: "x")))
      return try #require(rep.colorAt(x: Int(Double(rep.pixelsWide) * 0.45), y: Int(Double(rep.pixelsHigh) * 0.735))?.usingColorSpace(.deviceRGB))
    }
    let red = try pixel(IconSpec(badge: "I", color: "#FF0000")), plain = try pixel(IconSpec())
    #expect(red.redComponent > 0.9 && red.greenComponent < 0.15)
    #expect(plain.greenComponent > 0.3)
  }

  /// With APPCLONE_SNAPSHOTS set to a folder, also saves them for looking at.
  @Test func viewsRender() async throws {
    let s = try setUp2(); defer { finish(s) }
    let (model, _) = model(s)
    try await saveSnapshot("empty", ContentView(model: model))
    #expect(try await model.create(fixtureDraft(model)))
    var d = try fixtureDraft(model)
    d.name = "Fixture Work"
    #expect(await model.create(d))
    try setVersion("2.0", of: s.source)
    model.reload()
    try await saveSnapshot("list", ContentView(model: model))
    try await saveSnapshot("choose", CreateView(model: model))
    try await saveSnapshot("create", CreateView(model: model, draft: fixtureDraft(model)))
    try await saveSnapshot("remove", RemoveView(model: model, clone: model.clones[0]))
  }
}

@MainActor func saveSnapshot(_ name: String, _ view: some View) async throws {
  let host = NSHostingView(rootView: view.background(Color(nsColor: .windowBackgroundColor)))
  let window = NSWindow(contentRect: NSRect(x: -5000, y: -5000, width: 640, height: 400), styleMask: [.titled], backing: .buffered, defer: false)
  window.isReleasedWhenClosed = false
  window.contentView = host
  if host.fittingSize.width < 560 { window.setContentSize(host.fittingSize) }
  try await Task.sleep(nanoseconds: 700_000_000)  // lets the views finish loading
  let rep = try #require(host.bitmapImageRepForCachingDisplay(in: host.bounds))
  host.cacheDisplay(in: host.bounds, to: rep)
  let png = try #require(rep.representation(using: .png, properties: [:]))
  var colours = Set<[Int]>()  // a blank view has one
  for x in stride(from: 0, to: rep.pixelsWide, by: 3) { for y in stride(from: 0, to: rep.pixelsHigh, by: 3) {
    if let c = rep.colorAt(x: x, y: y)?.usingColorSpace(.deviceRGB) { colours.insert([c.redComponent, c.greenComponent, c.blueComponent].map { Int($0 * 255) }) }
  } }
  #expect(colours.count > 20, "\(name) looks blank")
  if let dir = ProcessInfo.processInfo.environment["APPCLONE_SNAPSHOTS"] { try png.write(to: URL(fileURLWithPath: dir).appendingPathComponent("\(name).png")) }
}
