import Foundation
import Testing

@testable import AppCloneCore

/// Runs the built `appclone` binary against a throwaway home.
@Suite(.serialized) struct CLITests {
  struct Env {
    let t: TempDir, paths: Paths, source: URL
    init(inBuildFolder: Bool = false, id: String = "test.vendor.fixture", scheme: String = "appclone-fixture") throws {
      t = try TempDir(inBuildFolder: inBuildFolder)
      paths = try AppCloneCoreTests.paths(in: t)
      source = try makeFixtureApp(at: t.url.appendingPathComponent("Fixture.app"), id: id, scheme: scheme)
      let template = try JSONEncoder().encode(fixtureTemplate(source, scheme: scheme))
      try FileManager.default.createDirectory(at: paths.userTemplates, withIntermediateDirectories: true)
      try template.write(to: paths.userTemplates.appendingPathComponent("fixture.json"))
    }
    func run(_ args: String..., input: String = "") throws -> (status: Int32, out: String) { try run(args, input: input) }
    func run(_ args: [String], input: String = "") throws -> (status: Int32, out: String) {
      let p = Process(), out = Pipe(), stdin = Pipe()
      p.executableURL = builtProduct("appclone")
      p.arguments = args
      p.environment = ["APPCLONE_HOME": paths.home.path, "PATH": "/usr/bin:/bin"]
      p.standardOutput = out; p.standardError = out; p.standardInput = stdin
      try p.run()
      stdin.fileHandleForWriting.write(Data(input.utf8)); try stdin.fileHandleForWriting.close()
      let d = out.fileHandleForReading.readDataToEndOfFile()
      p.waitUntilExit()
      return (p.terminationStatus, String(decoding: d, as: UTF8.self))
    }
    func cleanUp() {
      LaunchServices.unregister(paths.applications.appendingPathComponent("Fixture KD.app"))
      t.remove()
    }
  }

  @Test func createListDoctorRemove() throws {
    let e = try Env(); defer { e.cleanUp() }
    #expect(try e.run("templates").out.contains("fixture"))
    #expect(try e.run("list").out.contains("No clones"))

    let made = try e.run("create", "fixture", "--name", "Fixture KD", "--badge", "KD")
    #expect(made.status == 0, "\(made.out)")
    #expect(FileManager.default.fileExists(atPath: e.paths.applications.appendingPathComponent("Fixture KD.app").path))
    let list = try e.run("list").out
    #expect(list.contains("fixture-kd") && list.contains("1.2.3"))
    let doctor = try e.run("doctor", "fixture-kd")
    #expect(doctor.status == 0, "\(doctor.out)")

    // Saying no, or nothing at all, keeps everything.
    for answer in ["n\n", ""] {
      let r = try e.run("remove", "fixture-kd", input: answer)
      #expect(r.status != 0)
      #expect(r.out.contains(e.paths.profile("fixture-kd").path))
      #expect(FileManager.default.fileExists(atPath: e.paths.profile("fixture-kd").path))
    }
    #expect(try e.run("list").out.contains("fixture-kd"))
  }

  @Test func dailyUseCommands() throws {
    let e = try Env(); defer { e.cleanUp() }
    #expect(try e.run("create", "fixture", "--name", "Fixture KD", "--badge-color", "#2563EB").status == 0)
    #expect(try e.run("refresh", "fixture-kd").out.contains("already up to date"))
    var p = try plist(InfoPlist.url(in: e.source)); p["CFBundleShortVersionString"] = "2.0"; try writePlist(p, to: InfoPlist.url(in: e.source))
    #expect(try e.run("doctor").out.contains("appclone refresh fixture-kd"))
    let r = try e.run("refresh", "--all")
    #expect(r.status == 0 && r.out.contains("1.2.3 -> 2.0"), "\(r.out)")
    let i = try e.run("icon", "fixture-kd", "--badge", "Z")
    #expect(i.status == 0, "\(i.out)")
    let n = try e.run("rename", "fixture-kd", "Fixture Two")
    #expect(n.status == 0, "\(n.out)")
    #expect(try e.run("list").out.contains("Fixture Two"))
    LaunchServices.unregister(e.paths.applications.appendingPathComponent("Fixture Two.app"))
    for bad in [["refresh"], ["refresh", "x", "--all"], ["icon", "fixture-kd"], ["dock", "add", "fixture-kd"], ["login", "nope"]] {
      let p = try e.run(bad)
      #expect(p.status != 0, "\(bad)")
    }
  }

