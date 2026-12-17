import AppCloneCore
import ArgumentParser
import Foundation

@main struct AppClone: ParsableCommand {
  static let configuration = CommandConfiguration(
    commandName: "appclone", abstract: "Run a second, fully separate copy of a Mac app.",
    subcommands: [
      Templates.self, Create.self, List.self, Launch.self, Login.self, Refresh.self, Rename.self, SetIcon.self, DockCommand.self, ShellCommand.self, Doctor.self, Remove.self,
    ])

  static func manager() throws -> CloneManager { try .standard() }
  static var templates: TemplateStore { TemplateStore(userDirectory: Paths.standard.userTemplates) }
}

extension CloneManager {
  func clone(_ slug: String) throws -> CloneRecord {
    do { return try registry.record(slug) } catch { throw AppCloneError("\(error); see `appclone list`") }
  }
}

func fileURL(_ path: String) -> URL { URL(fileURLWithPath: (path as NSString).expandingTildeInPath) }

func table(_ rows: [[String]]) {
  let widths = rows[0].indices.map { c in rows.map { $0[c].count }.max() ?? 0 }
  for r in rows {
    let line = zip(r, widths).map { $0 + String(repeating: " ", count: $1 - $0.count) }.joined(separator: "  ")
    print(line.trimmingCharacters(in: .whitespaces))
  }
}

struct Templates: ParsableCommand {
  static let configuration = CommandConfiguration(abstract: "List the apps that can be cloned.")
  func run() throws {
    let m = try AppClone.manager()
    table([["TEMPLATE", "APP", "INSTALLED AT"]] + (try AppClone.templates.all().map { [$0.id, $0.displayName, $0.isGeneric ? "pass --source" : m.source(for: $0)?.path ?? "not installed"] }))
  }
}

struct Create: ParsableCommand {
  static let configuration = CommandConfiguration(abstract: "Create a clone.")
  @Argument(help: "Template ID; see `appclone templates`.") var template: String
  @Option(help: "Name shown in macOS. Default: the app's name plus the next free number.") var name: String?
  @Option(help: "Short ID for commands and folders. Default: from the name.") var slug: String?
  @Option(help: "Text on the icon's badge. Default: from the name.") var badge: String?
  @Option(help: "Badge colour, such as #2563EB. Default: picked from the slug.") var badgeColor: String?
  @Option(help: "Picture to use as the icon. It gets a badge only if you also pass --badge.") var icon: String?
  @Flag(help: "Pin the clone to the Dock. This restarts the Dock.") var dock = false
  @Option(help: "Path to the original app, if it isn't where the template expects.") var source: String?

  func run() throws {
    let m = try AppClone.manager(), t = try AppClone.templates.template(template)
    let app = try m.resolve(t, source: source.map(fileURL)), name = try self.name ?? m.freeName(for: app.name)
    let reuses = try m.hasKeptData(slug ?? Naming.slug(from: name))
    let r = try m.create(
      template: t, name: name, slug: slug,
      icon: IconSpec(badge: badge ?? (icon == nil ? Naming.defaultBadge(for: name, app: app.name) : nil), color: badgeColor, image: icon.map(fileURL)),
      source: app.url)
    print("""
      Created \(r.name) (\(r.slug)), from \(app.name) \(r.sourceVersion)
        app:   \(r.appPath)
        data:  \(r.profilePath)
      Start it with: appclone launch \(r.slug)
      """)
    if reuses { print("It uses the data kept from an earlier clone with this ID.") }
    if !t.homeLinks.isEmpty { print("Shared with your normal setup (links): \(t.homeLinks.joined(separator: ", "))") }
    if !t.shellFiles.isEmpty { print("Terminals in the clone run your own shell startup files.") }
    if let scheme = m.urlSchemes(of: r).first {
      print("Links such as \(scheme)://… keep opening in the original app. If signing in to the clone needs one, use: appclone login \(r.slug)")
    }
    if dock { try pin(r, m) }
  }
}

struct List: ParsableCommand {
  static let configuration = CommandConfiguration(abstract: "List your clones.")
  func run() throws {
    let m = try AppClone.manager(), all = try m.registry.all()
    guard !all.isEmpty else { return print("No clones yet. Create one with: appclone create claude --name \"Claude Work\"") }
    table([["SLUG", "NAME", "VERSION", "ORIGINAL", "STATUS"]] + all.map { r in
      let now = m.status(r)
      let status = [(now.appMissing, "app missing"), (now.stale, "stale"), (now.running, "running")].filter(\.0).map(\.1)
      return [r.slug, r.name, r.sourceVersion, now.originalVersion ?? "missing", status.isEmpty ? "ok" : status.joined(separator: ", ")]
    })
  }
}

struct Launch: ParsableCommand {
  static let configuration = CommandConfiguration(abstract: "Start a clone.")
  @Argument var slug: String
  func run() throws {
    let m = try AppClone.manager()
    try m.launch(m.clone(slug))
  }
}

