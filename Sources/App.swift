import FinderSync
import SwiftUI

#if !TESTING
  @main
#endif
struct LehandGit: App {
  @NSApplicationDelegateAdaptor(Delegate.self) var delegate
  var body: some Scene {
    Settings { MenuSettings() }
      .commands {
        CommandGroup(replacing: .newItem) {
          Button("Открыть репозиторий…") { delegate.choose() }.keyboardShortcut("o")
          Button("Клонировать репозиторий…") { delegate.chooseFolder(.clone) }
          Button("Создать репозиторий…") { delegate.chooseFolder(.create) }
          Button("Расширения Finder…") { FIFinderSyncController.showExtensionManagementInterface() }
        }
      }
  }
}

@MainActor
class Delegate: NSObject, NSApplicationDelegate, NSWindowDelegate {
  static weak var current: Delegate?
  var windows: [NSWindow] = []
  func windowWillClose(_ notification: Notification) {
    if welcomeWindow === notification.object as? NSWindow { welcomeWindow = nil }
    windows.removeAll { $0 === notification.object as? NSWindow }
  }
  private weak var welcomeWindow: NSWindow?
  private var receivedOpenRequest = false
  func applicationDidFinishLaunching(_ notification: Notification) {
    Delegate.current = self
    try? Shared.ensureDirectory()

    startMonitor()
    Timer.scheduledTimer(withTimeInterval: 15, repeats: true) { [weak self] _ in
      Task { @MainActor in self?.startMonitor() }
    }
    // AppKit identifies a normal launch separately from a URL or document open.
    if notification.userInfo?[NSApplication.launchIsDefaultUserInfoKey] as? Bool == true,
      !receivedOpenRequest
    {
      welcome()
    }
  }
  func startMonitor() {
    guard FIFinderSyncController.isExtensionEnabled else { return }
    MonitorLauncher.ensureRunning(in: Bundle.main.bundleURL.appendingPathComponent("Contents"))
  }
  func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows flag: Bool) -> Bool
  {
    guard !flag else { return true }
    if NSAppleEventManager.shared().currentAppleEvent?.eventID == kAEReopenApplication {
      welcome()
    }
    return false
  }
  func welcome() {
    if let welcomeWindow {
      welcomeWindow.makeKeyAndOrderFront(nil)
      return
    }
    welcomeWindow = window(
      "LehandGit",
      Welcome(
        open: choose, clone: { self.chooseFolder(.clone) },
        create: { self.chooseFolder(.create) }, settings: settings))
  }
  @discardableResult
  func window<V: View>(_ title: String, _ view: V) -> NSWindow {
    let w = NSWindow(contentViewController: NSHostingController(rootView: view))
    w.isReleasedWhenClosed = false
    windows.append(w)
    w.delegate = self
    w.title = title
    if view is Project || view is SplitDiff, let area = NSScreen.main?.visibleFrame {
      w.setContentSize(
        NSSize(width: min(1230, area.width - 48), height: min(820, area.height - 70)))
    }
    w.center()
    w.makeKeyAndOrderFront(nil)
    NSApp.activate()
    return w
  }
  func choose() {
    let panel = NSOpenPanel()
    panel.canChooseDirectories = true
    panel.canChooseFiles = false
    if panel.runModal() == .OK, let url = panel.url { launch(url, 0) }
  }
  func application(_ application: NSApplication, open urls: [URL]) {
    guard let url = urls.first else { return }
    receivedOpenRequest = true
    if url.isFileURL {
      welcomeWindow?.close()
      launch(url, 0)
      return
    }
    guard let request = FinderRequest(url) else { return }
    welcomeWindow?.close()
    if request.action == .settings {
      settings()
      return
    }
    let target = URL(fileURLWithPath: request.path)
    let setup = request.action == .clone || request.action == .create
    let scope = Trust.scope(target, setup: setup)
    guard scope.map(Trust.contains) == true || confirmOpen(target, scope: scope, setup: setup)
    else { return }
    launch(target, request.action.id, fromFinder: true)
  }
  private func confirmOpen(_ target: URL, scope: Trust?, setup: Bool) -> Bool {
    let alert = NSAlert()
    alert.messageText = "Открыть проект в LehandGit?"
    alert.informativeText =
      (scope?.path ?? target.path) + "\nОткрывайте только доверенные репозитории."
    alert.showsSuppressionButton = scope != nil
    alert.suppressionButton?.title =
      setup
      ? "Доверять этой папке и всем подпапкам" : "Всегда доверять этому репозиторию"
    alert.addButton(withTitle: "Открыть")
    alert.addButton(withTitle: "Отмена").keyEquivalent = "\u{1b}"
    if scope != nil { alert.addButton(withTitle: "Доверять папке и подпапкам…") }
    NSApp.activate()
    do {
      switch alert.runModal() {
      case .alertFirstButtonReturn:
        if let scope, alert.suppressionButton?.state == .on {
          if setup {
            try Trust.rememberRoot(URL(fileURLWithPath: scope.path), covering: scope)
          } else {
            Trust.remember(scope)
          }
        }
        return true
      case .alertThirdButtonReturn:
        guard let scope else { return false }
        return try Trust.chooseRoot(covering: scope)
      default: return false
      }
    } catch {
      NSAlert(error: error).runModal()
      return false
    }
  }
  func launch(_ url: URL, _ page: Int, fromFinder: Bool = false) {
    guard let action = Action(rawValue: page) else { return }
    if action == .settings {
      settings()
      return
    }
    Task { [self] in
      do {
        if let op = action.operation {
          let repo = try await Task.detached { try Git.locate(url) }.value
          dialog(repo, op)
          return
        }
        if action != .log && action != .sync {
          try await execute(action, at: url, openAfterSetup: !fromFinder)
          return
        }
        let git = try await Task.detached { try Git.locate(url) }.value
        window(
          git.root.lastPathComponent + " — LehandGit",
          Project(
            git: git, page: page, showDialog: { [weak self] op, rev in self?.dialog(git, op, rev) }
          ) { [weak self] view in
            self?.window(view.path + " — Diff", view)
          })
      } catch {
        NSApp.activate()
        NSAlert(error: error).runModal()
      }
    }
  }
}

