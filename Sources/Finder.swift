import FinderSync

@objc(FinderMenu)
class FinderMenu: FIFinderSync {
  let controller = FIFinderSyncController.default()
  var watched = Set<URL>()
  var displayed = [URL: String]()
  var snapshots = [String: Snapshot]()
  var badgeID = ""
  func registerBadges(_ prefs: Preferences) {
    guard badgeID != prefs.badgeID else { return }
    badgeID = prefs.badgeID
    for key in BadgeArt.keys {
      if let image = BadgeArt.image(key, theme: prefs.badgeTheme, large: prefs.large) {
        controller.setBadgeImage(image, label: key, forBadgeIdentifier: badgeID + key)
      }
    }
  }
  var timer: Timer?
  var menuURL: URL?
  var nextLaunch = Date.distantPast
  func ensureMonitor() {
    guard Date() > nextLaunch,
      Date().timeIntervalSince(Shared.read("running", as: Date.self) ?? .distantPast) > 14
    else { return }
    nextLaunch = Date().addingTimeInterval(12)
    let helper = Bundle.main.bundleURL.deletingLastPathComponent().deletingLastPathComponent()
      .appendingPathComponent("Helpers/LehandGitStatus.app")
    let config = NSWorkspace.OpenConfiguration()
    config.activates = false
    NSWorkspace.shared.openApplication(at: helper, configuration: config) { app, _ in
      if app == nil, let url = URL(string: "lehandgit-status://start"),
        NSWorkspace.shared.urlForApplication(toOpen: url)?.lastPathComponent
          == "LehandGitStatus.app"
      {
        NSWorkspace.shared.open(url)
      }
    }
  }
  override init() {
    super.init()
    controller.directoryURLs = [URL(fileURLWithPath: "/", isDirectory: true)]
    registerBadges(Preferences.saved)
    timer = Timer.scheduledTimer(withTimeInterval: 1.5, repeats: true) { [weak self] _ in
      self?.update()
    }
  }
  func folder(_ path: String) -> FolderInfo? {
    guard path != "/" else { return nil }
    let info = Shared.read(FolderQuery.response(path), as: FolderInfo.self)
    let age = Date().timeIntervalSince(info?.date ?? .distantPast)
    if age > 2
      && Date().timeIntervalSince(Shared.read("running", as: Date.self) ?? .distantPast) < 15
    {
      try? Shared.write(FolderQuery(path: path, date: Date()), FolderQuery.key(path))
    }
    return age < 30 && info?.path == path ? info : nil
  }
  func snapshot(_ path: String) -> Snapshot? {
    var dir = path as NSString
    while dir.length > 1 {
      let root = dir as String
      if let existing = snapshots[root] { return existing }
      if let data = Shared.read(Snapshot.name(root), as: Snapshot.self), data.root == root,
        Date().timeIntervalSince(data.date) < 30
      {
        snapshots[root] = data
        return data
      }
      dir = dir.deletingLastPathComponent as NSString
    }
    return nil
  }
  override func beginObservingDirectory(at url: URL) {
    watched.insert(url)
    update()
  }
  override func endObservingDirectory(at url: URL) {
    watched.remove(url)
    displayed = displayed.filter { $0.key.deletingLastPathComponent().path != url.path }
  }
  override func requestBadgeIdentifier(for url: URL) {
    displayed[url] = ""
    if let data = snapshots.values.filter({ url.path.hasPrefix($0.root + "/") }).max(by: {
      $0.root.count < $1.root.count
    }) {
      set(url, data)
    }
  }
  func set(_ url: URL, _ data: Snapshot?) {
    var value = ""
    if let data {
      let key = String(url.path.dropFirst(data.root.count + 1))
      value = data.states[key] ?? ""
      if value.isEmpty && key.contains("/") {
        var parent = (key as NSString).deletingLastPathComponent
        while !parent.isEmpty {
          if data.states[parent] == "Ignored" {
            value = "Ignored"
            break
          }
          parent = (parent as NSString).deletingLastPathComponent
        }
      }
    }
    if !value.isEmpty { value = badgeID + value }
    if displayed[url] != value {
      controller.setBadgeIdentifier(value, for: url)
      displayed[url] = value
    }
  }
  func update() {
    if !watched.isEmpty { ensureMonitor() }
    snapshots.removeAll()
    let prefs = Preferences.saved
    registerBadges(prefs)
    let enabled = prefs.badges
    var byFolder = [String: Snapshot]()
    for url in watched {
      _ = folder(url.path)
      if enabled { byFolder[url.path] = snapshot(url.path) }
    }
    for url in Array(displayed.keys) {
      let parent = url.deletingLastPathComponent().path
      if enabled, byFolder[parent] == nil, !watched.contains(where: { $0.path == parent }) {
        _ = folder(parent)
        byFolder[parent] = snapshot(parent)
      }
      set(url, byFolder[parent])
    }
  }
  override func menu(for menuKind: FIMenuKind) -> NSMenu? {
    guard
      let url = menuKind == .contextualMenuForItems
        ? controller.selectedItemURLs()?.first : controller.targetedURL()
    else { return nil }
    menuURL = url
    let dir = url.hasDirectoryPath ? url : url.deletingLastPathComponent()
    var cursor = dir
    let info = folder(dir.path)
    var repo = info?.root != nil || snapshot(dir.path) != nil
    while !repo && cursor.path != "/" {
      repo = FileManager.default.fileExists(atPath: cursor.appendingPathComponent(".git").path)
      cursor.deleteLastPathComponent()
    }
    let menu = NSMenu()
    let sub = NSMenu()
    func add(_ action: Action, to parent: NSMenu) {
      let item = parent.addItem(
        withTitle: action.info.0, action: #selector(openProject(_:)), keyEquivalent: "")
      item.image = icon(action.info.1)
      item.target = self
      item.tag = action.id

    }
    let prefs = Preferences.saved
    // Before the first monitor reply, a sandboxed Finder may not be able to read .git.
    let unknown = info == nil && !FileManager.default.isReadableFile(atPath: dir.path)
    let choices = Action.choices(
      repository: repo, directory: url.hasDirectoryPath, unknown: unknown)
    for action in choices where prefs.pinned.contains(action.id) && (repo || action.general) {
      add(action, to: menu)
    }
    let main = menu.addItem(withTitle: "LehandGit", action: nil, keyEquivalent: "")
    main.image = icon("arrow.triangle.branch")
    main.submenu = sub
    for action in choices where action != .settings {
      if [.diff, .fetch, .branch, .stash].contains(action) { sub.addItem(.separator()) }
      add(action, to: sub)
    }
    sub.addItem(.separator())
    add(.settings, to: sub)
    return menu
  }
  @objc func openProject(_ sender: NSMenuItem) {
    guard let url = menuURL ?? controller.selectedItemURLs()?.first ?? controller.targetedURL()
    else { return }
    if let action = Action(rawValue: sender.tag),
      let target = FinderRequest.link(path: url.path, action: action)
    {
      NSWorkspace.shared.open(target)
    }
  }
}
