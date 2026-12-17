import CryptoKit
import Foundation

@testable import AppCloneCore

struct TempDir {
  let url: URL
  /// LaunchServices never picks apps in the system temp folder as link handlers,
  /// so tests that need one build it under the (git-ignored) build folder.
  init(inBuildFolder: Bool = false) throws {
    let base = inBuildFolder ? builtProduct("FixtureApp").deletingLastPathComponent() : URL(fileURLWithPath: NSTemporaryDirectory())
    url = base.resolvingSymlinksInPath()
      .appendingPathComponent("appclone-tests-\(UUID().uuidString)")
    try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
  }
  func remove() { try? FileManager.default.removeItem(at: url) }
}

func sha256(_ d: Data) -> String { SHA256.hash(data: d).map { String(format: "%02x", $0) }.joined() }

func write(_ text: String, to url: URL) throws {
  try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
  try Data(text.utf8).write(to: url)
}

func plist(_ url: URL) throws -> [String: Any] {
  try PropertyListSerialization.propertyList(from: Data(contentsOf: url), format: nil) as! [String: Any]
}

func writePlist(_ d: [String: Any], to url: URL) throws {
  try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
  try PropertyListSerialization.data(fromPropertyList: d, format: .xml, options: 0).write(to: url)
}

/// Builds a minimal asar holding package.json plus one more file.
/// Returns the archive and the hash of its header, as Electron computes it.
func makeAsar(packageJSON: String, other: String = "main") -> (data: Data, headerHash: String) {
  let pkg = Data(packageJSON.utf8), js = Data(other.utf8)
  func entry(_ d: Data, _ offset: Int) -> [String: Any] {
    ["size": d.count, "offset": "\(offset)",
     "integrity": ["algorithm": "SHA256", "hash": sha256(d), "blockSize": 4_194_304, "blocks": [sha256(d)]] as [String: Any]]
  }
  let files: [String: Any] = ["files": ["main.js": entry(js, 0), "package.json": entry(pkg, js.count)]]
  let json = try! JSONSerialization.data(withJSONObject: files)
  let padded = (json.count + 3) / 4 * 4
  var d = Data()
  for v in [4, padded + 8, padded + 4, json.count] { withUnsafeBytes(of: UInt32(v).littleEndian) { d.append(contentsOf: $0) } }
  d.append(json)
  d.append(Data(count: padded - json.count))
  d.append(js)
  d.append(pkg)
  return (d, sha256(json))
}

/// Reads a file back out of an asar and checks its recorded hash on the way.
func readAsar(_ data: Data, _ name: String) throws -> (content: Data, hashOK: Bool, headerHash: String) {
  func u32(_ at: Int) -> Int { Int(data[at]) | Int(data[at + 1]) << 8 | Int(data[at + 2]) << 16 | Int(data[at + 3]) << 24 }
  let header = data.subdata(in: 16..<16 + u32(12))
  let root = try JSONSerialization.jsonObject(with: header) as! [String: Any]
  let e = (root["files"] as! [String: Any])[name] as! [String: Any]
  let start = 8 + u32(4) + Int(e["offset"] as! String)!
  let content = data.subdata(in: start..<start + (e["size"] as! Int))
  let integ = e["integrity"] as! [String: Any]
  let ok = integ["hash"] as? String == sha256(content) && (integ["blocks"] as? [String])?.first == sha256(content)
  return (content, ok, sha256(header))
}

func builtProduct(_ name: String) -> URL {
  // The test bundle sits next to the other built products.
  var dir = Bundle(for: Token.self).bundleURL.deletingLastPathComponent()
  while !FileManager.default.fileExists(atPath: dir.appendingPathComponent(name).path), dir.path != "/" { dir.deleteLastPathComponent() }
  return dir.appendingPathComponent(name)
}
private final class Token {}