struct Project: View {
  let git: Git
  @State var page: Int
  let showDialog: (Operation, Revision?) -> Void
  @State private var locals = Set<String>()
  let openDiff: (SplitDiff) -> Void
  @State private var actionCodes = [String: String]()
  @State private var work = [String]()
  @State private var comparing = false
  @State private var compareRef = "HEAD"
  @State private var comparisonBase: String?
  @State private var hoverTask: Task<Void, Never>?
  @State private var branches = [String]()
  @State private var branch = "--all"
  @State private var current = ""
  @State private var revisions = [Revision]()
  @State private var graph = [GraphRow]()
  @State private var files = [String]()
  @State private var selectedFile: String?

  @State private var selected: String?
  @State private var detail = ""
  @State private var search = ""
  @State private var message = ""
  @State private var busy = false
  @State private var pending: [String]?
  @State private var notice: String?
  @State private var detailID = UUID()
  @State private var needsRefresh = false

  private func tab(_ title: String, _ index: Int, _ key: KeyEquivalent) -> some View {
    Button {
      page = index
    } label: {
      Text(title).fontWeight(page == index ? .semibold : .regular)
        .padding(.horizontal, 14).padding(.vertical, 5)
        .background(
          page == index ? Color(nsColor: .controlBackgroundColor) : .clear,
          in: RoundedRectangle(cornerRadius: 7)
        )
        .contentShape(Rectangle())
    }
    .buttonStyle(.plain)
    .keyboardShortcut(key)
    .accessibilityAddTraits(page == index ? .isSelected : [])
  }

