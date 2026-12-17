import Foundation

/// Sends the app's links (claude://…) to a clone for as long as it lasts, so a browser
/// sign-in can finish there. While the lock is held, the clones' scheme guards stand
/// back (see AppCloneLauncher). The lock goes away with the process, even if it's killed,
/// and a watcher started here then gives the links back.
public final class LoginSession {
  private let lock: Int32
  private let clone: String
  private let owners: [String: String]
  private var ended = false

  init(lockFile: URL, launcher: URL, clone: String, original: String, schemes: [String]) throws {
    let fd = open(lockFile.path, O_CREAT | O_RDWR | O_CLOEXEC, 0o600)
    guard fd >= 0 else { throw AppCloneError("can't open \(lockFile.path)") }
    // A guard that checks the lock holds it for an instant, so try for a moment.
    var locked = false
    for _ in 0..<20 where !locked {
      locked = flock(fd, LOCK_EX | LOCK_NB) == 0
      if !locked { usleep(50_000) }
    }
    guard locked else {
      close(fd)
      throw AppCloneError("another sign-in is still going on; finish that one first")
    }
    lock = fd
    self.clone = clone
    owners = Dictionary(schemes.map { s in
      let now = URLSchemes.defaultHandlerBundleID(for: s)
      return (s, now.flatMap { $0.contains(".appclone.") ? nil : $0 } ?? original)
    }, uniquingKeysWith: { a, _ in a })
    let watcher = Process()
    watcher.executableURL = launcher
    watcher.arguments = ["--appclone-login-watch", clone, lockFile.path] + owners.flatMap { [$0.key, $0.value] }
    watcher.standardInput = FileHandle.nullDevice; watcher.standardOutput = FileHandle.nullDevice; watcher.standardError = FileHandle.nullDevice
    try watcher.run()
    // A guard or an earlier login's watcher may be giving the links back at this very
    // moment, and macOS can take a little while to report a change. So keep trying.
    for _ in 0..<30 where !schemes.allSatisfy(isOurs) {
      hold()
      usleep(50_000)
    }
    if let s = schemes.first(where: { !isOurs($0) }) {
      end()
      throw AppCloneError("macOS didn't let the clone handle \(s):// links")
    }
  }

  private func isOurs(_ scheme: String) -> Bool { URLSchemes.defaultHandlerBundleID(for: scheme)?.caseInsensitiveCompare(clone) == .orderedSame }

  /// Takes the links back if another app claimed them. Call this every second or so.
  public func hold() {
    for s in owners.keys where !isOurs(s) { URLSchemes.setDefaultHandler(bundleID: clone, for: s) }
  }

  /// Gives the links back.
  public func end() {
    guard !ended else { return }
    ended = true
    for (s, owner) in owners { URLSchemes.setDefaultHandler(bundleID: owner, for: s) }
    close(lock)
  }

  deinit { end() }
}
