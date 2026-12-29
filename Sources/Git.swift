import Foundation

struct Failure: LocalizedError {
  let message: String
  var errorDescription: String? { message }
  init(_ message: String) { self.message = message }
}

struct Revision: Identifiable {
  let id, author, date, refs, subject: String
  let parents: [String]
}

struct Git {
  let root: URL

  var head: String? {
    try? run(["rev-parse", "--verify", "HEAD"]).trimmingCharacters(in: .newlines)
  }

  // Trust and Git must use the same working directory. A link to a file is
  // itself a Git entry, whereas a link to a folder leads into that folder.
  static func directory(for url: URL) -> URL {
    var directory: ObjCBool = false
    if FileManager.default.fileExists(atPath: url.path, isDirectory: &directory),
      directory.boolValue
    {
      return URL(fileURLWithPath: url.path, isDirectory: true)
    }
    return url.deletingLastPathComponent()
  }

  static func locate(_ url: URL) throws -> Git {
    let directory = directory(for: url)
    var path = try Git(root: directory).run(["rev-parse", "--show-toplevel"])
    if path.last == "\n" { path.removeLast() }
    return Git(root: URL(fileURLWithPath: path, isDirectory: true))
  }

  func run(
    _ args: [String], progress: ((String) -> Void)? = nil, started: ((Process) -> Void)? = nil
  ) throws -> String {
    let p = Process()
    let pipe = Pipe()
    p.executableURL = URL(fileURLWithPath: "/usr/bin/git")
    p.currentDirectoryURL = root
    p.arguments = ["--no-pager", "-c", "color.ui=false", "-c", "core.quotepath=false"] + args
    var env = ProcessInfo.processInfo.environment
    env["GIT_TERMINAL_PROMPT"] = "0"
    // Only use literal pathspecs when passing file names. Stash invokes "git clean :/"
    // internally and needs Git to interpret its own pathspec magic.
    for key in [
      "GIT_DIR", "GIT_WORK_TREE", "GIT_INDEX_FILE", "GIT_COMMON_DIR",
      "GIT_LITERAL_PATHSPECS", "GIT_GLOB_PATHSPECS", "GIT_NOGLOB_PATHSPECS", "GIT_ICASE_PATHSPECS",
    ] {
      env.removeValue(forKey: key)
    }
    if let command = args.first,
      ["add", "commit", "diff", "blame", "ls-tree", "reset"].contains(command),
      let separator = args.firstIndex(of: "--"), separator + 1 < args.count
    {
      env["GIT_LITERAL_PATHSPECS"] = "1"
    }
    env["GIT_OPTIONAL_LOCKS"] = "0"
    env["GIT_EDITOR"] = "true"
    if args.first == "-c", args.contains("core.fsmonitor=false") { env["GIT_NO_LAZY_FETCH"] = "1" }
    p.environment = env
    p.standardInput = FileHandle.nullDevice
    p.standardOutput = pipe
    let errorURL = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    guard
      FileManager.default.createFile(
        atPath: errorURL.path, contents: nil, attributes: [.posixPermissions: 0o600])
    else { throw Failure("Нет доступа к временной папке") }
    defer { try? FileManager.default.removeItem(at: errorURL) }
    let errors = try FileHandle(forWritingTo: errorURL)
    defer { try? errors.close() }
    p.standardError = progress == nil ? errors : pipe.fileHandleForWriting
    try p.run()
    started?(p)
    var data = Data()
    let limit = 8 * 1024 * 1024
    var pending = Data()
    while true {
      let block = pipe.fileHandleForReading.availableData
      if block.isEmpty { break }
      data.append(block.prefix(max(0, limit + 1 - data.count)))
      if let progress {
        for byte in block {
          if byte == 10 || byte == 13 {
            if !pending.isEmpty {
              progress(String(decoding: pending, as: UTF8.self))
              pending.removeAll(keepingCapacity: true)
            }
          } else if pending.count < 65536 {
            pending.append(byte)
          }
        }
      }
    }
    if !pending.isEmpty { progress?(String(decoding: pending, as: UTF8.self)) }
    p.waitUntilExit()
    if p.terminationReason == .uncaughtSignal { throw Failure("Операция прервана.") }
    let diagnostic = (try? String(contentsOf: errorURL, encoding: .utf8)) ?? ""
    guard
      p.terminationStatus == 0
        || (args.first == "diff" && args.contains("--no-index") && p.terminationStatus == 1)
    else {
      throw Failure(diagnostic + String(decoding: data, as: UTF8.self))
    }
    if data.count > limit {
      if args.contains("--no-index") || args.contains("-z") || args.contains("--null")
        || args.first == "cat-file"
      {
        throw Failure("Объём данных Git превышает 8 МБ.")
      }
      return String(decoding: data.prefix(limit), as: UTF8.self) + "\n… Показаны первые 8 МБ"
    }
    guard let output = String(data: data, encoding: .utf8) else {
      if args.first == "cat-file" { throw Failure("Файл не в UTF-8.") }
      if args.contains("-z") { throw Failure("Git вернул данные с неподдерживаемой кодировкой.") }
      return String(decoding: data, as: UTF8.self)
    }
    return output.isEmpty
      && ["push", "pull", "fetch", "switch", "merge", "rebase", "commit", "stash"].contains(
        args.first ?? "")
      ? diagnostic : output
  }

