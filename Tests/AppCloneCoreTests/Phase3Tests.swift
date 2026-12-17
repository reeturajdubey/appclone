import Foundation
import Testing

@testable import AppCloneCore

@Suite struct BundledTemplateTests {
  @Test func bundledTemplatesAreComplete() throws {
    let all = try TemplateStore(userDirectory: nil).all()
    #expect(all.map(\.id) == ["chatgpt", "claude", "cursor", "generic-electron", "vscode"])
    for t in all {
      // Without all three, data leaks into the original's folders.
      #expect(t.args.contains { $0.hasPrefix("--user-data-dir=$PROFILE/") || $0.hasPrefix("--user-data-dir=$SHORT/") }, "\(t.id)")
      #expect(t.env["HOME"] == "$PROFILE/home" && t.env["CFFIXED_USER_HOME"] == "$PROFILE/home", "\(t.id)")
      #expect(t.homeLinks.contains("Library/Keychains"), "\(t.id)")
      // Tools in these folders rewrite them with the clone's paths.
      #expect(t.homeLinks.allSatisfy { ["Library/Keychains", ".ssh", ".gitconfig"].contains($0) }, "\(t.id)")
      #expect(t.stripEntitlements.contains("keychain-access-groups"), "\(t.id)")
      #expect(!t.urlSchemes.isEmpty, "\(t.id)")
    }
  }

