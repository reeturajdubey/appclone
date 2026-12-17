import Foundation

enum Profile {
  private static func productNameFile(_ dir: URL) -> URL { dir.appendingPathComponent("product-name") }

  /// The product name the data was made with. The keychain key that unlocks the sign-in is
  /// named after it, so a clone created again from kept data must use the same one.
  static func productName(at dir: URL) throws -> String? {
    let file = productNameFile(dir)
    guard FileManager.default.fileExists(atPath: file.path) else { return nil }
    return try Naming.internalName(for: String(contentsOf: file, encoding: .utf8))
  }
  static func save(productName: String, at dir: URL) throws {
    try Data(productName.utf8).write(to: productNameFile(dir), options: .atomic)
  }

  /// Creates the clone's data folder, or fills in what's missing from an existing one.
  /// Never replaces anything that's already there.
  static func prepare(at dir: URL, template: Template, values: Placeholders, realHome: URL) throws {
    let fm = FileManager.default, home = dir.appendingPathComponent("home")
    try fm.createDirectory(at: dir, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
    // Apps fail at launch if the standard folders aren't there.
    for d in ["Library/Logs", "Library/Caches", "Library/Preferences", "Library/Application Support", "Desktop", "Documents", "Downloads"] {
      try fm.createDirectory(at: home.appendingPathComponent(d), withIntermediateDirectories: true)
    }
    // Codex, for one, stops if the folder it's given isn't there.
    for value in template.env.values where value.hasPrefix("$PROFILE/") {
      try fm.createDirectory(atPath: values.expand(value), withIntermediateDirectories: true)
    }
    for path in template.homeLinks {
      let target = realHome.appendingPathComponent(path), link = home.appendingPathComponent(path)
      guard fm.fileExists(atPath: target.path), (try? fm.attributesOfItem(atPath: link.path)) == nil else { continue }
      try fm.createDirectory(at: link.deletingLastPathComponent(), withIntermediateDirectories: true)
      try fm.createSymbolicLink(at: link, withDestinationURL: target)
    }
    for path in template.shellFiles { try writeShellFile(path, home: home, realHome: realHome) }
    for (path, seed) in template.configSeed {
      let file = dir.appendingPathComponent(path)
      var config: [String: Any] = [:]
      if fm.fileExists(atPath: file.path) {
        guard let d = try JSONSerialization.jsonObject(with: Data(contentsOf: file)) as? [String: Any] else { throw AppCloneError("\(file.path) is not a JSON object") }
        config = d
      }
      for (k, v) in seed where config[k] == nil { config[k] = values.expand(v) }
      try fm.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
      try JSONSerialization.data(withJSONObject: config, options: [.prettyPrinted, .withoutEscapingSlashes]).write(to: file, options: .atomic)
    }
  }

  /// For use in shell code.
  static func quoted(_ s: String) -> String { "'" + s.replacingOccurrences(of: "'", with: #"'\''"#) + "'" }

  /// Runs the user's own startup file with the real HOME. A plain link would run it with
  /// the clone's, and tools such as pyenv then write the clone's path into folders they
  /// share with the user's normal terminal.
  private static func writeShellFile(_ path: String, home: URL, realHome: URL) throws {
    let fm = FileManager.default, real = realHome.appendingPathComponent(path), file = home.appendingPathComponent(path)
    guard fm.fileExists(atPath: real.path) else { return }
    if (try? fm.destinationOfSymbolicLink(atPath: file.path)) == real.path { try fm.removeItem(at: file) }  // made by an earlier version
    guard (try? fm.attributesOfItem(atPath: file.path)) == nil else { return }
    let text = """
      # Made by AppClone: runs your own \(path) with your real home folder.
      _appclone_home=$HOME
      export HOME=\(quoted(realHome.path))
      . \(quoted(real.path))
      export HOME=$_appclone_home
      unset _appclone_home

      """
    try Data(text.utf8).write(to: file)
  }
}
