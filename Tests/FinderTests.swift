import AppKit

extension Tests {
  @MainActor static func finder(_ g: Git) async throws {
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
    try g.save(".gitignore", "*.tmp\n")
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
    let path = g.root.appendingPathComponent("sub").path
    try Shared.write(FolderQuery(path: path, date: Date()), FolderQuery.key(path))
    let task = Task { await FolderMonitor.service() }
    defer { task.cancel() }
    for _ in 0..<120 {
      if Shared.read(Snapshot.name(g.root.path), as: Snapshot.self) != nil { break }
      try await Task.sleep(for: .milliseconds(50))
    }
    let info = Shared.read(FolderQuery.response(path), as: FolderInfo.self)
    let cached = Shared.read(Snapshot.name(g.root.path), as: Snapshot.self)
    try check(info?.root == g.root.path && cached?.states == snapshot.states, "monitor")
    task.cancel()
    await task.value
    try Shared.write(Preferences(badges: false), "menu.json")
    let folder = Shared.directory.appendingPathComponent(Snapshot.name(g.root.path))
    try FileManager.default.removeItem(at: folder)
    let disabled = StatusCache()
    await disabled.publish(g)
    try check(!FileManager.default.fileExists(atPath: folder.path), "disabled status cache")
  }
}
