import AppKit

func check(
  _ value: @autoclosure () throws -> Bool, _ label: String,
  file: StaticString = #fileID, line: UInt = #line
) throws {
  guard try value() else { throw Failure("\(file):\(line) • \(label)") }
}

func rejects<T>(_ label: String, _ body: () throws -> T) throws {
  do { _ = try body() } catch { return }
  throw Failure("Ожидался отказ • " + label)
}

extension Git {
  func command(_ args: String...) throws -> String {
    try run(args).trimmingCharacters(in: .newlines)
  }
  func write(_ file: String, _ content: String) throws {
    let path = root.appendingPathComponent(file)
    try FileManager.default.createDirectory(
      at: path.deletingLastPathComponent(), withIntermediateDirectories: true)
    try content.write(to: path, atomically: true, encoding: .utf8)
  }
  func has(_ file: String) -> Bool {
    FileManager.default.fileExists(atPath: root.appendingPathComponent(file).path)
  }
  func identity() throws {
    _ = try run(["config", "user.name", "LehandGit Test"])
    _ = try run(["config", "user.email", "test@example.invalid"])
  }
  func revision(_ ref: String = "HEAD") throws -> Revision {
    guard let r = try history(ref, offset: 0).first else { throw Failure("Нет версии " + ref) }
    return r
  }
  @discardableResult
  func perform(_ args: [String]) throws -> String {
    try transfer(args, progress: { _ in }, files: { _, _ in })
  }
  @discardableResult
  func op(_ operation: Operation, _ options: Options = Options(), _ rev: Revision? = nil) throws
    -> String
  {
    try perform(options.command(operation, rev))
  }
  @discardableResult
  func save(_ path: String, _ text: String = "data\n") throws -> Revision {
    try write(path, text)
    _ = try run(Action.add.args(path: path))
    try perform(["commit", "-m", "Change " + path])
    return try revision()
  }
}

extension Tests {
  @MainActor static func scenarios() async throws {
    let tmp = FileManager.default.temporaryDirectory.appendingPathComponent(
      "LehandGit # + & " + UUID().uuidString)
    let manager = FileManager.default
    try manager.createDirectory(at: tmp, withIntermediateDirectories: true)
    defer { try? manager.removeItem(at: tmp) }
    func make(_ name: String, empty: Bool = false) throws -> Git {
      let root = tmp.appendingPathComponent(name, isDirectory: true)
      try manager.createDirectory(at: root, withIntermediateDirectories: true)
      let repo = Git(root: root.resolvingSymlinksInPath())
      try repo.perform(repo.createCommand())
      _ = try repo.run(["symbolic-ref", "HEAD", "refs/heads/main"])
      try repo.identity()
      if !empty { try repo.save("readme", "base\n") }
      return repo
    }
    try historyAndDiff(make("история", empty: true))
    print("✓ 251 коммит, страницы журнала, сравнение версий, UTF-8, ограничение 8 МБ и отмена")
    try files(make("файлы", empty: true))
    print("✓ Init, Add, Unstage до первого коммита, Commit, Sign-off, Diff, Blame, RefLog")
    try branches(make("ветки"))
    print("✓ Ветки, теги, detached HEAD, Merge, Cherry-pick, Revert и Rebase")
    try resetAndDrop(make("сброс"))
    print("✓ Reset Soft, Mixed и Hard, удаление промежуточного коммита, резервная ветка")
    try stashes(make("тайник"))
    print("✓ Stash, Apply, List, Keep Index, Staged, Untracked и Ignored")
    try conflicts(make("конфликт"))
    print("✓ Конфликты, отказ от коммита и защита от устаревшего HEAD")
    try remote(make("автор"), parent: Git(root: tmp))
    print("✓ Clone, Push выбранного коммита, Fetch, Prune, Tags, Dry Run и режимы Pull")
    try await finder(make("значки"))
    print("✓ Finder, URL команд, настройки, значки, снимки статуса и фоновый монитор")
  }

