import AppKit
import Foundation

extension Git {
  func snapshot(summaryOnly: Bool = false) throws -> Snapshot {
    // Finder must not invoke repository-defined programs when a directory becomes visible.
    var flags = [
      "-c", "core.fsmonitor=false", "-c", "core.hooksPath=/dev/null", "-c",
      "core.untrackedCache=false",
    ]
    let keys = try run(flags + ["config", "--name-only", "--null", "--list"])
    for key in keys.split(separator: "\0")
    where key.hasPrefix("filter.")
      && (key.hasSuffix(".clean") || key.hasSuffix(".process") || key.hasSuffix(".required"))
    {
      flags += ["-c", String(key) + (key.hasSuffix(".required") ? "=false" : "=")]
    }
    // The empty relative path is the repository itself, including an empty working tree.
    var states = ["": "Normal"]
    let priorities = [
      "Ignored": -1, "Normal": 0, "Unversioned": 1, "Added": 2, "Deleted": 3, "Modified": 4,
      "Conflict": 5,
    ]
    func record(_ file: String, _ value: String) {
      var name = file as NSString
      while true {
        let key = name as String
        // Later untracked entries must not hide a tracked modification in the same folder.
        if let current = states[key],
          priorities[current, default: -1] >= priorities[value, default: 0]
        {
          break
        }
        states[key] = value
        if name.length == 0 { break }
        name = name.deletingLastPathComponent as NSString
      }
    }
    // A project visible from its parent only needs its highest-priority change.
    var status = ["status", "--porcelain=v1", "-z", "--no-renames", "--ignore-submodules=all"]
    if summaryOnly {
      status.append("--untracked-files=normal")
    } else {
      let tracked = try run(flags + ["ls-files", "-z", "--cached"])
      for file in tracked.split(separator: "\0") { record(String(file), "Normal") }
      status += ["--ignored=matching", "--untracked-files=all"]
    }
    let changes = try run(flags + status)
    for entry in changes.split(separator: "\0") {
      let code = String(entry.prefix(2))
      let value: String
      if code.contains("U") || ["AA", "DD"].contains(code) {
        value = "Conflict"
      } else if code == "??" {
        value = "Unversioned"
      } else if code == "!!" {
        value = "Ignored"
      } else if code.contains("D") {
        value = "Deleted"
      } else if code == "A " {
        value = "Added"
      } else {
        value = "Modified"
      }
      var file = summaryOnly ? "" : String(entry.dropFirst(3))
      if file.hasSuffix("/") { file.removeLast() }
      record(file, value)
    }
    return Snapshot(root: root.path, states: states, date: Date())
  }
}
actor StatusCache {
  static let shared = StatusCache()
  var updated = [String: Date]()
  func publish(_ git: Git, summaryOnly: Bool = false) {
    let path = git.root.path
    let summary = Snapshot.summaryName(path)
    let key = summaryOnly ? summary : Snapshot.name(path)
    guard Preferences.saved.badges, Date().timeIntervalSince(updated[key] ?? .distantPast) > 2
    else { return }
    updated[key] = Date()
    do {
      let data = try git.snapshot(summaryOnly: summaryOnly)
      if !summaryOnly { try Shared.write(data, key) }
      // Keep the summary separate so a parent window never replaces the file list.
      guard let state = data.badge(for: path) else { return }
      let badge = Snapshot(root: path, states: ["": state], date: data.date)
      try Shared.write(badge, summary)
      updated[summary] = data.date
    } catch {
      NSLog("LehandGit status: %@", error.localizedDescription)
    }
  }
}

enum FolderMonitor {
  static func visibleRepositories(_ query: FolderQuery) -> Set<String> {
    let parent = URL(fileURLWithPath: query.path, isDirectory: true)
    var roots = Set<String>()
    for name in query.children ?? [] {
      guard !name.isEmpty, name != ".", name != "..", name != ".git",
        !name.contains("/"), !name.contains("\0")
      else { continue }
      let child = parent.appendingPathComponent(name, isDirectory: true)
      guard FileManager.default.fileExists(atPath: child.appendingPathComponent(".git").path),
        (try? child.resourceValues(forKeys: [.isSymbolicLinkKey]).isSymbolicLink) == false
      else { continue }
      roots.insert(child.path)
    }
    return roots
  }

  static func service() async {
    let manager = FileManager.default
    var expiry = Date()
    var heartbeat = Date()
    var lastQuery = Date()
    while !Task.isCancelled {
      if Date().timeIntervalSince(lastQuery) > 45
        && NSRunningApplication.runningApplications(withBundleIdentifier: "app.lehandgit.LehandGit")
          .isEmpty
      {
        return
      }
      if Date() >= heartbeat {
        try? Shared.write(Date(), "running")
        heartbeat = Date().addingTimeInterval(6)
      }
      let files = (try? manager.contentsOfDirectory(atPath: Shared.directory.path)) ?? []
      for name in files where name.hasPrefix("query-") {
        let url = Shared.directory.appendingPathComponent(name)
        guard let query = Shared.read(name, as: FolderQuery.self),
          name == FolderQuery.key(query.path)
        else { continue }
        try? manager.removeItem(at: url)
        guard Date().timeIntervalSince(query.date) < 15, query.path.hasPrefix("/"),
          !query.path.contains("\0")
        else { continue }
        lastQuery = Date()
        var cursor = query.path as NSString
        var root: String?
        while cursor.length > 1 {
          if manager.fileExists(atPath: cursor.appendingPathComponent(".git")) {
            root = cursor as String
            break
          }
          cursor = cursor.deletingLastPathComponent as NSString
        }
        var info = FolderInfo(path: query.path, root: root, date: Date())
        if Preferences.saved.badges {
          if let root {
            let repo = Git(root: URL(fileURLWithPath: root, isDirectory: true))
            Task { await StatusCache.shared.publish(repo) }
          }
          let repositories = visibleRepositories(query)
          info.repositories = repositories
          for path in repositories {
            let repo = Git(root: URL(fileURLWithPath: path, isDirectory: true))
            Task { await StatusCache.shared.publish(repo, summaryOnly: true) }
          }
        }
        try? Shared.write(info, FolderQuery.response(query.path))
      }
      if Date() > expiry {
        for name in files
        where name.hasPrefix("folder-")
          || (name.hasSuffix(".json") && name != "menu.json" && !name.hasPrefix("query-"))
        {
          let url = Shared.directory.appendingPathComponent(name)
          if let date = try? url.resourceValues(forKeys: [.contentModificationDateKey])
            .contentModificationDate, Date().timeIntervalSince(date) > 90
          {
            try? manager.removeItem(at: url)
          }
        }
        expiry = Date().addingTimeInterval(60)
      }
      try? await Task.sleep(for: .milliseconds(500))
    }
  }
}
