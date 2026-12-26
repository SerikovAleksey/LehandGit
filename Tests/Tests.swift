import Foundation

@main
struct Tests {
  @MainActor
  static func main() async {
    defer { try? FileManager.default.removeItem(at: Shared.directory) }
    do {
      try original()
      print(
        "✓ История, граф слияния, clone, сравнение, доверие, commit, amend, checkout, push и pull")
      try await scenarios()
      print("Все тесты прошли.")
    } catch {
      FileHandle.standardError.write(Data("Ошибка теста: \(error.localizedDescription)\n".utf8))
      exit(1)
    }
  }

  static func original() throws {
    let directory = FileManager.default.temporaryDirectory.appendingPathComponent(
      "git тест #& " + UUID().uuidString, isDirectory: true)
    try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: directory) }
    let repo = Git(root: directory)
    _ = try repo.run(["init", "-b", "main"])
    _ = try repo.run(["config", "user.name", "Test"])
    _ = try repo.run(["config", "user.email", "test@example.invalid"])
    let file = directory.appendingPathComponent("Пример.txt")
    try "Привет".write(to: file, atomically: true, encoding: .utf8)
    let git = try Git.locate(file)
    precondition(git.root.resolvingSymlinksInPath() == directory.resolvingSymlinksInPath())
    let empty = try git.history("--all", offset: 0)
    precondition(empty.isEmpty)
    for args in [
      ["add", "-A"], ["commit", "-m", "Первый"], ["switch", "-c", "feature"],
      ["commit", "--allow-empty", "-m", "Second"], ["switch", "--", "main"],
    ] { _ = try git.run(args) }
    let all = try git.history("--all", offset: 0)
    let main = try git.history("refs/heads/main", offset: 0)
    let next = try git.history("--all", offset: 1)
    precondition(
      all.count == 2 && main.count == 1 && main.first?.subject == "Первый" && next.count == 1)
    let patch = try git.run(["show", "--stat", "--patch", main[0].id, "--"])
    precondition(patch.contains("+Привет"))
    _ = try git.run(["merge", "--no-ff", "feature", "-m", "Merge"])
    let rows = GraphRow.layout(try git.history("--all", offset: 0))
    precondition(rows.count == 3 && rows.first?.edges.count == 2 && rows[1].column == 1)
    let copy = directory.appendingPathComponent("copy")
    var transferLines = [String]()
    var transferFiles = [String]()
    _ = try git.transfer(
      ["clone", "--no-local", "--", directory.path, "copy"],
      progress: { transferLines.append($0) },
      files: { paths, _ in transferFiles = paths })
    precondition(!transferLines.isEmpty && transferFiles.contains("Пример.txt"))
    let clone = try Git.locate(copy)
    let clean = try clone.snapshot()
    precondition(clean.states["Пример.txt"] == "Normal")
    try "Изменение".write(
      to: copy.appendingPathComponent("Пример.txt"), atomically: true, encoding: .utf8)
    try "abc".write(to: copy.appendingPathComponent("new"), atomically: true, encoding: .utf8)
    let dirty = try clone.snapshot()
    precondition(dirty.states["Пример.txt"] == "Modified" && dirty.states["new"] == "Unversioned")
    _ = try clone.run(Action.add.args(path: copy.appendingPathComponent("new").path))
    let staged = try clone.snapshot()
    precondition(staged.states["new"] == "Added")
    let compare = try clone.compare("Пример.txt", from: "HEAD", to: workingTree)
    precondition(
      compare.left.count == 1 && compare.right.count == 1 && compare.lines.first?.changed == true)
    let added = try clone.compare("new", from: "HEAD", to: workingTree)
    precondition(
      added.left.isEmpty && added.lines.first?.old == nil && added.lines.first?.changed == true)
    let changes = try clone.workingFiles()
    precondition(changes.contains("M Пример.txt") && changes.contains("A new"))
    let list = try git.actions(all)
    precondition(list[main[0].id]?.contains("A") == true)
    let folderScope = Trust.scope(copy, setup: false)
    precondition(
      folderScope?.path == clone.root.standardizedFileURL.path
        && Trust.scope(file, setup: false)?.path == git.root.standardizedFileURL.path)
    let before = try clone.run(["rev-parse", "HEAD"]).trimmingCharacters(
      in: .whitespacesAndNewlines)
    _ = try clone.run(["add", "-A"])
    _ = try clone.run([
      "-c", "user.name=Test", "-c", "user.email=test@example.invalid", "commit", "-m", "change",
    ])
    let historyDiff = try clone.compare("Пример.txt", from: before, to: "HEAD")
    precondition(historyDiff.right == compare.right)
    try FileManager.default.removeItem(at: copy.appendingPathComponent("new"))
    let deleted = try clone.compare("new", from: "HEAD", to: workingTree)
    precondition(deleted.right.isEmpty && deleted.lines.first?.changed == true)
    let aligned = Comparison.align("a\nb\nc\n", "a\nw\nx\nc\n", patch: "@@ -2 +2,2 @@\n")
    precondition(
      aligned.lines.count == 4 && aligned.lines[2].old == nil && aligned.lines[3].old == 2
        && !aligned.lines[3].changed)
    let trusted = folderScope!
    Trust.remember(trusted)
    precondition(Trust.contains(trusted) && !Trust.contains(Trust.scope(file, setup: false)!))
    Trust.reset()
    precondition(!Trust.contains(trusted))
    _ = try clone.run(["config", "user.name", "Test"])
    _ = try clone.run(["config", "user.email", "test@example.invalid"])
    _ = try clone.run(["add", "-u"])
    try "one\ntwo".write(
      to: copy.appendingPathComponent("a b.swift"), atomically: true, encoding: .utf8)
    let candidates = try clone.commitFiles()
    precondition(
      candidates.contains { $0.id == "a b.swift" && $0.added == "2" && $0.ext == "swift" })
    var commit = CommitPlan()
    commit.paths = ["a b.swift"]
    commit.message = "selected only"
    commit.branch = "local-feature"
    commit.author = "Other Author <other@example.invalid>"
    commit.date = Date(timeIntervalSince1970: 1_700_000_000)
    _ = try commit.execute(clone, expected: clone.position)
    let stagedAfter = try clone.run(["diff", "--cached", "--name-only"])
    let recorded = try clone.run(["log", "-1", "--format=%an %at", "--name-only"])
    precondition(
      clone.branchName == "local-feature" && stagedAfter == "new\n"
        && recorded.contains("Other Author 1700000000") && !recorded.contains("new"))
    commit.branch = ""
    commit.amend = true
    commit.paths = []
    commit.message = "edited"
    _ = try commit.execute(clone, expected: clone.position)
    let stillStaged = try clone.run(["diff", "--cached", "--name-only"])
    precondition(stillStaged == "new\n")
    var opts = Options()
    opts.name = "save this"
    _ = try clone.run(opts.command(.stash, nil))
    let stashes = try clone.run(["stash", "list"])
    precondition(stashes.contains(opts.name))
    opts.remote = "origin"
    opts.ref = "main"
    opts.dry = true
    _ = try clone.run(opts.command(.fetch, nil))
    let locals = try clone.localIDs()
    precondition(locals.contains(clone.head!) && !locals.contains(before))
    let savedHead = clone.head!
    _ = try clone.dropLocal(savedHead, expected: clone.position)
    let backup = try clone.run(["branch", "--contains", savedHead])
    precondition(backup.contains("backup/before-drop-"))
    func perform(_ operation: Operation, _ options: Options) throws {
      let command = try options.command(operation, nil)
      _ = try clone.transfer(
        command, progress: { transferLines.append($0) },
        files: { paths, _ in transferFiles = paths })
    }
    var selection = Options()
    selection.target = "refs/heads/main"
    try perform(.checkout, selection)
    precondition(clone.branchName == "main")
    selection.target = "refs/remotes/origin/feature"
    selection.name = "test-feature"
    try perform(.checkout, selection)
    let upstream = try clone.run(["rev-parse", "--abbrev-ref", "@{u}"])
    precondition(clone.branchName == "test-feature" && upstream == "origin/feature\n")
    selection.target = "refs/heads/main"
    try perform(.merge, selection)
    selection.remote = "origin"
    selection.ref = "test-feature"
    try perform(.push, selection)
    try perform(.pull, selection)
    try perform(.fetch, selection)

  }
}