  static func files(_ g: Git) throws {
    try rejects("повторный init") { try g.createCommand() }
    let path = "путь с пробелами/[a]*.txt"
    try g.write(path, "a\nb\n")
    try g.write("путь с пробелами/abc.txt", "no\n")
    _ = try g.run(Action.add.args(path: path))
    try check(try g.run(["ls-files", "-z"]) == path + "\0", "literal path")
    try g.perform(Action.unstage.args(path: path))
    try check(try g.command("ls-files").isEmpty && g.has(path), "unstage unborn")
    _ = try g.run(["add", "-A"])
    try g.perform(Action.unstage.args(path: "."))
    try check(try g.command("ls-files").isEmpty && g.has(path), "unstage all")
    var plan = CommitPlan()
    plan.paths = [path]
    plan.message = "first"
    plan.signoff = true
    _ = try plan.execute(g, expected: g.position)
    try check(
      try g.command("log", "-1", "--format=%B").contains("Signed-off-by: LehandGit Test"), "signoff"
    )
    try check(try g.run(Action.blame.args(path: path)).contains("LehandGit Test"), "blame")
    try check(try g.run(Action.reflog.args(path: "")).contains("first"), "reflog")
    try g.write(path, "a\nc\nd\n")
    try check(try g.run(Action.diff.args(path: path)).contains("+c"), "file diff")
    let entry = try g.commitFiles().first { $0.id == path }
    try check(entry?.added == "2" && entry?.removed == "1", "numstat")
    _ = try g.run(Action.add.args(path: path))
    try g.write(path, "unstaged\n")
    try g.perform(["commit", "-m", "index"])
    try check(try g.command("show", "HEAD:" + path) == "a\nc\nd", "index vs disk")
    try check(try g.compare(path, from: "HEAD", to: workingTree).right == ["unstaged"], "disk diff")
    try Data([0, 1, 2]).write(to: g.root.appendingPathComponent("binary"))
    try rejects("binary comparison") { try g.compare("binary", from: nil, to: workingTree) }
    try rejects("path traversal") { try g.compare("../file", from: nil, to: workingTree) }
    try g.write("old", "abc")
    _ = try g.run(["add", "old"])
    try g.perform(["commit", "-m", "staged"])
    _ = try g.run(["mv", "old", "new"])
    plan.paths = ["old", "new"]
    plan.message = "rename"
    _ = try plan.execute(g, expected: g.position)
    try check(try g.command("show", "HEAD:new") == "abc" && !g.has("old"), "rename")
  }

  static func branches(_ g: Git) throws {
    let base = try g.revision()
    try g.op(.branch, Options(name: "side"))
    let side = try g.save("side.txt")
    try g.op(.tag, Options(name: "v1"), base)
    try check(try g.command("rev-parse", "v1") == base.id, "tag at revision")
    try g.op(.checkout, Options(), base)
    try check(g.branchName == "HEAD" && g.head == base.id, "detach")
    try g.op(.checkout, Options(name: "work"), base)
    try g.op(.pick, Options(), side)
    try check(g.has("side.txt"), "cherry-pick")
    try g.op(.revert, Options(), try g.revision())
    try check(!g.has("side.txt"), "revert")
    try g.op(.checkout, Options(target: "refs/heads/main"))
    let other = try g.save("ours.txt")
    try g.op(.merge, Options(target: "refs/heads/side"))
    let merge = try g.revision()
    try check(merge.parents == [other.id, side.id] && g.has("side.txt"), "merge parents")
    try check(try g.details(merge.id).0 == ["A side.txt"], "first-parent diff")
    try g.op(.revert, Options(mainline: 1), merge)
    try check(!g.has("side.txt") && g.has("ours.txt"), "revert -m")
    try g.op(.pick, Options(mainline: 1), merge)
    try check(g.has("side.txt"), "pick -m")
    try g.op(.branch, Options(name: "topic", switchAfter: false), base)
    try check(g.branchName == "main", "branch without checkout")
    try g.op(.checkout, Options(target: "refs/heads/topic"))
    try g.save("topic.txt")
    try g.op(.rebase, Options(target: "refs/heads/main"))
    try check(
      try g.command("rev-parse", "HEAD^") == g.command("rev-parse", "main"), "rebase parent")
    try check(g.has("topic.txt") && g.has("side.txt"), "rebase tree")
    try rejects("option as branch") { try g.op(.branch, Options(name: "--help")) }
  }

