import CryptoKit
import Foundation

/// Gives a clone its own product name. Electron names its keychain key
/// "<product name> Safe Storage", so a clone that keeps the vendor's name asks for
/// the original's key and hangs until the prompt is answered.
///
/// The user agent has to keep the original's name, though: apps look for themselves
/// there. Claude's interface, for one, leaves no room for the window buttons without
/// it. So a small startup script puts that back before the app's own code runs.
enum ProductName {

  static func set(_ name: String, in app: URL) throws {
    let res = app.appendingPathComponent("Contents/Resources"), fm = FileManager.default
    let unpacked = res.appendingPathComponent("app/package.json"), asar = res.appendingPathComponent("app.asar")
    if fm.fileExists(atPath: unpacked.path) {
      let (json, boot) = try renamed(Data(contentsOf: unpacked), to: name, folder: "app")
      try json.write(to: unpacked)
      try boot.script.write(to: res.appendingPathComponent(boot.file))
    } else if fm.fileExists(atPath: asar.path) {
      try patch(asar, name: name, app: app)
    } else {
      throw AppCloneError("\(app.lastPathComponent) has no Resources/app or app.asar, so it doesn't look like an Electron app")
    }
  }

  private static func renamed(_ json: Data, to name: String, folder: String) throws -> (package: Data, boot: (file: String, script: Data)) {
    guard var pkg = try JSONSerialization.jsonObject(with: json) as? [String: Any] else { throw AppCloneError("package.json is not an object") }
    let key = pkg["productName"] == nil ? "name" : "productName"  // Electron prefers productName
    guard let oldName = pkg[key] as? String else { throw AppCloneError("package.json has no name") }
    guard oldName.caseInsensitiveCompare(name) != .orderedSame else {
      throw AppCloneError("\"\(name)\" is the original app's own name, so the two would share a keychain key; choose another")
    }
    let main = pkg["main"] as? String ?? "index.js"
    // `require` can't load every module, and an `import` from a CommonJS script would
    // finish after the app is ready, which is too late for parts of the app's setup.
    let isModule = main.hasSuffix(".mjs") || (pkg["type"] as? String == "module" && !main.hasSuffix(".cjs"))
    let file = isModule ? "appclone-boot.mjs" : "appclone-boot.cjs"
    pkg[key] = name
    pkg["main"] = "../\(file)"  // Electron resolves this against the app folder, or app.asar
    return (try JSONSerialization.data(withJSONObject: pkg, options: [.withoutEscapingSlashes]), (file, try bootScript(oldName: oldName, newName: name, main: "./\(folder)/\(main)", isModule: isModule)))
  }

  private static func bootScript(oldName: String, newName: String, main: String, isModule: Bool) throws -> Data {
    // Electron drops the spaces from the name in the user agent.
    func token(_ name: String) -> String { " " + name.replacingOccurrences(of: " ", with: "") + "/" }
    let encoder = JSONEncoder()
    encoder.outputFormatting = .withoutEscapingSlashes
    let path = isModule ? main.addingPercentEncoding(withAllowedCharacters: .urlPathAllowed) ?? main : main  // import takes a URL
    let values = try [token(newName), token(oldName), path].map { String(decoding: try encoder.encode($0), as: UTF8.self) }
    return Data("""
      // Made by AppClone. Gives the user agent its original name back, then starts the app.
      \(isModule ? #"import { app } from "electron";"# : #"const { app } = require("electron");"#)
      app.userAgentFallback = app.userAgentFallback.replace(\(values[0]), () => \(values[1]));
      \(isModule ? "await import" : "require")(\(values[2]));

      """.utf8)
  }

