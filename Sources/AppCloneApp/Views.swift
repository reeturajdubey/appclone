import AppCloneCore
import SwiftUI
import UniformTypeIdentifiers

func appIcon(_ path: String) -> Image { Image(nsImage: NSWorkspace.shared.icon(forFile: path)) }

/// The main window: your clones.
struct ContentView: View {
  @ObservedObject var model: AppModel
  @State private var creating = false
  @State private var removing: AppModel.Clone?

  var body: some View {
    VStack(spacing: 0) {
      if let p = model.problem { Banner(text: p, symbol: "exclamationmark.triangle.fill") }
      if let l = model.login { LoginBanner(model: model, login: l) }
      if model.clones.isEmpty, model.problem == nil {
        VStack(spacing: 12) {
          Image(systemName: "square.on.square").font(.system(size: 44)).foregroundStyle(.secondary)
          Text("No clones yet").font(.title2)
          Text("A clone is a second copy of an app, with its own account and settings.").foregroundStyle(.secondary)
          Button("New Clone…") { creating = true }.buttonStyle(.borderedProminent).controlSize(.large)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
      } else {
        List(model.clones) { c in CloneRow(model: model, clone: c) { removing = c } }
      }
      if let b = model.busy {
        HStack(spacing: 8) { ProgressView().controlSize(.small); Text(b) }.padding(8).frame(maxWidth: .infinity).background(.bar)
      }
    }
    .frame(minWidth: 560, minHeight: 340)
    .toolbar {
      if model.stale.count > 1 {
        Button("Refresh All") { Task { await model.refresh(model.stale.map(\.id)) } }
          .disabled(model.busy != nil || !model.canRefreshAny).help(model.canRefreshAny ? "Running clones are left as they are" : "Quit the clones first")
      }
      Button { creating = true } label: { Label("New Clone", systemImage: "plus") }.help("New Clone").disabled(model.busy != nil)
    }
    .sheet(isPresented: $creating) { CreateView(model: model) }
    .sheet(item: $removing) { RemoveView(model: model, clone: $0) }
  }
}

struct Banner: View {
  let text, symbol: String
  var body: some View {
    Label(text, systemImage: symbol).frame(maxWidth: .infinity, alignment: .leading).padding(10).background(.orange.opacity(0.18)).textSelection(.enabled)
  }
}

struct LoginBanner: View {
  let model: AppModel
  let login: AppModel.Login
  var body: some View {
    HStack {
      VStack(alignment: .leading, spacing: 2) {
        Text("Sign in to \(login.name) now").font(.headline)
        Text("\(login.scheme):// links go to it, and not to the original app, until you click Done.").font(.callout).foregroundStyle(.secondary)
      }
      Spacer()
      Text(timerInterval: Date()...max(Date(), login.end), countsDown: true).monospacedDigit().foregroundStyle(.secondary)
      Button("Done") { model.endLogin() }.buttonStyle(.borderedProminent)
    }
    .padding(12).background(.blue.opacity(0.14))
  }
}

struct CloneRow: View {
  let model: AppModel
  let clone: AppModel.Clone
  let remove: () -> Void

  private var state: String {
    let s = clone.status
    if s.appMissing { return s.originalVersion == nil ? "The app and the original are missing" : "The app is missing; refresh to make it again" }
    guard let now = s.originalVersion else { return "The original app is missing" }
    if s.stale { return "Version \(clone.record.sourceVersion); the original is now \(now)" }
    return "Version \(clone.record.sourceVersion)" + (s.oldLauncher ? "; made by another version of AppClone" : "")
  }

  var body: some View {
    HStack(spacing: 12) {
      appIcon(clone.record.appPath).resizable().frame(width: 44, height: 44).accessibilityHidden(true)
      VStack(alignment: .leading, spacing: 2) {
        HStack(spacing: 6) {
          Text(clone.record.name).font(.headline)
          if clone.status.running { Text("Running").font(.caption).padding(.horizontal, 6).padding(.vertical, 1).background(.green.opacity(0.25), in: Capsule()) }
        }
        Text(state).font(.callout).foregroundStyle(clone.status.needsRefresh ? AnyShapeStyle(.orange) : AnyShapeStyle(.secondary))
      }
      Spacer()
      if clone.status.needsRefresh { RefreshButton(model: model, clone: clone) }
      if clone.usesLinks { Button("Sign In…") { Task { await model.beginLogin(clone.id) } }.disabled(model.login != nil) }
      Button("Open") { Task { await model.launch(clone.id) } }.disabled(clone.status.appMissing)
      Menu {
        Button("Show in Finder") { NSWorkspace.shared.activateFileViewerSelecting([URL(fileURLWithPath: clone.record.appPath)]) }.disabled(clone.status.appMissing)
        Divider()
        Button("Remove…", role: .destructive, action: remove)
      } label: { Label("More", systemImage: "ellipsis.circle").labelStyle(.iconOnly) }
        .menuStyle(.borderlessButton).menuIndicator(.hidden).fixedSize()
    }
    .padding(.vertical, 6)
    .disabled(model.busy != nil)
  }
}

struct RefreshButton: View {
  let model: AppModel
  let clone: AppModel.Clone
  var body: some View {
    Button("Refresh") { Task { await model.refresh([clone.id]) } }
      .disabled(clone.status.running)
      .help(clone.status.running ? "Quit \(clone.record.name) first" : "Bring it up to date. Its data and sign-in stay.")
  }
}

/// Choose an app, then name it and give it an icon.
struct CreateView: View {
  @ObservedObject var model: AppModel
  @State var draft: Draft?
  @State private var preview: NSImage?
  @State private var previewProblem: String?
  @Environment(\.dismiss) private var dismiss