  static func resetAndDrop(_ g: Git) throws {
    let base = try g.revision()
    let tip = try g.save("readme", "edited\n")
    for mode in ["--soft", "--mixed", "--hard"] {
      try g.op(.reset, Options(reset: mode), base)
      let status = try g.command("status", "--porcelain")
      try check(
        g.head == base.id
          && status == (mode == "--soft" ? "M  readme" : mode == "--mixed" ? " M readme" : ""), mode
      )
      try g.op(.reset, Options(reset: "--hard"), tip)
    }
    let mid = try g.save("middle")
    let last = try g.save("last")
    _ = try g.dropLocal(mid.id, expected: g.position)
    try check(g.has("last") && !g.has("middle"), "middle delete")
    try check(try g.command("rev-parse", "HEAD^") == tip.id, "parent after delete")
    try check(
      try g.command("branch", "--contains", last.id).contains("backup/before-drop-"), "backup ref")
    try rejects("root drop") { try g.dropLocal(base.id, expected: g.position) }
    try g.write("dirty", "untracked")
    try rejects("dirty drop") { try g.dropLocal(g.head!, expected: g.position) }
  }

  static func stashes(_ g: Git) throws {
    try g.write("readme", "save\n")
    try g.write("new", "file")
    try g.op(.stash, Options(name: "both"))
    try check(try g.run(Action.list.args(path: "")).contains("both") && !g.has("new"), "stash list")
    try g.perform(Action.apply.args(path: ""))
    try check(try g.command("diff").contains("+save") && g.has("new"), "stash apply")
    _ = try g.run(["add", "readme"])
    try g.op(.stash, Options(name: "keep", keepIndex: true))
    try check(try g.command("status", "--porcelain") == "M  readme", "keep index")
    try g.write("other", "unstaged")
    try g.op(.stash, Options(name: "staged", staged: true))
    try check(try g.command("status", "--porcelain") == "?? other", "stash staged")
    try g.save(".gitignore", "*.tmp\n")
    try g.write("ignored.tmp", "ignored")
    try g.op(.stash, Options(name: "regular", untracked: false))
    try check(g.has("other") && g.has("ignored.tmp"), "regular stash")
    try g.op(.stash, Options(name: "all", ignored: true))
    try check(!g.has("other") && !g.has("ignored.tmp"), "stash all")
    try g.perform(Action.apply.args(path: ""))
    try check(g.has("other") && g.has("ignored.tmp"), "restore all")
  }

  static func conflicts(_ g: Git) throws {
    let before = g.position
    try g.op(.branch, Options(name: "conflict"))
    try g.save("readme", "one\n")
    try g.op(.checkout, Options(target: "refs/heads/main"))
    try g.save("readme", "two\n")
    try g.write("new", "new")
    let plan = CommitPlan(message: "test", paths: ["new"])
    try rejects("stale commit") { try plan.execute(g, expected: before) }
    try rejects("merge conflict") { try g.op(.merge, Options(target: "refs/heads/conflict")) }
    let conflict = try g.snapshot()
    try check(
      try conflict.states["readme"] == "Conflict" && conflict.badge(for: g.root.path) == "Conflict"
        && g.snapshot(summaryOnly: true).badge(for: g.root.path) == "Conflict", "conflict badge")
    try rejects("unresolved commit") { try plan.execute(g, expected: g.position) }
    _ = try g.run(["merge", "--abort"])
    try check(try g.command("show", "HEAD:readme") == "two", "merge abort")
  }
}
