import Foundation

enum InfoPlist {
  static func url(in app: URL) -> URL { app.appendingPathComponent("Contents/Info.plist") }

  static func read(_ file: URL) throws -> [String: Any] {
    guard let d = try PropertyListSerialization.propertyList(from: Data(contentsOf: file), format: nil) as? [String: Any] else {
      throw AppCloneError("\(file.path) is not a property list dictionary")
    }
    return d
  }

  static func write(_ plist: [String: Any], to file: URL) throws {
    try PropertyListSerialization.data(fromPropertyList: plist, format: .xml, options: 0).write(to: file)
  }

  static func rewrite(_ old: [String: Any], name: String, internalName: String, bundleID: String, iconFile: String?, metadata: [String: String]) -> [String: Any] {
    var p = old
    p["CFBundleIdentifier"] = bundleID
    p["CFBundleName"] = internalName
    p["CFBundleDisplayName"] = name
    if let iconFile {
      p["CFBundleIconFile"] = iconFile
      p["CFBundleIconName"] = nil  // would win over CFBundleIconFile
    }
    p["SUFeedURL"] = nil
    p["SUEnableAutomaticChecks"] = false
    p["AppCloneMetadata"] = metadata
    return p
  }
}
