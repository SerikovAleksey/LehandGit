import AppKit

@MainActor
private final class LaunchProbe: Delegate {
  var greetings = 0
  var commands = [Action]()
  override func startMonitor() {}
  override func welcome() { greetings += 1 }
  override func launch(_ url: URL, _ page: Int, fromFinder: Bool) {
    if fromFinder, let action = Action(rawValue: page) { commands.append(action) }
  }
  func finish(defaultLaunch: Bool) {
    applicationDidFinishLaunching(
      Notification(
        name: NSApplication.didFinishLaunchingNotification,
        userInfo: [NSApplication.launchIsDefaultUserInfoKey: defaultLaunch]))
  }
}

extension Tests {
  @MainActor static func folderTrust(_ g: Git) throws {
    let manager = FileManager.default
    let root = g.root.appendingPathComponent("Мои проекты", isDirectory: true)
    let sibling = g.root.appendingPathComponent("Мои проекты 2", isDirectory: true)
    defer {
      Trust.reset()
      try? manager.removeItem(at: root)
      try? manager.removeItem(at: sibling)
    }
    func scope(_ url: URL, setup: Bool = false) throws -> Trust {
      guard let result = Trust.scope(url, setup: setup) else { throw Failure("scope: \(url.path)") }
      return result
    }
    func make(_ url: URL) throws -> Git {
      try manager.createDirectory(at: url, withIntermediateDirectories: true)
      let repo = Git(root: url)
      _ = try repo.run(["init", "-b", "main"])
      try repo.write("src/file", "test")
      return repo
    }
    let project = try make(root.appendingPathComponent("one/project", isDirectory: true))
    let other = try make(sibling)
    let file = project.root.appendingPathComponent("src/file")
    let exact = try scope(file)
    let marker = project.root.appendingPathComponent(".git")
    let attrs = try manager.attributesOfItem(atPath: marker.path)
    let legacy = "\(attrs[.systemNumber]!)-\(attrs[.systemFileNumber]!)-true"
    UserDefaults.standard.set([exact.path: legacy], forKey: Trust.key)
    try check(Trust.contains(exact), "existing exact grant")
    if let uuid = try marker.resourceValues(forKeys: [.volumeUUIDStringKey]).volumeUUIDString {
      try check(
        (UserDefaults.standard.dictionary(forKey: Trust.key)?[exact.path] as? String)
          == "\(uuid)-\(attrs[.systemFileNumber]!)-true", "upgrade to stable volume identity")
    }
    let nested = try make(project.root.appendingPathComponent("nested", isDirectory: true))
    try check(try !Trust.contains(scope(nested.root)), "exact trust does not include nested repos")
    try rejects("unrelated folder cannot grant access") {
      try Trust.rememberRoot(sibling, covering: exact)
    }
    try rejects("files cannot be trusted as folders") { try Trust.rememberRoot(file) }
    try Trust.rememberRoot(root, covering: exact)
    try Trust.rememberRoot(root)
    try check(Trust.roots == [root.path], "only one entry per root")
    try check(try Trust.contains(scope(root, setup: true)), "root folder without .git")
    try check(try Trust.contains(scope(nested.root)), "nested repository")
    let future = root.appendingPathComponent("two/three/four", isDirectory: true)
    try manager.createDirectory(at: future, withIntermediateDirectories: true)
    try check(try Trust.contains(scope(future, setup: true)), "create and clone in a subfolder")
    let created = try make(future)
    try check(
      try Trust.contains(scope(created.root.appendingPathComponent("src/file"))), "new repo")
    try check(try !Trust.contains(scope(other.root)), "sibling with matching prefix")
    try check(try !Trust.contains(scope(g.root)), "parent remains untrusted")
    let link = root.appendingPathComponent("outside")
    try manager.createSymbolicLink(at: link, withDestinationURL: sibling)
    try check(try !Trust.contains(scope(link)), "directory link targets another project")
    try check(try !Trust.contains(scope(link.appendingPathComponent("src/file"))), "symlink escape")
    let fileLink = sibling.appendingPathComponent("link")
    try manager.createSymbolicLink(at: fileLink, withDestinationURL: file)
    try check(try !Trust.contains(scope(fileLink)), "file link cannot authorize its parent project")

    let direct = LaunchProbe()
    direct.finish(defaultLaunch: true)
    try check(direct.greetings == 1, "direct launch")
    let finder = LaunchProbe()
    let command = FinderRequest.link(path: created.root.path, action: .commit)!
    finder.application(.shared, open: [command])
    finder.finish(defaultLaunch: false)
    finder.application(.shared, open: [command])
    try check(
      finder.greetings == 0 && finder.commands == [.commit, .commit], "Finder launch and reuse")
    let background = LaunchProbe()
    background.finish(defaultLaunch: false)
    try check(background.greetings == 0, "no welcome before URL delivery")

    Trust.forget(root.path, recursive: true)
    try check(try Trust.contains(exact) && !Trust.contains(scope(nested.root)), "revoke tree only")
    try Trust.rememberRoot(root)
    let moved = sibling.appendingPathComponent("moved")
    try manager.moveItem(at: root, to: moved)
    _ = try make(root)
    try check(try !Trust.contains(scope(root)), "replaced trusted directory")
    Trust.reset()
    try check(Trust.roots.isEmpty && Trust.projects.isEmpty, "reset both types of grant")
  }