  func history(_ ref: String, offset: Int) throws -> [Revision] {
    let raw = try run([
      "log", "--date-order", "--decorate=short", "--skip=\(offset)", "-n", "250", "-z",
      "--format=%H%x00%an%x00%as%x00%D%x00%s%x00%P", ref, "--",
    ])
    let fields = raw.components(separatedBy: "\0")
    return stride(from: 0, to: fields.count - 1, by: 6).compactMap { i in
      guard i + 5 < fields.count else { return nil }
      return Revision(
        id: fields[i], author: fields[i + 1], date: fields[i + 2], refs: fields[i + 3],
        subject: fields[i + 4], parents: fields[i + 5].split(separator: " ").map(String.init))
    }
  }
}

struct Trust {
  let path: String
  let identity: String
  private let legacyIdentity: String
  static let key = "trustedFolders.v1"
  private static let rootsKey = "trustedFolderTrees.v1"

  // An exact grant identifies the repository's .git entry. A recursive grant
  // identifies the chosen directory itself, even before any projects exist.
  private static func identify(_ folder: URL, repository: Bool) -> Trust? {
    let item = repository ? folder.appendingPathComponent(".git") : folder
    guard let attrs = try? FileManager.default.attributesOfItem(atPath: item.path),
      let device = attrs[.systemNumber], let inode = attrs[.systemFileNumber]
    else { return nil }
    // macOS may assign a different device number after a reboot or remount.
    let volume = try? item.resourceValues(forKeys: [.volumeUUIDStringKey]).volumeUUIDString
    let legacy = "\(device)-\(inode)-\(repository)"
    return Trust(
      path: folder.path, identity: volume.map { "\($0)-\(inode)-\(repository)" } ?? legacy,
      legacyIdentity: legacy)
  }

  static func scope(_ target: URL, setup: Bool) -> Trust? {
    var folder = Git.directory(for: target).resolvingSymlinksInPath().standardizedFileURL
    while folder.path != "/" {
      let marker = folder.appendingPathComponent(".git")
      let repo = FileManager.default.fileExists(atPath: marker.path)
      if setup || repo { return identify(folder, repository: repo) }
      folder.deleteLastPathComponent()
    }
    return nil
  }

  private static func saved(_ key: String) -> [String: String] {
    UserDefaults.standard.dictionary(forKey: key) as? [String: String] ?? [:]
  }

  static var roots: [String] { saved(rootsKey).keys.sorted() }
  static var projects: [String] { saved(key).keys.sorted() }

  static func contains(_ scope: Trust) -> Bool {
    if let value = saved(key)[scope.path] {
      if value == scope.identity { return true }
      if value == scope.legacyIdentity {
        remember(scope)
        return true
      }
    }

    let trees = saved(rootsKey)
    guard !trees.isEmpty else { return false }
    var folder = URL(fileURLWithPath: scope.path, isDirectory: true)
    while true {
      if let value = trees[folder.path], identify(folder, repository: false)?.identity == value {
        return true
      }
      if folder.path == "/" { return false }
      folder.deleteLastPathComponent()
    }
  }

  static func remember(_ scope: Trust) {
    var projects = saved(key)
    projects[scope.path] = scope.identity
    UserDefaults.standard.set(projects, forKey: key)
  }

