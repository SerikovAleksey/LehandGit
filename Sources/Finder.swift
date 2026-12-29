import FinderSync

@objc(FinderMenu)
class FinderMenu: FIFinderSync {
  let controller = FIFinderSyncController.default()
  private let contents = Bundle.main.bundleURL.deletingLastPathComponent()
    .deletingLastPathComponent()
  var watched = Set<URL>()
  var displayed = [URL: String]()
  var snapshots = [String: Snapshot]()
  var rootBadges = [String: String]()
  var badgeID = ""
  var badgesEnabled = false
  func registerBadges(_ prefs: Preferences) {
    badgesEnabled = prefs.badges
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
  override init() {
    super.init()
    controller.directoryURLs = [URL(fileURLWithPath: "/", isDirectory: true)]
    registerBadges(Preferences.saved)
    timer = Timer.scheduledTimer(withTimeInterval: 1.5, repeats: true) { [weak self] _ in
      self?.update()
    }
  }
  func folder(_ path: String, children: Set<String>? = nil) -> FolderInfo? {
    guard path != "/" else { return nil }
    let info = Shared.read(FolderQuery.response(path), as: FolderInfo.self)
    let age = Date().timeIntervalSince(info?.date ?? .distantPast)
    if age > 2 && MonitorLauncher.hasHeartbeat() {
      let query = FolderQuery(path: path, date: Date(), children: children)
      try? Shared.write(query, FolderQuery.key(path))
    }
    return age < 30 && info?.path == path ? info : nil
  }
  func snapshot(_ path: String) -> Snapshot? {
    var dir = path as NSString
    while dir.length > 1 {
      let root = dir as String
      if let existing = snapshots[root] { return existing }
      if let data = Snapshot.read(root) {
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
    guard badgesEnabled else { return }
    let path = url.path
    let data = snapshots.values.filter { path == $0.root || path.hasPrefix($0.root + "/") }
      .max { $0.root.count < $1.root.count }
    set(url, data)
  }
  func set(_ url: URL, _ data: Snapshot?) {
    let path = url.path
    let badge = rootBadges[path] ?? data?.badge(for: path)
    let value = badge.map { badgeID + $0 } ?? ""
    if displayed[url] != value {
      controller.setBadgeIdentifier(value, for: url)
      displayed[url] = value
    }
  }
  func update() {
    if !watched.isEmpty {
      MonitorLauncher.ensureRunning(in: contents)
    }
    snapshots.removeAll()
    rootBadges.removeAll()
    registerBadges(Preferences.saved)
    let groups = Dictionary(grouping: displayed.keys) { $0.deletingLastPathComponent().path }
    for path in Set(watched.map(\.path)).union(groups.keys) {
      let items = groups[path] ?? []
      let children =
        badgesEnabled ? Set(items.filter(\.hasDirectoryPath).map(\.lastPathComponent)) : nil
      let info = folder(path, children: children)
      let data = badgesEnabled ? snapshot(path) : nil
      if badgesEnabled, let roots = info?.repositories {
        for root in roots {
          rootBadges[root] = Snapshot.read(root, summaryOnly: true)?.badge(for: root)
        }
      }
      for url in items { set(url, data) }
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
      // Let the host activate only when the requested dialog or window is ready.
      let config = NSWorkspace.OpenConfiguration()
      config.activates = false
      config.addsToRecentItems = false
      NSWorkspace.shared.open(
        [target], withApplicationAt: contents.deletingLastPathComponent(), configuration: config
      ) { _, error in
        if let error { NSLog("LehandGit Finder: %@", error.localizedDescription) }
      }
    }
  }
}
