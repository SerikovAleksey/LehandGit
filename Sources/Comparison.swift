import SwiftUI

let workingTree = "WORKTREE"

struct ChangeLine {
  let old: Int?
  let new: Int?
  let changed: Bool
}
struct Comparison {
  let left: [String]
  let right: [String]
  let lines: [ChangeLine]
  static func align(_ before: String, _ after: String, patch: String) -> Self {
    func split(_ text: String) -> [String] {
      if text.isEmpty { return [] }
      let normalized = text.replacingOccurrences(of: "\r\n", with: "\n")
      var lines = normalized.components(separatedBy: "\n")
      if normalized.hasSuffix("\n") { lines.removeLast() } else { lines[lines.count - 1] += "  ⏎̸" }
      return lines
    }
    let left = split(before)
    let right = split(after)
    var result = [ChangeLine]()
    var a = 0
    var b = 0
    func append(_ x: Int, _ y: Int, _ changed: Bool) {
      for i in 0..<max(x, y) {
        result.append(
          ChangeLine(old: i < x ? a + i : nil, new: i < y ? b + i : nil, changed: changed))
      }
      a += x
      b += y
    }
    func range(_ field: Substring) -> (Int, Int) {
      let parts = field.dropFirst().split(separator: ",")
      let count = parts.count > 1 ? Int(parts[1]) ?? 0 : 1
      return ((Int(parts[0]) ?? 1) - (count == 0 ? 0 : 1), count)
    }
    for line in patch.split(separator: "\n") where line.hasPrefix("@@ ") {
      let parts = line.split(separator: " ")
      guard parts.count >= 4 else { continue }
      let (x, m) = range(parts[1])
      let (y, n) = range(parts[2])
      guard x >= a, y >= b, x + m <= left.count, y + n <= right.count else { continue }
      append(x - a, y - b, false)
      append(m, n, true)
    }
    append(left.count - a, right.count - b, false)
    return Self(left: left, right: right, lines: result)
  }
}

extension Git {
  func details(_ id: String, base: String? = nil) throws -> ([String], String) {
    if id == workingTree {
      let ref = base ?? "HEAD"
      let exists = (try? run(["rev-parse", "--verify", ref])) != nil
      let flags = ["diff", "--no-ext-diff", "--no-textconv", "--no-renames"]
      var paths = try workingFiles()
      if base != nil && exists {
        let fields = try run(flags + ["--name-status", "-z", ref, "--"]).split(
          separator: "\0")
        // A path deleted since the base may have been recreated as untracked.
        let untracked = paths.filter { $0.hasPrefix("? ") }
        let names = Set(untracked.map { String($0.dropFirst(2)) })
        paths = untracked
        for i in stride(from: 0, to: fields.count, by: 2) where i + 1 < fields.count {
          let name = String(fields[i + 1])
          if !names.contains(name) { paths.append(String(fields[i]) + " " + name) }
        }
      }
      let patch = exists ? try run(flags + [ref, "--"]) : ""
      let summary = paths.isEmpty ? "Нет изменений" : paths.joined(separator: "\n")
      return (paths, summary + "\n\n" + patch)
    }
    let options = [
      "show", "--first-parent", "--no-ext-diff", "--no-textconv", "--no-renames",
    ]
    let raw = try run(options + ["-z", "--name-status", "--format=", id, "--"])
    let fields = raw.split(separator: "\0")
    var paths = [String]()
    for i in stride(from: 0, to: fields.count, by: 2) where i + 1 < fields.count {
      paths.append(String(fields[i].suffix(1)) + " " + String(fields[i + 1]))
    }
    return (paths, try run(options + ["--patch", "--format=fuller", id, "--"]))
  }
  func workingFiles() throws -> [String] {
    try run(["status", "--porcelain=v1", "-z", "--no-renames", "--untracked-files=all"]).split(
      separator: "\0"
    ).map { line in
      let xy = line.prefix(2)
      let code = xy == "??" ? "?" : String(xy.last == " " ? xy.first! : xy.last!)
      return code + " " + String(line.dropFirst(3))
    }
  }
  func compare(_ path: String, from base: String?, to revision: String) throws -> Comparison {
    func blob(_ ref: String?) throws -> String {
      guard let ref else { return "" }
      if ref == workingTree {
        let url = root.appendingPathComponent(path)
        guard
          url.deletingLastPathComponent().resolvingSymlinksInPath().path.hasPrefix(
            root.resolvingSymlinksInPath().path + "/")
            || url.deletingLastPathComponent().resolvingSymlinksInPath().path
              == root.resolvingSymlinksInPath().path
        else { throw Failure("Путь вне проекта") }
        let fm = FileManager.default
        let attr: [FileAttributeKey: Any]
        do { attr = try fm.attributesOfItem(atPath: url.path) } catch let error as CocoaError
          where error.code == .fileReadNoSuchFile || error.code == .fileNoSuchFile
        { return "" }
        if attr[.type] as? FileAttributeType == .typeSymbolicLink {
          return try fm.destinationOfSymbolicLink(atPath: url.path)
        }
        guard attr[.type] as? FileAttributeType == .typeRegular,
          (attr[.size] as? Int ?? 0) <= 8_388_608
        else { throw Failure("Сравнение доступно для обычных файлов до 8 МБ.") }
        guard let text = String(data: try Data(contentsOf: url), encoding: .utf8) else {
          throw Failure("Файл не в UTF-8.")
        }
        return text
      }
      if ref == "HEAD", (try? run(["rev-parse", "--verify", "HEAD"])) == nil { return "" }
      let entry = try run(["ls-tree", "-z", ref, "--", path])
      if entry.isEmpty { return "" }
      guard entry.contains(" blob ") else { throw Failure("Выберите обычный файл.") }
      return try run(["cat-file", "blob", ref + ":" + path])
    }
    let old = try blob(base)
    let new = try blob(revision)
    guard !old.contains("\0"), !new.contains("\0") else {
      throw Failure("Двоичный файл. Текстовое сравнение недоступно.")
    }
    let temp = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    try FileManager.default.createDirectory(
      at: temp, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700])
    defer { try? FileManager.default.removeItem(at: temp) }
    try old.write(to: temp.appendingPathComponent("before"), atomically: true, encoding: .utf8)
    try new.write(to: temp.appendingPathComponent("after"), atomically: true, encoding: .utf8)
    let patch = try Git(root: temp).run([
      "diff", "--no-index", "--text", "--no-ext-diff", "--no-textconv", "-U0", "--", "before",
      "after",
    ])
    return Comparison.align(old, new, patch: patch)
  }
}
struct SplitDiff: View {
  let repo: Git
  let path: String
  let base: String?
  let revision: String
  @State private var content: Comparison?
  @State private var error = ""
  @State private var changesOnly = false