struct Login: ParsableCommand {
  static let configuration = CommandConfiguration(
    abstract: "Sign in on a clone.", discussion: "Until you press Return, links such as claude://… open in this clone instead of the original app.")
  @Argument var slug: String
  @Option(help: "Give up after this many seconds.") var timeout = 300

  /// Set by Ctrl-C, a closed terminal window, or kill.
  static var stopped: sig_atomic_t = 0

  func validate() throws { guard timeout > 0 else { throw ValidationError("--timeout must be more than 0") } }

  func run() throws {
    let m = try AppClone.manager(), r = try m.clone(slug)
    signal(SIGTSTP, SIG_IGN)  // paused, it would keep the links
    for s in [SIGINT, SIGQUIT, SIGTERM, SIGHUP] { signal(s) { _ in Login.stopped = 1 } }
    let session = try m.beginLogin(r)
    defer { session.end() }
    try m.launch(r)
    print("Sign in to \(r.name) now. Links go to it, and not to the original app, until you press Return (or \(timeout) s pass).")
    let end = Date().addingTimeInterval(Double(timeout))
    var input = [pollfd(fd: 0, events: Int16(POLLIN), revents: 0)], how = "Time is up."
    while Date() < end {
      session.hold()
      if Login.stopped != 0 { how = "Stopped."; break }
      if poll(&input, nfds_t(input.count), 500) > 0 {
        var buffer = [UInt8](repeating: 0, count: 256)
        if read(0, &buffer, buffer.count) > 0 { how = "Done."; break }
        input = []  // no keyboard here, so wait for the time to pass
      }
    }
    session.end()
    print("\(how) Links open in the original app again.")
  }
}

func printKeychainNotice(_ done: CloneManager.Rebuilt, _ m: CloneManager) {
  if let notice = done.keychainNotice(m) { print("  \(notice)") }
}

/// Changing a name or an icon rebuilds the clone, which also brings it up to date.
func printUpdate(_ done: CloneManager.Rebuilt, _ m: CloneManager) {
  if done.oldVersion != done.record.sourceVersion { print("This also updated it: \(done.oldVersion) -> \(done.record.sourceVersion)") }
  printKeychainNotice(done, m)
}

struct Refresh: ParsableCommand {
  static let configuration = CommandConfiguration(abstract: "Bring a clone up to date with the original app. Its data and sign-in stay.")
  @Argument var slug: String?
  @Flag(help: "Refresh every clone.") var all = false
  @Flag(help: "Rebuild even if it's up to date.") var force = false

  func validate() throws { guard all != (slug != nil) else { throw ValidationError("pass one clone's slug, or --all") } }

  func run() throws {
    let m = try AppClone.manager()
    let records = try slug.map { [try m.clone($0)] } ?? m.registry.all()
    if records.isEmpty { print("No clones to refresh.") }
    var failed = false
    for r in records {
      do {
        guard let done = try m.refresh(r, force: force) else { print("\(r.name): already up to date (\(r.sourceVersion))"); continue }
        print("\(r.name): \(done.oldVersion) -> \(done.record.sourceVersion)")
        printKeychainNotice(done, m)
      } catch {
        guard all else { throw error }  // with --all, carry on with the others
        FileHandle.standardError.write(Data("\(r.name): \(error)\n".utf8))
        failed = true
      }
    }
    if failed { throw ExitCode(1) }
  }
}

struct Rename: ParsableCommand {
  static let configuration = CommandConfiguration(abstract: "Change a clone's name. Its slug, data and sign-in stay.")
  @Argument var slug: String
  @Argument(help: "The new name.") var name: String
  func run() throws {
    let m = try AppClone.manager(), r = try m.clone(slug), done = try m.rename(r, to: name), n = done.record
    print("\(r.name) is now \(n.name): \(n.appPath)\nThe badge is unchanged; see `appclone icon`.")
    if let p = done.dockProblem { print("Its Dock tile couldn't be updated: \(p)") }
    printUpdate(done, m)
  }
}

struct SetIcon: ParsableCommand {
  static let configuration = CommandConfiguration(commandName: "icon", abstract: "Change a clone's icon.")
  @Argument var slug: String
  @Option(help: "Text on the badge; \"\" removes it.") var badge: String?
  @Option(help: "Badge colour, such as #2563EB.") var badgeColor: String?
  @Option(help: "Picture to use in place of the original's icon. It gets a badge only if you also pass --badge.") var icon: String?
  @Flag(help: "Go back to the original app's icon.") var reset = false

  func validate() throws {
    let changes = badge != nil || badgeColor != nil || icon != nil
    guard changes != reset else { throw ValidationError("pass --badge, --badge-color or --icon, or else --reset") }
  }

