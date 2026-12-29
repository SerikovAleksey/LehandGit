import AppKit

enum Action: Int, CaseIterable, Identifiable {
  case log, commit, sync, clone, create, settings, diff, add, unstage, fetch, pull, push, branch,
    checkout, merge, rebase, tag, stash, apply, list, reflog, blame
  var id: Int { rawValue }
  var info: (String, String) {
    switch self {
    case .log: return ("Git Show Log", "clock.arrow.circlepath")
    case .commit: return ("Git Commit…", "checkmark.circle")
    case .sync: return ("Git Sync…", "arrow.triangle.2.circlepath")
    case .clone: return ("Git Clone…", "square.and.arrow.down.on.square")
    case .create: return ("Git Create Repository Here…", "folder.badge.plus")
    case .settings: return ("Settings…", "gearshape")
    case .diff: return ("Diff", "rectangle.split.2x1")
    case .add: return ("Add…", "plus.circle")
    case .unstage: return ("Unstage…", "arrow.uturn.backward")
    case .fetch: return ("Fetch…", "arrow.down.circle")
    case .pull: return ("Pull…", "arrow.down.to.line")
    case .push: return ("Push…", "arrow.up.to.line")
    case .branch: return ("Create Branch…", "arrow.triangle.branch")
    case .checkout: return ("Switch / Checkout…", "arrow.left.arrow.right")
    case .merge: return ("Merge…", "arrow.triangle.merge")
    case .rebase: return ("Rebase…", "arrow.triangle.pull")
    case .tag: return ("Create Tag…", "tag")
    case .stash: return ("Stash Save…", "archivebox")
    case .apply: return ("Stash Apply…", "tray.and.arrow.up")
    case .list: return ("Stash List", "clock.arrow.circlepath")
    case .reflog: return ("RefLog", "clock.arrow.circlepath")
    case .blame: return ("Blame", "person.text.rectangle")
    }
  }
  var general: Bool { [.clone, .create, .settings].contains(self) }
  static func choices(repository: Bool, directory: Bool, unknown: Bool = false) -> [Action] {
    allCases.filter {
      (repository || unknown || $0.general) && ($0 != .blame || !directory)
        && ($0 != .create || !repository)
    }
  }
}

struct FinderRequest {
  let path: String
  let action: Action

  static func link(path: String, action: Action) -> URL? {
    var link = URLComponents()
    link.scheme = "lehandgit"
    link.host = "open"
    link.queryItems = [
      URLQueryItem(name: "path", value: path),
      URLQueryItem(name: "view", value: String(action.id)),
    ]
    return link.url
  }

  init?(_ url: URL) {
    guard url.scheme == "lehandgit", url.host == "open",
      let items = URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems,
      let path = items.first(where: { $0.name == "path" })?.value, path.hasPrefix("/"),
      !path.contains("\0"),
      let value = items.first(where: { $0.name == "view" })?.value,
      let index = Int(value), let action = Action(rawValue: index)
    else { return nil }
    self.path = path
    self.action = action
  }
}

func icon(_ name: String, size: CGFloat = 16) -> NSImage? {
  NSImage(systemSymbolName: name, accessibilityDescription: nil)?
    .withSymbolConfiguration(.init(pointSize: size * 0.85, weight: .medium))
}

enum Shared {
  #if TESTING
    static let directory = FileManager.default.temporaryDirectory
      .appendingPathComponent("LehandGit-tests-" + UUID().uuidString)
  #else
    static let directory = URL(fileURLWithPath: String(cString: getpwuid(getuid()).pointee.pw_dir))
      .appendingPathComponent("Library/Application Support/LehandGit")
  #endif
  static func read<T: Decodable>(_ name: String, as type: T.Type) -> T? {
    guard let data = try? Data(contentsOf: directory.appendingPathComponent(name)) else {
      return nil
    }
    return try? JSONDecoder().decode(type, from: data)
  }
  static func ensureDirectory() throws {
    try FileManager.default.createDirectory(
      at: directory, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
  }
  static func write<T: Encodable>(_ value: T, _ name: String) throws {
    try ensureDirectory()
    try JSONEncoder().encode(value).write(
      to: directory.appendingPathComponent(name), options: .atomic)
  }
}

enum MonitorLauncher {
  static func hasHeartbeat(at now: Date = Date()) -> Bool {
    guard let last = Shared.read("running", as: Date.self) else { return false }
    return (0..<15).contains(now.timeIntervalSince(last))
  }

  static func configuration() -> NSWorkspace.OpenConfiguration {
    let config = NSWorkspace.OpenConfiguration()
    config.activates = false
    config.promptsUserIfNeeded = false
    config.addsToRecentItems = false
    return config
  }

  // Finder can run multiple extension processes alongside the main app. Hold the
  // lock until Launch Services replies, and share the retry delay across them.
  static func claimLaunch(at now: Date, isRunning: () -> Bool) -> FileHandle? {
    guard !hasHeartbeat(at: now) else { return nil }
    try? Shared.ensureDirectory()
    let path = Shared.directory.appendingPathComponent("launch.lock").path
    let fd = open(path, O_CREAT | O_RDWR | O_EXLOCK | O_NONBLOCK | O_CLOEXEC | O_NOFOLLOW, 0o600)
    guard fd >= 0 else { return nil }
    let lock = FileHandle(fileDescriptor: fd, closeOnDealloc: true)
    if let last = Shared.read("lastLaunch", as: Date.self),
      (0..<30).contains(now.timeIntervalSince(last))
    {
      return nil
    }
    guard !isRunning() else { return nil }
    try? Shared.write(now, "lastLaunch")
    return lock
  }

