import FinderSync
import SwiftUI

struct MenuSettings: View {
  @State private var prefs = Preferences.saved
  @State private var error = ""
  var body: some View {
    TabView {
      finder.tabItem { Label("Finder", systemImage: "menucard") }
      TrustedFolders().tabItem { Label("Доверенные папки", systemImage: "checkmark.shield") }
    }.padding(12).frame(width: 550, height: 650)
  }
  private var finder: some View {
    VStack(alignment: .leading, spacing: 12) {
      Text("Контекстное меню Finder").font(.title2.bold())
      Text(
        "Отметьте команды для первого уровня меню Finder Sync. Остальные останутся в LehandGit."
      ).foregroundStyle(.secondary)
      List {
        ForEach([true, false], id: \.self) { general in
          Section(general ? "Папки" : "Репозитории") {
            ForEach(Action.allCases.filter { $0.general == general }) { action in
              Toggle(
                isOn: Binding(
                  get: { prefs.pinned.contains(action.id) },
                  set: { value in
                    if value {
                      prefs.pinned.insert(action.id)
                    } else {
                      prefs.pinned.remove(action.id)
                    }
                    save()
                  })
              ) {
                HStack {
                  if let image = icon(action.info.1) { Image(nsImage: image) }
                  Text(action.info.0)
                }
              }.toggleStyle(.checkbox)
            }
          }
        }
      }
      Toggle("Значки Git во всех репозиториях Finder", isOn: $prefs.badges).onChange(
        of: prefs.badges
      ) { save() }
      HStack {
        Picker(
          "Стиль",
          selection: Binding(
            get: { prefs.badgeTheme },
            set: {
              prefs.theme = $0
              save()
            })
        ) {
          ForEach(BadgeArt.themes, id: \.self) { Text($0).tag($0) }
        }.frame(width: 145)
        Toggle(
          "Крупные",
          isOn: Binding(
            get: { prefs.large },
            set: {
              prefs.enlarged = $0
              save()
            }))
        ForEach(BadgeArt.keys, id: \.self) { key in
          if let image = BadgeArt.image(key, theme: prefs.badgeTheme, large: prefs.large) {
            Image(nsImage: image).resizable().frame(width: 20, height: 20).help(key)
          }
        }
      }.disabled(!prefs.badges)
      Text("Положение значков зависит от режима просмотра Finder.").font(.caption).foregroundStyle(
        .secondary)
      HStack {
        Button("Расширения Finder…") { FIFinderSyncController.showExtensionManagementInterface() }
        Spacer()
        Button("По умолчанию") {
          prefs = Preferences()
          save()
        }
      }
      if !error.isEmpty { Text(error).foregroundStyle(.red) }
    }.padding(20)
  }
  func save() {
    do {
      try Shared.write(prefs, "menu.json")
      error = ""
    } catch { self.error = error.localizedDescription }
  }
}

extension Trust {
  @MainActor @discardableResult
  static func chooseRoot(covering scope: Trust? = nil) throws -> Bool {
    let panel = NSOpenPanel()
    panel.title = "Доверенная папка"
    panel.prompt = "Доверять"
    panel.canChooseDirectories = true
    panel.canChooseFiles = false
    panel.canCreateDirectories = false
    let detail =
      "LehandGit будет доверять всем проектам в этой папке и её подпапках, включая новые."
    if let scope {
      panel.directoryURL = URL(fileURLWithPath: scope.path, isDirectory: true)
      panel.message = "Выберите эту папку или одну из родительских. " + detail
    } else {
      panel.message = detail
    }
    guard panel.runModal() == .OK, let url = panel.url else { return false }
    try rememberRoot(url, covering: scope)
    return true
  }
}

private struct TrustedFolders: View {
  @State private var roots = Trust.roots
  @State private var projects = Trust.projects

  var body: some View {
    VStack(alignment: .leading, spacing: 12) {
      Text("Доверенные папки").font(.title2.bold())
      Text(
        "Добавьте общую папку проектов. LehandGit будет открывать все репозитории в ней и её подпапках без запроса доверия."
      )
      .foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
      List {
        Section("Папки со всеми подпапками") {
          if roots.isEmpty { Text("Нет выбранных папок").foregroundStyle(.secondary) }
          entries(roots, recursive: true)
        }
        if !projects.isEmpty {
          Section("Отдельные проекты и папки") { entries(projects, recursive: false) }
        }
      }
      HStack {
        Button {
          do { try Trust.chooseRoot() } catch { NSAlert(error: error).runModal() }
        } label: {
          Label("Добавить папку…", systemImage: "plus")
        }
        Spacer()
        Button("Сбросить всё", role: .destructive) { Trust.reset() }
          .disabled(roots.isEmpty && projects.isEmpty)
      }
      Text("Это разрешение действует и для новых проектов. Подтверждения команд Git сохранятся.")
        .font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
    }
    .padding(20)
    .onReceive(NotificationCenter.default.publisher(for: UserDefaults.didChangeNotification)) { _ in
      roots = Trust.roots
      projects = Trust.projects
    }
  }

