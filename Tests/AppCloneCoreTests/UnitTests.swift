import Foundation
import JavaScriptCore
import Testing

@testable import AppCloneCore

@Suite struct NamingTests {
  @Test(arguments: [("Claude KD", "claude-kd"), ("  Claude / KD: 2 ", "claude-kd-2"), ("Café ☕️ Work", "cafe-work")])
  func slug(name: String, want: String) throws { #expect(try Naming.slug(from: name) == want) }

  @Test func slugWithNoUsableCharactersIsRejected() {
    #expect(throws: AppCloneError.self) { try Naming.slug(from: "☕️") }
  }
  @Test(arguments: ["../evil", "a/b", "", "Upper", "-x"]) func unsafeSlugIsRejected(s: String) {
    #expect(throws: AppCloneError.self) { try Naming.validate(slug: s) }
  }
  @Test func bundleFileNameDropsPathCharacters() throws {
    #expect(try Naming.bundleFileName(for: "A/B: ☕️") == "A-B- ☕️.app")
    #expect(try Naming.bundleFileName(for: " .hidden ") == "hidden.app")
  }
  @Test(arguments: ["", "...", "  "]) func nameWithNothingVisibleIsRejected(name: String) {
    #expect(throws: AppCloneError.self) { try Naming.bundleFileName(for: name) }
  }
  @Test(arguments: [("Claude KD", "KD"), ("Claude 2", "2"), ("Claude Sembi", "SEM"), ("Work", "WOR"), ("Claude", "CLA")])
  func defaultBadge(name: String, want: String) { #expect(Naming.defaultBadge(for: name, app: "Claude") == want) }
  @Test func bundleID() { #expect(Naming.bundleID(source: "com.x.app", slug: "claude-kd") == "com.x.app.appclone.claude-kd") }
}

@Suite struct TemplateTests {
  @Test func bundledClaudeTemplateSetsBothHomeVariables() throws {
    let t = try TemplateStore(userDirectory: nil).template("claude")
    #expect(t.env["HOME"] == "$PROFILE/home")
    #expect(t.env["CFFIXED_USER_HOME"] == "$PROFILE/home")
    #expect(t.urlSchemes == ["claude"])
  }
  @Test func unknownTemplateThrows() {
    #expect(throws: AppCloneError.self) { try TemplateStore(userDirectory: nil).template("nope") }
  }
  @Test func userTemplateOverridesBundledOne() throws {
    let t = try TempDir(); defer { t.remove() }
    try write(#"{"id":"claude","displayName":"Mine","sourceBundleIds":[],"searchPaths":[],"strategy":"electron-userdata"}"#, to: t.url.appendingPathComponent("claude.json"))
    #expect(try TemplateStore(userDirectory: t.url).template("claude").displayName == "Mine")
  }
  @Test func brokenUserTemplateIsReportedByFileName() throws {
    let t = try TempDir(); defer { t.remove() }
    try write("{", to: t.url.appendingPathComponent("bad.json"))
    #expect { try TemplateStore(userDirectory: t.url).all() } throws: { "\($0)".contains("bad.json") }
  }
  @Test func placeholdersExpand() {
    let v = Placeholders(profile: "/p", slug: "s", name: "N", home: "/h")
    #expect(v.expand("$PROFILE/x $SLUG $NAME") == "/p/x s N")
    #expect(v.expand("~/Claude-$SLUG") == "/h/Claude-s")
    #expect(v.expand("a~b") == "a~b")
  }
}

@Suite struct RegistryTests {
  func record(_ slug: String) -> CloneRecord {
    CloneRecord(slug: slug, name: "N", template: "claude", bundleID: "x.\(slug)", appPath: "/a", profilePath: "/p", sourcePath: "/s", sourceVersion: "1", createdAt: Date(timeIntervalSince1970: 0))
  }
  @Test func roundTrip() throws {
    let t = try TempDir(); defer { t.remove() }
    let r = Registry(file: t.url.appendingPathComponent("sub/registry.json"))
    #expect(try r.all().isEmpty)
    try r.add(record("b")); try r.add(record("a"))
    #expect(try r.all().map(\.slug) == ["a", "b"])
    try r.remove("a")
    #expect(try r.all().map(\.slug) == ["b"])
    #expect(throws: AppCloneError.self) { try r.record("a") }
  }
  @Test func duplicateSlugIsRejected() throws {
    let t = try TempDir(); defer { t.remove() }
    let r = Registry(file: t.url.appendingPathComponent("registry.json"))
    try r.add(record("a"))
    #expect(throws: AppCloneError.self) { try r.add(record("a")) }
  }
  @Test func corruptRegistryIsAnErrorAndIsNotOverwritten() throws {
    let t = try TempDir(); defer { t.remove() }
    let f = t.url.appendingPathComponent("registry.json"); try write("{oops", to: f)
    #expect(throws: AppCloneError.self) { try Registry(file: f).add(record("a")) }
    #expect(try String(contentsOf: f, encoding: .utf8) == "{oops")
  }
}

@Suite struct InfoPlistTests {
  @Test func rewrite() {
    let old: [String: Any] = ["CFBundleIdentifier": "com.x", "CFBundleName": "X", "CFBundleExecutable": "X", "CFBundleIconName": "I", "SUFeedURL": "u", "Keep": 1]
    let new = InfoPlist.rewrite(old, name: "X/KD", internalName: "X-KD", bundleID: "com.x.appclone.kd", iconFile: "appclone.icns", metadata: ["slug": "kd"])
    #expect(new["CFBundleIdentifier"] as? String == "com.x.appclone.kd")
    #expect(new["CFBundleName"] as? String == "X-KD")
    #expect(new["CFBundleDisplayName"] as? String == "X/KD")
    #expect(new["CFBundleExecutable"] as? String == "X")
    #expect(new["CFBundleIconFile"] as? String == "appclone.icns")
    #expect(new["CFBundleIconName"] == nil)
    #expect(new["SUFeedURL"] == nil)
    #expect(new["SUEnableAutomaticChecks"] as? Bool == false)
    #expect(new["Keep"] as? Int == 1)
    #expect((new["AppCloneMetadata"] as? [String: String])?["slug"] == "kd")
  }
  @Test func iconIsKeptWhenNoneIsGiven() {
    let new = InfoPlist.rewrite(["CFBundleIconName": "I", "CFBundleIconFile": "old"], name: "N", internalName: "N", bundleID: "b", iconFile: nil, metadata: [:])
    #expect(new["CFBundleIconName"] as? String == "I")
    #expect(new["CFBundleIconFile"] as? String == "old")
  }
}

@Suite struct EntitlementTests {
  @Test func stripsTeamBoundKeysAndAllowsForeignLibraries() {
    let out = Entitlements.forClone([
      "com.apple.developer.team-identifier": "T", "keychain-access-groups": ["T.x"],
      "com.apple.security.cs.allow-jit": true, "com.apple.security.device.camera": true,
    ], strip: ["keychain-access-groups"])
    #expect(Set(out.keys) == ["com.apple.security.cs.allow-jit", "com.apple.security.device.camera", "com.apple.security.cs.disable-library-validation"])
  }
}

@Suite struct ProductNameTests {
  func app(_ t: TempDir, digestFlag: UInt8? = nil) throws -> URL {
    let app = try makeFixtureApp(at: t.url.appendingPathComponent("F.app"))
    if let digestFlag {
      let fw = app.appendingPathComponent("Contents/Frameworks/Electron Framework.framework/Versions/A/Electron Framework")
      var d = try Data(contentsOf: fw)
      for _ in 0..<2 { d.append(Data("AGbevlPCksUGKNL8TSn7wGmJEuJsXb2A".utf8)); d.append(contentsOf: [digestFlag, digestFlag]); d.append(Data(count: 32)) }
      try d.write(to: fw)
    }
    return app
  }

  @Test func asarKeepsItsSizeAndAllHashesStayValid() throws {
    let t = try TempDir(); defer { t.remove() }
    let a = try app(t), file = a.appendingPathComponent("Contents/Resources/app.asar")
    let before = try Data(contentsOf: file)
    try ProductName.set("Fixture KD", in: a)
    let after = try Data(contentsOf: file)
    #expect(after.count == before.count)
    let pkg = try readAsar(after, "package.json")
    #expect(pkg.hashOK)
    #expect((try JSONSerialization.jsonObject(with: pkg.content) as? [String: Any])?["productName"] as? String == "Fixture KD")
    #expect(try readAsar(after, "main.js").content == Data("main".utf8))
    let integ = try plist(a.appendingPathComponent("Contents/Info.plist"))["ElectronAsarIntegrity"] as? [String: [String: String]]
    #expect(integ?["Resources/app.asar"]?["hash"] == pkg.headerHash)
  }

  @Test func embeddedDigestIsRecomputedInEverySlice() throws {
    let t = try TempDir(); defer { t.remove() }
    let a = try app(t, digestFlag: 1)
    try ProductName.set("Fixture KD", in: a)
    let integ = try plist(a.appendingPathComponent("Contents/Info.plist"))["ElectronAsarIntegrity"] as! [String: [String: String]]
    let want = Data(sha256Bytes("Resources/app.asar" + "SHA256" + integ["Resources/app.asar"]!["hash"]!))
    let tail = try Data(contentsOf: a.appendingPathComponent("Contents/Frameworks/Electron Framework.framework/Versions/A/Electron Framework")).suffix(132)
    #expect(Data(tail.dropFirst(34).prefix(32)) == want)
    #expect(Data(tail.suffix(32)) == want)
  }

  @Test func unusedDigestIsLeftAlone() throws {
    let t = try TempDir(); defer { t.remove() }
    let a = try app(t, digestFlag: 0)
    try ProductName.set("Fixture KD", in: a)
    let d = try Data(contentsOf: a.appendingPathComponent("Contents/Frameworks/Electron Framework.framework/Versions/A/Electron Framework"))
    #expect(Data(d.suffix(32)) == Data(count: 32))
  }

  @Test func nameThatDoesNotFitIsRejectedWithoutChangingAnything() throws {
    let t = try TempDir(); defer { t.remove() }
    let a = try app(t), file = a.appendingPathComponent("Contents/Resources/app.asar"), before = try Data(contentsOf: file)
    #expect(throws: AppCloneError.self) { try ProductName.set(String(repeating: "x", count: 500), in: a) }
    #expect(try Data(contentsOf: file) == before)
  }

  /// Runs the clone's startup script with a stand-in for Electron. Returns the user
  /// agent it leaves behind and the module it hands over to.
  func boot(_ app: URL, electronSays ua: String) throws -> (userAgent: String, next: String) {
    let js = try #require(JSContext())
    js.exceptionHandler = { _, e in Issue.record("startup script failed: \(e!)") }
    js.evaluateScript("var app = {}, loaded = ''; function require(m) { if (m === 'electron') return { app }; loaded = m; }")
    js.setObject(ua, forKeyedSubscript: "ua" as NSString)
    js.evaluateScript("app.userAgentFallback = ua")
    let script = try String(contentsOf: app.appendingPathComponent("Contents/Resources/appclone-boot.cjs"), encoding: .utf8)
    js.evaluateScript("(function () {\n\(script)\n})()")  // as Node wraps it
    return (js.evaluateScript("app.userAgentFallback").toString(), js.evaluateScript("loaded").toString())
  }

  /// Apps recognise themselves by their name in the user agent. Claude's interface only
  /// leaves room for the window buttons if it finds "claude/<version>" there.
  @Test func cloneKeepsTheOriginalsUserAgent() throws {
    let t = try TempDir(); defer { t.remove() }
    let a = try app(t)
    try ProductName.set("Fixture KD", in: a)
    let pkg = try JSONSerialization.jsonObject(with: readAsar(Data(contentsOf: a.appendingPathComponent("Contents/Resources/app.asar")), "package.json").content) as? [String: Any]
    #expect(pkg?["main"] as? String == "../appclone-boot.cjs")
    let r = try boot(a, electronSays: "Mozilla/5.0 (Macintosh) AppleWebKit/537.36 FixtureKD/1.2.3 Chrome/1 Electron/2 Safari/537.36")
    #expect(r.userAgent == "Mozilla/5.0 (Macintosh) AppleWebKit/537.36 Fixture/1.2.3 Chrome/1 Electron/2 Safari/537.36")
    #expect(r.next == "./app.asar/main.js")
  }

  @Test func startupScriptHandlesOddNamesAndMissingMain() throws {
    let t = try TempDir(); defer { t.remove() }
    let a = t.url.appendingPathComponent("U.app"), f = a.appendingPathComponent("Contents/Resources/app/package.json")
    try write(#"{"productName":"My $& App"}"#, to: f)
    try ProductName.set(#"Q "x" \ KD"#, in: a)
    let r = try boot(a, electronSays: #"A Q"x"\KD/1 B"#)
    #expect(r.userAgent == "A My$&App/1 B")
    #expect(r.next == "./app/index.js")
  }

  @Test func unpackedPackageJSON() throws {
    let t = try TempDir(); defer { t.remove() }
    let a = t.url.appendingPathComponent("U.app"), f = a.appendingPathComponent("Contents/Resources/app/package.json")
    try write(#"{"name":"Cursor","version":"1"}"#, to: f)
    try ProductName.set("Cursor KD", in: a)
    let d = try JSONSerialization.jsonObject(with: Data(contentsOf: f)) as? [String: Any]
    #expect(d?["name"] as? String == "Cursor KD")
    #expect(d?["version"] as? String == "1")
  }
  @Test func appWithNeitherIsRejected() throws {
    let t = try TempDir(); defer { t.remove() }
    #expect(throws: AppCloneError.self) { try ProductName.set("x", in: t.url) }
  }
}

@Suite struct HelperTests {
  @Test func helpersAreRenamedAndGetTheKeysTheyLack() throws {
    let t = try TempDir(); defer { t.remove() }
    let a = try makeFixtureApp(at: t.url.appendingPathComponent("F.app"))
    try Helpers.rename(in: a, from: "Fixture", to: "Fixture KD", bundleID: "b.kd")
    let fw = a.appendingPathComponent("Contents/Frameworks")
    let names = try FileManager.default.contentsOfDirectory(atPath: fw.path).filter { $0.hasSuffix(".app") }.sorted()
    #expect(names == ["Fixture KD Helper (Renderer).app", "Fixture KD Helper.app"])
    let h = fw.appendingPathComponent("Fixture KD Helper (Renderer).app/Contents")
    #expect(FileManager.default.isExecutableFile(atPath: h.appendingPathComponent("MacOS/Fixture KD Helper (Renderer)").path))
    let p = try plist(h.appendingPathComponent("Info.plist"))
    #expect(p["CFBundleExecutable"] as? String == "Fixture KD Helper (Renderer)")
    #expect(p["CFBundleIdentifier"] as? String == "b.kd.helper")
  }
}

@Suite struct ProfileTests {
  /// Tools such as pyenv write their own folder's path into files they share. If the
  /// clone's path gets in there, removing the clone breaks them for the real user.
  @Test func shellSetupSeesTheRealHomeAndTheShellItselfTheClones() throws {
    let t = try TempDir(); defer { t.remove() }
    let home = t.url.appendingPathComponent("it's real"), dir = t.url.appendingPathComponent("profile"), cloneHome = dir.appendingPathComponent("home")
    try write("export TOOL_ROOT=\"$HOME/.tool\"\n", to: home.appendingPathComponent(".zshrc"))
    try FileManager.default.createDirectory(at: cloneHome, withIntermediateDirectories: true)
    // Profiles made by earlier versions have a link here.
    try FileManager.default.createSymbolicLink(at: cloneHome.appendingPathComponent(".zshrc"), withDestinationURL: home.appendingPathComponent(".zshrc"))
    try Profile.prepare(at: dir, template: fixtureTemplate(t.url), values: Placeholders(profile: dir.path, slug: "kd", name: "N", home: home.path), realHome: home)
    let r = try Shell.run("/usr/bin/env", ["-i", "HOME=\(cloneHome.path)", "/bin/zsh", "-d", "-i", "-c", "print -r -- \"$TOOL_ROOT|$HOME\""])
    #expect(String(decoding: r.out, as: UTF8.self) == "\(home.path)/.tool|\(cloneHome.path)\n")
    #expect(try String(contentsOf: home.appendingPathComponent(".zshrc"), encoding: .utf8) == "export TOOL_ROOT=\"$HOME/.tool\"\n")
    #expect(!FileManager.default.fileExists(atPath: cloneHome.appendingPathComponent(".zprofile").path))
  }

  @Test func claudeTemplateLinksNoToolFolders() throws {
    let t = try TemplateStore(userDirectory: nil).template("claude")
    #expect(Set(t.homeLinks) == ["Library/Keychains", ".ssh", ".gitconfig"])
    #expect(t.shellFiles.contains(".zshrc"))
  }

  @Test func createsHomeLinksAndSeed() throws {
    let t = try TempDir(); defer { t.remove() }
    let p = try paths(in: t), dir = p.profile("kd"), fm = FileManager.default
    try Profile.prepare(at: dir, template: fixtureTemplate(t.url), values: Placeholders(profile: dir.path, slug: "kd", name: "N", home: p.home.path), realHome: p.home)
    for d in ["Library/Logs", "Library/Caches", "Library/Preferences", "Library/Application Support", "Downloads"] {
      #expect(fm.fileExists(atPath: dir.appendingPathComponent("home/\(d)").path))
    }
    #expect(try fm.destinationOfSymbolicLink(atPath: dir.appendingPathComponent("home/.gitconfig").path) == p.home.appendingPathComponent(".gitconfig").path)
    #expect((try? fm.destinationOfSymbolicLink(atPath: dir.appendingPathComponent("home/.missing").path)) == nil)
    let seed = try JSONSerialization.jsonObject(with: Data(contentsOf: dir.appendingPathComponent("userData/config.json"))) as? [String: String]
    #expect(seed == ["files": p.home.path + "/Files-kd"])
    #expect(try fm.attributesOfItem(atPath: dir.path)[.posixPermissions] as? Int == 0o700)
  }
  @Test func existingValuesAndFilesAreKept() throws {
    let t = try TempDir(); defer { t.remove() }
    let p = try paths(in: t), dir = p.profile("kd")
    try write(#"{"files":"mine","other":1}"#, to: dir.appendingPathComponent("userData/config.json"))
    try write("own", to: dir.appendingPathComponent("home/.gitconfig"))
    try write("own", to: dir.appendingPathComponent("home/.zshrc"))
    try Profile.prepare(at: dir, template: fixtureTemplate(t.url), values: Placeholders(profile: dir.path, slug: "kd", name: "N", home: p.home.path), realHome: p.home)
    let d = try JSONSerialization.jsonObject(with: Data(contentsOf: dir.appendingPathComponent("userData/config.json"))) as? [String: Any]
    #expect(d?["files"] as? String == "mine")
    #expect(d?["other"] as? Int == 1)
    #expect(try String(contentsOf: dir.appendingPathComponent("home/.gitconfig"), encoding: .utf8) == "own")
    #expect(try String(contentsOf: dir.appendingPathComponent("home/.zshrc"), encoding: .utf8) == "own")
  }
}
