import SwiftUI

let workingTree = "WORKTREE"

struct ChangeLine {
  let old: Int?
  let new: Int?
  let changed: Bool
}
struct Comparison {
  struct Hunk {
    let rows: Range<Int>
    let removed, added: Int
  }
  let left: [String]
  let right: [String]
  let lines: [ChangeLine]
  let hunks: [Hunk]

  static func align(_ before: String, _ after: String, patch: String, unified: Bool = false) -> Self
  {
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
    var hunks = [Hunk]()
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
      let start = result.count
      if unified {
        append(m, 0, true)
        append(0, n, true)
      } else {
        append(m, n, true)
      }
      if result.count > start {
        hunks.append(Hunk(rows: start..<result.count, removed: m, added: n))
      }
    }
    append(left.count - a, right.count - b, false)
    return Self(left: left, right: right, lines: result, hunks: hunks)
  }

  // The map always covers the entire file, even when unchanged lines are hidden.
  func mapRow(at fraction: CGFloat, tolerance: CGFloat, changesOnly: Bool) -> Int? {
    guard !lines.isEmpty else { return nil }
    let count = CGFloat(lines.count)
    let row = min(Int(min(1, max(0, fraction)) * count), lines.count - 1)
    if let closest = nearestChange(to: row),
      changesOnly || CGFloat(abs(closest - row)) <= tolerance * count
    {
      return closest
    }
    return changesOnly ? nil : row
  }

  func nearestChange(to row: Int) -> Int? {
    if lines.indices.contains(row), lines[row].changed { return row }
    let next = hunks.firstIndex { $0.rows.lowerBound > row } ?? hunks.count
    let candidates = [
      next > 0 ? hunks[next - 1].rows.upperBound - 1 : nil,
      next < hunks.count ? hunks[next].rows.lowerBound : nil,
    ].compactMap { $0 }
    return candidates.min(by: { abs($0 - row) < abs($1 - row) })
  }
}

extension Git {
  func details(_ id: String, base: String? = nil) throws -> (files: [String], summary: String) {
    if id == workingTree {
      var paths = try workingFiles()
      if let base, base != "HEAD" || head != nil {
        let fields = try run([
          "diff", "--no-ext-diff", "--no-textconv", "--no-renames", "--name-status", "-z", base,
          "--",
        ]).split(separator: "\0")
        // A path deleted since the base may have been recreated as untracked.
        let untracked = paths.filter { $0.hasPrefix("? ") }
        let names = Set(untracked.map { String($0.dropFirst(2)) })
        paths = untracked
        for i in stride(from: 0, to: fields.count, by: 2) where i + 1 < fields.count {
          let name = String(fields[i + 1])
          if !names.contains(name) { paths.append(String(fields[i]) + " " + name) }
        }
      }
      return (paths, "")
    }
    let raw = try run([
      "show", "--first-parent", "--no-ext-diff", "--no-textconv", "--no-renames",
      "-z", "--name-status", "--format=%H%n%an <%ae> · %ai%n%n%B", id, "--",
    ])
    let fields = raw.split(separator: "\0")
    var paths = [String]()
    for i in stride(from: 1, to: fields.count, by: 2) where i + 1 < fields.count {
      paths.append(String(fields[i].suffix(1)) + " " + String(fields[i + 1]))
    }
    return (paths, String(fields.first ?? "").trimmingCharacters(in: .newlines))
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
  func compare(_ path: String, from base: String?, to revision: String, unified: Bool = false)
    throws -> Comparison
  {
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
    return Comparison.align(old, new, patch: patch, unified: unified)
  }
}

struct SplitDiff: View {
  let repo: Git
  let path: String
  let base: String?
  let revision: String
  var inline = false
  @State private var content: Comparison?
  @State private var error = ""

  var body: some View {
    Group {
      if let content {
        DiffViewer(content: content, path: path, base: base, revision: revision, inline: inline)
      } else if !error.isEmpty {
        Text(error).textSelection(.enabled).padding()
      } else {
        ProgressView().controlSize(.small)
      }
    }
    .frame(
      minWidth: inline ? 260 : 780, idealWidth: inline ? nil : 1150, maxWidth: .infinity,
      minHeight: inline ? 140 : 460, idealHeight: inline ? nil : 720, maxHeight: .infinity
    )
    .background(Color(nsColor: .textBackgroundColor))
    .task {
      let git = repo
      let file = path
      let old = base
      let new = revision
      let unified = inline
      do {
        let result = try await Task.detached {
          try git.compare(file, from: old, to: new, unified: unified)
        }.value
        if !Task.isCancelled { content = result }
      } catch {
        if !Task.isCancelled { self.error = error.localizedDescription }
      }
    }
  }
}

private struct DiffViewer: View {
  let content: Comparison
  let path: String
  let base: String?
  let revision: String
  let inline: Bool
  @State private var changesOnly = false
  @State private var visible = 0..<0
  @State private var target: Int?
  private var mapWidth: CGFloat { inline ? 58 : 78 }
  private var currentRow: Int {
    target.flatMap { visible.contains($0) ? $0 : nil } ?? visible.lowerBound
  }

