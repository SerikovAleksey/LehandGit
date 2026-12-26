import Foundation

struct CommitFile: Identifiable {
  let id: String
  let code: String
  let added: String
  let removed: String
  var ext: String { (id as NSString).pathExtension }
  var status: String {
    switch code {
    case "??": return "Новый"
    case "DD", "AA": return "Конфликт"
    default:
      if code.contains("U") { return "Конфликт" }
      if code.contains("D") { return "Удалён" }
      if code.contains("A") { return "Добавлен" }
      return "Изменён"
    }
  }
}

struct CommitPlan {
  var message = ""
  var amend = false
  var author = ""
  var date: Date?
  var branch = ""
  var signoff = false
  var paths = Set<String>()
  func execute(_ git: Git, expected: String) throws -> String {
    guard !message.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty, amend || !paths.isEmpty
    else { throw Failure("Введите сообщение и выберите файлы.") }
    guard git.position == expected else {
      throw Failure("Ветка или HEAD изменились. Обновите список.")
    }
    let files = try git.commitFiles()
    guard paths.isSubset(of: Set(files.map(\.id))),
      !files.contains(where: { $0.status == "Конфликт" })
    else { throw Failure("Обновите список файлов и проверьте конфликты.") }
    var args = ["commit", "--only", "-m", message]
    if amend { args.append("--amend") }
    if signoff { args.append("--signoff") }
    if !author.isEmpty {
      guard author.range(of: "^.+ <[^<>]+>$", options: .regularExpression) != nil else {
        throw Failure("Укажите автора в формате Имя <email>.")
      }
      args += ["--author", author]
    }
    if let date { args += ["--date", ISO8601DateFormatter().string(from: date)] }
    if !branch.isEmpty {
      guard !branch.hasPrefix("-") else { throw Failure("Недопустимое имя ветки.") }
      _ = try git.run(["check-ref-format", "--branch", branch])
      _ = try git.run(["switch", "-c", branch])
    }
    let new = files.filter { $0.code == "??" && paths.contains($0.id) }.map(\.id)
    if !new.isEmpty { _ = try git.run(["add", "-N", "--"] + new) }
    return try git.run(args + ["--"] + paths.sorted())
  }
}

extension Git {
  var branchName: String {
    (try? run(["symbolic-ref", "--short", "HEAD"]).trimmingCharacters(in: .newlines)) ?? "HEAD"
  }
  var position: String { branchName + " · " + (head ?? "") }
  func commitFiles() throws -> [CommitFile] {
    let status = try run([
      "status", "--porcelain=v1", "-z", "--no-renames", "--untracked-files=all",
    ])
    var stats = [String: (String, String)]()
    let base = head
    let options = ["diff", "--no-ext-diff", "--no-textconv", "--numstat", "--no-renames", "-z"]
    if let base {
      for row in try run(options + [base, "--"]).split(separator: "\0") {
        let parts = row.split(separator: "\t", maxSplits: 2).map(String.init)
        if parts.count == 3 { stats[parts[2]] = (parts[0], parts[1]) }
      }
    }
    return status.split(separator: "\0").compactMap { entry in
      guard entry.count > 3 else { return nil }
      let code = String(entry.prefix(2))
      let path = String(entry.dropFirst(3))
      var pair = stats[path] ?? ("0", "0")
      if code == "??" || base == nil {
        let url = root.appendingPathComponent(path)
        if let info = try? url.resourceValues(forKeys: [.isRegularFileKey, .fileSizeKey]),
          info.isRegularFile == true, (info.fileSize ?? 0) < 8_388_608,
          let data = try? Data(contentsOf: url), !data.contains(0)
        {
          pair = (
            String(data.filter { $0 == 10 }.count + (data.last == 10 || data.isEmpty ? 0 : 1)), "0"
          )
        } else {
          pair = ("—", "—")
        }
      }
      return CommitFile(id: path, code: code, added: pair.0, removed: pair.1)
    }
  }
  func localIDs() throws -> Set<String> {
    let raw = try run(["rev-list", "--branches", "--not", "--remotes"])
    return Set(raw.split(separator: "\n").map(String.init))
  }
  func dropLocal(_ id: String, expected: String) throws -> String {
    guard position == expected, branchName != "HEAD", try localIDs().contains(id),
      try run(["status", "--porcelain"]).isEmpty
    else { throw Failure("Нужны чистая рабочая копия и локальный коммит текущей ветки.") }
    _ = try run(["merge-base", "--is-ancestor", id, "HEAD"])
    let range = try run(["rev-list", "--parents", id + "^..HEAD"]).split(separator: "\n")
    guard range.allSatisfy({ $0.split(separator: " ").count == 2 }),
      range.contains(where: { $0.hasPrefix(id + " ") })
    else { throw Failure("Удаление доступно только для линейной истории с родителем.") }
    let backup = "backup/before-drop-" + String(UUID().uuidString.prefix(8))
    _ = try run(["branch", backup, "HEAD"])
    do {
      if head == id {
        _ = try run(["reset", "--soft", id + "^"])
      } else {
        _ = try run(["rebase", "--onto", id + "^", id])
      }
      return "Резервная ветка " + backup
    } catch { throw Failure("Резервная ветка " + backup + "\n" + error.localizedDescription) }
  }
}

