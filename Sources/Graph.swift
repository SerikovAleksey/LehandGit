import SwiftUI

struct Lane {
  let hash: String
  let color: Int
}
struct Edge {
  let from: Int
  let to: Int
  let color: Int
}
struct GraphRow {
  let revision: Revision
  let column: Int
  let color: Int
  let edges: [Edge]
  let incoming: Bool
  static func layout(_ commits: [Revision]) -> [GraphRow] {
    var lanes = [Lane]()
    var palette = 0
    func newLane(_ hash: String) -> Lane {
      defer { palette += 1 }
      return Lane(hash: hash, color: palette)
    }
    return commits.map { r in
      let before = lanes
      let index = lanes.firstIndex { $0.hash == r.id } ?? lanes.count
      let lane = index == lanes.count ? newLane(r.id) : lanes.remove(at: index)
      for (n, parent) in r.parents.enumerated() where !lanes.contains(where: { $0.hash == parent })
      {
        lanes.insert(
          n == 0 ? Lane(hash: parent, color: lane.color) : newLane(parent),
          at: min(index + n, lanes.count))
      }
      var edges = [Edge]()
      for (i, l) in before.enumerated() where i != index {
        if let dest = lanes.firstIndex(where: { $0.hash == l.hash }) {
          edges.append(Edge(from: i, to: dest, color: l.color))
        }
      }
      for parent in r.parents {
        if let dest = lanes.firstIndex(where: { $0.hash == parent }) {
          edges.append(Edge(from: index, to: dest, color: lanes[dest].color))
        }
      }
      return GraphRow(
        revision: r, column: index, color: lane.color, edges: edges, incoming: index < before.count)
    }
  }
}
struct GraphCell: View {
  let row: GraphRow
  let columns: Int
  var body: some View {
    Canvas { ctx, size in
      let colors: [Color] = [.blue, .orange, .green, .purple, .pink, .teal, .indigo, .brown]
      func paint(_ i: Int) -> GraphicsContext.Shading { .color(colors[i % colors.count]) }
      func x(_ i: Int) -> CGFloat {
        10 + CGFloat(i) * min(15, (size.width - 20) / CGFloat(max(columns - 1, 1)))
      }
      let mid = size.height / 2
      let node = CGPoint(x: x(row.column), y: mid)
      for edge in row.edges {
        var p = Path()
        p.move(to: CGPoint(x: x(edge.from), y: 0))
        p.addLine(to: CGPoint(x: x(edge.from), y: mid))
        p.addCurve(
          to: CGPoint(x: x(edge.to), y: size.height),
          control1: CGPoint(x: x(edge.from), y: mid + 7),
          control2: CGPoint(x: x(edge.to), y: size.height - 7))
        ctx.stroke(p, with: paint(edge.color), lineWidth: 1.8)
      }
      if row.incoming {
        var p = Path()
        p.move(to: CGPoint(x: node.x, y: 0))
        p.addLine(to: node)
        ctx.stroke(p, with: paint(row.color), lineWidth: 1.8)
      }
      let circle = Path(ellipseIn: CGRect(x: node.x - 5, y: mid - 5, width: 10, height: 10))
      ctx.fill(circle, with: paint(row.color))
      if row.revision.parents.count > 1 {
        ctx.fill(
          Path(ellipseIn: CGRect(x: node.x - 2.5, y: mid - 2.5, width: 5, height: 5)),
          with: .color(.white))
      }
    }
  }
}
final class ColumnHeader: NSTableHeaderView {
  private var index = -1
  override func menu(for event: NSEvent) -> NSMenu? {
    guard let table = tableView else { return nil }
    index = column(at: convert(event.locationInWindow, from: nil))
    guard table.tableColumns.indices.contains(index) else { return nil }
    let menu = NSMenu()
    menu.autoenablesItems = false
    for (offset, title) in [(-1, "Переместить влево"), (1, "Переместить вправо")] {
      let item = menu.addItem(
        withTitle: title, action: #selector(moveColumn(_:)), keyEquivalent: "")
      item.target = self
      item.tag = offset
      item.isEnabled = table.tableColumns.indices.contains(index + offset)
    }
    return menu
  }
  @objc func moveColumn(_ item: NSMenuItem) {
    tableView?.moveColumn(index, toColumn: index + item.tag)
  }
}
final class HoverTable: NSTableView {
  var hover: ((Int) -> Void)?
  private var tracking: NSTrackingArea?
  private var delayed: DispatchWorkItem?
  private var last = -1
  override func updateTrackingAreas() {
    super.updateTrackingAreas()
    if let tracking { removeTrackingArea(tracking) }
    let area = NSTrackingArea(
      rect: .zero,
      options: [.inVisibleRect, .activeInKeyWindow, .mouseMoved, .mouseEnteredAndExited],
      owner: self, userInfo: nil)
    addTrackingArea(area)
    tracking = area
  }
  override func mouseMoved(with event: NSEvent) {
    super.mouseMoved(with: event)
    let index = row(at: convert(event.locationInWindow, from: nil))
    guard index != last else { return }
    delayed?.cancel()
    last = index
    let item = DispatchWorkItem { [weak self] in
      guard let self, index >= 0, index < self.numberOfRows, self.last == index else { return }
      self.hover?(index)
    }
    delayed = item
    DispatchQueue.main.asyncAfter(deadline: .now() + 0.32, execute: item)
  }
  override func mouseExited(with event: NSEvent) {
    last = -1
    delayed?.cancel()
    super.mouseExited(with: event)
  }
  override func mouseDown(with event: NSEvent) {
    delayed?.cancel()
    super.mouseDown(with: event)
  }
}
struct LogTable: NSViewRepresentable {
  let rows: [GraphRow]
  let search: String
  let actions: [String: String]
  let localIDs: Set<String>
  let invoke: (Operation, Revision) -> Void
  @Binding var selected: String?
  func makeCoordinator() -> Coordinator { Coordinator(self) }
  func makeNSView(context: Context) -> NSScrollView {
    let scroll = NSScrollView()
    scroll.hasVerticalScroller = true
    scroll.hasHorizontalScroller = true
    scroll.autohidesScrollers = true
    let table = HoverTable()
    table.headerView = ColumnHeader(frame: table.headerView?.frame ?? .zero)
    table.rowHeight = 29
    table.intercellSpacing = NSSize(width: 6, height: 0)
    table.allowsColumnReordering = true
    table.allowsColumnResizing = true
    table.columnAutoresizingStyle = .lastColumnOnlyAutoresizingStyle
    for (key, title, width) in [
      ("graph", "Граф", 78), ("id", "Коммит", 74), ("message", "Сообщение", 360),
      ("actions", "Действия", 88), ("author", "Автор", 134), ("date", "Дата", 103),
    ] {
      let column = NSTableColumn(identifier: NSUserInterfaceItemIdentifier(key))
      column.title = title
      column.minWidth = 46
      column.width = CGFloat(width)
      column.resizingMask =
        key == "message" ? [.userResizingMask, .autoresizingMask] : [.userResizingMask]
      table.addTableColumn(column)
    }
    table.autosaveName = "LehandGitLogColumns"
    table.autosaveTableColumns = true
    table.delegate = context.coordinator
    table.dataSource = context.coordinator
    table.hover = { [weak c = context.coordinator] i in c?.select(i) }
    let menu = NSMenu()
    menu.delegate = context.coordinator
    table.menu = menu
    context.coordinator.table = table
    scroll.documentView = table
    return scroll
  }
  func updateNSView(_ scroll: NSScrollView, context: Context) {
    guard let table = scroll.documentView as? HoverTable else { return }
    let c = context.coordinator
    let changed = c.ids != rows.map(\.revision.id)
    let searching = c.owner.search != search
    let reload = changed || searching || c.owner.actions != actions
    c.owner = self
    c.updating = true
    defer { c.updating = false }
    if reload {
      c.ids = rows.map(\.revision.id)
      c.columns = 1 + (rows.map(\.column).max() ?? 0)
      table.reloadData()
    }
    if let selected, let i = c.ids.firstIndex(of: selected) {
      if table.selectedRow != i {
        table.selectRowIndexes(IndexSet(integer: i), byExtendingSelection: false)
      }
    } else if table.selectedRow >= 0 {
      table.deselectAll(nil)
    }
    if searching, let i = rows.firstIndex(where: { c.matches($0.revision) }) {
      table.scrollRowToVisible(i)
    }
  }
  final class Coordinator: NSObject, NSTableViewDataSource, NSTableViewDelegate, NSMenuDelegate {
    var owner: LogTable
    weak var table: NSTableView?
    var updating = false
    var ids = [String]()
    var columns = 1
    init(_ owner: LogTable) { self.owner = owner }
    func menuNeedsUpdate(_ menu: NSMenu) {
      menu.removeAllItems()
      guard let i = table?.clickedRow, owner.rows.indices.contains(i) else { return }
      let revision = owner.rows[i].revision
      let local = owner.localIDs.contains(revision.id)
      let title = menu.addItem(
        withTitle: String(revision.id.prefix(9)) + (local ? " · Локальный" : " · История"),
        action: nil, keyEquivalent: "")
      title.isEnabled = false
      let groups: [[Operation]] = [
        local ? [.push, .pull, .fetch] : [], [.compare, .checkout, .branch, .tag],
        [.merge, .rebase, .pick, .revert], [.reset] + (local ? [.drop] : []), [.copy],
      ]
      for group in groups where !group.isEmpty {
        menu.addItem(.separator())
        for operation in group {
          let item = menu.addItem(
            withTitle: operation.rawValue, action: #selector(performOperation(_:)),
            keyEquivalent: "")
          item.target = self
          item.representedObject = revision
          item.displayGitIcon(operation.image)
        }
      }
    }
    @objc func performOperation(_ item: NSMenuItem) {
      guard let rev = item.representedObject as? Revision, let op = Operation(rawValue: item.title)
      else { return }
      if op == .copy {
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(rev.id, forType: .string)
      } else {
        owner.invoke(op, rev)
      }
    }
    func matches(_ r: Revision) -> Bool {
      [r.subject, r.id, r.author, r.refs].contains {
        $0.localizedCaseInsensitiveContains(owner.search)
      }
    }
    func select(_ i: Int) {
      if !updating && owner.rows.indices.contains(i) { owner.selected = owner.rows[i].revision.id }
    }
    func tableViewSelectionDidChange(_ notification: Notification) {
      select(table?.selectedRow ?? -1)
    }
    func numberOfRows(in tableView: NSTableView) -> Int { owner.rows.count }
    func tableView(_ tableView: NSTableView, viewFor column: NSTableColumn?, row i: Int) -> NSView?
    {
      let row = owner.rows[i]
      let r = row.revision
      let field = NSTextField(labelWithString: "")
      field.lineBreakMode = .byTruncatingTail
      switch column?.identifier.rawValue {
      case "graph": return NSHostingView(rootView: GraphCell(row: row, columns: columns))
      case "id":
        field.stringValue = String(r.id.prefix(8))
        field.font = .monospacedSystemFont(ofSize: 11, weight: .regular)
      case "date": field.stringValue = r.date
      case "actions":
        field.stringValue = owner.actions[r.id] ?? ""
        field.textColor = .secondaryLabelColor
      case "author": field.stringValue = r.author
      default:
        let label = NSMutableAttributedString()
        if !r.refs.isEmpty {
          let color: NSColor =
            r.refs.contains("HEAD ->")
            ? .systemGreen : r.refs.contains("tag:") ? .systemOrange : .systemBlue
          label.append(
            NSAttributedString(
              string: " " + r.refs + " ",
              attributes: [
                .foregroundColor: color, .font: NSFont.boldSystemFont(ofSize: 11),
                .backgroundColor: color.withAlphaComponent(0.13),
              ]))
        }
        label.append(NSAttributedString(string: " " + r.subject))
        field.attributedStringValue = label
        if !owner.search.isEmpty && matches(r) {
          field.drawsBackground = true
          field.backgroundColor = NSColor.systemYellow.withAlphaComponent(0.28)
        }
      }
      field.toolTip = field.stringValue
      return NSHostingView(
        rootView: FieldView(field: field).frame(
          maxWidth: .infinity, maxHeight: .infinity, alignment: .leading))
    }
  }
}
private struct FieldView: NSViewRepresentable {
  let field: NSTextField
  func makeNSView(context: Context) -> NSTextField {
    field.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
    return field
  }
  func updateNSView(_ nsView: NSTextField, context: Context) {}
}

extension NSMenuItem {
  func displayGitIcon(_ name: String) {
    image = icon(name)
    // NSMenuItem.ImageVisibility.visible is public in macOS 27, but the
    // Command Line Tools build also targets the macOS 26.5 SDK.
    if responds(to: NSSelectorFromString("setPreferredImageVisibility:")) {
      setValue(1, forKey: "preferredImageVisibility")
    }
  }
}