/// A fake vendor app shaped like an Electron one.
@discardableResult
func makeFixtureApp(at app: URL, id: String = "test.vendor.fixture", name: String = "Fixture", scheme: String = "appclone-fixture") throws -> URL {
  let fm = FileManager.default, c = app.appendingPathComponent("Contents")
  for d in ["MacOS", "Resources", "Frameworks/Electron Framework.framework/Versions/A"] {
    try fm.createDirectory(at: c.appendingPathComponent(d), withIntermediateDirectories: true)
  }
  try fm.copyItem(at: builtProduct("FixtureApp"), to: c.appendingPathComponent("MacOS/\(name)"))
  for suffix in ["", " (Renderer)"] {
    let h = c.appendingPathComponent("Frameworks/\(name) Helper\(suffix).app/Contents")
    try fm.createDirectory(at: h.appendingPathComponent("MacOS"), withIntermediateDirectories: true)
    try fm.copyItem(at: builtProduct("FixtureApp"), to: h.appendingPathComponent("MacOS/\(name) Helper\(suffix)"))
    // No CFBundleExecutable, like Cursor's helpers.
    try writePlist(["CFBundleIdentifier": "\(id).helper", "CFBundleName": "Electron Helper\(suffix)", "CFBundlePackageType": "APPL"], to: h.appendingPathComponent("Info.plist"))
  }
  let fw = c.appendingPathComponent("Frameworks/Electron Framework.framework")
  try fm.copyItem(at: builtProduct("FixtureApp"), to: fw.appendingPathComponent("Versions/A/Electron Framework"))
  try fm.createSymbolicLink(atPath: fw.appendingPathComponent("Versions/Current").path, withDestinationPath: "A")
  try fm.createSymbolicLink(atPath: fw.appendingPathComponent("Electron Framework").path, withDestinationPath: "Versions/Current/Electron Framework")
  try writePlist(["CFBundleIdentifier": "\(id).framework", "CFBundleExecutable": "Electron Framework", "CFBundlePackageType": "FMWK"],
                 to: fw.appendingPathComponent("Versions/A/Resources/Info.plist"))
  try fm.createSymbolicLink(atPath: fw.appendingPathComponent("Resources").path, withDestinationPath: "Versions/Current/Resources")
  try fm.copyItem(at: URL(fileURLWithPath: "/System/Library/CoreServices/CoreTypes.bundle/Contents/Resources/GenericApplicationIcon.icns"), to: c.appendingPathComponent("Resources/app.icns"))
  let asar = makeAsar(packageJSON: "{\n  \"name\": \"fixture\",\n  \"productName\": \"\(name)\",\n                    \"main\": \"main.js\",\n  \"description\": \"padding padding padding padding\"\n}\n")
  try asar.data.write(to: c.appendingPathComponent("Resources/app.asar"))
  try writePlist([
    "CFBundleIdentifier": id, "CFBundleName": name, "CFBundleDisplayName": name, "CFBundleExecutable": name,
    "CFBundlePackageType": "APPL", "CFBundleShortVersionString": "1.2.3", "CFBundleIconName": "Old", "CFBundleIconFile": "app",
    "SUFeedURL": "https://example.invalid/feed",
    "CFBundleURLTypes": [["CFBundleURLName": name, "CFBundleURLSchemes": [scheme]]],
    "ElectronAsarIntegrity": ["Resources/app.asar": ["algorithm": "SHA256", "hash": asar.headerHash]],
  ], to: c.appendingPathComponent("Info.plist"))
  return app
}

func fixtureTemplate(_ source: URL, scheme: String = "appclone-fixture") -> Template {
  Template(
    id: "fixture", displayName: "Fixture", sourceBundleIds: [], searchPaths: [source.path], strategy: "electron-userdata",
    args: ["--user-data-dir=$PROFILE/userData"], env: ["HOME": "$PROFILE/home"], homeLinks: [".gitconfig", ".missing"], shellFiles: [".zshrc", ".zprofile"],
    urlSchemes: [scheme], stripEntitlements: ["keychain-access-groups"],
    configSeed: ["userData/config.json": ["files": "~/Files-$SLUG"]])
}

func paths(in t: TempDir) throws -> Paths {
  let home = t.url.appendingPathComponent("realhome")
  try write("[user]\n", to: home.appendingPathComponent(".gitconfig"))
  return Paths(home: home, support: home.appendingPathComponent("Library/Application Support/AppClone"), applications: home.appendingPathComponent("Applications"))
}

func sha256Bytes(_ s: String) -> [UInt8] { Array(SHA256.hash(data: Data(s.utf8))) }

extension CloneManager {
  func create(template: Template, name: String, slug: String?, badge: String?, source: URL? = nil) throws -> CloneRecord {
    try create(template: template, name: name, slug: slug, icon: IconSpec(badge: badge), source: source)
  }
}
