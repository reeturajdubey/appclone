import Foundation

/// What AppClone knows about one app.
public struct Template: Codable {
  public var id, displayName: String
  public var sourceBundleIds, searchPaths: [String]
  public var strategy: String
  public var args: [String]
  public var env: [String: String]
  /// Paths in the real home that are linked into the clone's home.
  public var homeLinks: [String]
  /// Shell startup files to run from the real home. See Profile.
  public var shellFiles: [String]
  /// "*" means all of the app's own.
  public var urlSchemes: [String]
  public var stripEntitlements: [String]
  /// Profile-relative JSON file -> values to set if they're missing.
  public var configSeed: [String: [String: String]]
  public var knownSharedPaths: [String]
  /// For an app whose keychain item has a fixed name, so all its clones share one.
  public var keychainItem: String?
  /// The app's terminal command, for `appclone shell`.
  public var cli: CLI?
  public var notes: String

  public struct CLI: Codable {
    public var command: String
    public var env: [String: String]
  }

  var usesShortLink: Bool { (args + env.values + (cli?.env.values.map { $0 } ?? []) + configSeed.values.flatMap(\.values)).contains { $0.contains("$SHORT") } }

  /// For apps AppClone doesn't know; the user has to say which one.
  public var isGeneric: Bool { sourceBundleIds.isEmpty && searchPaths.isEmpty }

  init(
    id: String, displayName: String, sourceBundleIds: [String], searchPaths: [String], strategy: String, args: [String] = [],
    env: [String: String] = [:], homeLinks: [String] = [], shellFiles: [String] = [], urlSchemes: [String] = [], stripEntitlements: [String] = [],
    configSeed: [String: [String: String]] = [:], knownSharedPaths: [String] = [], keychainItem: String? = nil, cli: CLI? = nil, notes: String = ""
  ) {
    self.id = id; self.displayName = displayName; self.sourceBundleIds = sourceBundleIds; self.searchPaths = searchPaths
    self.strategy = strategy; self.args = args; self.env = env; self.homeLinks = homeLinks; self.shellFiles = shellFiles; self.urlSchemes = urlSchemes
    self.stripEntitlements = stripEntitlements; self.configSeed = configSeed; self.knownSharedPaths = knownSharedPaths; self.keychainItem = keychainItem; self.cli = cli; self.notes = notes
  }

  public init(from decoder: Decoder) throws {
    let c = try decoder.container(keyedBy: CodingKeys.self)
    func optional<T: Decodable>(_ key: CodingKeys, _ fallback: T) throws -> T { try c.decodeIfPresent(T.self, forKey: key) ?? fallback }
    self.init(
      id: try c.decode(String.self, forKey: .id), displayName: try c.decode(String.self, forKey: .displayName),
      sourceBundleIds: try optional(.sourceBundleIds, []), searchPaths: try optional(.searchPaths, []),
      strategy: try c.decode(String.self, forKey: .strategy), args: try optional(.args, []), env: try optional(.env, [:]),
      homeLinks: try optional(.homeLinks, []), shellFiles: try optional(.shellFiles, []), urlSchemes: try optional(.urlSchemes, []),
      stripEntitlements: try optional(.stripEntitlements, []), configSeed: try optional(.configSeed, [:]),
      knownSharedPaths: try optional(.knownSharedPaths, []), keychainItem: try c.decodeIfPresent(String.self, forKey: .keychainItem), cli: try c.decodeIfPresent(CLI.self, forKey: .cli), notes: try optional(.notes, ""))
  }
}

public struct TemplateStore {
  let userDirectory: URL?
  public init(userDirectory: URL?) { self.userDirectory = userDirectory }

  /// Bundled templates, with the user's own replacing any that share an ID.
  public func all() throws -> [Template] {
    var byID: [String: Template] = [:]
    for data in [PackageResources.chatgpt_json, PackageResources.claude_json, PackageResources.cursor_json, PackageResources.generic_electron_json, PackageResources.vscode_json] {
      let t = try JSONDecoder().decode(Template.self, from: Data(data))
      byID[t.id] = t
    }
    let files = userDirectory.flatMap { try? FileManager.default.contentsOfDirectory(at: $0, includingPropertiesForKeys: nil) } ?? []
    for f in files where f.pathExtension == "json" {
      do {
        let t = try JSONDecoder().decode(Template.self, from: Data(contentsOf: f))
        byID[t.id] = t
      } catch { throw AppCloneError("template \(f.lastPathComponent) can't be read: \(error)") }
    }
    return byID.values.sorted { $0.id < $1.id }
  }

  public func template(_ id: String) throws -> Template {
    let known = try all()
    guard let t = known.first(where: { $0.id == id }) else {
      throw AppCloneError("no template \"\(id)\" (available: \(known.map(\.id).joined(separator: ", ")))")
    }
    return t
  }
}

/// $PROFILE, $SLUG, $NAME, ~ for the real home, and $SHORT: a link to the profile with a
/// short path, for apps that keep sockets in their data folder. macOS allows those 103 characters.
public struct Placeholders {
  let profile, slug, name, home: String
  public init(profile: String, slug: String, name: String, home: String) {
    self.profile = profile; self.slug = slug; self.name = name; self.home = home
  }
  public func expand(_ s: String) -> String {
    let tilde = s == "~" || s.hasPrefix("~/") ? home + s.dropFirst() : s
    return tilde.replacingOccurrences(of: "$PROFILE", with: profile).replacingOccurrences(of: "$SHORT", with: "\(home)/.appclone/\(slug)")
      .replacingOccurrences(of: "$SLUG", with: slug).replacingOccurrences(of: "$NAME", with: name)
  }
}
