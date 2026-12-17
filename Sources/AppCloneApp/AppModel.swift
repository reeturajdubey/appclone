import AppCloneCore
import AppKit

/// What the user has filled in for a new clone.
struct Draft {
  let template: Template
  let source: URL
  /// The original app's name.
  let app: String
  var name: String
  var picture: URL?
  var pin = false
  /// Nil until the user picks one.
  var color: String?
  private var chosenBadge: String?

  init(template: Template, source: URL, app: String, name: String) {
    self.template = template; self.source = source; self.app = app; self.name = name
  }

  /// Follows the name until the user types one. A picture gets none unless asked for.
  var badge: String {
    get { chosenBadge ?? (picture == nil ? Naming.defaultBadge(for: name, app: app) : "") }
    set { chosenBadge = newValue }
  }
  var slug: String { (try? Naming.slug(from: name)) ?? "" }
  var icon: IconSpec {
    let plain = IconSpec(badge: badge, image: picture)
    return IconSpec(badge: badge, color: plain.badge == nil ? nil : color, image: picture)
  }
}

/// Everything the windows show and do. The work itself is all in AppCloneCore.
@MainActor final class AppModel: ObservableObject {
  struct Message { let title, text: String }
  struct App: Identifiable {
    let template: Template
    let url: URL?
    var id: String { template.id }
  }
  struct Clone: Identifiable {
    let record: CloneRecord
    let status: CloneManager.Status
    let usesLinks: Bool
    var id: String { record.slug }
  }
  struct Login {
    let slug, name, scheme: String
    let end: Date
    fileprivate let session: LoginSession
  }

  let manager: CloneManager
  @Published private(set) var clones: [Clone] = []
  @Published private(set) var apps: [App] = []
  /// What's being done right now. One thing at a time.
  @Published private(set) var busy: String?
  @Published private(set) var login: Login?
  /// Why the list can't be trusted, if it can't.
  @Published private(set) var problem: String?

  /// Where removed things go; tests don't use the real Trash.
  var discard: (URL) throws -> Void = { _ = try CloneManager.trash($0) }
  private let present: (Message) -> Void

  init(manager: CloneManager, present: @escaping (Message) -> Void) {
    self.manager = manager
    self.present = present
    reload()
  }

  var stale: [Clone] { clones.filter(\.status.needsRefresh) }
  /// A running clone has to be quit first.
  var canRefreshAny: Bool { stale.contains { !$0.status.running } }

  func reload() {
    // Separately, so that a broken template doesn't hide the clones.
    var problems: [String] = []
    do { apps = try manager.templates.all().filter { !$0.isGeneric }.map { App(template: $0, url: manager.source(for: $0)) } } catch { problems.append("\(error)") }
    do {
      clones = try manager.registry.all().map { Clone(record: $0, status: manager.status($0), usesLinks: !manager.urlSchemes(of: $0).isEmpty) }
      if let l = login, !clones.contains(where: { $0.id == l.slug }) { endLogin() }  // removed with the command-line tool
    } catch { problems.append("\(error)") }
    problem = problems.isEmpty ? nil : problems.joined(separator: "\n")
  }

  // MARK: Create

  func draft(for app: App) throws -> Draft { try draft(app.template, source: app.url) }

  /// For an app the user picked from a folder.
  func draft(forAppAt url: URL) throws -> Draft { try draft(manager.template(forAppAt: url), source: url) }

  private func draft(_ t: Template, source: URL?) throws -> Draft {
    let app = try manager.resolve(t, source: source)
    return try Draft(template: t, source: app.url, app: app.name, name: manager.freeName(for: app.name))
  }

  /// Returns true if the clone was made.
  func create(_ d: Draft) async -> Bool {
    let m = manager
    guard let r = await work("Creating \(d.name)…", failed: "\(d.name) wasn't created", {
      try m.create(template: d.template, name: d.name, slug: nil, icon: d.icon, source: d.source)
    }) else { return false }
    if d.pin { _ = await work("Pinning \(r.name)…", failed: "\(r.name) was created, but isn't in the Dock") { try m.pin(r) } }
    return true
  }

