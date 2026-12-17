import AppCloneCore
import SwiftUI

@main struct AppCloneApp: App {
  @NSApplicationDelegateAdaptor(Delegate.self) private var delegate
  @StateObject private var model: AppModel
  @AppStorage("showInMenuBar") private var showInMenuBar = true

  init() {
    do {
      let m = AppModel(manager: try .standard(), present: Self.alert)
      _model = StateObject(wrappedValue: m)
      Delegate.model = m
    } catch { fatalError("\(error)") }
  }

  var body: some Scene {
    Window("AppClone", id: "main") { ContentView(model: model) }
      .defaultSize(width: 640, height: 420)
      .commands { CommandGroup(after: .toolbar) { Toggle("Show in Menu Bar", isOn: $showInMenuBar) } }
    MenuBarExtra(isInserted: $showInMenuBar) { MenuView(model: model) } label: {
      Image(systemName: model.stale.isEmpty ? "square.on.square" : "arrow.triangle.2.circlepath").accessibilityLabel("AppClone")
    }
  }

  /// An alert of its own, because the main window may be closed. Shown from the run loop, so
  /// that the app's other work carries on meanwhile.
  static var alertsOpen = 0
  static func alert(_ m: AppModel.Message) {
    alertsOpen += 1
    RunLoop.main.perform(inModes: [.common]) {  // also while the app waits to quit
      MainActor.assumeIsolated {
        let a = NSAlert()
        a.messageText = m.title
        a.informativeText = m.text
        NSApp.activate(ignoringOtherApps: true)
        a.runModal()
        alertsOpen -= 1
      }
    }
  }
}

@MainActor final class Delegate: NSObject, NSApplicationDelegate {
  static var model: AppModel?
  private var timer: Timer?

  func applicationDidFinishLaunching(_: Notification) {
    let center = NSWorkspace.shared.notificationCenter
    for name in [NSWorkspace.didLaunchApplicationNotification, NSWorkspace.didTerminateApplicationNotification] {
      center.addObserver(self, selector: #selector(reload), name: name, object: nil)
    }
    // Apps get updated, and the command-line tool makes changes too.
    timer = .scheduledTimer(timeInterval: 60, target: self, selector: #selector(reload), userInfo: nil, repeats: true)
  }

  func applicationDidBecomeActive(_: Notification) { reload() }

  @objc private func reload() { if Self.model?.busy == nil { Self.model?.reload() } }

  func applicationShouldTerminateAfterLastWindowClosed(_: NSApplication) -> Bool {
    UserDefaults.standard.object(forKey: "showInMenuBar") as? Bool == false
  }

  /// Never stop halfway through making or removing a clone, and show how it went.
  func applicationShouldTerminate(_: NSApplication) -> NSApplication.TerminateReply {
    guard let model = Self.model, model.busy != nil || AppCloneApp.alertsOpen > 0 else { return .terminateNow }
    Task {
      while model.busy != nil || AppCloneApp.alertsOpen > 0 { try? await Task.sleep(nanoseconds: 100_000_000) }
      NSApp.reply(toApplicationShouldTerminate: true)
    }
    return .terminateLater
  }

  func applicationWillTerminate(_: Notification) { Self.model?.endLogin() }
}