  private var filter: Binding<Bool> {
    Binding(
      get: { changesOnly },
      set: { enabled in
        // Capture the current change before the new rows reset the scroll position.
        target = content.nearestChange(to: currentRow)
        changesOnly = enabled
      })
  }

  var body: some View {
    ScrollViewReader { proxy in
      VStack(spacing: 0) {
        HStack(spacing: 10) {
          Text(verbatim: path).font(.headline).lineLimit(1).truncationMode(.middle).help(path)
          Spacer(minLength: 0)
          if !inline {
            Toggle("Только изменения", isOn: filter).toggleStyle(.checkbox)
              .disabled(content.hunks.isEmpty)
          }
          if content.hunks.count > 1 {
            Button {
              move(forward: false, proxy)
            } label: {
              Image(systemName: "chevron.up")
            }
            .help("Предыдущее изменение")
            Button {
              move(forward: true, proxy)
            } label: {
              Image(systemName: "chevron.down")
            }
            .help("Следующее изменение")
          }
        }.padding(.horizontal, 12).frame(height: inline ? 34 : 42)
        if !inline {
          HStack(spacing: 0) {
            Text(base.map { String($0.prefix(12)) } ?? "Нет предыдущей версии")
              .frame(maxWidth: .infinity)
            Divider().frame(height: 28)
            Text(revision == workingTree ? "Рабочая копия" : String(revision.prefix(12)))
              .frame(maxWidth: .infinity)
          }.padding(.leading, mapWidth).font(.body.monospaced().bold()).background(.bar)
        }
        Divider()
        if content.lines.isEmpty || (inline && content.hunks.isEmpty) {
          Text("Нет текстовых изменений").foregroundStyle(.secondary)
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        } else {
          HStack(spacing: 0) {
            DiffMap(content: content, inline: inline, visible: visible, changesOnly: changesOnly) {
              jump(to: $0, proxy)
            }.frame(width: mapWidth)
            Divider()
            GeometryReader { geo in
              ScrollView {
                LazyVStack(spacing: 0) {
                  if changesOnly {
                    ForEach(content.hunks, id: \.rows) { hunk in
                      rows(hunk.rows, geo.size)
                    }
                  } else {
                    rows(content.lines.indices, geo.size)
                  }
                }
              }
              .coordinateSpace(name: "diff")
              .onPreferenceChange(VisibleRows.self) { visible = $0 }
              .onChange(of: changesOnly, initial: true) {
                if let index = target ?? content.hunks.first?.rows.lowerBound {
                  jump(to: index, proxy)
                }
              }
            }
          }
        }
      }
    }
  }

  private func jump(to index: Int, _ proxy: ScrollViewProxy) {
    target = index
    proxy.scrollTo(index, anchor: .center)
  }

  private func move(forward: Bool, _ proxy: ScrollViewProxy) {
    let row = currentRow
    let hunks = content.hunks
    let next =
      forward
      ? hunks.first { $0.rows.lowerBound > row } ?? hunks.first
      : hunks.last { $0.rows.upperBound <= row } ?? hunks.last
    if let next { jump(to: next.rows.lowerBound, proxy) }
  }

  private func rows(_ indices: Range<Int>, _ size: CGSize) -> some View {
    ForEach(indices, id: \.self) { i in
      let line = content.lines[i]
      Group {
        if inline {
          unifiedRow(line)
        } else {
          HStack(alignment: .top, spacing: 0) {
            cell(line.old, content.left, .red, line.changed, size.width / 2)
            cell(line.new, content.right, .green, line.changed, size.width / 2)
          }.fixedSize(horizontal: false, vertical: true)
            .overlay(Rectangle().fill(Color(nsColor: .separatorColor)).frame(width: 1))
        }
      }
      .font(.system(size: 12, design: .monospaced))
      .background {
        GeometryReader { row in
          let frame = row.frame(in: .named("diff"))
          if frame.maxY > 0 && frame.minY < size.height {
            Color.clear.preference(key: VisibleRows.self, value: i..<(i + 1))
          }
        }
      }
    }
  }

  private func unifiedRow(_ line: ChangeLine) -> some View {
    let removed = line.new == nil
    let color: Color = removed ? .red : .green
    let text = line.new.map { content.right[$0] } ?? line.old.map { content.left[$0] } ?? ""
    return HStack(alignment: .top, spacing: 6) {
      number(line.old)
      number(line.new)
      Text(line.changed ? (removed ? "−" : "+") : " ").foregroundStyle(color).bold()
      Text(verbatim: text).textSelection(.enabled).fixedSize(horizontal: false, vertical: true)
        .frame(maxWidth: .infinity, alignment: .leading)
    }.padding(.trailing, 6).padding(.vertical, 2)
      .background(line.changed ? color.opacity(0.16) : .clear)
  }