  // MARK: Use

  func launch(_ slug: String) async {
    let m = manager
    await work("Opening…", failed: "The clone didn't open") { try m.launch(m.registry.record(slug)) }
  }

  /// Brings clones up to date, one after the other. A failure doesn't stop the rest.
  func refresh(_ slugs: [String]) async {
    let m = manager
    var notes: [String] = [], failed = false
    for slug in slugs {
      let name = clones.first { $0.id == slug }?.record.name ?? slug
      let result = await attempt("Refreshing \(name)…") { try m.refresh(m.registry.record(slug)) }
      switch result {
      case .success(let done)?: if let n = done?.keychainNotice(m) { notes.append(n) }
      case .failure(let e)?: notes.append("\(name): \(e)"); failed = true
      case nil: return
      }
    }
    if !notes.isEmpty { present(Message(title: failed ? "Not everything was refreshed" : "Refreshed", text: notes.joined(separator: "\n\n"))) }
  }

  func removalPlan(_ slug: String, keepData: Bool) throws -> [URL] { try manager.removalPlan(manager.registry.record(slug), keepData: keepData) }

  /// True if the new clone would take over data kept from a removed one.
  func reusesData(_ d: Draft) -> Bool { manager.hasKeptData(d.slug) }
  func remove(_ r: CloneRecord, keepData: Bool) async -> Bool {
    let m = manager, discard = discard
    if busy == nil, login?.slug == r.slug { endLogin() }  // it would keep giving the links to the removed clone
    guard let dockProblem = await work("Removing…", failed: "The clone wasn't removed", { try m.remove(r, keepData: keepData, discard: discard) }) else { return false }
    if let dockProblem { present(Message(title: "\(r.name) was removed, but is still in the Dock", text: dockProblem)) }
    return true
  }

  // MARK: Sign in

  func beginLogin(_ slug: String, timeout: Double = 300) async {
    guard login == nil else { return }
    let m = manager
    guard let (r, session) = await work("Getting ready to sign in…", failed: "Signing in didn't start", {
      let r = try m.registry.record(slug), session = try m.beginLogin(r)
      do { try m.launch(r) } catch { session.end(); throw error }
      return (r, session)
    }) else { return }
    login = Login(slug: r.slug, name: r.name, scheme: m.urlSchemes(of: r).first ?? "", end: Date().addingTimeInterval(timeout), session: session)
    Task { [weak self] in
      while let now = self?.login, now.session === session {
        if Date() >= now.end {
          self?.endLogin()
          self?.present(Message(title: "Time is up", text: "Links open in the original app again. If you hadn't finished signing in to \(now.name), start again."))
          return
        }
        session.hold()
        try? await Task.sleep(nanoseconds: 500_000_000)
      }
    }
  }

  func endLogin() {
    login?.session.end()
    login = nil
  }

  // MARK: Running things

  func show(_ error: Error, title: String) { present(Message(title: title, text: "\(error)")) }

  @discardableResult
  private func work<T>(_ what: String, failed: String, _ body: @escaping () throws -> T) async -> T? {
    switch await attempt(what, body) {
    case .success(let value)?: return value
    case .failure(let error)?: show(error, title: failed); return nil
    case nil: return nil
    }
  }

  /// Runs in the background, so the window stays responsive. Returns nil if something else is going on.
  private func attempt<T>(_ what: String, _ body: @escaping () throws -> T) async -> Result<T, Error>? {
    guard busy == nil else { return nil }
    busy = what
    let result = await withCheckedContinuation { done in
      DispatchQueue.global(qos: .userInitiated).async { done.resume(returning: Result(catching: body)) }
    }
    busy = nil
    reload()
    return result
  }
}
