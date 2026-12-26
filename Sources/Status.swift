import AppKit
import Foundation

extension Git {
  func snapshot() throws -> Snapshot {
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
    let tracked = try run(flags + ["ls-files", "-z", "--cached"])
    var states = [String: String]()
    let priorities = [
      "Normal": 0, "Unversioned": 1, "Added": 2, "Deleted": 3, "Modified": 4, "Conflict": 5,
    ]
    func record(_ file: String, _ value: String) {
      var name = file as NSString
      while name.length > 0 {
        let key = name as String
        // Later untracked entries must not hide a tracked modification in the same folder.
        if let current = states[key],
          priorities[current, default: -1] >= priorities[value, default: 0]
        {
          break
        }
        states[key] = value
        name = name.deletingLastPathComponent as NSString
      }
    }
    for file in tracked.split(separator: "\0") { record(String(file), "Normal") }
    let changes = try run(
      flags + [
        "status", "--porcelain=v1", "-z", "--ignored=matching", "--untracked-files=all",
        "--no-renames", "--ignore-submodules=all",
      ])
    for entry in changes.split(separator: "\0") {
      let code = String(entry.prefix(2))
      var file = String(entry.dropFirst(3))
      if file.hasSuffix("/") { file.removeLast() }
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
      if value == "Ignored" {
        states[file] = value
      } else {
        record(file, value)
      }
    }
    return Snapshot(root: root.path, states: states, date: Date())
  }
}
actor StatusCache {
  static let shared = StatusCache()
  var updated = [String: Date]()
  func publish(_ git: Git) {
    let path = git.root.path
    guard Preferences.saved.badges, Date().timeIntervalSince(updated[path] ?? .distantPast) > 2
    else { return }
    updated[path] = Date()
    do { try Shared.write(git.snapshot(), Snapshot.name(path)) } catch {
      NSLog("LehandGit status: %@", error.localizedDescription)
    }
  }
}

enum FolderMonitor {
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
        if let root, Preferences.saved.badges {
          let repo = Git(root: URL(fileURLWithPath: root, isDirectory: true))
          Task { await StatusCache.shared.publish(repo) }
        }
        try? Shared.write(
          FolderInfo(path: query.path, root: root, date: Date()), FolderQuery.response(query.path))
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
