import Foundation

/// Switches that vendors set inside Electron's binary.
enum Fuses {
  private static let marker = Data("dL7pKGdnNz796PbbjQWNKmHXBZaB9tsX".utf8)

  /// Whether ELECTRON_RUN_AS_NODE works. It does in versions too old to have the switch.
  static func runsAsNode(_ app: URL) throws -> Bool {
    let fm = FileManager.default, dir = app.appendingPathComponent("Contents/Frameworks")
    for name in try fm.contentsOfDirectory(atPath: dir.path) where name.hasSuffix(".framework") {
      let binary = dir.appendingPathComponent("\(name)/\(name.dropLast(".framework".count))").resolvingSymlinksInPath()
      guard fm.fileExists(atPath: binary.path) else { continue }
      let data = try Data(contentsOf: binary, options: .alwaysMapped)
      // After the marker: a version, the number of switches, then one character for each.
      if let at = data.range(of: marker)?.upperBound, at + 2 < data.endIndex { return data[at + 2] == UInt8(ascii: "1") }
    }
    return true
  }
}
