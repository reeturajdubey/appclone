import AppKit
import CoreServices

enum LaunchServices {
  private static let tool =
    "/System/Library/Frameworks/CoreServices.framework/Frameworks/LaunchServices.framework/Support/lsregister"

  /// Also makes macOS drop the source app's cached icon.
  static func register(_ app: URL) { _ = try? Shell.run(tool, ["-f", app.path]) }
  static func unregister(_ app: URL) { _ = try? Shell.run(tool, ["-u", app.path]) }
  static func isRunning(bundleID: String) -> Bool { !NSRunningApplication.runningApplications(withBundleIdentifier: bundleID).isEmpty }
}

public enum URLSchemes {
  public static func defaultHandlerBundleID(for scheme: String) -> String? {
    LSCopyDefaultHandlerForURLScheme(scheme as CFString)?.takeRetainedValue() as String?
  }

  /// The replacement API is async and needs a running run loop, so this uses the old one.
  @discardableResult
  public static func setDefaultHandler(bundleID: String, for scheme: String) -> Bool {
    LSSetDefaultHandlerForURLScheme(scheme as CFString, bundleID as CFString) == noErr
  }
}