  var body: some View {
    VStack(spacing: 0) {
      HStack {
        Label(current, systemImage: "arrow.triangle.branch").lineLimit(1).help(git.root.path)
        Spacer()
        HStack(spacing: 0) {
          tab("Show Log", 0, "1")
          tab("Изменения", 1, "2")
          tab("Ветки и синхронизация", 2, "3")
        }.padding(3).background(.quaternary, in: RoundedRectangle(cornerRadius: 10)).fixedSize()
        Spacer()
        if busy { ProgressView().controlSize(.small) }
        Button {
          NSWorkspace.shared.open(git.root)
        } label: {
          Image(systemName: "folder")
        }
        Button {
          refresh()
        } label: {
          Image(systemName: "arrow.clockwise")
        }.keyboardShortcut("r")
      }.padding()
      Divider()
      if page == 0 {
        history
      } else {
        if page == 1 { changes } else { actions }
        Divider()
        output
      }
    }.disabled(busy)
      .frame(minWidth: 900, idealWidth: 1120, minHeight: 590, idealHeight: 740)
      .task { refresh() }
      .onReceive(NotificationCenter.default.publisher(for: .repositoryChanged)) { note in
        if note.object as? String == git.root.path {
          if busy { needsRefresh = true } else { refresh() }
        }
      }
      .onChange(of: page) {
        hoverTask?.cancel()
        refresh()
      }
      .onChange(of: selected) {
        if let selected, selected != workingTree { comparisonBase = nil }
        showRevision()
      }

      .sheet(isPresented: $comparing) {
        VStack(alignment: .leading, spacing: 16) {
          Text("Сравнить рабочую копию").font(.title2.bold())
          Picker("С версией", selection: $compareRef) {
            Text("HEAD").tag("HEAD")
            ForEach(branches, id: \.self) { Text($0).tag($0) }
            ForEach(revisions) { r in Text(String(r.id.prefix(8)) + " " + r.subject).tag(r.id) }
          }
          HStack {
            Button("Отмена") { comparing = false }
            Spacer()
            Button("Сравнить") {
              comparing = false
              selectWork(base: compareRef)
            }.keyboardShortcut(.defaultAction)
          }
        }.padding(24).frame(width: 490)
      }
      .alert(
        "Выполнить команду?",
        isPresented: Binding(get: { pending != nil }, set: { if !$0 { pending = nil } }),
        presenting: pending
      ) { args in
        Button("Выполнить") { refresh(args) }
        Button("Отмена", role: .cancel) {}
      } message: { args in
        Text(git.root.path + "\n\ngit " + args.joined(separator: " "))
      }
      .alert(
        "LehandGit",
        isPresented: Binding(get: { notice != nil }, set: { if !$0 { notice = nil } })
      ) {
        Button("OK") {}
      } message: {
        Text(notice ?? "")
      }
  }