enum Operation: String, CaseIterable {
  case commit = "Commit…"
  case stash = "Stash Changes…"
  case fetch = "Fetch…"
  case pull = "Pull…"
  case push = "Push…"
  case merge = "Merge to current branch…"
  case reset = "Reset…"
  case checkout = "Switch / Checkout…"
  case branch = "Create Branch at this Version…"
  case tag = "Create Tag…"
  case rebase = "Rebase…"
  case revert = "Revert…"
  case pick = "Cherry-pick…"
  case drop = "Delete local commit…"
  case compare = "Compare with Working Tree"
  case copy = "Скопировать хеш"
  var image: String {
    switch self {
    case .commit: return "checkmark.circle"
    case .stash: return "archivebox"
    case .fetch: return "arrow.down.circle"
    case .pull: return "arrow.down.to.line"
    case .push: return "arrow.up.to.line"
    case .merge: return "arrow.triangle.merge"
    case .reset: return "backward.end"
    case .checkout: return "arrow.left.arrow.right"
    case .branch: return "arrow.triangle.branch"
    case .tag: return "tag"
    case .rebase: return "arrow.triangle.pull"
    case .revert: return "arrow.uturn.backward"
    case .pick: return "hand.point.up.left"
    case .drop: return "trash"
    case .compare: return "rectangle.split.2x1"
    case .copy: return "doc.on.doc"
    }
  }
}