  /// An app that updates itself would replace the clone with the original.
  @Test func clonesDontUpdateThemselves() throws {
    let store = TemplateStore(userDirectory: nil)
    for id in ["cursor", "vscode"] { #expect(try store.template(id).args.contains("--disable-updates")) }
    #expect(try store.template("chatgpt").env["CODEX_SPARKLE_ENABLED"] == "false")
  }

  /// The `code` and `cursor` commands get the launcher's environment but not its arguments.
  /// Both have to name the same folder, or they open a second, empty window.
  @Test func terminalCommandFindsTheRunningClone() throws {
    let store = TemplateStore(userDirectory: nil)
    for (id, folder) in [("cursor", "Cursor"), ("vscode", "Code")] {
      let t = try store.template(id)
      #expect(t.args.contains("--user-data-dir=\(try #require(t.env["VSCODE_APPDATA"]))/\(folder)"))
    }
  }

  /// Their socket is in the data folder, and macOS allows 103 characters for its path.
  @Test func socketPathsAreShortEnough() throws {
    let values = Placeholders(profile: "/Users/someone.with-a-long-name/Library/Application Support/AppClone/profiles/visual-studio-code-2", slug: "visual-studio-code-2", name: "", home: "/Users/someone.with-a-long-name")
    for id in ["cursor", "vscode"] {
      let dir = try #require(TemplateStore(userDirectory: nil).template(id).args.first { $0.hasPrefix("--user-data-dir=") }).dropFirst(16)
      #expect(values.expand("\(dir)/10.100-shared.sock").utf8.count <= 103)
    }
  }
}

extension ProductNameTests {
  /// Cursor and VS Code. `require` can't load a module that uses top-level await.
  @Test(arguments: [("./out/main.js", "module"), ("./out/main.mjs", nil)] as [(String, String?)])
  func moduleAppsGetAModuleStartupScript(main: String, type: String?) throws {
    let t = try TempDir(); defer { t.remove() }
    let res = t.url.appendingPathComponent("U.app/Contents/Resources"), f = res.appendingPathComponent("app/package.json")
    try write(#"{"name":"Cursor","main":"\#(main)"\#(type.map { #","type":"\#($0)""# } ?? "")}"#, to: f)
    try ProductName.set("Cursor KD", in: t.url.appendingPathComponent("U.app"))
    let pkg = try JSONSerialization.jsonObject(with: Data(contentsOf: f)) as? [String: Any]
    #expect(pkg?["main"] as? String == "../appclone-boot.mjs")
    let script = try String(contentsOf: res.appendingPathComponent("appclone-boot.mjs"), encoding: .utf8)
    #expect(script.contains(#"import { app } from "electron";"#) && !script.contains("require("))
    #expect(script.contains(#"await import("./app/\#(main)");"#))
    #expect(script.contains(#"" CursorKD/", () => " Cursor/""#))
  }

  @Test func commonJSFileInAModuleAppStaysCommonJS() throws {
    let t = try TempDir(); defer { t.remove() }
    let f = t.url.appendingPathComponent("U.app/Contents/Resources/app/package.json")
    try write(#"{"name":"Cursor","main":"main.cjs","type":"module"}"#, to: f)
    try ProductName.set("Cursor KD", in: t.url.appendingPathComponent("U.app"))
    #expect((try JSONSerialization.jsonObject(with: Data(contentsOf: f)) as? [String: Any])?["main"] as? String == "../appclone-boot.cjs")
  }
}

extension IntegrationTests {
  /// `code .` runs the app's executable as plain Node, which refuses unknown options.
  @Test func nodeModeGetsTheEnvironmentButNoExtraArguments() throws {
    let s = try setUp2(); defer { finish(s) }
    let r = try s.m.create(template: s.tpl, name: "Fixture KD", slug: nil, badge: nil)
    let out = s.t.url.appendingPathComponent("out.txt"), p = Process()
    p.executableURL = URL(fileURLWithPath: r.appPath).appendingPathComponent("Contents/MacOS/Fixture")
    p.arguments = ["cli.js", "--out=\(out.path)"]
    p.environment = ["ELECTRON_RUN_AS_NODE": "1", "HOME": NSHomeDirectory()]
    try p.run(); p.waitUntilExit()
    let lines = try String(contentsOf: out, encoding: .utf8).split(separator: "\n").map(String.init)
    #expect(lines.filter { $0.hasPrefix("arg=") }.dropFirst() == ["arg=cli.js", "arg=--out=\(out.path)"])
    #expect(lines.contains("HOME=\(r.profilePath)/home"))
  }

  func start(_ r: CloneRecord, _ args: [String], env: [String: String] = [:]) throws -> Process {
    let p = Process()
    p.executableURL = URL(fileURLWithPath: r.appPath).appendingPathComponent("Contents/MacOS/Fixture")
    p.arguments = args
    p.environment = env.merging(["HOME": NSHomeDirectory()]) { a, _ in a }
    try p.run()
    return p
  }
  func guardArguments(_ r: CloneRecord) throws -> String {
    let all = String(decoding: try Shell.run("/bin/ps", ["-axww", "-o", "command"]).out, as: UTF8.self)
    return all.split(separator: "\n").first { $0.contains("--appclone-scheme-guard \(r.bundleID) ") && $0.contains(r.appPath) }.map(String.init) ?? ""
  }

  /// Most vendors turn running as Node off. Their apps then start normally in spite of the
  /// variable, which anything started by another Electron app can inherit.
  @Test func appsThatCantRunAsNodeAlwaysGetTheirArguments() throws {
    let s = try setUp2(); defer { finish(s) }
    let framework = s.source.appendingPathComponent("Contents/Frameworks/Electron Framework.framework/Versions/A/Electron Framework")
    var d = try Data(contentsOf: framework)
    let at = try #require(d.range(of: Data("dL7pKGdnNz796PbbjQWNKmHXBZaB9tsX".utf8))).upperBound
    d[at + 2] = UInt8(ascii: "0")
    try d.write(to: framework)
    let off = try s.m.create(template: s.tpl, name: "Fixture Off", slug: nil, badge: nil)
    let out = s.t.url.appendingPathComponent("out.txt"), node = ["ELECTRON_RUN_AS_NODE": "1"]
    let p = try start(off, ["--out=\(out.path)", "--stay=2"], env: node)
    usleep(700_000)
    #expect(try !guardArguments(off).isEmpty)
    p.waitUntilExit()
    #expect(try String(contentsOf: out, encoding: .utf8).contains("arg=--user-data-dir=\(off.profilePath)/userData\n"))

    d[at + 2] = UInt8(ascii: "1")
    try d.write(to: framework)
    let on = try s.m.create(template: s.tpl, name: "Fixture On", slug: nil, badge: nil)
    let q = try start(on, ["--stay=2"], env: node)
    usleep(700_000)
    #expect(try guardArguments(on).isEmpty)
    q.waitUntilExit()
  }

  @Test func launchDoesntPassOnRunAsNode() throws {
    let s = try setUp2(); defer { finish(s) }
    var tpl = s.tpl
    tpl.args = ["--out=$PROFILE/out.txt"]
    let r = try s.m.create(template: tpl, name: "Fixture KD", slug: nil, badge: nil)
    setenv("ELECTRON_RUN_AS_NODE", "1", 1)
    defer { unsetenv("ELECTRON_RUN_AS_NODE") }
    try s.m.launch(r)
    #expect(waitFor(8) { FileManager.default.fileExists(atPath: r.profilePath + "/out.txt") })
  }

  @Test func everyLinkSchemeIsGuardedOnce() throws {
    let s = try setUp2(); defer { finish(s) }
    var p = try plist(InfoPlist.url(in: s.source))
    let many = (1...20).map { "appclone-n\($0)" }
    p["CFBundleURLTypes"] = [["CFBundleURLSchemes": many], ["CFBundleURLSchemes": ["APPCLONE-N1", "appclone-n2"]]]
    try writePlist(p, to: InfoPlist.url(in: s.source))
    var tpl = s.tpl
    tpl.urlSchemes = ["*"]
    let r = try s.m.create(template: tpl, name: "Fixture KD", slug: nil, badge: nil)
    #expect(s.m.urlSchemes(of: r) == many)
    let app = try start(r, ["--stay=2"])
    usleep(700_000)
    #expect(try guardArguments(r).contains(" appclone-n20 "))
    app.waitUntilExit()
  }

  /// They carry the vendor's own label, so a clone would take over the original's.
  @Test func vendorsBackgroundAgentsAreLeftOut() throws {
    let s = try setUp2(); defer { finish(s) }
    for d in ["LaunchAgents", "LaunchDaemons"] { try write("x", to: s.source.appendingPathComponent("Contents/Library/\(d)/vendor.plist")) }
    let r = try s.m.create(template: s.tpl, name: "Fixture KD", slug: nil, badge: nil)
    for d in ["LaunchAgents", "LaunchDaemons"] {
      #expect(!FileManager.default.fileExists(atPath: r.appPath + "/Contents/Library/\(d)"))
      #expect(FileManager.default.fileExists(atPath: s.source.path + "/Contents/Library/\(d)/vendor.plist"))
    }
  }

  @Test func starTakesTheAppsOwnLinkSchemes() throws {
    let s = try setUp2(scheme: "appclone-own"); defer { finish(s) }
    var p = try plist(InfoPlist.url(in: s.source))
    p["CFBundleURLTypes"] = [["CFBundleURLSchemes": ["appclone-own", "HTTPS", "mailto"]], ["CFBundleURLSchemes": ["appclone-two"]], ["CFBundleURLName": "none"]]
    try writePlist(p, to: InfoPlist.url(in: s.source))
    var tpl = s.tpl
    tpl.urlSchemes = ["*"]
    let r = try s.m.create(template: tpl, name: "Fixture KD", slug: nil, badge: nil)
    // Web and mail links belong to the user's browser and mail app.
    #expect(s.m.urlSchemes(of: r) == ["appclone-own", "appclone-two"])
  }

  @Test func genericTemplateTakesItsNameFromTheApp() throws {
    let s = try setUp2(); defer { finish(s) }
    let g = try TemplateStore(userDirectory: nil).template("generic-electron")
    #expect { try s.m.resolve(g, source: nil) } throws: { "\($0)".contains("--source") }
    let found = try s.m.resolve(g, source: s.source)
    #expect(found.name == "Fixture" && found.url == s.source)
    let r = try s.m.create(template: g, name: "Fixture KD", slug: nil, icon: IconSpec(badge: "KD"), source: s.source)
    #expect(try productName(r) == "Fixture KD")
    #expect(try s.m.refresh(r, force: true) != nil)
  }

  @Test func genericTemplateRefusesOtherApps() throws {
    let s = try setUp2(); defer { finish(s) }
    let g = try TemplateStore(userDirectory: nil).template("generic-electron")
    try FileManager.default.removeItem(at: s.source.appendingPathComponent("Contents/Resources/app.asar"))
    #expect { try s.m.create(template: g, name: "Fixture KD", slug: nil, icon: IconSpec(), source: s.source) } throws: { "\($0)".contains("Electron") }
    #expect(try FileManager.default.contentsOfDirectory(atPath: s.m.paths.applications.path).isEmpty)
  }

  // MARK: short link

  func withShortLink(_ s: Setup) throws -> (Template, URL) {
    var tpl = s.tpl
    tpl.args = ["--user-data-dir=$SHORT/userData"]
    try write(String(decoding: JSONEncoder().encode(tpl), as: UTF8.self), to: s.m.paths.userTemplates.appendingPathComponent("fixture.json"))
    return (tpl, s.m.paths.home.appendingPathComponent(".appclone/fixture-kd"))
  }

  @Test func shortLinkLeadsToTheProfileAndGoesWithTheClone() throws {
    let s = try setUp2(); defer { finish(s) }
    let (tpl, link) = try withShortLink(s), fm = FileManager.default
    var r = try s.m.create(template: tpl, name: "Fixture KD", slug: nil, badge: nil)
    #expect(try fm.destinationOfSymbolicLink(atPath: link.path) == r.profilePath)
    let log = URL(fileURLWithPath: r.profilePath).appendingPathComponent("x.log")
    try write("\(link.path)/userData/x", to: log)
    #expect(try s.m.leaks(r).found.isEmpty)
    try fm.removeItem(at: link)
    r = try #require(try s.m.refresh(r, force: true)).record  // repairs it
    #expect(fm.fileExists(atPath: link.path))
    try s.m.remove(r, keepData: true, discard: { try fm.removeItem(at: $0) })
    #expect((try? fm.attributesOfItem(atPath: link.path)) == nil)
    #expect(fm.fileExists(atPath: log.path))
    #expect(!fm.fileExists(atPath: link.deletingLastPathComponent().path))  // nothing left in the home folder
  }

  @Test func shortLinkNeverReplacesSomethingElse() throws {
    let s = try setUp2(); defer { finish(s) }
    let (tpl, link) = try withShortLink(s), fm = FileManager.default
    try write("mine", to: link)
    #expect(throws: AppCloneError.self) { try s.m.create(template: tpl, name: "Fixture KD", slug: nil, badge: nil) }
    #expect(try String(contentsOf: link, encoding: .utf8) == "mine")
    #expect(try s.m.registry.all().isEmpty)
    try fm.removeItem(at: link)
    let r = try s.m.create(template: tpl, name: "Fixture KD", slug: nil, badge: nil)
    try fm.removeItem(at: link)
    try write("mine", to: link)
    try s.m.remove(r, keepData: false, discard: { try fm.removeItem(at: $0) })
    #expect(try String(contentsOf: link, encoding: .utf8) == "mine")
  }

  /// Otherwise the app makes a real folder there, and its data ends up outside the profile.
  @Test func startingTheCloneRestoresALostShortLink() throws {
    let s = try setUp2(); defer { finish(s) }
    let (tpl, link) = try withShortLink(s), fm = FileManager.default
    let r = try s.m.create(template: tpl, name: "Fixture KD", slug: nil, badge: nil)
    #expect(try !s.m.doctor(r).contains { $0.message.contains(".appclone/") })
    try fm.removeItem(at: link.deletingLastPathComponent())
    #expect(try s.m.doctor(r).contains { $0.level == .warning && $0.message.contains(link.path) })
    try start(r, []).waitUntilExit()
    #expect(try fm.destinationOfSymbolicLink(atPath: link.path) == r.profilePath)
  }

  @Test func dataInPlaceOfTheShortLinkIsReportedAndKept() throws {
    let s = try setUp2(); defer { finish(s) }
    let (tpl, link) = try withShortLink(s), fm = FileManager.default
    let r = try s.m.create(template: tpl, name: "Fixture KD", slug: nil, badge: nil)
    #expect(s.m.strayData(r) == nil)
    try fm.removeItem(at: link)
    #expect(s.m.strayData(r) == nil)
    try write("signed in", to: link.appendingPathComponent("userData/Cookies"))
    #expect(s.m.strayData(r)?.path == link.path)
    #expect(try s.m.doctor(r).contains { $0.level == .problem && $0.message.contains(link.path) })
    #expect(throws: AppCloneError.self) { try s.m.launch(r) }
    #expect { try s.m.refresh(r, force: true) } throws: { "\($0)".contains(link.path) && !"\($0)".contains("--slug") }
    try start(r, []).waitUntilExit()
    try s.m.remove(r, keepData: false, discard: { try fm.removeItem(at: $0) })
    #expect(try String(contentsOf: link.appendingPathComponent("userData/Cookies"), encoding: .utf8) == "signed in")
  }

  @Test func shortLinkIsMadeWhereverTheTemplateUsesIt() throws {
    var t = Template(id: "x", displayName: "X", sourceBundleIds: [], searchPaths: [], strategy: "electron-userdata")
    #expect(!t.usesShortLink)
    t.cli = Template.CLI(command: "x", env: ["X": "$SHORT/cli"])
    #expect(t.usesShortLink)
    t.cli = nil
    t.configSeed = ["a.json": ["dir": "$SHORT/a"]]
    #expect(t.usesShortLink)
  }

  @Test func failedCreateRemovesTheShortLink() throws {
    let s = try setUp2(); defer { finish(s) }
    let (tpl, link) = try withShortLink(s)
    let late = CloneManager(paths: s.m.paths, launcher: s.m.launcher, beforeRegistering: { throw AppCloneError("late") })
    #expect(throws: AppCloneError.self) { try late.create(template: tpl, name: "Fixture KD", slug: nil, badge: nil) }
    #expect((try? FileManager.default.attributesOfItem(atPath: link.path)) == nil)
  }

  // MARK: shell

  @Test func shellFunctionRunsTheCommandWithTheClonesSettings() throws {
    let s = try setUp2(); defer { finish(s) }
    var tpl = s.tpl
    tpl.cli = Template.CLI(command: "printenv", env: ["MY_CONFIG": "$PROFILE/it's here"])
    try write(String(decoding: JSONEncoder().encode(tpl), as: UTF8.self), to: s.m.paths.userTemplates.appendingPathComponent("fixture.json"))
    let r = try s.m.create(template: tpl, name: "Fixture KD", slug: nil, badge: nil)
    let code = try s.m.shellFunction(r)
    for sh in ["/bin/zsh", "/bin/bash"] {
      let out = try Shell.run(sh, ["-c", "eval \(Profile.quoted(code)); fixture-kd MY_CONFIG; echo \"after=$MY_CONFIG\""])
      #expect(String(decoding: out.out, as: UTF8.self) == "\(r.profilePath)/it's here\nafter=\n", "\(sh): \(out.err)")
    }
  }

  @Test func shellFunctionNamesAreUsable() throws {
    let s = try setUp2(); defer { finish(s) }
    var tpl = s.tpl
    tpl.cli = Template.CLI(command: "printenv", env: [:])
    try write(String(decoding: JSONEncoder().encode(tpl), as: UTF8.self), to: s.m.paths.userTemplates.appendingPathComponent("fixture.json"))
    let r = try s.m.create(template: tpl, name: "Fixture Two", slug: "2", badge: nil)
    // "2" fails in bash. The last one would replace the command itself.
    for bad in [nil, "if", "time", "a b", "x;y", "", "printenv"] as [String?] {
      #expect { try s.m.shellFunction(r, name: bad) } throws: { "\($0)".contains("--name") }
    }
    let code = try s.m.shellFunction(r, name: "fixture2")
    for sh in ["/bin/zsh", "/bin/bash"] { #expect(try Shell.run(sh, ["-c", "\(code); fixture2 HOME"]).status == 0) }
  }

  @Test func shellSaysSoIfTheAppHasNoCommand() throws {
    let s = try setUp2(); defer { finish(s) }
    let r = try s.m.create(template: s.tpl, name: "Fixture KD", slug: nil, badge: nil)
    #expect(throws: AppCloneError.self) { try s.m.shellFunction(r) }
  }

  @Test func keychainItemWithAFixedNameIsKnownToBeShared() throws {
    #expect(try TemplateStore(userDirectory: nil).template("chatgpt").keychainItem == "Codex Storage Key")
    let s = try setUp2(); defer { finish(s) }
    var tpl = s.tpl
    tpl.keychainItem = "Fixed Key"
    try write(String(decoding: JSONEncoder().encode(tpl), as: UTF8.self), to: s.m.paths.userTemplates.appendingPathComponent("fixture.json"))
    let a = try s.m.create(template: tpl, name: "Fixture A", slug: nil, badge: nil)
    #expect(s.m.keychainItem(a) == "Fixed Key" && !s.m.sharesKeychainItem(a))
    let b = try s.m.create(template: tpl, name: "Fixture B", slug: nil, badge: nil)
    #expect(s.m.sharesKeychainItem(a) && s.m.sharesKeychainItem(b))
  }

  // MARK: leaks

  @Test func leaksCountsPathsOutsideTheProfile() throws {
    let s = try setUp2(); defer { finish(s) }
    let r = try s.m.create(template: s.tpl, name: "Fixture KD", slug: nil, badge: nil)
    let home = s.m.paths.home.path, logs = URL(fileURLWithPath: r.profilePath).appendingPathComponent("userData/logs")
    try write("""
      read \(home)/.cursor/plugins/a/b.json and "\(home)/.cursor/plugins/c"
      {"p":"\(home)/Library/Application Support/Cursor/AgentStores/x.db"}
      fine: \(r.profilePath)/userData/x \(r.appPath)/Contents/x \(home)/.gitconfig \(home)/.zshrc
      fine: file://\(r.appPath.replacingOccurrences(of: " ", with: "%20"))/x file://\(r.profilePath.replacingOccurrences(of: " ", with: "%20"))/x
      other user: \(home)2/.cursor/no
      file://\(home.replacingOccurrences(of: " ", with: "%20"))/.claude/settings.json,
      """, to: logs.appendingPathComponent("main.log"))
    try write("\(home)/.cursor/secret", to: logs.appendingPathComponent("not-a-log.json"))
    let found = try s.m.leaks(r).found
    #expect(found.map(\.path) == ["~/.cursor/plugins", "~/.claude/settings.json", "~/Library/Application Support/Cursor"])
    #expect(found.map(\.count) == [2, 1, 1])
  }

  /// Chromium's databases have files named like logs, with page content such as chats.
  @Test func leaksSkipsDatabasesAndCountsTheLogsItRead() throws {
    let s = try setUp2(); defer { finish(s) }
    let r = try s.m.create(template: s.tpl, name: "Fixture KD", slug: nil, badge: nil)
    let data = URL(fileURLWithPath: r.profilePath).appendingPathComponent("userData"), text = "\(s.m.paths.home.path)/.cursor/x"
    try write(text, to: data.appendingPathComponent("Session Storage/000093.log"))
    try write("MANIFEST-000001\n", to: data.appendingPathComponent("Session Storage/CURRENT"))
    #expect(try s.m.leaks(r).logs == 0 && s.m.leaks(r).found.isEmpty)
    try write(text, to: data.appendingPathComponent("logs/20261217.log"))  // named by date
    #expect(try s.m.leaks(r).logs == 1 && s.m.leaks(r).found.count == 1)
  }

  @Test func leaksIgnoresLinksOutOfTheProfile() throws {
    let s = try setUp2(); defer { finish(s) }
    let r = try s.m.create(template: s.tpl, name: "Fixture KD", slug: nil, badge: nil)
    let mine = s.m.paths.home.appendingPathComponent("elsewhere")
    try write("\(s.m.paths.home.path)/.cursor/x", to: mine.appendingPathComponent("my.log"))
    try FileManager.default.createSymbolicLink(at: URL(fileURLWithPath: r.profilePath).appendingPathComponent("link"), withDestinationURL: mine)
    #expect(try s.m.leaks(r).found.isEmpty)
  }
}