  init(model: AppModel, draft: Draft? = nil) {
    self.model = model
    _draft = State(initialValue: draft)
  }

  var body: some View {
    VStack(alignment: .leading, spacing: 16) {
      if let d = Binding($draft) { form(d) } else { grid }
    }
    .padding(20).frame(width: 480)
    .disabled(model.busy != nil)
    .interactiveDismissDisabled(model.busy != nil)
  }

  // MARK: Choose an app

  @ViewBuilder private var grid: some View {
    Text("Which app do you want to clone?").font(.title2)
    LazyVGrid(columns: [GridItem(.adaptive(minimum: 130), spacing: 12)], spacing: 12) {
      ForEach(model.apps) { app in
        Tile(name: app.template.displayName, note: app.url == nil ? "Not installed" : nil, icon: app.url.map { appIcon($0.path) } ?? Image(systemName: "questionmark.app.dashed")) {
          start { try model.draft(for: app) }
        }
        .disabled(app.url == nil)
      }
      Tile(name: "Other app…", note: "Electron apps only", icon: Image(systemName: "folder"), action: chooseApp)
    }
    HStack { Spacer(); Button("Cancel", role: .cancel) { dismiss() }.keyboardShortcut(.cancelAction) }
  }

  private func start(_ make: () throws -> Draft) {
    do { draft = try make() } catch { model.show(error, title: "That app can't be used") }
  }

  private func chooseApp() {
    let p = NSOpenPanel()
    p.directoryURL = URL(fileURLWithPath: "/Applications")
    p.allowedContentTypes = [.applicationBundle]
    if p.runModal() == .OK, let url = p.url { start { try model.draft(forAppAt: url) } }
  }

  // MARK: Name and icon

  @ViewBuilder private func form(_ d: Binding<Draft>) -> some View {
    Text("New clone of \(d.wrappedValue.app)").font(.title2)
    HStack(alignment: .top, spacing: 20) {
      VStack(spacing: 8) {
        Group { if let preview { Image(nsImage: preview).resizable() } else { Color.clear } }.frame(width: 112, height: 112).accessibilityLabel("Icon preview")
        Button("Choose Picture…") { choosePicture(d) }
        if d.wrappedValue.picture != nil { Button("Use App's Icon") { d.wrappedValue.picture = nil } }
      }
      Form {
        TextField("Name:", text: d.name)
        TextField("Badge:", text: d.badge, prompt: Text("None"))
        LabeledContent("Colour:") { swatches(d) }.disabled(d.wrappedValue.icon.badge == nil)
        Toggle("Add to Dock", isOn: d.pin).disabled(model.manager.dock == nil).help("This restarts the Dock")
      }
    }
    if let previewProblem { Text(previewProblem).foregroundStyle(.red) }
    Text(model.reusesData(d.wrappedValue)
      ? "An earlier clone with this name left its data. This one will use it, including its sign-in. Choose another name to start empty."
      : "It starts empty: you sign in and set it up as if the app were new. The original app doesn't change.").font(.callout).foregroundStyle(.secondary)
    HStack {
      Button("Back") { draft = nil; preview = nil; previewProblem = nil }
      Spacer()
      if let b = model.busy { ProgressView().controlSize(.small); Text(b) }
      Button("Cancel", role: .cancel) { dismiss() }.keyboardShortcut(.cancelAction)
      Button("Create") { let now = d.wrappedValue; Task { if await model.create(now) { dismiss() } } }
        .keyboardShortcut(.defaultAction).disabled(d.wrappedValue.name.trimmingCharacters(in: .whitespaces).isEmpty)
    }
    .task(id: PreviewKey(d.wrappedValue)) { await updatePreview(d.wrappedValue) }
  }

  private func swatches(_ d: Binding<Draft>) -> some View {
    let now = d.wrappedValue.color ?? IconSpec.defaultColor(slug: d.wrappedValue.slug)
    return HStack(spacing: 5) {
      ForEach(Array(zip(IconSpec.palette, ["Red", "Blue", "Green", "Amber", "Purple", "Teal", "Pink", "Grey"])), id: \.0) { hex, name in
        Button { d.wrappedValue.color = hex } label: {
          Circle().fill(Color(hex: hex)).frame(width: 18, height: 18)
            .overlay { if hex == now { Image(systemName: "checkmark").font(.system(size: 9, weight: .bold)).foregroundStyle(.white) } }
        }
        .buttonStyle(.plain).accessibilityLabel(name).accessibilityAddTraits(hex == now ? .isSelected : [])
      }
    }
  }