  static func monitorLaunch() throws {
    let config = MonitorLauncher.configuration()
    try check(
      !config.activates && !config.promptsUserIfNeeded && !config.addsToRecentItems,
      "silent monitor launch")
    let now = Date()
    try Shared.write(now, "running")
    defer {
      try? FileManager.default.removeItem(at: Shared.directory.appendingPathComponent("running"))
    }
    func claim(after seconds: TimeInterval, running: Bool = false) -> FileHandle? {
      MonitorLauncher.claimLaunch(at: now.addingTimeInterval(seconds)) { running }
    }
    try check(claim(after: 10) == nil, "healthy monitor")
    try check(claim(after: 60, running: true) == nil, "stale heartbeat with a live process")
    guard let pending = claim(after: 60) else { throw Failure("monitor launch blocked") }
    try check(claim(after: 120) == nil, "concurrent launch while waiting for macOS")
    try pending.close()
    try check(claim(after: 72) == nil, "retry too soon")
    guard let retry = claim(after: 91) else { throw Failure("monitor retry blocked") }
    try retry.close()
  }

  static func folderBadges(_ g: Git) throws {
    let root = g.root.path
    let file = "папка/deep/file"
    try g.save(".gitignore", "*.tmp\ncache/\n")
    try g.save(file)
    try g.write("папка/deep/cache/sub/a", "ignored")
    try g.write("папка/temp/a.tmp", "ignored")
    func expect(_ state: String) throws {
      let full = try g.snapshot()
      let summary = try g.snapshot(summaryOnly: true)
      try check(
        full.badge(for: root) == state && full.badge(for: root + "/папка") == state
          && full.badge(for: root + "/папка/deep") == state && summary.states == ["": state],
        "recursive folder badge \(state)")
    }
    try expect("Normal")
    let clean = try g.snapshot()
    try check(
      clean.badge(for: root + "/папка/deep/cache/sub") == "Ignored"
        && clean.badge(for: root + "/папка/temp") == "Ignored"
        && clean.badge(for: root + "-other/папка") == nil, "ignored directories and path boundary")
    let new = "папка/deep/new"
    try g.write(new, "new")
    try expect("Unversioned")
    _ = try g.run(["add", "--", new])
    try expect("Added")
    try FileManager.default.removeItem(at: g.root.appendingPathComponent(file))
    try expect("Deleted")
    try g.write(file, "changed")
    try expect("Modified")
    _ = try g.run(["restore", "--staged", "--", new])
    try FileManager.default.removeItem(at: g.root.appendingPathComponent(new))
    _ = try g.run(["restore", "--", file])
    try expect("Normal")
  }