  var history: some View {
    HSplitView {
      List(
        selection: Binding<String?>(
          get: { branch },
          set: { value in
            if let value, value != branch {
              branch = value
              refresh()
            }
          })
      ) {
        Label("Все ветки", systemImage: "point.3.connected.trianglepath.dotted").tag("--all")
        ForEach(["heads", "remotes", "tags"], id: \.self) { kind in
          let prefix = "refs/" + kind + "/"
          Section(kind == "heads" ? "Локальные" : kind == "tags" ? "Теги" : "Удалённые") {
            ForEach(branches.filter { $0.hasPrefix(prefix) }, id: \.self) { name in
              Text(String(name.dropFirst(prefix.count))).lineLimit(1).help(name).tag(name)
            }
          }
        }
      }.listStyle(.sidebar).frame(minWidth: 165, idealWidth: 190, maxWidth: 240)
      VSplitView {
        VStack(spacing: 0) {
          HStack {
            TextField("Поиск по загруженным коммитам", text: $search).textFieldStyle(.roundedBorder)
            Text("\(revisions.count)").foregroundStyle(.secondary)
            Button("Ещё 250") { refresh(more: true) }.disabled(
              revisions.isEmpty || revisions.count % 250 != 0)
          }.padding(9)
          workingRow
          LogTable(
            rows: graph, search: search, actions: actionCodes, localIDs: locals,
            invoke: { op, revision in
              if op == .compare {
                selectWork(base: revision.id)
              } else {
                showDialog(op, revision)
              }
            }, selected: $selected)
        }.frame(minHeight: 210, idealHeight: 390)
        HSplitView {
          fileList.frame(minWidth: 160, idealWidth: 245, maxWidth: 300)
          if let selectedFile, let diff = fileDiff(selectedFile, inline: true) {
            diff.id(selectedFile)
          } else {
            VStack(alignment: .leading, spacing: 0) {
              if !files.isEmpty {
                Label(
                  "Выберите файл слева. Двойной щелчок откроет сравнение версий.",
                  systemImage: "doc.text.magnifyingglass"
                )
                .foregroundStyle(.secondary).padding(12)
              }
              ScrollView {
                Text(verbatim: detail).textSelection(.enabled).padding(12)
                  .frame(maxWidth: .infinity, alignment: .leading)
              }
            }.frame(maxWidth: .infinity, maxHeight: .infinity)
              .background(Color(nsColor: .textBackgroundColor))
          }
        }.frame(minHeight: 140)
      }
    }
  }
  var fileList: some View {
    VStack(spacing: 0) {
      HStack {
        Text("Файлы").font(.headline)
        Spacer()
        Text("\(files.count)").foregroundStyle(.secondary).monospacedDigit()
      }.padding(.horizontal, 12).frame(height: 34)
      Divider()
      List(files, id: \.self, selection: $selectedFile) { file in
        let path = String(file.dropFirst(2))
        HStack(spacing: 6) {
          Text(String(file.prefix(1))).monospaced().bold().foregroundStyle(
            file.hasPrefix("A") || file.hasPrefix("?")
              ? Color.green
              : file.hasPrefix("D") ? Color.red : Color.blue)
          Text(verbatim: path).lineLimit(1).truncationMode(.middle)
        }.frame(maxWidth: .infinity, alignment: .leading).contentShape(Rectangle())
          .help(path).tag(file)
      }
      .contextMenu(forSelectionType: String.self) { entries in
        if let file = entries.first, let diff = fileDiff(file) {
          Button("Открыть сравнение") { openDiff(diff) }
        }
      } primaryAction: { entries in
        if let file = entries.first, let diff = fileDiff(file) { openDiff(diff) }
      }
    }
  }
  var output: some View {
    ScrollView([.vertical, .horizontal]) {
      LazyVStack(alignment: .leading, spacing: 1) {
        let lines = detail.components(separatedBy: "\n")
        ForEach(lines.indices, id: \.self) { i in
          let line = lines[i]
          Text(verbatim: line).fixedSize(horizontal: true, vertical: true).foregroundStyle(
            line.hasPrefix("+")
              ? Color.green
              : line.hasPrefix("-")
                ? Color.red : line.hasPrefix("@@") ? Color.accentColor : Color.primary)
        }
      }.font(.system(.body, design: .monospaced)).textSelection(.enabled).padding()
    }.frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading).background(
      Color(nsColor: .textBackgroundColor)
    )
    .id(detailID)
  }
  var changes: some View {
    VStack(alignment: .leading) {
      HStack {
        Button("Commit…") { showDialog(.commit, nil) }
        Button("Добавить всё") { pending = ["add", "-A"] }
        Button("Снять всё с индекса") { pending = Action.unstage.args(path: ".") }
        TextField("Сообщение коммита", text: $message)
        Button("Commit индекса") { pending = ["commit", "-m", message] }.disabled(
          message.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
      }
      Text("Коммит включает все подготовленные изменения проекта.").foregroundStyle(.secondary)
    }.padding()
  }
  var actions: some View {
    VStack(alignment: .leading) {
      HStack {
        Button("Fetch…") { showDialog(.fetch, nil) }
        Button("Pull…") { showDialog(.pull, nil) }
        Button("Push…") { showDialog(.push, nil) }
        Button("Stash…") { showDialog(.stash, nil) }
        Button("Stash apply") { pending = ["stash", "apply"] }
      }
      HStack {
        Button("Создать ветку…") { showDialog(.branch, nil) }
        Button("Switch / Checkout…") { showDialog(.checkout, nil) }
        Button("Merge…") { showDialog(.merge, nil) }
        Button("Rebase…") { showDialog(.rebase, nil) }
        Button("Создать тег…") { showDialog(.tag, nil) }
      }
    }.padding()
  }

  var workingRow: some View {
    HStack(spacing: 8) {
      Button {
        selectWork()
      } label: {
        HStack(spacing: 8) {
          Image(systemName: "folder.badge.gearshape").foregroundStyle(Color.accentColor)
          Text("Working Tree Changes").fontWeight(.semibold)
          Text("\(work.count)").foregroundStyle(.secondary)
          if let comparisonBase, selected == workingTree {
            Text("↔ " + comparisonBase).lineLimit(1)
          }
          Spacer()
        }.frame(height: 32).contentShape(Rectangle())
      }.buttonStyle(.plain)
      Button {
        refresh()
      } label: {
        Image(systemName: "arrow.clockwise")
      }
      .buttonStyle(.plain).help("Обновить статус")
    }.padding(.horizontal, 12)
      .background(Color.accentColor.opacity(selected == workingTree ? 0.22 : 0.065))
      .contentShape(Rectangle())
      .onHover { inside in
        hoverTask?.cancel()
        if inside {
          hoverTask = Task {
            do { try await Task.sleep(for: .milliseconds(280)) } catch { return }
            if selected != workingTree { selectWork() }
          }
        }
      }
      .contextMenu {
        ForEach([Operation.pull, .fetch, .commit, .stash], id: \.self) { op in
          Button {
            showDialog(op, nil)
          } label: {
            Label(op.rawValue, systemImage: op.image)
          }
        }
        Divider()
        Button {
          selectWork()
          if work.count == 1, let file = work.first {
            openDiff(
              SplitDiff(
                repo: git, path: String(file.dropFirst(2)), base: "HEAD", revision: workingTree))
          }
        } label: {
          Label("Show Diff", systemImage: "rectangle.split.2x1")
        }
        Button {
          comparing = true
        } label: {
          Label("Compare…", systemImage: "arrow.left.arrow.right")
        }
      }
  }
  func selectWork(base: String? = nil) {
    hoverTask?.cancel()
    comparisonBase = base
    if selected == workingTree { showRevision() } else { selected = workingTree }
  }
  func fileDiff(_ entry: String, inline: Bool = false) -> SplitDiff? {
    guard let id = selected else { return nil }
    let base =
      id == workingTree
      ? (comparisonBase ?? "HEAD") : revisions.first(where: { $0.id == id })?.parents.first
    let path = String(entry.dropFirst(2))
    return SplitDiff(repo: git, path: path, base: base, revision: id, inline: inline)
  }
  func showRevision() {
    selectedFile = nil
    files = []
    guard page == 0, let id = selected else { return }
    let token = UUID()
    detailID = token
    detail = "Загрузка…"
    let repo = git
    let base = comparisonBase
    Task {
      do {
        let result = try await Task.detached { try repo.details(id, base: base) }.value
        if token == detailID {
          files = result.files
          detail = result.files.isEmpty ? "Нет изменений\n\n" + result.summary : result.summary
          if id == workingTree && base == nil { work = files }
        }
      } catch { if token == detailID { detail = error.localizedDescription } }
    }
  }
  func refresh(_ command: [String]? = nil, more: Bool = false) {
    guard !busy else { return }
    busy = true
    let repo = git
    let mode = page
    let ref = branch
    let offset = more ? revisions.count : 0
    let keepWorking = selected == workingTree
    if !more {
      selected = nil
      detailID = UUID()
      detail = ""
      revisions = []
      graph = []
    }
    Task {
      defer {
        busy = false
        if needsRefresh {
          needsRefresh = false
          refresh()
        }
      }
      do {
        if let command {
          let result: Result<String, Error>
          do { result = .success(try await runTransfer(repo, command)) } catch {
            result = .failure(error)
          }
          switch result {
          case .success(let text):
            if command.first == "commit" { message = "" }
            if Git.transferIndex(command) == nil {
              notice = text.isEmpty ? "Готово" : String(text.prefix(2000))
            }
          case .failure(let error): notice = String(error.localizedDescription.prefix(3000))
          }
        }
        let snapshot = try await Task.detached {
          let status = try repo.run(["status", "--short", "--branch"])
          let refs = try repo.run([
            "for-each-ref", "--format=%(refname)", "refs/heads", "refs/remotes", "refs/tags",
          ]).split(separator: "\n").map(String.init)
          let target = refs.contains(ref) ? ref : "--all"
          var rows = [Revision]()
          var text = status
          if mode == 0 { rows = try repo.history(target, offset: offset) }
          if mode == 1 {
            for staged in [true, false] {
              text += staged ? "\nИндекс\n" : "\nРабочая копия\n"
              text += try repo.run(
                ["diff", "--no-ext-diff", "--no-textconv"] + (staged ? ["--cached"] : []))
            }
          }
          if mode == 2 {
            text += try "\n" + repo.run(["branch", "-avv"]) + "\n" + repo.run(["stash", "list"])
          }
          return (
            status, refs, target, rows, text, mode == 0 ? try repo.workingFiles() : [],
            mode == 0 ? (try? repo.localIDs()) ?? [] : []
          )
        }.value
        current = String(snapshot.0.prefix(while: { $0 != "\n" }).dropFirst(3))
        branches = snapshot.1
        branch = snapshot.2
        if mode == 0 {
          work = snapshot.5
          locals = snapshot.6
          revisions += snapshot.3
          if !more { actionCodes = [:] }
          let pageRows = snapshot.3
          Task {
            let codes = await Task.detached { (try? repo.actions(pageRows)) ?? [:] }.value
            actionCodes.merge(codes) { _, new in new }
          }
          graph = GraphRow.layout(revisions)
          if !more {
            selected = keepWorking ? workingTree : (revisions.first?.id ?? workingTree)

          }
        } else {
          detail = snapshot.4
        }
      } catch {
        detail = error.localizedDescription
        notice = detail
      }
    }
  }
}

