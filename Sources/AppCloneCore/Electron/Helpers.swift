import Foundation

enum Helpers {
  /// Electron starts "<CFBundleName> Helper*.app" and aborts if it isn't there, so
  /// the helpers have to be renamed whenever the app is.
  static func rename(in app: URL, from old: String, to new: String, bundleID: String) throws {
    let fm = FileManager.default, dir = app.appendingPathComponent("Contents/Frameworks")
    for item in try fm.contentsOfDirectory(at: dir, includingPropertiesForKeys: nil)
    where item.pathExtension == "app" && item.lastPathComponent.hasPrefix("\(old) Helper") {
      let oldName = item.deletingPathExtension().lastPathComponent
      let newName = new + oldName.dropFirst(old.count)
      let macOS = item.appendingPathComponent("Contents/MacOS"), info = InfoPlist.url(in: item)
      try fm.moveItem(at: macOS.appendingPathComponent(oldName), to: macOS.appendingPathComponent(newName))
      var p = try InfoPlist.read(info)
      for key in ["CFBundleExecutable", "CFBundleName", "CFBundleDisplayName"] { p[key] = newName }  // may be missing
      p["CFBundleIdentifier"] = "\(bundleID).helper"
      try InfoPlist.write(p, to: info)
      try fm.moveItem(at: item, to: dir.appendingPathComponent("\(newName).app"))
    }
  }
}
