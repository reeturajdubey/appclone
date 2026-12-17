import Foundation

public struct AppCloneError: Error, CustomStringConvertible {
  public let description: String
  public init(_ message: String) { description = message }
}

/// Every folder AppClone touches. Injectable so tests never use the real home.
public struct Paths {
  public let home, support, applications: URL

  public init(home: URL, support: URL, applications: URL) {
    self.home = home
    self.support = support
    self.applications = applications
  }

  /// APPCLONE_HOME points everything at another home folder; the CLI tests use it.
  public static var standard: Paths {
    let home = ProcessInfo.processInfo.environment["APPCLONE_HOME"].map { URL(fileURLWithPath: $0) } ?? FileManager.default.homeDirectoryForCurrentUser
    return Paths(
      home: home, support: home.appendingPathComponent("Library/Application Support/AppClone"),
      applications: home.appendingPathComponent("Applications"))
  }

  public func profile(_ slug: String) -> URL { support.appendingPathComponent("profiles/\(slug)") }
  func shortLink(_ slug: String) -> URL { home.appendingPathComponent(".appclone/\(slug)") }
  /// The clone's own copy of a picture chosen with --icon.
  func icon(_ slug: String) -> URL { support.appendingPathComponent("icons/\(slug).png") }
  var loginLock: URL { support.appendingPathComponent("login.lock") }
  var lockFile: URL { support.appendingPathComponent("lock") }
  public var registryFile: URL { support.appendingPathComponent("registry.json") }
  public var userTemplates: URL { support.appendingPathComponent("templates") }
}

public enum Naming {
  /// "Claude KD" -> "claude-kd". ASCII only, because it ends up in bundle IDs and paths.
  public static func slug(from name: String) throws -> String {
    let ascii = name.folding(options: [.diacriticInsensitive, .caseInsensitive], locale: Locale(identifier: "en_US_POSIX"))
    let words = ascii.lowercased().split { !($0.isASCII && ($0.isLetter || $0.isNumber)) }
    guard !words.isEmpty else { throw AppCloneError("\"\(name)\" needs at least one letter from a to z or a digit") }
    return words.joined(separator: "-")
  }

  public static func validate(slug: String) throws {
    guard slug.range(of: "^[a-z0-9]+(-[a-z0-9]+)*$", options: .regularExpression) != nil else {
      throw AppCloneError("invalid slug \"\(slug)\": use lowercase letters, digits and single dashes")
    }
  }

  /// The name as used for files: the app, its helpers, and the product name (which
  /// also names the keychain item). Only CFBundleDisplayName keeps the raw name.
  public static func internalName(for name: String) throws -> String {
    let safe = name.map { "/:".contains($0) ? "-" : String($0) }.joined()
    let visible = safe.trimmingCharacters(in: .whitespacesAndNewlines).drop { $0 == "." }
    guard !visible.isEmpty else { throw AppCloneError("\"\(name)\" can't be used as an app name") }
    return String(visible)
  }

  public static func bundleFileName(for name: String) throws -> String { try internalName(for: name) + ".app" }

  /// Up to three characters from what the name adds to the app's own: "Claude KD" -> "KD".
  public static func defaultBadge(for name: String, app: String) -> String {
    let suffix = name.hasPrefix(app) ? name.dropFirst(app.count).filter { $0.isLetter || $0.isNumber } : ""
    return String((suffix.isEmpty ? name : suffix).prefix(3)).uppercased()
  }

  public static func bundleID(source: String, slug: String) -> String { "\(source).appclone.\(slug)" }
}