struct Options {
  var name = ""
  var remote = ""
  var ref = ""
  var target = ""
  var pullMode = "--ff-only"
  var squash = false
  var noCommit = false
  var keepIndex = false
  var untracked = true
  var staged = false
  var ignored = false
  var prune = false
  var tags = false
  var pushTag = ""
  var tagsOnly = false
  var dry = false
  var switchAfter = true
  var reset = "--mixed"
  var mainline = 1
  func command(_ op: Operation, _ revision: Revision?) throws -> [String] {
    let id = revision?.id ?? "HEAD"
    let line = (revision?.parents.count ?? 0) > 1 ? ["-m", String(mainline)] : []
    let onlyTags = op == .push && tags && tagsOnly
    guard !name.hasPrefix("-"), onlyTags || !ref.hasPrefix("-"), !remote.hasPrefix("-") else {
      throw Failure("Проверьте имя.")
    }
    switch op {
    case .stash:
      return ["stash", "push"]
        + (staged
          ? ["--staged"]
          : (keepIndex ? ["--keep-index"] : [])
            + (ignored ? ["--all"] : untracked ? ["--include-untracked"] : []))
        + (name.isEmpty ? [] : ["-m", name])
    case .fetch:
      guard !remote.isEmpty else { throw Failure("Нет удалённых репозиториев.") }
      let flags = (prune ? ["--prune"] : []) + (tags ? ["--tags"] : []) + (dry ? ["--dry-run"] : [])
      return ["fetch"] + flags
        + (remote == "*"
          ? ["--all"]
          : [remote]
            + (ref.isEmpty ? [] : ["refs/heads/" + ref + ":refs/remotes/" + remote + "/" + ref]))
    case .pull:
      var args = ["pull", pullMode]
      if pullMode == "--ff" || pullMode == "--no-ff" { args.append("--no-rebase") }
      if noCommit && (pullMode == "--ff" || pullMode == "--no-ff") { args.append("--no-commit") }
      if squash && pullMode == "--ff" { args.append("--squash") }
      if tags { args.append("--tags") }
      if prune { args.append("--prune") }
      if !remote.isEmpty {
        guard !ref.isEmpty else { throw Failure("Выберите удалённую ветку.") }
        args += ["--", remote, "refs/heads/" + ref]
      }
      return args
    case .push:
      if remote.isEmpty && revision == nil && !tags { return ["push"] }
      guard !remote.isEmpty else { throw Failure("Выберите сервер.") }
      var args = ["push"]
      if tags {
        guard !pushTag.isEmpty else { throw Failure("Выберите тег или все локальные теги.") }
        args.append(pushTag == "*" ? "--tags" : "--no-follow-tags")
      }
      args.append(remote)
      // An explicit tag refspec or --tags suppresses Git's default branch push.
      if !onlyTags {
        guard !ref.isEmpty else { throw Failure("Выберите удалённую ветку.") }
        args.append(id + ":refs/heads/" + ref)
      }
      if tags && pushTag != "*" {
        let tag = "refs/tags/" + pushTag
        args.append(tag + ":" + tag)
      }
      return args
    case .merge, .rebase:
      let base = target.isEmpty ? revision?.id : target
      guard let base, !base.hasPrefix("-") else { throw Failure("Выберите ветку.") }
      return op == .merge ? ["merge", "--no-edit", "--", base] : ["rebase", base]
    case .reset: return ["reset", reset, id]
    case .checkout:
      if target.hasPrefix("refs/heads/") {
        return ["switch", "--", String(target.dropFirst("refs/heads/".count))]
      }
      if target.hasPrefix("refs/remotes/") {
        guard !name.isEmpty else { throw Failure("Введите имя локальной ветки.") }
        return ["switch", "--track", "-c", name, target]
      }
      guard revision != nil else { throw Failure("Выберите ветку.") }
      return name.isEmpty ? ["switch", "--detach", id] : ["switch", "-c", name, id]
    case .branch, .tag:
      guard !name.isEmpty else { throw Failure("Введите имя.") }
      if op == .tag { return ["tag", name, id] }
      return switchAfter ? ["switch", "-c", name, id] : ["branch", name, id]
    case .revert: return ["revert", "--no-edit"] + line + [id]
    case .pick: return ["cherry-pick"] + line + [id]
    default: throw Failure("Операция недоступна")
    }
  }
}

extension Action {
  var operation: Operation? {
    switch self {
    case .commit: return .commit
    case .stash: return .stash
    case .fetch: return .fetch
    case .pull: return .pull
    case .push: return .push
    case .checkout: return .checkout
    case .branch: return .branch
    case .tag: return .tag
    case .merge: return .merge
    case .rebase: return .rebase
    default: return nil
    }
  }

  func args(path: String) -> [String] {
    switch self {
    case .diff: return ["diff", "--no-ext-diff", "--no-textconv", "--", path]
    case .add: return ["add", "--", path]
    // A path-limited reset also works on an unborn branch and never changes the worktree.
    case .unstage: return ["reset", "--", path]
    case .apply: return ["stash", "apply"]
    case .list: return ["stash", "list"]
    case .reflog: return ["reflog", "-100"]
    case .blame: return ["blame", "--", path]
    default: return []
    }
  }
}

extension Git {
  func createCommand() throws -> [String] {
    guard !FileManager.default.fileExists(atPath: root.appendingPathComponent(".git").path)
    else { throw Failure("Здесь уже есть репозиторий.") }
    return ["init"]
  }

  func cloneCommand(source: String, name: String) throws -> [String] {
    let source = source.trimmingCharacters(in: .whitespacesAndNewlines)
    let name = name.trimmingCharacters(in: .whitespacesAndNewlines)
    guard !source.isEmpty, !source.hasPrefix("-"), !name.isEmpty, !name.hasPrefix("-"),
      !name.contains("/"), name != ".", name != "..", !name.contains("\0"), !source.contains("\0")
    else { throw Failure("Проверьте источник и имя новой папки.") }
    let destination = root.appendingPathComponent(name, isDirectory: true)
    guard !FileManager.default.fileExists(atPath: destination.path) else {
      throw Failure("Такая папка уже существует.")
    }
    return [
      "-c", "protocol.allow=never", "-c", "protocol.https.allow=always", "-c",
      "protocol.ssh.allow=always", "-c", "protocol.file.allow=always", "clone", "--", source, name,
    ]
  }
}