  var body: some View {
    VStack(spacing: 0) {
      HStack {
        Text(path).font(.headline).lineLimit(1).truncationMode(.middle)
        Spacer()
        Toggle("Только изменения", isOn: $changesOnly).toggleStyle(.checkbox)
      }.padding(12)
      HStack(spacing: 0) {
        Text(base.map { String($0.prefix(12)) } ?? "Нет предыдущей версии").frame(
          maxWidth: .infinity)
        Divider().frame(height: 28)
        Text(revision == workingTree ? "Рабочая копия" : String(revision.prefix(12))).frame(
          maxWidth: .infinity)
      }.font(.body.monospaced().bold()).background(.bar)
      Divider()
      if let content {
        GeometryReader { geo in
          ScrollView {
            LazyVStack(spacing: 0) {
              ForEach(content.lines.indices, id: \.self) { i in
                let line = content.lines[i]
                if !changesOnly || line.changed {
                  HStack(alignment: .top, spacing: 0) {
                    cell(line.old, content.left, .red, line.changed, geo.size.width / 2)
                    cell(line.new, content.right, .green, line.changed, geo.size.width / 2)
                  }.overlay(Rectangle().fill(Color(nsColor: .separatorColor)).frame(width: 1))
                }
              }
            }
          }
        }
      } else if !error.isEmpty {
        Text(error).frame(maxWidth: .infinity, maxHeight: .infinity)
      } else {
        ProgressView().frame(maxWidth: .infinity, maxHeight: .infinity)
      }
    }.frame(minWidth: 780, idealWidth: 1150, minHeight: 460, idealHeight: 720)
      .task {
        let git = repo
        let file = path
        let old = base
        let new = revision
        do {
          content = try await Task.detached { try git.compare(file, from: old, to: new) }.value
        } catch { self.error = error.localizedDescription }
      }
  }
  func cell(_ number: Int?, _ lines: [String], _ color: Color, _ changed: Bool, _ width: CGFloat)
    -> some View
  {
    HStack(alignment: .top, spacing: 8) {
      Text(number.map { String($0 + 1) } ?? "").foregroundStyle(.secondary).frame(
        width: 52, alignment: .trailing)
      Text(verbatim: number.map { lines[$0] } ?? "").textSelection(.enabled).fixedSize(
        horizontal: false, vertical: true
      ).frame(maxWidth: .infinity, alignment: .leading)
    }.font(.system(size: 12, design: .monospaced)).padding(.vertical, 2).frame(
      width: width, alignment: .leading
    ).background(
      changed ? (number == nil ? Color.gray.opacity(0.1) : color.opacity(0.19)) : Color.clear)
  }
}