  func run() throws {
    let m = try AppClone.manager(), r = try m.clone(slug)
    // A new picture replaces the badge too, unless one is given.
    let text = reset ? nil : badge ?? (icon == nil ? r.badge : nil)
    let done = try m.setIcon(r, IconSpec(badge: text, color: badgeColor, image: icon.map(fileURL)), keepImage: !reset)
    print("Changed the icon of \(r.name). If the Dock shows the old one, open the clone once.")
    printUpdate(done, m)
  }
}

func pin(_ r: CloneRecord, _ m: CloneManager) throws {
  print(try m.pin(r) ? "Pinned \(r.name) to the Dock." : "\(r.name) is in the Dock already.")
}

struct DockCommand: ParsableCommand {
  static let configuration = CommandConfiguration(commandName: "dock", abstract: "Pin a clone to the Dock, or unpin it.", subcommands: [Add.self, Unpin.self])
  struct Add: ParsableCommand {
    static let configuration = CommandConfiguration(abstract: "Pin a clone. This restarts the Dock.")
    @Argument var slug: String
    func run() throws {
      let m = try AppClone.manager()
      try pin(m.clone(slug), m)
    }
  }
  struct Unpin: ParsableCommand {
    static let configuration = CommandConfiguration(commandName: "remove", abstract: "Unpin a clone. This restarts the Dock.")
    @Argument var slug: String
    func run() throws {
      let m = try AppClone.manager(), r = try m.clone(slug)
      guard let dock = m.dock else { throw AppCloneError("the Dock isn't available in a test run") }
      print(try dock.remove(URL(fileURLWithPath: r.appPath)) ? "Unpinned \(r.name)." : "\(r.name) isn't in the Dock.")
    }
  }
}

struct ShellCommand: ParsableCommand {
  static let configuration = CommandConfiguration(
    commandName: "shell", abstract: "Print a shell function that runs the app's terminal command with settings kept for the clone.",
    discussion: "`codex` shares them with the ChatGPT clone. `claude` gets its own, separate from the Claude clone's.\n\nFor example, add this to ~/.zshrc to get a `claude-work` command:\n  eval \"$(appclone shell claude-work)\"")
  @Argument var slug: String
  @Option(help: "What to call the command. Default: the slug.") var name: String?
  func run() throws {
    let m = try AppClone.manager()
    print(try m.shellFunction(m.clone(slug), name: name))
  }
}

struct Doctor: ParsableCommand {
  static let configuration = CommandConfiguration(abstract: "Check one clone, or all of them.")
  @Argument var slug: String?
  @Flag(help: "Also search the clone's logs for folders outside its own.") var leaks = false
  func run() throws {
    let m = try AppClone.manager()
    let records = try slug.map { [try m.clone($0)] } ?? m.registry.all()
    var broken = false
    for r in records {
      print("\(r.name) (\(r.slug))")
      for f in try m.doctor(r) {
        print("  \(f.level.rawValue): \(f.message)")
        if f.level == .problem { broken = true }
      }
      if leaks {
        let (logs, found) = try m.leaks(r)
        print(logs == 0 ? "  No logs to search. Start the clone and use it first; if this stays, the app keeps none." : found.isEmpty ? "  No folders outside the clone's own in \(logs) log file\(logs == 1 ? "" : "s")." : "  Folders outside the clone's own in its logs. Projects you opened are expected here:")
        for l in found { print("    \(l.count)\t\(l.path)") }
      }
    }
    if records.isEmpty { print("No clones to check.") }
    if broken { throw ExitCode(1) }
  }
}

struct Remove: ParsableCommand {
  static let configuration = CommandConfiguration(abstract: "Move a clone and its data to the Trash.")
  @Argument var slug: String
  @Flag(help: "Keep the clone's data, so creating it again picks up where it left off.") var keepData = false
  @Flag(help: "Remove it even if it's running.") var force = false
  @Flag(name: .shortAndLong, help: "Don't ask.") var yes = false

  func run() throws {
    let m = try AppClone.manager(), r = try m.clone(slug)
    print("This moves to the Trash:")
    for u in try m.removalPlan(r, keepData: keepData) { print("  \(u.path)") }
    if !keepData { print("That includes the clone's sign-in, settings and local history.") }
    if let stray = m.strayData(r) { print("This stays, and may hold data from the clone: \(stray.path)") }
    if !yes {
      print("Continue? [y/N] ", terminator: "")
      fflush(stdout)
      guard let a = readLine()?.lowercased(), ["y", "yes"].contains(a) else { print("Nothing removed."); throw ExitCode(1) }
    }
    let dockProblem = try m.remove(r, keepData: keepData, force: force)
    print("Removed \(r.name).")
    if let dockProblem { print("Its Dock tile couldn't be removed: \(dockProblem)") }
    if !keepData {
      let item = m.keychainItem(r)
      print(m.sharesKeychainItem(r)
        ? "Keep the keychain item \"\(item)\": another clone needs it to stay signed in."
        : "Its keychain item, \"\(item)\", is still there; delete it in Keychain Access if you want.")
    }
  }
}