  static func rememberRoot(_ url: URL, covering scope: Trust? = nil) throws {
    let folder = url.resolvingSymlinksInPath().standardizedFileURL
    guard url.isFileURL,
      (try? folder.resourceValues(forKeys: [.isDirectoryKey]).isDirectory) == true,
      let root = identify(folder, repository: false)
    else { throw Failure("Не удалось определить выбранную папку.") }
    if let scope, root.path != "/", scope.path != root.path, !scope.path.hasPrefix(root.path + "/")
    {
      throw Failure("Выберите папку проекта или одну из её родительских папок.")
    }
    var trees = saved(rootsKey)
    trees[root.path] = root.identity
    UserDefaults.standard.set(trees, forKey: rootsKey)
  }

  static func forget(_ path: String, recursive: Bool) {
    let name = recursive ? rootsKey : key
    var entries = saved(name)
    entries.removeValue(forKey: path)
    UserDefaults.standard.set(entries, forKey: name)
  }

  static func reset() {
    UserDefaults.standard.removeObject(forKey: key)
    UserDefaults.standard.removeObject(forKey: rootsKey)
  }
}

extension Git {
  func actions(_ rows: [Revision]) throws -> [String: String] {
    guard !rows.isEmpty else { return [:] }
    let output = try run(
      [
        "log", "--no-walk=unsorted", "--format=!%H", "-z", "--name-status", "--no-renames",
        "--diff-merges=first-parent",
      ] + rows.map(\.id) + ["--"])
    var fields = output.split(separator: "\0").makeIterator()
    var result = [String: String]()
    var key = ""
    while let token = fields.next() {
      if token.first == "!" {
        key = String(token.dropFirst())
        continue
      }
      let code = String(token.suffix(1))
      if !(result[key] ?? "").contains(code) { result[key, default: ""] += code + " " }
      _ = fields.next()
    }
    return result
  }
}

extension Git {
  static func transferIndex(_ args: [String]) -> Int? {
    var index = 0
    while index < args.count && args[index] == "-c" { index += 2 }
    guard index < args.count,
      [
        "clone", "push", "pull", "fetch", "switch", "merge", "rebase", "reset",
        "branch", "tag", "revert", "cherry-pick", "stash", "commit", "init",
      ].contains(args[index])
    else { return nil }
    return index
  }

  func transfer(
    _ args: [String], progress: @escaping (String) -> Void, files: ([String], String) -> Void,
    started: ((Process) -> Void)? = nil
  )
    throws -> String
  {
    guard let index = Self.transferIndex(args) else { return try run(args) }
    let operation = args[index]
    var command = args
    if ["clone", "push", "pull", "fetch", "switch", "merge"].contains(operation) {
      command.insert("--progress", at: index + 1)
    }
    if ["pull", "fetch", "push"].contains(operation) { command.insert("--verbose", at: index + 1) }
    let before =
      ["pull", "switch", "merge", "rebase", "reset", "revert", "cherry-pick", "commit"].contains(
        operation) ? head : nil
    if operation == "push" {
      var sources = args.compactMap { arg in
        arg.range(of: ":refs/").map { String(arg[..<$0.lowerBound]) }
      }
      if args.contains("--tags") { sources.append("--tags") }
      if sources.isEmpty { sources = ["HEAD"] }
      if let paths = try? run(
        ["log", "--format=", "--name-only", "-z"] + sources + ["--not", "--remotes", "--"]
      ) {
        files(
          Array(Set(paths.split(separator: "\0").map(String.init))).sorted(),
          "Файлы локальных коммитов (по известным remote-tracking ссылкам)")
      }
    }
    let result = try run(command, progress: progress, started: started)
    if operation == "clone", let destination = args.last {
      let clone = Git(root: root.appendingPathComponent(destination, isDirectory: true))
      if let paths = try? clone.run(["ls-files", "-z"]) {
        files(paths.split(separator: "\0").map(String.init), "Файлы рабочей копии")
      }
    } else if let before, let after = head,
      let paths = try? run(["diff", "--name-only", "-z", before, after, "--"])
    {
      files(paths.split(separator: "\0").map(String.init), "Обновлённые файлы")
    }
    return result
  }
}
