import Foundation

enum Shell {
  /// Runs a tool. stdout and stderr go to files, so large output can't fill a pipe and hang.
  static func run(_ tool: String, _ args: [String]) throws -> (status: Int32, out: Data, err: String) {
    let dir = FileManager.default.temporaryDirectory, id = UUID().uuidString
    let outURL = dir.appendingPathComponent("\(id).out"), errURL = dir.appendingPathComponent("\(id).err")
    defer { for u in [outURL, errURL] { try? FileManager.default.removeItem(at: u) } }
    for u in [outURL, errURL] { try Data().write(to: u) }
    let p = Process()
    p.executableURL = URL(fileURLWithPath: tool)
    p.arguments = args
    p.standardOutput = try FileHandle(forWritingTo: outURL)
    p.standardError = try FileHandle(forWritingTo: errURL)
    try p.run()
    p.waitUntilExit()
    return (p.terminationStatus, try Data(contentsOf: outURL), try String(contentsOf: errURL, encoding: .utf8))
  }

  static func check(_ tool: String, _ args: [String]) throws {
    let r = try run(tool, args)
    guard r.status == 0 else {
      throw AppCloneError("\((tool as NSString).lastPathComponent) failed (\(r.status)): \(r.err.trimmingCharacters(in: .whitespacesAndNewlines))")
    }
  }
}