  @Test func templateCommands() throws {
    let e = try Env(); defer { e.cleanUp() }
    let list = try e.run("templates").out
    #expect(list.contains("generic-electron") && list.contains("--source"))
    let none = try e.run("create", "generic-electron")
    #expect(none.status != 0 && none.out.contains("--source"))
    // Named after the app, not after the template.
    let made = try e.run("create", "generic-electron", "--source", e.source.path)
    #expect(made.status == 0 && made.out.contains("Created Fixture 2 (fixture-2), from Fixture 1.2.3"), "\(made.out)")
    LaunchServices.unregister(e.paths.applications.appendingPathComponent("Fixture 2.app"))
    #expect(try e.run("shell", "fixture-2").status != 0)
    #expect(try e.run("doctor", "fixture-2", "--leaks").out.contains("No logs"))
    try write("\(e.paths.home.path)/.cursor/mcp.json", to: e.paths.profile("fixture-2").appendingPathComponent("home/Library/Logs/x/main.log"))
    let leaks = try e.run("doctor", "fixture-2", "--leaks")
    #expect(leaks.status == 0 && leaks.out.contains("~/.cursor/mcp.json"), "\(leaks.out)")
    #expect(try !e.run("doctor", "fixture-2").out.contains("mcp.json"))
  }

  /// However `login` ends, links go back to the original.
  @Test(arguments: [SIGINT, SIGQUIT, SIGHUP, SIGKILL]) func loginGivesLinksBackWhenStopped(by sig: Int32) throws {
    let tag = UUID().uuidString.prefix(8).lowercased(), scheme = "appclonetest\(tag)", id = "test.vendor.f\(tag)"
    let e = try Env(inBuildFolder: true, id: id, scheme: scheme)
    defer { LaunchServices.unregister(e.source); e.cleanUp() }
    LaunchServices.register(e.source)
    #expect(try e.run("create", "fixture", "--name", "Fixture KD").status == 0)
    #expect(URLSchemes.setDefaultHandler(bundleID: id, for: scheme))
    let p = Process(), stdin = Pipe()
    p.executableURL = builtProduct("appclone")
    p.arguments = ["login", "fixture-kd", "--timeout", "30"]
    p.environment = ["APPCLONE_HOME": e.paths.home.path, "PATH": "/usr/bin:/bin"]
    p.standardInput = stdin; p.standardOutput = FileHandle.nullDevice; p.standardError = FileHandle.nullDevice
    try p.run()
    #expect(waitFor(5) { handler(scheme) == "\(id).appclone.fixture-kd" })
    sleep(2)  // the fixture has quit by now, and its guard with it
    #expect(p.isRunning && handler(scheme) == "\(id).appclone.fixture-kd")
    kill(p.processIdentifier, SIGTSTP)  // Ctrl-Z must not freeze it with the links taken
    kill(p.processIdentifier, sig)
    #expect(waitFor(4) { !p.isRunning })
    if p.isRunning { kill(p.processIdentifier, SIGKILL) }
    #expect(waitFor(4) { handler(scheme) == id }, "handler is still \(handler(scheme) ?? "nil")")
  }

  @Test func listShowsEmojiNamesWhole() throws {
    let e = try Env(); defer { e.cleanUp() }
    let made = try e.run("create", "fixture", "--name", "Fixture 👩‍💻")
    #expect(made.status == 0, "\(made.out)")
    #expect(try e.run("list").out.contains("Fixture 👩‍💻  1.2.3"))
    LaunchServices.unregister(e.paths.applications.appendingPathComponent("Fixture 👩‍💻.app"))
  }

  @Test func doctorFailsWhenSomethingIsBroken() throws {
    let e = try Env(); defer { e.cleanUp() }
    #expect(try e.run("create", "fixture", "--name", "Fixture KD").status == 0)
    try FileManager.default.removeItem(at: e.paths.profile("fixture-kd"))
    let r = try e.run("doctor")
    #expect(r.status == 1)
    #expect(r.out.contains("profile is missing"))
  }

  @Test func defaultNameUsesTheNextFreeNumber() throws {
    let e = try Env(); defer { e.cleanUp() }
    #expect(try e.run("create", "fixture").out.contains("Fixture 2"))
    #expect(try e.run("create", "fixture").out.contains("Fixture 3"))
    // No --badge given: it comes from the name, so clones never look identical.
    #expect(FileManager.default.fileExists(atPath: e.paths.applications.appendingPathComponent("Fixture 2.app/Contents/Resources/appclone.icns").path))
    for n in 2...3 { LaunchServices.unregister(e.paths.applications.appendingPathComponent("Fixture \(n).app")) }
  }

  @Test func errorsAreShortAndNonZero() throws {
    let e = try Env(); defer { e.cleanUp() }
    let r = try e.run("launch", "nope")
    #expect(r.status != 0)
    #expect(r.out.contains("no clone named"))
    #expect(try e.run("create", "nope").status != 0)
  }
}
