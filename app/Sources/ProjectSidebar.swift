import AppKit

final class ProjectSidebar: NSStackView, NSTableViewDataSource, NSTableViewDelegate {
    private struct Row: Equatable {
        let navigation: NavigationRow
        let status: StepStatus?
    }

    private let table = NSTableView()
    private let newButton: NSButton
    private var rows: [Row] = []
    private var updating = false
    var onSelection: (() -> Void)?

    var selected: NavigationRow? {
        rows.indices.contains(table.selectedRow) ? rows[table.selectedRow].navigation : nil
    }

    init(target: AnyObject, action: Selector) {
        newButton = NSButton(title: "New Conversion…", target: target, action: action)
        super.init(frame: .zero)
        orientation = .vertical
        alignment = .leading
        spacing = 12
        edgeInsets = NSEdgeInsets(top: 18, left: 14, bottom: 18, right: 14)
        let heading = NSTextField(labelWithString: "Projects")
        heading.font = .systemFont(ofSize: 20, weight: .semibold)
        heading.alignment = .left
        addArrangedSubview(heading)
        addArrangedSubview(newButton)
        let column = NSTableColumn(identifier: NSUserInterfaceItemIdentifier("project"))
        column.title = "Rulebooks"
        table.addTableColumn(column)
        table.headerView = nil
        table.rowHeight = 30
        table.style = .sourceList
        table.backgroundColor = .clear
        table.intercellSpacing = NSSize(width: 0, height: 2)
        table.columnAutoresizingStyle = .lastColumnOnlyAutoresizingStyle
        table.dataSource = self
        table.delegate = self
        let list = NSScrollView()
        list.documentView = table
        list.drawsBackground = false
        list.hasVerticalScroller = true
        addArrangedSubview(list)
        list.widthAnchor.constraint(equalTo: widthAnchor, constant: -28).isActive = true
        widthAnchor.constraint(equalToConstant: 260).isActive = true
    }

    required init?(coder: NSCoder) { fatalError("Use init(target:action:)") }

    override var isOpaque: Bool { true }

    override func draw(_ dirtyRect: NSRect) {
        let dark = effectiveAppearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua
        let background = dark
            ? NSColor(srgbRed: 0.23, green: 0.21, blue: 0.19, alpha: 1)
            : NSColor(srgbRed: 0.92, green: 0.88, blue: 0.82, alpha: 1)
        background.setFill()
        dirtyRect.fill()
        super.draw(dirtyRect)
    }

    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        needsDisplay = true
    }

    func setImportEnabled(_ enabled: Bool) { newButton.isEnabled = enabled }

    func update(_ projects: [ProjectState], preferred: NavigationRow? = nil) {
        let previousSelection = selected
        let updated = projects.flatMap { project in
            Destination.allCases.map { destination in
                Row(navigation: NavigationRow(project: project.name, destination: destination),
                    status: destination.phase.map { project.status(for: $0) })
            }
        }
        guard updated != rows || preferred != nil else { return }
        updating = true
        defer { updating = false }
        if updated != rows {
            rows = updated
            table.reloadData()
        }
        let wanted = preferred ?? previousSelection
        if let wanted, let index = rows.firstIndex(where: { $0.navigation == wanted }) {
            table.selectRowIndexes(IndexSet(integer: index), byExtendingSelection: false)
            if preferred != nil { table.scrollRowToVisible(index) }
        } else if !rows.isEmpty {
            table.selectRowIndexes(IndexSet(integer: 0), byExtendingSelection: false)
        } else {
            table.deselectAll(nil)
        }
    }

    func numberOfRows(in tableView: NSTableView) -> Int { rows.count }

    func tableView(_ tableView: NSTableView, heightOfRow row: Int) -> CGFloat {
        rows[row].navigation.destination == .overview ? 38 : 30
    }

    func tableView(_ tableView: NSTableView, viewFor tableColumn: NSTableColumn?, row: Int) -> NSView? {
        let item = rows[row]
        let isProject = item.navigation.destination == .overview
        let label = NSTextField(labelWithString: isProject ? item.navigation.project : item.navigation.destination.label)
        label.font = .systemFont(ofSize: 13, weight: isProject ? .semibold : .regular)
        label.lineBreakMode = .byTruncatingTail
        label.toolTip = item.status?.rawValue ?? item.navigation.project
        let cell = NSTableCellView()
        let stack = NSStackView()
        stack.orientation = .horizontal
        stack.alignment = .centerY
        stack.spacing = 5
        if let status = item.status { stack.addArrangedSubview(statusIcon(status)) }
        stack.addArrangedSubview(label)
        cell.textField = label
        stack.translatesAutoresizingMaskIntoConstraints = false
        cell.addSubview(stack)
        NSLayoutConstraint.activate([
            stack.leadingAnchor.constraint(equalTo: cell.leadingAnchor, constant: isProject ? 6 : 18),
            stack.trailingAnchor.constraint(equalTo: cell.trailingAnchor, constant: -6),
            stack.centerYAnchor.constraint(equalTo: cell.centerYAnchor)
        ])
        return cell
    }

    func tableViewSelectionDidChange(_ notification: Notification) {
        if !updating { onSelection?() }
    }
}