  private func number(_ index: Int?) -> some View {
    let digits = max(3, String(max(content.left.count, content.right.count)).count)
    return Text(index.map { String($0 + 1) } ?? "").foregroundStyle(.secondary)
      .frame(width: CGFloat(digits * 8 + 5), alignment: .trailing)
  }

  private func cell(
    _ number: Int?, _ lines: [String], _ color: Color, _ changed: Bool, _ width: CGFloat
  )
    -> some View
  {
    HStack(alignment: .top, spacing: 8) {
      self.number(number)
      Text(verbatim: number.map { lines[$0] } ?? "").textSelection(.enabled).fixedSize(
        horizontal: false, vertical: true
      ).frame(maxWidth: .infinity, alignment: .leading)
    }.padding(.trailing, 5).padding(.vertical, 2).frame(width: width)
      .frame(maxHeight: .infinity, alignment: .topLeading)
      .background(
        changed ? (number == nil ? Color.gray.opacity(0.1) : color.opacity(0.19)) : .clear)
  }
}

private struct VisibleRows: PreferenceKey {
  static let defaultValue = 0..<0
  static func reduce(value: inout Range<Int>, nextValue: () -> Range<Int>) {
    let next = nextValue()
    guard !next.isEmpty else { return }
    value =
      value.isEmpty
      ? next : min(value.lowerBound, next.lowerBound)..<max(value.upperBound, next.upperBound)
  }
}

private struct DiffMap: View {
  let content: Comparison
  let inline: Bool
  let visible: Range<Int>
  let changesOnly: Bool
  let jump: (Int) -> Void

  var body: some View {
    GeometryReader { geo in
      let step = min(6, geo.size.height / CGFloat(content.lines.count))
      Canvas { context, size in
        func band(_ start: Int, _ count: Int, _ x: CGFloat, _ width: CGFloat, _ color: Color) {
          guard count > 0 else { return }
          let h = max(2, step * CGFloat(count))
          let y = min(size.height - h, max(0, step * (CGFloat(start) + CGFloat(count) / 2) - h / 2))
          let rect = CGRect(x: x, y: y, width: width, height: h)
          context.fill(Path(rect), with: .color(color.opacity(0.3)))
          context.fill(Path(CGRect(x: x, y: y, width: 3, height: h)), with: .color(color))
        }
        let width = inline ? size.width : size.width / 2
        for hunk in content.hunks {
          let start = hunk.rows.lowerBound
          // Keep both colors visible when a replacement fits in a couple of pixels.
          let compact =
            inline && hunk.removed > 0 && hunk.added > 0
            && step * CGFloat(hunk.rows.count) < 4
          let span = compact ? width / 2 : width
          band(start, hunk.removed, 0, span, .red)
          band(inline ? start + hunk.removed : start, hunk.added, size.width - span, span, .green)
        }
        // Sample at screen resolution, but always draw every change marker above.
        func stroke(_ text: String, _ x: CGFloat, _ y: CGFloat) {
          let prefix = text.utf8.prefix(88)
          let indent = prefix.prefix { $0 == 32 || $0 == 9 }.count
          guard prefix.count > indent else { return }
          let unit = (width - 7) / 88
          let rect = CGRect(
            x: x + 5 + CGFloat(indent) * unit, y: y,
            width: max(1, CGFloat(prefix.count - indent) * unit),
            height: min(2, max(0.6, step * 0.65)))
          context.fill(Path(rect), with: .color(.primary.opacity(0.34)))
        }
        let stride = max(1, Int(CGFloat(content.lines.count) / max(1, size.height)))
        for i in Swift.stride(from: 0, to: content.lines.count, by: stride) {
          let line = content.lines[i]
          let y = (CGFloat(i) + 0.5) * step
          if let old = line.old, !inline || line.new == nil { stroke(content.left[old], 0, y) }
          if let new = line.new { stroke(content.right[new], size.width - width, y) }
        }
      }
      .background(Color.primary.opacity(0.035))
      .overlay(alignment: .top) {
        if !visible.isEmpty && visible.count < content.lines.count {
          let height = max(6, CGFloat(visible.count) * step)
          let center = CGFloat(visible.lowerBound + visible.upperBound) * step / 2
          Rectangle().fill(Color.accentColor.opacity(0.09))
            .border(Color.accentColor.opacity(0.75))
            .frame(height: height)
            .offset(y: min(max(0, center - height / 2), geo.size.height - height))
        }
      }
      .contentShape(Rectangle())
      .gesture(
        DragGesture(minimumDistance: 0).onChanged { event in
          let height = max(1, step * CGFloat(content.lines.count))
          if let index = content.mapRow(
            at: event.location.y / height, tolerance: 2 / height, changesOnly: changesOnly)
          {
            jump(index)
          }
        }
      )
      .help("Карта файла. Нажмите или перетащите указатель для перехода к строке.")
    }
  }
}