  @MainActor static func finder(_ g: Git) async throws {
    try folderTrust(g)
    try monitorLaunch()
    for action in Action.allCases {
      let path = "/папка/Foo + & = # % ?"
      let request = FinderRequest(FinderRequest.link(path: path, action: action)!)
      try check(request?.path == path && request?.action == action, "Finder URL \(action)")
      try check(icon(action.info.1) != nil, "icon \(action.info.1)")
      try check(
        action.general || action == .sync || action == .log || action.operation != nil
          || !action.args(path: ".").isEmpty, "no route for \(action)")
    }
    for op in Operation.allCases {
      try check(icon(op.image) != nil, "icon \(op.image)")
    }
    for link in [
      "lehandgit://open?path=relative&view=1", "lehandgit://open?path=/abc&view=52",
      "lehandgit://open?path=/a%00b&view=0", "lehandgit://bad?path=/folder&view=1",
    ] {
      try check(FinderRequest(URL(string: link)!) == nil, "invalid Finder link")
    }
    let items = Action.choices(repository: true, directory: false)
    try check(!items.contains(.create) && items.contains(.blame), "file menu")
    try check(!Action.choices(repository: true, directory: true).contains(.blame), "directory menu")
    try check(
      Set(Action.choices(repository: false, directory: true)) == [.create, .clone, .settings],
      "plain folder menu")
    try check(
      Action.choices(repository: false, directory: true, unknown: true).contains(.commit),
      "pending folder query")
    for theme in BadgeArt.themes {
      for size in [true, false] {
        let prefs = Preferences(
          pinned: [Action.diff.id], badges: true, theme: theme, enlarged: size)
        try Shared.write(prefs, "menu.json")
        try check(
          Preferences.saved.badgeID == prefs.badgeID
            && Preferences.saved.pinned == [Action.diff.id], "settings")
        for key in BadgeArt.keys {
          try check(BadgeArt.image(key, theme: theme, large: size) != nil, "badge \(key)")
        }
      }
    }
    let status = TransferStatus()
    status.receive("Receiving objects: 15% (3/20)")
    status.receive("Receiving objects: 50% (10/20)")
    try check(
      status.lines.count == 1 && status.fraction == 0.5 && status.remaining.hasSuffix("10"),
      "progress")
    status.receive("Done")
    try check(
      status.lines.count == 2 && status.fraction == nil && status.remaining.isEmpty, "progress end")
    try folderBadges(g)
    try g.save("sub/file")
    try g.write("sub/file", "modified")
    try g.write("sub/new", "untracked")
    try g.write("sub/ignored.tmp", "ignored")
    try g.write("added", "staged")
    _ = try g.run(["add", "added"])
    _ = try g.run(["rm", "readme"])
    try g.write("untracked", "new")
    let snapshot = try g.snapshot()
    try check(
      snapshot.states["sub/file"] == "Modified" && snapshot.states["sub"] == "Modified"
        && snapshot.states["sub/ignored.tmp"] == "Ignored" && snapshot.states["added"] == "Added"
        && snapshot.states["readme"] == "Deleted" && snapshot.states["untracked"] == "Unversioned"
        && snapshot.states[".gitignore"] == "Normal", "badges")
    // Finder has only opened the parent, not the project itself.
    let parent = g.root.deletingLastPathComponent().path
    let query = FolderQuery(
      path: parent, date: Date(),
      children: [g.root.lastPathComponent, "missing", ".", "..", ".git"])
    try Shared.write(query, FolderQuery.key(parent))
    let task = Task { await FolderMonitor.service() }
    defer { task.cancel() }
    for _ in 0..<120 {
      if Snapshot.read(g.root.path, summaryOnly: true) != nil { break }
      try await Task.sleep(for: .milliseconds(50))
    }
    let projects = Shared.read(FolderQuery.response(parent), as: FolderInfo.self)
    try check(
      projects?.root == nil && projects?.repositories == [g.root.path]
        && Snapshot.read(g.root.path, summaryOnly: true)?.states == ["": "Modified"]
        && Snapshot.read(g.root.path) == nil, "project badge from outside the repository")
    let path = g.root.appendingPathComponent("sub").path
    try Shared.write(FolderQuery(path: path, date: Date()), FolderQuery.key(path))
    for _ in 0..<120 {
      if Shared.read(Snapshot.name(g.root.path), as: Snapshot.self) != nil { break }
      try await Task.sleep(for: .milliseconds(50))
    }
    let info = Shared.read(FolderQuery.response(path), as: FolderInfo.self)
    let cached = Shared.read(Snapshot.name(g.root.path), as: Snapshot.self)
    try check(info?.root == g.root.path && cached?.states == snapshot.states, "monitor")
    try check(MonitorLauncher.hasHeartbeat(), "monitor heartbeat")
    task.cancel()
    await task.value
    await StatusCache().publish(g, summaryOnly: true)
    try check(
      Snapshot.read(g.root.path)?.states == snapshot.states, "summary preserved file badges")
    try Shared.write(Preferences(badges: false), "menu.json")
    let folder = Shared.directory.appendingPathComponent(Snapshot.name(g.root.path))
    try FileManager.default.removeItem(at: folder)
    let summary = Shared.directory.appendingPathComponent(Snapshot.summaryName(g.root.path))
    try FileManager.default.removeItem(at: summary)
    let disabled = StatusCache()
    await disabled.publish(g)
    await disabled.publish(g, summaryOnly: true)
    try check(
      Snapshot.read(g.root.path) == nil && Snapshot.read(g.root.path, summaryOnly: true) == nil,
      "disabled status cache")
  }
}
