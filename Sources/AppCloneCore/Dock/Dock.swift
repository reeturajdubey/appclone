import Foundation

/// Pins apps to the Dock by editing its preferences. Other tiles are never touched.
public struct Dock {
  let domain: String
  let restart: () throws -> Void
  /// Seconds the Dock needs to quit and start again.
  let settle: Double

  init(domain: String, settle: Double = 0, restart: @escaping () throws -> Void) {
    self.domain = domain
    self.settle = settle
    self.restart = restart
  }

  /// The user's Dock. It only rereads its preferences when it starts, hence the restart.
  public static var standard: Dock { Dock(domain: "com.apple.dock", settle: 1.5) { try Shell.check("/usr/bin/killall", ["Dock"]) } }

  public func contains(_ app: URL) -> Bool { (try? Self.has(app, in: tiles())) ?? false }

  /// Returns false if it was there already.
  @discardableResult
  public func add(_ app: URL) throws -> Bool {
    guard try !Self.has(app, in: tiles()) else { return false }
    try change({ Self.has(app, in: $0) }) { $0 + [["tile-type": "file-tile", "tile-data": Self.tileData(app)] as [String: Any]] }
    return true
  }

  /// Returns false if it wasn't there.
  @discardableResult
  public func remove(_ app: URL) throws -> Bool {
    guard try Self.has(app, in: tiles()) else { return false }
    try change({ !Self.has(app, in: $0) }) { $0.filter { !Self.has(app, in: [$0]) } }
    return true
  }

  /// Points a tile at an app's new place, without moving the tile. Does nothing if there isn't one.
  func replace(_ old: URL, with new: URL) throws {
    guard try Self.has(old, in: tiles()) else { return }
    try change({ Self.has(new, in: $0) && !Self.has(old, in: $0) }) {
      $0.map { tile in
        guard Self.has(old, in: [tile]), var t = tile as? [String: Any] else { return tile }
        t["tile-data"] = Self.tileData(new)
        return t
      }
    }
  }

  private static func tileData(_ app: URL) -> [String: Any] {
    let url = URL(fileURLWithPath: app.path, isDirectory: true).absoluteString
    return ["file-label": app.deletingPathExtension().lastPathComponent, "file-data": ["_CFURLString": url, "_CFURLStringType": 15] as [String: Any]]
  }

  /// Throws if there's no list. Taking that for an empty one would unpin everything.
  private func tiles() throws -> [Any] {
    CFPreferencesAppSynchronize(domain as CFString)
    guard let t = CFPreferencesCopyAppValue("persistent-apps" as CFString, domain as CFString) as? [Any] else { throw AppCloneError("can't read the list of apps in the Dock") }
    return t
  }

  /// A Dock that started moments ago has unsaved changes, and writes its old list back
  /// when it quits. So check afterwards, and do it again if needed.
  private func change(_ done: ([Any]) -> Bool, _ edit: ([Any]) -> [Any]) throws {
    for _ in 0..<3 {
      let now = try tiles()
      if !done(now) { CFPreferencesSetAppValue("persistent-apps" as CFString, edit(now) as CFArray, domain as CFString) }
      guard CFPreferencesAppSynchronize(domain as CFString) else { throw AppCloneError("can't save the Dock's settings") }
      try restart()
      Thread.sleep(forTimeInterval: settle)
      if try done(tiles()) { return }
    }
    throw AppCloneError("the Dock keeps undoing the change; try again in a minute")
  }

  private static func has(_ app: URL, in tiles: [Any]) -> Bool {
    tiles.contains { ($0 as? [String: Any]).flatMap(path) == app.standardizedFileURL.path }
  }

  private static func path(_ tile: [String: Any]) -> String? {
    guard let data = (tile["tile-data"] as? [String: Any])?["file-data"] as? [String: Any], let s = data["_CFURLString"] as? String else { return nil }
    return (s.hasPrefix("file:") ? URL(string: s) : URL(fileURLWithPath: s))?.standardizedFileURL.path
  }
}
