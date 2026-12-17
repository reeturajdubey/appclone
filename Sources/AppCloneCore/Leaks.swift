import Foundation

extension CloneManager {
  public struct Leak {
    /// With ~ for the home folder, cut to the part that says whose it is.
    public let path: String
    public let count: Int
  }

  /// Paths in the user's real home that turn up in the clone's logs, most frequent first.
  /// - logs: how many log files there were. Without any, finding nothing means nothing.
  /// They aren't all leaks: project folders the user opened are there too.
  public func leaks(_ r: CloneRecord) throws -> (logs: Int, found: [Leak]) {
    let fm = FileManager.default, template = try TemplateStore(userDirectory: paths.userTemplates).template(r.template)
    let expected = [r.profilePath, r.appPath, paths.shortLink(r.slug).path] + (template.homeLinks + template.shellFiles).map { "\(paths.home.path)/\($0)" }
    var counts: [String: Int] = [:], logs = 0
    let files = fm.enumerator(at: URL(fileURLWithPath: r.profilePath), includingPropertiesForKeys: [.isRegularFileKey])  // doesn't follow links
    for case let f as URL in files ?? .init() where f.pathExtension == "log" {
      guard try f.resourceValues(forKeys: [.isRegularFileKey]).isRegularFile == true, !isDatabase(f) else { continue }
      logs += 1
      let log = try Data(contentsOf: f, options: .mappedIfSafe)
      for home in Set(Self.spellings(paths.home.path)) {
        for path in Self.paths(under: home, in: log, except: expected.flatMap(Self.spellings)) {
          let parts = path.split(separator: "/")
          guard let first = parts.first else { continue }
          counts["~/" + parts.prefix(first == "Library" ? 3 : 2).joined(separator: "/"), default: 0] += 1
        }
      }
    }
    return (logs, counts.map { Leak(path: $0.key, count: $0.value) }.sorted { ($1.count, $0.path) < ($0.count, $1.path) })
  }

  /// Chromium's databases name a file like 000093.log, with page content such as chats in it.
  private func isDatabase(_ f: URL) -> Bool {
    f.deletingPathExtension().lastPathComponent.allSatisfy(\.isNumber)
      && FileManager.default.fileExists(atPath: f.deletingLastPathComponent().appendingPathComponent("CURRENT").path)
  }

  /// As is, and as in a file:// link.
  private static func spellings(_ path: String) -> [String] { [path, path.addingPercentEncoding(withAllowedCharacters: .urlPathAllowed) ?? path] }

  /// What follows "<home>/" wherever that's in the text.
  private static func paths(under home: String, in log: Data, except: [String]) -> [String] {
    let expected = except.map { Data($0.utf8) }
    let start = Data((home + "/").utf8), stops = Set("\"'`,;:()[]{}<>|*?\\".utf8), spaced = Data("Library/Application Support".utf8)
    func isEnd(_ byte: UInt8?) -> Bool { byte.map { $0 <= 0x20 || $0 == UInt8(ascii: "/") || stops.contains($0) } ?? true }
    var out: [String] = [], at = log.startIndex
    while let r = log.range(of: start, in: at..<log.endIndex) {
      // Compared before cutting at spaces, because these can have some.
      let here = log[r.lowerBound...]
      if expected.contains(where: { here.starts(with: $0) && isEnd(here.dropFirst($0.count).first) }) { at = r.upperBound; continue }
      // A space ends a path, except in the one folder name that always has one.
      var end = log[r.upperBound...].starts(with: spaced) ? r.upperBound + spaced.count : r.upperBound
      while end < log.endIndex, log[end] > 0x20, !stops.contains(log[end]) { end += 1 }
      let raw = String(decoding: log[r.upperBound..<end], as: UTF8.self)
      out.append(raw.removingPercentEncoding ?? raw)
      at = end
    }
    return out
  }

  /// A shell function that runs the app's terminal command with settings of the clone's own.
  public func shellFunction(_ r: CloneRecord, name: String? = nil) throws -> String {
    let template = try TemplateStore(userDirectory: paths.userTemplates).template(r.template)
    guard let cli = template.cli else { throw AppCloneError("AppClone doesn't know a terminal command for \(template.displayName)") }
    let name = name ?? r.slug
    let reserved: Set = ["if", "then", "else", "elif", "fi", "for", "foreach", "while", "until", "repeat", "do", "done", "case", "esac", "select",
      "function", "time", "coproc", "in", "end", "nocorrect", "noglob", "command", "builtin", "exec", "eval", cli.command]
    guard name.range(of: "^[A-Za-z_][A-Za-z0-9_-]*$", options: .regularExpression) != nil, !reserved.contains(name) else {
      throw AppCloneError("\"\(name)\" can't be used as a command name; choose one with --name")
    }
    let values = Placeholders(profile: r.profilePath, slug: r.slug, name: r.name, home: paths.home.path)
    let env = cli.env.sorted { $0.key < $1.key }.map { "\($0.key)=\(Profile.quoted(values.expand($0.value))) " }.joined()
    return "\(name)() { \(env)command \(cli.command) \"$@\"; }"
  }
}
