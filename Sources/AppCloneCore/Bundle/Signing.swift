import Foundation

enum Entitlements {
  /// Entitlements that name the vendor's team stop an ad-hoc app from launching.
  static func forClone(_ vendor: [String: Any], strip: [String]) -> [String: Any] {
    var e = vendor.filter { !$0.key.hasPrefix("com.apple.developer.") && !strip.contains($0.key) }
    e["com.apple.security.cs.disable-library-validation"] = true
    return e
  }

  static func read(from app: URL) throws -> [String: Any] {
    let r = try Shell.run("/usr/bin/codesign", ["-d", "--entitlements", "-", "--xml", app.path])
    guard r.status == 0, !r.out.isEmpty else { return [:] }  // unsigned, or none
    return try PropertyListSerialization.propertyList(from: r.out, format: nil) as? [String: Any] ?? [:]
  }
}

enum Signing {
  static func signAdHoc(_ app: URL, entitlements: [String: Any]) throws {
    let file = FileManager.default.temporaryDirectory.appendingPathComponent("\(UUID().uuidString).plist")
    defer { try? FileManager.default.removeItem(at: file) }
    try InfoPlist.write(entitlements, to: file)
    try Shell.check("/usr/bin/codesign", ["--force", "--deep", "--sign", "-", "--entitlements", file.path, app.path])
  }

  /// What macOS ties keychain access to.
  static func codeHash(_ binary: URL) throws -> String? {
    let r = try Shell.run("/usr/bin/codesign", ["-d", "-vvv", binary.path])
    return r.err.split(separator: "\n").first { $0.hasPrefix("CDHash=") }.map { String($0.dropFirst(7)) }
  }

  /// nil if the signature is valid, otherwise codesign's complaint.
  static func problem(with app: URL) throws -> String? {
    let r = try Shell.run("/usr/bin/codesign", ["--verify", "--deep", "--strict", app.path])
    return r.status == 0 ? nil : r.err.trimmingCharacters(in: .whitespacesAndNewlines)
  }
}
