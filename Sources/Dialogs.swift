import SwiftUI

extension Notification.Name {
  static let repositoryChanged = Notification.Name("LehandGitRepositoryChanged")
}

extension Operation {
  fileprivate var hasRemoteOptions: Bool { self == .push || self == .fetch || self == .pull }
}

struct Dialog: View {
  let git: Git
  let op: Operation
  let revision: Revision?
  let close: () -> Void
  let diff: (SplitDiff) -> Void
  @State private var plan = CommitPlan()
  @State private var options = Options()
  @State private var files = [CommitFile]()
  @State private var position = ""
  @State private var branch = ""
  @State private var upstreamName = ""
  @State private var previous = ""
  @State private var draft = ""
  @State private var setAuthor = false
  @State private var setDate = false
  @State private var createBranch = false
  @State private var remotes = [String]()
  @State private var autoSelectedRemote = false
  @State private var localBranches = [String]()
  @State private var localTags = [String]()
  @State private var refs = [String]()
  @State private var busy = true
  @State private var error = ""
  @State private var confirm = false
  @State private var preview = ""
  @State private var search = ""
  @State private var date = Date()
  @State private var author = ""
  @State private var branchInput = ""
  var body: some View {
    VStack(alignment: .leading, spacing: 12) {
      HStack {
        if let image = icon(op.image, size: 30) { Image(nsImage: image) }
        VStack(alignment: .leading) {
          Text(git.root.lastPathComponent).font(.title2.bold())
          Text(git.root.path).foregroundStyle(.secondary).lineLimit(1).truncationMode(.middle)
        }
        Spacer()
        if busy { ProgressView().controlSize(.small) }
        Label(branch, systemImage: "arrow.triangle.branch").font(.headline)
      }.lineLimit(1)
      Divider()
      if op.hasRemoteOptions {
        // Branch and tag controls can appear after the window has been sized.
        ScrollView {
          VStack(alignment: .leading, spacing: 12) {
            revisionLabel
            optionsView
          }.frame(maxWidth: .infinity, alignment: .leading)
        }.scrollBounceBehavior(.basedOnSize)
      } else {
        revisionLabel
        if op == .commit { commitView } else { optionsView }
      }
      if !error.isEmpty {
        let message = Text(error).foregroundStyle(.red).textSelection(.enabled)
          .frame(maxWidth: .infinity, alignment: .leading)
        ViewThatFits(in: .vertical) {
          message.fixedSize(horizontal: false, vertical: true)
          ScrollView { message }
        }.frame(maxHeight: 74).fixedSize(horizontal: false, vertical: true)
      }
      Divider()
      HStack {
        if op == .commit {
          Text("Выбрано \(plan.paths.count) из \(files.count)").foregroundStyle(.secondary)
          Button("Обновить") { load() }
        }
        Spacer()
        Button("Отмена", action: close).keyboardShortcut(.cancelAction)
        Button(op == .commit ? "Commit" : "Продолжить") { prepare() }.keyboardShortcut(
          .defaultAction
        )
        .disabled(
          position.isEmpty
            || (op == .commit
              && (plan.message.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
                || (plan.paths.isEmpty && !plan.amend)))
        )
      }.fixedSize(horizontal: false, vertical: true)
    }.padding(18).disabled(busy).frame(
      minWidth: op == .commit ? 800 : 530, idealWidth: op == .commit ? 940 : 580,
      minHeight: op == .commit ? 570 : 260
    )
    .task { load() }
    .alert("Подтвердите операцию", isPresented: $confirm) {
      Button("Выполнить", role: op == .drop || op == .reset || plan.amend ? .destructive : nil) {
        execute()
      }
      Button("Отмена", role: .cancel) {}
    } message: {
      Text(preview)
    }
  }
  @ViewBuilder private var revisionLabel: some View {
    if let revision {
      Text(String(revision.id.prefix(12)) + "   " + revision.subject).font(.body.monospaced())
        .lineLimit(3).textSelection(.enabled)
    }
  }
  var filtered: [CommitFile] {
    files.filter { search.isEmpty || $0.id.localizedCaseInsensitiveContains(search) }
  }
  var commitView: some View {
    VStack(alignment: .leading, spacing: 9) {
      HStack {
        Text("Сообщение коммита").font(.headline)
        Spacer()
        Toggle("Amend last commit", isOn: $plan.amend).disabled(
          !position.contains(" · ") || position.hasSuffix(" · ")
        )
        .onChange(of: plan.amend) {
          if plan.amend {
            draft = plan.message
            plan.message = previous
          } else {
            plan.message = draft
          }
        }
        Toggle("Sign-off", isOn: $plan.signoff)
      }
      TextEditor(text: $plan.message).font(.body.monospaced()).frame(
        minHeight: 78, idealHeight: 108, maxHeight: 170
      ).border(.quaternary)
      HStack {
        Toggle("Set author", isOn: $setAuthor)
        TextField("Имя <email>", text: $author).disabled(!setAuthor)
        Toggle("Set author date", isOn: $setDate)
        DatePicker("", selection: $date).labelsHidden().disabled(!setDate)
      }
      HStack {
        Toggle("Создать и переключиться на новую ветку", isOn: $createBranch)
        TextField("Имя ветки", text: $branchInput).disabled(!createBranch)
      }
      Divider()
      HStack {
        Text("Файлы").font(.headline)
        Button("Выбрать все") { plan.paths.formUnion(filtered.map(\.id)) }
        Button("Снять все") { plan.paths.subtract(filtered.map(\.id)) }
        Spacer()
        TextField("Фильтр по пути", text: $search).textFieldStyle(.roundedBorder).frame(width: 210)
      }
      Table(filtered) {
        TableColumn("✓") { file in
          Toggle(
            "",
            isOn: Binding(
              get: { plan.paths.contains(file.id) },
              set: { on in if on { plan.paths.insert(file.id) } else { plan.paths.remove(file.id) }
              })
          ).labelsHidden().toggleStyle(.checkbox)
        }.width(28)
        TableColumn("Путь") { file in
          Button {
            diff(SplitDiff(repo: git, path: file.id, base: "HEAD", revision: workingTree))
          } label: {
            Text(file.id).lineLimit(1).truncationMode(.middle).help(file.id)
          }.buttonStyle(.plain)
        }
        TableColumn("Статус") { file in Text(file.status).help(file.code) }.width(105)
        TableColumn("Расширение") { file in Text(file.ext) }.width(102)
        TableColumn("+ Строк") { file in Text(file.added).foregroundStyle(.green).monospacedDigit()
        }.width(68)
        TableColumn("− Строк") { file in Text(file.removed).foregroundStyle(.red).monospacedDigit()
        }.width(68)
      }.frame(minHeight: 142)
      Text("Коммит включает отмеченные файлы целиком. Нажмите на путь для сравнения с HEAD.").font(
        .callout
      ).foregroundStyle(.secondary)
    }
  }
  @ViewBuilder var optionsView: some View {
    switch op {
    case .stash:
      TextField("Stash message", text: $options.name)
      Toggle("Только индекс", isOn: $options.staged)
      Group {
        Toggle("Оставить подготовленные изменения в индексе", isOn: $options.keepIndex)
        Toggle("Включить неотслеживаемые файлы", isOn: $options.untracked).disabled(options.ignored)
        Toggle("Включить также игнорируемые файлы", isOn: $options.ignored)
      }.disabled(options.staged)
    case .fetch, .push, .pull:
      GroupBox("Удалённый репозиторий") {
        VStack(alignment: .leading, spacing: 12) {
          Picker("Сервер", selection: $options.remote) {
            if op == .fetch { Text("Все").tag("*") }
            if op == .push && options.tags {
              if options.remote.isEmpty { Text("Выберите сервер").tag("") }
            } else if op == .pull || (op == .push && revision == nil) {
              Text("По настройкам Git").tag("")
            }
            ForEach(remotes, id: \.self) { Text($0).tag($0) }
          }.onChange(of: options.remote) {
            options.ref = op == .fetch || branch == "HEAD" ? "" : branch
          }
          if op == .pull && options.remote.isEmpty && !upstreamName.isEmpty {
            Text("Отслеживаемая ветка: " + upstreamName).foregroundStyle(.secondary)
          }
          if !options.remote.isEmpty && options.remote != "*" && !options.tagsOnly {
            HStack {
              TextField("Удалённая ветка", text: $options.ref)
              Menu("Выбрать ветку") {
                if op == .fetch { Button("Все ветки") { options.ref = "" } }
                ForEach(refs.filter { $0.hasPrefix(options.remote + "/") }, id: \.self) { item in
                  Button(item) { options.ref = String(item.dropFirst(options.remote.count + 1)) }
                }
              }.fixedSize()
            }
          }
        }.frame(maxWidth: .infinity, alignment: .leading).padding(8)
      }
      if op == .push {
        pushOptions
      } else {
        GroupBox("Параметры") {
          VStack(alignment: .leading, spacing: 10) {
            if op == .pull {
              Picker("Обновление", selection: $options.pullMode) {
                Text("Только Fast Forward").tag("--ff-only")
                Text("Merge").tag("--ff")
                Text("Merge без Fast Forward").tag("--no-ff")
                Text("Rebase").tag("--rebase")
              }
              Toggle("Squash", isOn: $options.squash).disabled(options.pullMode != "--ff")
              Toggle("Без коммита слияния", isOn: $options.noCommit)
                .disabled(options.pullMode != "--ff" && options.pullMode != "--no-ff")
              if options.pullMode == "--ff" && options.noCommit && !options.squash {
                Text(
                  "Fast Forward всё равно может переместить ветку. Для просмотра перед коммитом выберите Merge без Fast Forward."
                )
                .font(.caption).foregroundStyle(.secondary)
              }
            }
            Toggle("Удалить устаревшие удалённые ссылки (prune)", isOn: $options.prune)
            Toggle("Загрузить все теги", isOn: $options.tags)
            if op == .fetch { Toggle("Проверить без изменений", isOn: $options.dry) }
          }.frame(maxWidth: .infinity, alignment: .leading).padding(8)
        }
      }
    case .checkout, .merge, .rebase:
      GroupBox("Источник") {
        VStack(alignment: .leading, spacing: 10) {
          Picker("Ветка", selection: $options.target) {
            Text(revision == nil ? "Выберите ветку" : "Выбранный коммит").tag("")
            Section("Локальные") {
              ForEach(localBranches, id: \.self) { item in
                Text(item + (item == branch ? " (текущая)" : "")).tag("refs/heads/" + item)
              }
            }
            Section("Удалённые") {
              ForEach(refs, id: \.self) { item in Text(item).tag("refs/remotes/" + item) }
            }
          }.onChange(of: options.target) {
            let path = String(options.target.dropFirst("refs/remotes/".count))
            options.name =
              options.target.hasPrefix("refs/remotes/")
              ? String(path.drop(while: { $0 != "/" }).dropFirst()) : ""
          }
          if op == .checkout && options.target.hasPrefix("refs/remotes/") {
            TextField("Создать отслеживающую ветку", text: $options.name)
            if localBranches.contains(options.name) {
              Text("Такая ветка уже есть. Выберите её в разделе «Локальные» или измените имя.")
                .foregroundStyle(.orange)
            }
          } else if op == .checkout && options.target.isEmpty && revision != nil {
            TextField("Новая ветка (пусто — detached HEAD)", text: $options.name)
          }
        }.padding(8)
      }
    case .branch, .tag:
      TextField(op == .tag ? "Имя тега" : "Название новой ветки", text: $options.name)
      if op == .tag {
        Text(
          "Тег создаётся локально. Чтобы отправить его на сервер, откройте Push и включите «Отправить теги»."
        )
        .font(.callout).foregroundStyle(.secondary)
      }
      if op == .branch { Toggle("Переключиться после создания", isOn: $options.switchAfter) }
    case .reset:
      Picker("Режим", selection: $options.reset) {
        Text("Soft — сохранить индекс и файлы").tag("--soft")
        Text("Mixed — сбросить индекс, сохранить файлы").tag("--mixed")
        Text("Hard — перезаписать индекс и файлы").tag("--hard")
      }
      if options.reset == "--hard" {
        Text("Незакоммиченные изменения могут быть безвозвратно потеряны.").foregroundStyle(.red)
      }
    case .drop:
      Text(
        "Удаление из текущей ветки. Для последнего коммита изменения останутся в индексе. Для более раннего последующие коммиты будут перенесены через rebase. Перед операцией создаётся резервная ветка."
      ).fixedSize(horizontal: false, vertical: true)
    case .revert, .pick:
      if let revision, revision.parents.count > 1 {
        Picker("Основной родитель", selection: $options.mainline) {
          ForEach(revision.parents.indices, id: \.self) { i in
            Text(String(revision.parents[i].prefix(12))).tag(i + 1)
          }
        }
      }
      Text(
        op == .pick
          ? "Применить изменения к текущей ветке." : "Создать обратный коммит в текущей ветке.")
    default: EmptyView()
    }
  }
  var pushOptions: some View {
    GroupBox("Параметры") {
      VStack(alignment: .leading, spacing: 10) {
        Toggle("Отправить теги", isOn: $options.tags)
          .disabled(localTags.isEmpty)
          .onChange(of: options.tags) {
            if options.tags {
              autoSelectedRemote = options.remote.isEmpty && remotes.count == 1
              if autoSelectedRemote { options.remote = remotes[0] }
            } else if autoSelectedRemote {
              options.remote = ""
            }
            options.tagsOnly = options.tags && revision == nil && branch == "HEAD"
          }
        if localTags.isEmpty && !busy {
          Text("В этом репозитории нет локальных тегов.").foregroundStyle(.secondary)
        } else if options.tags {
          Picker("Тег", selection: $options.pushTag) {
            if localTags.count > 1 {
              Text("Выберите тег").tag("")
              Text("Все локальные теги (\(localTags.count))").tag("*")
              Divider()
            }
            ForEach(localTags, id: \.self) { tag in Text(tag).tag(tag) }
          }
          if revision == nil {
            Toggle("Только теги, без ветки", isOn: $options.tagsOnly)
          }
          if options.pushTag == "*" {
            Text("Будут отправлены все теги репозитория, включая теги с других веток.")
              .font(.callout).foregroundStyle(.secondary)
          }
        }
      }.frame(maxWidth: .infinity, alignment: .leading).padding(8)
    }
  }
  func load() {
    busy = true
    error = ""
    let repo = git
    let operation = op
    Task {
      defer { busy = false }
      do {
        let data = try await Task.detached {
          let position = repo.position
          let files = operation == .commit ? try repo.commitFiles() : []
          let msg = operation == .commit ? (try? repo.run(["log", "-1", "--format=%B"])) ?? "" : ""
          let remotes = try repo.run(["remote"]).split(separator: "\n").map(String.init)
          let refs = try repo.run(["for-each-ref", "--format=%(refname:strip=2)", "refs/remotes"])
            .split(separator: "\n").map(String.init)
          let locals = try repo.run(["for-each-ref", "--format=%(refname:strip=2)", "refs/heads"])
            .split(separator: "\n").map(String.init)
          let tags =
            operation == .push
            ? try repo.run([
              "for-each-ref", "--sort=-creatordate", "--format=%(refname:strip=2)", "refs/tags",
            ]).split(separator: "\n").map(String.init) : []
          let upstream =
            operation == .pull
            ? try repo.run([
              "for-each-ref", "--format=%(upstream:short)", "refs/heads/" + repo.branchName,
            ])
            .trimmingCharacters(in: .newlines) : ""
          return (position, files, msg, remotes, refs, repo.branchName, locals, upstream, tags)
        }.value
        let initial = position.isEmpty
        position = data.0
        files = data.1
        previous = data.2.trimmingCharacters(in: .newlines)
        remotes = data.3
        refs = data.4.filter { !$0.hasSuffix("/HEAD") }
        localBranches = data.6
        localTags = data.8
        branch = data.5
        if initial {
          plan.paths = Set(files.filter { $0.code.first != " " && $0.code != "??" }.map(\.id))
          options.remote =
            remotes.contains("origin") ? "origin" : remotes.first ?? (op == .fetch ? "*" : "")
          if op == .pull || (op == .push && revision == nil) { options.remote = "" }
          if op == .push && branch != "HEAD" { options.ref = branch }
          if localTags.count == 1 { options.pushTag = localTags[0] }
          if op == .pull { upstreamName = data.7 }
        } else {
          plan.paths.formIntersection(files.map(\.id))
        }
      } catch { self.error = error.localizedDescription }
    }
  }
  func prepare() {
    error = ""
    do {
      if op == .commit {
        if createBranch && branchInput.isEmpty || setAuthor && author.isEmpty {
          throw Failure("Заполните выбранные поля.")
        }
        plan.author = setAuthor ? author : ""
        plan.date = setDate ? date : nil
        plan.branch = createBranch ? branchInput : ""
        if !plan.amend && !createBranch {
          execute()
          return
        }
        preview =
          (plan.amend ? "Заменить последний коммит. " : "")
          + (createBranch ? "Создать ветку " + branchInput : "") + "\nФайлов: "
          + String(plan.paths.count)
      } else if (op == .fetch || op == .push) && remotes.isEmpty {
        throw Failure("В этом проекте нет удалённых репозиториев.")
      } else if op == .checkout && options.target.hasPrefix("refs/remotes/")
        && localBranches.contains(options.name)
      {
        throw Failure("Локальная ветка уже существует.")
      } else if op == .drop {
        preview = "Удалить из ветки " + branch + " коммит " + (revision?.id ?? "") + "?"
      } else {
        preview = "git " + (try options.command(op, revision)).joined(separator: " ")
        if op == .push && options.tags {
          let tags = options.pushTag == "*" ? "все локальные теги" : "тег «\(options.pushTag)»"
          let scope = options.tagsOnly ? "без изменения веток" : "вместе с веткой «\(options.ref)»"
          preview = "Отправить \(tags) на \(options.remote) \(scope)?\n\n" + preview
        }
        if options.reset == "--hard" { preview += "\nНесохранённые изменения могут быть потеряны." }
      }
      confirm = true
    } catch { self.error = error.localizedDescription }
  }
  func execute() {
    busy = true
    let repo = git
    let operation = op
    let rev = revision
    let params = options
    let commit = plan
    let expected = position
    Task {
      do {
        try await Task.detached {
          guard repo.position == expected else {
            throw Failure("HEAD изменился. Откройте окно заново.")
          }
          if [.fetch, .push, .pull].contains(operation), !params.tagsOnly, !params.ref.isEmpty,
            !params.remote.isEmpty, params.remote != "*"
          {
            _ = try repo.run(["check-ref-format", "refs/heads/" + params.ref])
          }
        }.value
        if operation == .commit {
          _ = try await runTransfer(repo, ["commit"]) {
            try commit.execute(repo, expected: expected)
          }
        } else if operation == .drop, let rev {
          _ = try await runTransfer(repo, ["drop", rev.id]) {
            try repo.dropLocal(rev.id, expected: expected)
          }
        } else {
          _ = try await runTransfer(repo, params.command(operation, rev))
        }
        close()
        NotificationCenter.default.post(name: .repositoryChanged, object: repo.root.path)
      } catch {
        self.error = error.localizedDescription
        busy = false
        NotificationCenter.default.post(name: .repositoryChanged, object: repo.root.path)
      }
    }
  }
}

extension Delegate {
  func dialog(_ git: Git, _ op: Operation, _ revision: Revision? = nil) {
    let w = NSWindow(
      contentRect: NSRect(x: 0, y: 0, width: 900, height: 630),
      styleMask: [.titled, .closable, .resizable, .miniaturizable], backing: .buffered, defer: false
    )
    w.isReleasedWhenClosed = false
    windows.append(w)
    w.delegate = self
    w.contentViewController = NSHostingController(
      rootView: Dialog(
        git: git, op: op, revision: revision, close: { [weak w] in w?.close() },
        diff: { [weak self] view in self?.window(view.path + " — Diff", view) }))
    w.title = op.rawValue + " — " + git.root.lastPathComponent
    let availableHeight = (NSScreen.main?.visibleFrame.height ?? 760) - 60
    if op == .commit {
      w.setContentSize(NSSize(width: 930, height: min(660, availableHeight)))
    } else if op.hasRemoteOptions {
      let height: CGFloat = op == .pull || revision != nil ? 460 : 420
      w.setContentSize(NSSize(width: 580, height: min(height, availableHeight)))
    }
    w.center()
    w.makeKeyAndOrderFront(nil)
    NSApp.activate()
  }
}