  private func choosePicture(_ d: Binding<Draft>) {
    let p = NSOpenPanel()
    p.allowedContentTypes = [.image, .icns]
    if p.runModal() == .OK, let url = p.url { d.wrappedValue.picture = url }
  }

  private struct PreviewKey: Equatable {
    let badge, color: String?, picture: URL?, slug: String
    init(_ d: Draft) { badge = d.icon.badge; color = d.icon.color; picture = d.picture; slug = d.slug }
  }

  private func updatePreview(_ d: Draft) async {
    let m = model.manager, result = await Task.detached { Result { try m.iconPreview(app: d.source, icon: d.icon, slug: d.slug) } }.value
    guard !Task.isCancelled else { return }  // the user typed on
    switch result {
    case .success(let png): preview = NSImage(data: png); previewProblem = nil
    case .failure(let e): previewProblem = "\(e)"
    }
  }
}

struct Tile: View {
  let name: String
  let note: String?
  let icon: Image
  let action: () -> Void
  var body: some View {
    Button(action: action) {
      VStack(spacing: 6) {
        icon.resizable().scaledToFit().frame(width: 48, height: 48)
        Text(name).lineLimit(1)
        Text(note ?? " ").font(.caption).foregroundStyle(.secondary)
      }
      .frame(maxWidth: .infinity).padding(10).background(.quaternary.opacity(0.5), in: RoundedRectangle(cornerRadius: 10)).contentShape(Rectangle())
    }
    .buttonStyle(.plain)
  }
}

struct RemoveView: View {
  @ObservedObject var model: AppModel
  let clone: AppModel.Clone
  @State private var keepData = false
  @Environment(\.dismiss) private var dismiss

  var body: some View {
    let plan = Result { try model.removalPlan(clone.id, keepData: keepData) }, running = model.clones.first { $0.id == clone.id }?.status.running == true
    VStack(alignment: .leading, spacing: 12) {
      Text("Remove \(clone.record.name)?").font(.title2)
      Text(keepData ? "The app moves to the Trash. Its data stays, so creating it again with the same name picks up where it left off."
                    : "The app and its data move to the Trash, including its sign-in, settings and local history. The original app isn't affected.")
      Toggle("Keep its data", isOn: $keepData)
      switch plan {
      case .success(let items): VStack(alignment: .leading, spacing: 2) { ForEach(items, id: \.self) { Text(($0.path as NSString).abbreviatingWithTildeInPath).font(.caption).foregroundStyle(.secondary).textSelection(.enabled) } }
      case .failure(let e): Text("\(e)" as String).foregroundStyle(.red)
      }
      if let stray = model.manager.strayData(clone.record) { Text("This stays, and may hold data from the clone: \(stray.path)").font(.callout) }
      if running { Label("Quit \(clone.record.name) first.", systemImage: "exclamationmark.triangle.fill").foregroundStyle(.orange) }
      HStack {
        if let b = model.busy { ProgressView().controlSize(.small); Text(b) }
        Spacer()
        Button("Cancel", role: .cancel) { dismiss() }.keyboardShortcut(.cancelAction)
        Button("Move to Trash", role: .destructive) { Task { if await model.remove(clone.record, keepData: keepData) { dismiss() } } }
          .disabled(running || (try? plan.get()) == nil)
      }
    }
    .fixedSize(horizontal: false, vertical: true)
    .padding(20).frame(width: 480)
    .disabled(model.busy != nil)
  }
}

/// The menu-bar item.
struct MenuView: View {
  @ObservedObject var model: AppModel
  @Environment(\.openWindow) private var openWindow

  var body: some View {
    if model.login != nil { Button("Finish Signing In") { model.endLogin() }; Divider() }
    if model.problem != nil { Text("Something is wrong; see the AppClone window") }
    if model.stale.isEmpty { if model.problem == nil { Text("All clones are up to date") } } else {
      Text("Needs a refresh:")
      ForEach(model.stale) { c in
        Button(c.status.running ? "\(c.record.name) (quit it first)" : "Refresh \(c.record.name)") { Task { await model.refresh([c.id]) } }
          .disabled(c.status.running || model.busy != nil)
      }
    }
    Divider()
    ForEach(model.clones) { c in Button("Open \(c.record.name)") { Task { await model.launch(c.id) } }.disabled(c.status.appMissing || model.busy != nil) }
    Divider()
    Button("Show AppClone") { openWindow(id: "main"); NSApp.activate(ignoringOtherApps: true) }
    Button("Quit AppClone") { NSApp.terminate(nil) }
  }
}

extension Color {
  init(hex: String) {
    let v = Int(hex.dropFirst(), radix: 16) ?? 0
    self.init(red: Double(v >> 16) / 255, green: Double(v >> 8 & 255) / 255, blue: Double(v & 255) / 255)
  }
}