  private static func isRunning() -> Bool {
    let id = "app.lehandgit.LehandGit.status"
    return !NSRunningApplication.runningApplications(withBundleIdentifier: id).isEmpty
  }

  static func ensureRunning(in contents: URL) {
    guard let lock = claimLaunch(at: Date(), isRunning: isRunning) else { return }
    let helper = contents.appendingPathComponent("Helpers/LehandGitStatus.app")
    NSWorkspace.shared.openApplication(at: helper, configuration: configuration()) { _, error in
      try? lock.close()
      if let error { NSLog("LehandGit Status: %@", error.localizedDescription) }
    }
  }
}

struct Preferences: Codable {
  var pinned = Set([Action.clone, .create, .log, .commit].map(\.id))
  var badges = true
  var theme: String?
  var enlarged: Bool?
  var badgeTheme: String { BadgeArt.themes.contains(theme ?? "") ? theme! : "Classic" }
  var large: Bool { enlarged ?? true }
  var badgeID: String { badgeTheme + (large ? "-large" : "-small") }
  static var saved: Self { Shared.read("menu.json", as: Self.self) ?? Self() }
}
struct Snapshot: Codable {
  let root: String
  let states: [String: String]
  let date: Date
  static func name(_ root: String) -> String {
    String(root.utf8.reduce(UInt64(5381)) { ($0 &* 33) &+ UInt64($1) }, radix: 16) + ".json"
  }

  static func summaryName(_ root: String) -> String { "summary-" + name(root) }

  static func read(_ root: String, summaryOnly: Bool = false) -> Snapshot? {
    let file = summaryOnly ? summaryName(root) : name(root)
    guard let data = Shared.read(file, as: Snapshot.self), data.root == root,
      Date().timeIntervalSince(data.date) < 30
    else { return nil }
    return data
  }

  func badge(for path: String) -> String? {
    if path == root { return states[""] }
    guard path.hasPrefix(root + "/") else { return nil }
    var key = String(path.dropFirst(root.count + 1))
    if let state = states[key] { return state }
    // Git may report just the ignored directory, omitting all its children.
    while key.contains("/") {
      key = (key as NSString).deletingLastPathComponent
      if states[key] == "Ignored" { return "Ignored" }
    }
    return nil
  }
}

// Only paths and visible directory names cross the boundary, never Git commands.
struct FolderQuery: Codable {
  let path: String
  let date: Date
  var children: Set<String>?
  static func key(_ path: String) -> String { "query-" + Snapshot.name(path) }
  static func response(_ path: String) -> String { "folder-" + Snapshot.name(path) }
}
struct FolderInfo: Codable {
  let path: String
  let root: String?
  let date: Date
  var repositories: Set<String>?
}

enum BadgeArt {
  static let themes = ["Classic", "Flat", "Modern"]
  static let keys = [
    "Normal", "Added", "Modified", "Deleted", "Conflict", "Ignored", "Unversioned",
  ]
  static func image(_ key: String, theme: String, large: Bool) -> NSImage? {
    let color: NSColor
    let glyph: String
    switch key {
    case "Normal": (color, glyph) = (.systemGreen, "checkmark")
    case "Added": (color, glyph) = (.systemBlue, "plus")
    case "Modified": (color, glyph) = (.systemOrange, "pencil")
    case "Deleted": (color, glyph) = (.systemRed, "minus")
    case "Conflict": (color, glyph) = (.systemRed, "exclamationmark")
    case "Ignored": (color, glyph) = (.systemGray, "slash.circle")
    case "Unversioned": (color, glyph) = (.systemPurple, "questionmark")
    default: return nil
    }
    let size: CGFloat = large ? 30 : 22
    let rect = NSRect(x: (32 - size) / 2, y: (32 - size) / 2, width: size, height: size)
    guard
      let symbol = NSImage(systemSymbolName: glyph, accessibilityDescription: key)?
        .withSymbolConfiguration(
          NSImage.SymbolConfiguration(pointSize: size * 0.56, weight: .heavy)
            .applying(.init(paletteColors: [.white])))
    else { return nil }
    return NSImage(size: NSSize(width: 32, height: 32), flipped: false) { _ in
      let radius = theme == "Modern" ? size * 0.27 : size / 2
      let outline = NSBezierPath(roundedRect: rect, xRadius: radius, yRadius: radius)
      color.setFill()
      outline.fill()
      if theme != "Flat" {
        NSColor.white.setStroke()
        outline.lineWidth = 1.6
        outline.stroke()
      }
      symbol.draw(
        at: NSPoint(x: 16 - symbol.size.width / 2, y: 16 - symbol.size.height / 2),
        from: .zero, operation: .sourceOver, fraction: 1)
      return true
    }
  }
}
