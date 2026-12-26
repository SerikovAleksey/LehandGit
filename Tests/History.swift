import Foundation

extension Tests {
  static func historyAndDiff(_ g: Git) throws {
    // Generate both pages with a single local Git process.
    let stream = g.root.appendingPathComponent("commits")
    var input = ""
    for i in 1...251 {
      let subject = "Commit \(i)"
      input +=
        "commit refs/heads/main\ncommitter Test <test@example.invalid> \(1_700_000_000 + i) +0000\ndata \(subject.utf8.count)\n\(subject)\n\n"
    }
    try input.write(to: stream, atomically: true, encoding: .utf8)
    let process = Process()
    process.executableURL = URL(fileURLWithPath: "/usr/bin/git")
    process.currentDirectoryURL = g.root
    process.arguments = ["fast-import", "--quiet"]
    let handle = try FileHandle(forReadingFrom: stream)
    process.standardInput = handle
    try process.run()
    process.waitUntilExit()
    try handle.close()
    try FileManager.default.removeItem(at: stream)
    try check(process.terminationStatus == 0, "fast-import")
    let first = try g.history("--all", offset: 0)
    let second = try g.history("--all", offset: 250)
    try check(
      first.count == 250 && second.count == 1 && first.last?.parents.first == second.first?.id,
      "page boundary")
    try check(
      first.first?.subject == "Commit 251" && second.first?.subject == "Commit 1", "history order")
    try check(GraphRow.layout(first + second).allSatisfy { $0.column == 0 }, "linear graph")
    let empty = try g.details(first[0].id)
    try check(empty.files.isEmpty && empty.summary.contains("Commit 251"), "empty commit")
    let base = try g.save("notes", "a\nb\nc\nd\ne\n")
    let update = try g.save("notes", "x\nb\nc\nd\ny\n")
    try g.write("new", "Пример\n")
    let comparison = try g.compare("notes", from: base.id, to: workingTree)
    try check(
      comparison.lines.map(\.changed) == [true, false, false, false, true], "separate hunks")
    let info = try g.details(update.id)
    try check(
      info.files == ["M notes"] && info.summary.contains(update.subject)
        && !info.summary.contains("diff --git"), "no combined patch in Show Log")
    let preview = try g.compare("notes", from: base.id, to: update.id, unified: true)
    try check(
      preview.hunks.map(\.rows) == [0..<2, 5..<7] && preview.lines[0].new == nil
        && preview.lines[1].old == nil && preview.lines[2].old == 1 && preview.lines[2].new == 1,
      "unified preview shows removals before additions")
    try check(
      preview.mapRow(at: 0.5, tolerance: 0, changesOnly: false) == 3
        && preview.mapRow(at: 0.6, tolerance: 0, changesOnly: true) == 5
        && preview.mapRow(at: 0.6, tolerance: 0.15, changesOnly: false) == 5
        && preview.mapRow(at: 1, tolerance: 0, changesOnly: false) == 6, "file map navigation")
    let untracked = try g.compare("new", from: "HEAD", to: workingTree, unified: true)
    try check(
      untracked.right == ["Пример"] && untracked.hunks.first?.added == 1
        && untracked.hunks.first?.removed == 0, "untracked preview")
    let work = try g.details(workingTree, base: base.id)
    try check(work.summary.isEmpty && Set(work.files) == ["M notes", "? new"], "custom base")
    try check(try g.details(workingTree).0 == ["? new"], "default base")
    try g.write("folder/[a]*.txt", "selected\n")
    try g.write("folder/abc.txt", "other\n")
    _ = try g.run(["add", "--", "folder"])
    try g.perform(["commit", "-m", "Two files"])
    let multiple = try g.details("HEAD")
    try check(
      Set(multiple.files) == ["A folder/[a]*.txt", "A folder/abc.txt"]
        && !multiple.summary.contains("other"), "two files without patch content")
    let selected = try g.compare("folder/[a]*.txt", from: update.id, to: "HEAD", unified: true)
    try check(selected.left.isEmpty && selected.right == ["selected"], "single literal path")
    try FileManager.default.removeItem(at: g.root.appendingPathComponent("folder/abc.txt"))
    let deleted = try g.compare("folder/abc.txt", from: "HEAD", to: workingTree, unified: true)
    try check(
      deleted.right.isEmpty && deleted.hunks.first?.removed == 1
        && deleted.hunks.first?.added == 0, "deleted preview")
    let link = g.root.appendingPathComponent("link")
    try FileManager.default.createSymbolicLink(atPath: link.path, withDestinationPath: "notes")
    try check(
      try g.compare("link", from: nil, to: workingTree).right.first?.hasPrefix("notes") == true,
      "symlink")
    try Data([0xff, 0xee]).write(to: g.root.appendingPathComponent("invalid"))
    try rejects("invalid text") { try g.compare("invalid", from: nil, to: workingTree) }
    _ = try g.run(["add", "--", "invalid"])
    try g.perform(["commit", "-m", "invalid text"])
    try rejects("invalid blob") { try g.compare("invalid", from: nil, to: "HEAD") }
    try Data(repeating: 49, count: 8_388_609).write(to: g.root.appendingPathComponent("large"))
    try rejects("large text") { try g.compare("large", from: nil, to: workingTree) }
    try rejects("interrupted Git") {
      try g.run(["-c", "alias.pause=!exec /bin/sleep 2", "pause"], started: { $0.interrupt() })
    }
  }
}