  private func entries(_ paths: [String], recursive: Bool) -> some View {
    ForEach(paths, id: \.self) { path in
      HStack {
        Image(systemName: recursive ? "folder" : "arrow.triangle.branch")
        Text(verbatim: path).lineLimit(1).truncationMode(.middle).help(path)
        Spacer()
        Button {
          Trust.forget(path, recursive: recursive)
        } label: {
          Image(systemName: "minus.circle")
        }.buttonStyle(.borderless).help("Убрать из списка").accessibilityLabel("Убрать \(path)")
      }
    }
  }
}

extension Delegate {
  func settings() {
    window("LehandGit — Settings", MenuSettings())
  }
  func chooseFolder(_ action: Action) {
    let p = NSOpenPanel()
    p.canChooseDirectories = true
    p.canChooseFiles = false
    p.canCreateDirectories = true
    if p.runModal() == .OK, let url = p.url { launch(url, action.id) }
  }
  func execute(_ action: Action, at url: URL, openAfterSetup: Bool) async throws {
    let folder = Git.directory(for: url)
    let setup = action == .clone || action == .create
    let repo: Git
    if setup {
      repo = Git(root: folder)
    } else {
      repo = try await Task.detached { try Git.locate(url) }.value
    }
    let root = repo.root
    let item = url.standardizedFileURL.path
    let path = item == root.path ? "." : item
    let alert = NSAlert()
    alert.messageText = action.info.0
    alert.informativeText = setup ? folder.path : item
    alert.icon = icon(action.info.1, size: 64)
    var target = root
    var args = action.args(path: path)
    let name = NSTextField(frame: NSRect(x: 0, y: 0, width: 400, height: 26))
    let source = NSTextField(frame: name.frame)
    if action == .clone {
      source.placeholderString = "HTTPS, SSH или путь к локальному репозиторию"
      name.placeholderString = "Имя новой папки"
      let stack = NSStackView(views: [source, name])
      stack.orientation = .vertical
      stack.frame = NSRect(x: 0, y: 0, width: 400, height: 62)
      source.widthAnchor.constraint(equalToConstant: 400).isActive = true
      name.widthAnchor.constraint(equalToConstant: 400).isActive = true
      alert.accessoryView = stack
      alert.window.initialFirstResponder = source
    } else if action == .create {
      args = try repo.createCommand()
    }
    let readOnly: [Action] = [.diff, .blame, .list, .reflog]
    if !readOnly.contains(action) {
      if !args.isEmpty {
        alert.informativeText += "\n\ngit " + args.joined(separator: " ")
      }
      alert.addButton(withTitle: "Выполнить")
      alert.addButton(withTitle: "Отмена")
      NSApp.activate()
      guard alert.runModal() == .alertFirstButtonReturn else { return }
      if action == .clone {
        args = try repo.cloneCommand(source: source.stringValue, name: name.stringValue)
        target = folder.appendingPathComponent(args.last!, isDirectory: true)
      }
    }
    guard !args.isEmpty else { return }
    let command = args
    if Git.transferIndex(command) != nil {
      _ = try await runTransfer(repo, command)
      NotificationCenter.default.post(name: .repositoryChanged, object: root.path)
      if setup && openAfterSetup { launch(target, 0) }
      return
    }
    let progress = NSPanel(
      contentRect: NSRect(x: 0, y: 0, width: 400, height: 80), styleMask: [.titled],
      backing: .buffered, defer: false)
    progress.title = action.info.0
    progress.contentView = NSHostingView(rootView: ProgressView().padding())
    progress.center()
    progress.makeKeyAndOrderFront(nil)
    defer { progress.close() }
    let result = try await Task.detached { try repo.run(command) }.value
    if !readOnly.contains(action) {
      NotificationCenter.default.post(name: .repositoryChanged, object: root.path)
    }
    window(
      action.info.0 + " — " + root.lastPathComponent,
      ScrollView([.horizontal, .vertical]) {
        Text(
          verbatim: result.isEmpty
            ? (readOnly.contains(action) ? "Нет данных" : "Готово") : result
        ).font(.system(.body, design: .monospaced)).textSelection(.enabled).padding()
      }.frame(minWidth: 660, minHeight: 360))
  }
}

@MainActor
final class TransferStatus: ObservableObject {
  static var windows = [NSPanel]()
  @Published var process: Process?
  @Published var stopping = false
  @Published var phase = "Подготовка…"
  @Published var fraction: Double?
  @Published var remaining = ""
  @Published var lines = [String]()
  @Published var files = [String]()
  @Published var fileTitle = "Файлы"
  @Published var finished = false
  @Published var failed = false

  func receive(_ line: String) {
    guard !finished else { return }
    phase = line
    fraction = nil
    remaining = ""
    if let match = line.range(of: "[0-9]+%", options: .regularExpression),
      let percent = Double(line[match].dropLast())
    {
      fraction = min(1, percent / 100)
    }
    if let match = line.range(of: "\\([0-9]+/[0-9]+\\)", options: .regularExpression) {
      let counts = line[match].dropFirst().dropLast().split(separator: "/").compactMap { Int($0) }
      if counts.count == 2 {
        remaining = "Осталось в текущем этапе: \(max(0, counts[1] - counts[0]))"
      }
    }
    if let last = lines.last, let colon = line.firstIndex(of: ":"),
      fraction != nil, last.hasPrefix(line[...colon])
    {
      lines[lines.count - 1] = line
    } else {
      lines.append(line)
    }
    if lines.count > 3000 { lines.removeFirst(lines.count - 3000) }
  }
}