struct Welcome: View {
  let open, clone, create, settings: () -> Void
  @State private var finderEnabled = FIFinderSyncController.isExtensionEnabled

  var body: some View {
    VStack(spacing: 0) {
      HStack(spacing: 18) {
        Image(nsImage: NSApp.applicationIconImage).resizable().frame(width: 92, height: 92)
        VStack(alignment: .leading, spacing: 5) {
          Text("LehandGit").font(.system(size: 32, weight: .bold, design: .rounded))
          Text("Git для macOS").font(.title3).foregroundStyle(.secondary)
        }
        Spacer()
        Button(action: settings) {
          Image(systemName: "gearshape").font(.title2)
        }.buttonStyle(.borderless).help("Настройки LehandGit")
      }.padding(.bottom, 22)
      VStack(spacing: 10) {
        Button(action: open) {
          Label("Открыть репозиторий…", systemImage: "folder")
            .frame(maxWidth: .infinity)
        }.buttonStyle(.borderedProminent).keyboardShortcut(.defaultAction)
        HStack(spacing: 10) {
          Button(action: clone) {
            Label("Клонировать…", systemImage: "square.and.arrow.down")
              .frame(maxWidth: .infinity)
          }
          Button(action: create) {
            Label("Создать…", systemImage: "folder.badge.plus")
              .frame(maxWidth: .infinity)
          }
        }
      }.controlSize(.large)
      Divider().padding(.vertical, 22)
      HStack {
        Image(systemName: finderEnabled ? "checkmark.circle.fill" : "folder.badge.gearshape")
          .foregroundStyle(finderEnabled ? Color.green : .secondary)
        Text(finderEnabled ? "Расширение Finder включено" : "Меню и значки в Finder")
        Spacer()
        Button("Настроить…") { FIFinderSyncController.showExtensionManagementInterface() }
      }.foregroundStyle(.secondary)
    }.padding(30).frame(width: 440)
      .onReceive(
        NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)
      ) { _ in
        finderEnabled = FIFinderSyncController.isExtensionEnabled
      }
  }
}