  /// Rewrites package.json inside the archive at its original size, so no offsets
  /// move. Then updates everything Electron's integrity check compares:
  /// the file hashes in the header, the header hash in Info.plist, and the digest of
  /// that Info.plist table embedded in the framework.
  private static func patch(_ asar: URL, name: String, app: URL) throws {
    let file = try FileHandle(forUpdating: asar)
    defer { try? file.close() }
    func read(_ at: Int, _ count: Int) throws -> Data {
      try file.seek(toOffset: UInt64(at))
      guard let d = try file.read(upToCount: count), d.count == count else { throw AppCloneError("app.asar is truncated") }
      return d
    }
    let prefix = try read(0, 16).withUnsafeBytes { p in (0..<4).map { Int(UInt32(littleEndian: p.loadUnaligned(fromByteOffset: $0 * 4, as: UInt32.self))) } }
    let header = try read(16, prefix[3])
    guard let root = try JSONSerialization.jsonObject(with: header) as? [String: Any],
      let entry = (root["files"] as? [String: Any])?["package.json"] as? [String: Any],
      let size = entry["size"] as? Int, let offset = (entry["offset"] as? String).flatMap(Int.init)
    else { throw AppCloneError("app.asar has no readable package.json") }
    let start = 8 + prefix[1] + offset
    let old = try read(start, size)
    var (new, boot) = try renamed(old, to: name, folder: "app.asar")
    guard new.count <= old.count else { throw AppCloneError("the name is too long for this app; use one that's at least \(new.count - old.count) bytes shorter") }
    new.append(Data(repeating: UInt8(ascii: " "), count: old.count - new.count))

    var newHeader = header
    if let integrity = entry["integrity"] as? [String: Any] {
      guard let hash = integrity["hash"] as? String, let blocks = integrity["blocks"] as? [String],
        let blockSize = integrity["blockSize"] as? Int, blockSize > 0, hash == hex(old)
      else { throw AppCloneError("app.asar uses an integrity format AppClone doesn't know") }
      var swaps = [hash: hex(new)]
      for (i, b) in blocks.enumerated() { swaps[b] = hex(new.dropFirst(i * blockSize).prefix(blockSize)) }
      var text = String(decoding: header, as: UTF8.self)
      for (a, b) in swaps { text = text.replacingOccurrences(of: a, with: b) }
      newHeader = Data(text.utf8)
      guard newHeader.count == header.count else { throw AppCloneError("app.asar header changed size") }
    }

    let infoURL = InfoPlist.url(in: app)
    var info = try InfoPlist.read(infoURL)
    var table = info["ElectronAsarIntegrity"] as? [String: [String: String]] ?? [:]
    let keys = table.filter { $0.key.hasSuffix("Resources/app.asar") }.map(\.key)
    for k in keys {
      guard table[k]?["hash"] == hex(header) else { throw AppCloneError("app.asar doesn't match the hash in Info.plist") }
      table[k]?["hash"] = hex(newHeader)
    }

    try boot.script.write(to: app.appendingPathComponent("Contents/Resources/\(boot.file)"))
    try file.seek(toOffset: UInt64(start)); try file.write(contentsOf: new)
    try file.seek(toOffset: 16); try file.write(contentsOf: newHeader)
    guard !keys.isEmpty else { return }
    info["ElectronAsarIntegrity"] = table
    try InfoPlist.write(info, to: infoURL)
    try updateEmbeddedDigest(in: app, table: table)
  }

  private static func updateEmbeddedDigest(in app: URL, table: [String: [String: String]]) throws {
    let text = table.keys.sorted().map { $0 + (table[$0]?["algorithm"] ?? "") + (table[$0]?["hash"] ?? "") }.joined()
    let digest = Data(SHA256.hash(data: Data(text.utf8)))
    let sentinel = Data("AGbevlPCksUGKNL8TSn7wGmJEuJsXb2A".utf8)
    let dir = app.appendingPathComponent("Contents/Frameworks")
    for fw in try FileManager.default.contentsOfDirectory(at: dir, includingPropertiesForKeys: nil) where fw.lastPathComponent.hasSuffix(" Framework.framework") {
      let binary = fw.appendingPathComponent("Versions/Current/\(fw.deletingPathExtension().lastPathComponent)").resolvingSymlinksInPath()
      let data = try Data(contentsOf: binary, options: .alwaysMapped)
      var at = data.startIndex, slots: [Int] = []
      while let r = data.range(of: sentinel, in: at..<data.endIndex) {
        // Then: used flag, version, 32-byte digest. One per CPU slice.
        if r.upperBound + 34 <= data.endIndex, data[r.upperBound] == 1 {
          guard data[r.upperBound + 1] == 1 else { throw AppCloneError("Electron uses an integrity digest version AppClone doesn't know") }
          slots.append(r.upperBound + 2)
        }
        at = r.upperBound
      }
      guard !slots.isEmpty else { continue }
      let out = try FileHandle(forUpdating: binary)
      defer { try? out.close() }
      for s in slots { try out.seek(toOffset: UInt64(s)); try out.write(contentsOf: digest) }
    }
  }

  private static func hex(_ d: some DataProtocol) -> String { SHA256.hash(data: d).map { String(format: "%02x", $0) }.joined() }
}