struct TransferView: View {
  @ObservedObject var status: TransferStatus
  let operation: String
  let repo: Git
  let close: () -> Void

  var body: some View {
    VStack(alignment: .leading, spacing: 12) {
      HStack(spacing: 20) {
        Image(
          systemName: operation == "push"
            ? "folder.fill"
            : ["pull", "fetch", "clone"].contains(operation) ? "globe" : "arrow.triangle.branch")
        Image(systemName: "arrow.right").foregroundStyle(.secondary)
        Image(systemName: operation == "push" ? "globe" : "folder.fill")
        Spacer()
        Text(operation.capitalized).font(.title2.bold())
      }.font(.system(size: 36)).foregroundStyle(Color.accentColor)
      Text(status.phase).lineLimit(2).textSelection(.enabled)
      ProgressView(value: status.fraction).progressViewStyle(.linear).tint(.green)
        .scaleEffect(x: 1, y: 2)
      Text(status.remaining).foregroundStyle(.secondary)
      GroupBox("Журнал Git") {
        ScrollViewReader { proxy in
          ScrollView {
            Text(status.lines.joined(separator: "\n"))
              .font(.system(.callout, design: .monospaced)).textSelection(.enabled)
              .frame(maxWidth: .infinity, alignment: .leading)
            Color.clear.frame(height: 1).id("end")
          }.onChange(of: status.lines) { proxy.scrollTo("end", anchor: .bottom) }
        }.frame(minHeight: 140)
      }
      if !status.files.isEmpty {
        GroupBox("\(status.fileTitle) (\(status.files.count))") {
          ScrollView {
            LazyVStack(alignment: .leading) {
              ForEach(status.files.indices, id: \.self) { i in
                Text(status.files[i]).font(.system(.callout, design: .monospaced))
                  .textSelection(.enabled)
              }
            }.frame(maxWidth: .infinity, alignment: .leading)
          }.frame(minHeight: 100)
        }
      }
      HStack {
        Button("Показать журнал") {
          Delegate.current?.launch(repo.root, 0)
        }.disabled(!status.finished || (operation == "clone" && status.failed))
        Spacer()
        Button("Прервать") {
          status.stopping = true
          if let process = status.process, process.isRunning { process.interrupt() }
        }.disabled(status.finished || status.process == nil || status.stopping)
        Button("Закрыть", action: close).disabled(!status.finished).keyboardShortcut(.defaultAction)
      }
    }.padding(20).frame(minWidth: 650, minHeight: 480)
  }
}

@MainActor
func runTransfer(_ repo: Git, _ command: [String], work: (() throws -> String)? = nil) async throws
  -> String
{
  let index = work == nil ? Git.transferIndex(command) : 0
  guard let index else { return try await Task.detached { try repo.run(command) }.value }
  let status = TransferStatus()
  let operation = command[index]
  let project =
    operation == "clone"
    ? Git(root: repo.root.appendingPathComponent(command.last!, isDirectory: true)) : repo
  status.lines = [
    operation == "clone"
      ? "git clone --progress …"
      : operation == "drop"
        ? "Удаление локального коммита " + command.last! : "git " + command.joined(separator: " ")
  ]
  let panel = NSPanel(
    contentRect: NSRect(x: 0, y: 0, width: 720, height: 550),
    styleMask: [.titled, .resizable, .miniaturizable], backing: .buffered, defer: false)
  panel.hidesOnDeactivate = false
  panel.title = project.root.path + " — Git Command Progress — LehandGit"
  panel.isReleasedWhenClosed = false
  panel.contentView = NSHostingView(
    rootView: TransferView(
      status: status, operation: operation, repo: project,
      close: { [weak panel] in
        panel?.close()
        TransferStatus.windows.removeAll { $0 === panel }
      }))
  TransferStatus.windows.append(panel)
  panel.center()
  panel.makeKeyAndOrderFront(nil)
  NSApp.activate()
  let result = await Task.detached {
    Result {
      if let work { return try work() }
      return try repo.transfer(
        command,
        progress: { line in
          DispatchQueue.main.async { status.receive(line) }
        },
        files: { paths, title in
          DispatchQueue.main.async {
            status.files = paths
            status.fileTitle = title
          }
        },
        started: { process in
          DispatchQueue.main.async { status.process = process }
        })
    }
  }.value
  status.finished = true
  status.process = nil
  status.fraction = 0
  status.remaining = ""
  switch result {
  case .success(let output):
    if work != nil && !output.isEmpty { status.lines.append(output) }
    status.fraction = 1
    status.phase = "Готово"
  case .failure(let error):
    status.failed = true
    status.phase = status.stopping ? "Операция прервана" : "Ошибка"
    if status.lines.count == 1 { status.lines.append(error.localizedDescription) }
  }
  return try result.get()
}
