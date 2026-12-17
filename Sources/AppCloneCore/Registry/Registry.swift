import Foundation

public struct CloneRecord: Codable {
  public var slug, name, template, bundleID: String
  public var appPath, profilePath, sourcePath, sourceVersion: String
  public var createdAt: Date
  // Optional, so registries written by Phase 1 still load.
  public var badge, badgeColor: String?
  public var hasPicture: Bool?
  /// The name inside the app. It names the keychain key, so it stays when the clone is renamed.
  public var productName: String?
}

public struct Registry {
  let file: URL
  public init(file: URL) { self.file = file }

  public func all() throws -> [CloneRecord] {
    guard FileManager.default.fileExists(atPath: file.path) else { return [] }
    let decoder = JSONDecoder()
    decoder.dateDecodingStrategy = .iso8601
    do { return try decoder.decode([CloneRecord].self, from: Data(contentsOf: file)).sorted { $0.slug < $1.slug } } catch {
      throw AppCloneError("the registry at \(file.path) can't be read; fix or move it, then try again: \(error)")
    }
  }

  public func record(_ slug: String) throws -> CloneRecord {
    guard let r = try all().first(where: { $0.slug == slug }) else { throw AppCloneError("there's no clone named \"\(slug)\"") }
    return r
  }

  func add(_ r: CloneRecord) throws {
    var records = try all()
    guard !records.contains(where: { $0.slug == r.slug }) else { throw AppCloneError("a clone named \"\(r.slug)\" already exists") }
    records.append(r)
    try save(records)
  }

  func replace(_ r: CloneRecord) throws {
    _ = try record(r.slug)  // throws if it's gone
    try save(try all().map { $0.slug == r.slug ? r : $0 })
  }

  func remove(_ slug: String) throws { try save(try all().filter { $0.slug != slug }) }

  private func save(_ records: [CloneRecord]) throws {
    let encoder = JSONEncoder()
    encoder.dateEncodingStrategy = .iso8601
    encoder.outputFormatting = [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
    try FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
    try encoder.encode(records.sorted { $0.slug < $1.slug }).write(to: file, options: .atomic)
  }
}
