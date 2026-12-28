import AppKit
import UniformTypeIdentifiers

let bundle = Bundle.main.bundleURL
let contents = bundle.appendingPathComponent("Contents/Resources")
func launchSetting(_ name: String) -> String? {
    try? String(contentsOf: contents.appendingPathComponent(name), encoding: .utf8)
        .trimmingCharacters(in: .newlines)
}
if let path = launchSetting("cli-path") { setenv("PATH", path, 1) }
if let codex = launchSetting("codex-path") { setenv("RULEBOOK_CODEX", codex, 1) }
let root = bundle.pathExtension == "app"
    ? bundle.deletingLastPathComponent().deletingLastPathComponent()
    : URL(fileURLWithPath: FileManager.default.currentDirectoryPath)
let app = NSApplication.shared
setenv("PYTHONDONTWRITEBYTECODE", "1", 1)

func backend(_ arguments: [String]) throws -> Data {
    let process = Process()
    process.executableURL = URL(fileURLWithPath: "/usr/bin/env")
    process.arguments = ["python3", root.appendingPathComponent("progress_state.py").path] + arguments
    process.currentDirectoryURL = root
    let pipe = Pipe()
    process.standardOutput = pipe
    process.standardError = pipe
    try process.run()
    let data = pipe.fileHandleForReading.readDataToEndOfFile()
    process.waitUntilExit()
    guard process.terminationStatus == 0 else {
        throw NSError(domain: "Rulebook", code: 1, userInfo: [NSLocalizedDescriptionKey: String(decoding: data, as: UTF8.self)])
    }
    return data
}

func projectImportError(_ message: String) -> NSError {
    NSError(domain: "Rulebook", code: 1, userInfo: [NSLocalizedDescriptionKey: message])
}

func createProject(named name: String, from pdf: URL, in sourceBooks: URL) throws {
    guard !name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
        throw projectImportError("Enter a project name.")
    }
    guard name != ".", name != "..", !name.contains("/"), !name.contains(":"),
          name.rangeOfCharacter(from: .controlCharacters) == nil else {
        throw projectImportError("Use a single folder name without slashes, colons or control characters.")
    }
    guard !name.hasPrefix("-"), name != "obsidian" else {
        throw projectImportError("Choose a different name. This name is reserved by the conversion tools.")
    }

    let files = FileManager.default
    let folder = sourceBooks.appendingPathComponent(name, isDirectory: true)
    guard !files.fileExists(atPath: folder.path) else {
        throw projectImportError("A folder named “\(name)” already exists. Choose another project name.")
    }

    // Stage beside source-books so a failed or incomplete copy never appears in the project list.
    let staging = sourceBooks.deletingLastPathComponent()
        .appendingPathComponent(".project-import-\(UUID().uuidString)", isDirectory: true)
    try files.createDirectory(at: staging, withIntermediateDirectories: false)
    defer { try? files.removeItem(at: staging) }
    try files.copyItem(at: pdf.resolvingSymlinksInPath(),
                       to: staging.appendingPathComponent(pdf.lastPathComponent))
    for subfolder in ["output/markdown-conversion", "output/obsidian-conversion"] {
        try files.createDirectory(at: staging.appendingPathComponent(subfolder, isDirectory: true),
                                  withIntermediateDirectories: true)
    }
    // moveItem fails if another import has already created the destination.
    try files.moveItem(at: staging, to: folder)
}

final class ProjectSidebar: NSStackView {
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
}

final class ProjectDetailPane: NSView {
    override var isOpaque: Bool { true }

    override func draw(_ dirtyRect: NSRect) {
        let dark = effectiveAppearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua
        let background = dark
            ? NSColor(srgbRed: 0.19, green: 0.17, blue: 0.15, alpha: 1)
            : NSColor(srgbRed: 0.97, green: 0.95, blue: 0.91, alpha: 1)
        background.setFill()
        dirtyRect.fill()
        super.draw(dirtyRect)
    }

    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        needsDisplay = true
    }
}

final class Dashboard: NSObject, NSApplicationDelegate, NSWindowDelegate, NSTableViewDataSource, NSTableViewDelegate {
    let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 1080, height: 900),
                          styleMask: [.titled, .closable, .miniaturizable, .resizable], backing: .buffered, defer: false)
    let table = NSTableView()
    let title = NSTextField(labelWithString: "Select a project")
    let status = NSTextField(labelWithString: "")
    let summary = NSTextField(wrappingLabelWithString: "")
    let detailHeader = NSStackView()
    lazy var headerHeight = detailHeader.heightAnchor.constraint(equalToConstant: 240)
    let steps = NSStackView()
    lazy var stepsHeight = steps.heightAnchor.constraint(equalToConstant: 0)
    var displayedSteps = ""
    let details = NSTextView()
    let activity = NSTextView()
    enum Destination: CaseIterable {
        case overview, conversion, vault

        var label: String {
            switch self {
            case .overview: return "Project overview"
            case .conversion: return "Convert to Markdown"
            case .vault: return "Convert to Obsidian"
            }
        }
        var key: String { self == .vault ? "vault" : "conversion" }
    }
    struct NavigationRow: Equatable {
        let project: String
        let destination: Destination
    }
    let pageHeading = NSTextField(labelWithString: "")
    lazy var startButton = NSButton(title: "Start / Resume", target: self, action: #selector(start))
    lazy var pauseButton = NSButton(title: "Pause", target: self, action: #selector(pause))
    lazy var stopButton = NSButton(title: "Stop", target: self, action: #selector(stop))
    lazy var openVaultButton = NSButton(title: "Open Vault", target: self, action: #selector(openVault))
    lazy var completeReviewButton = NSButton(title: "Mark Review Complete", target: self, action: #selector(completeReview))
    lazy var contradictionsButton = NSButton(title: "Resolve Contradictions", target: self, action: #selector(resolveContradictions))
    var names: [String] = []
    var states: [String: [String: Any]] = [:]
    var workers: [String: Process] = [:]
    var timer: Timer?
    var closing = false
    var refreshing = false

    var navigationRows: [NavigationRow] {
        names.flatMap { name in Destination.allCases.map { NavigationRow(project: name, destination: $0) } }
    }
    var selectedRow: NavigationRow? {
        let rows = navigationRows
        return rows.indices.contains(table.selectedRow) ? rows[table.selectedRow] : nil
    }
    var selected: String? { selectedRow?.project }

    func applicationDidFinishLaunching(_ notification: Notification) {
        if let iconURL = Bundle.main.url(forResource: "AppIcon", withExtension: "icns"),
           let icon = NSImage(contentsOf: iconURL) {
            app.applicationIconImage = icon
        }
        let menu = NSMenu()
        let appMenu = NSMenuItem()
        menu.addItem(appMenu)
        let actions = NSMenu()
        actions.addItem(withTitle: "Quit Rulebook Converter", action: #selector(NSApplication.terminate(_:)), keyEquivalent: "q")
        appMenu.submenu = actions
        app.mainMenu = menu
        window.title = "Rulebook Converter"
        window.minSize = NSSize(width: 900, height: 780)
        window.delegate = self
        window.center()
        let split = NSSplitView()
        split.isVertical = true
        split.dividerStyle = .thin
        window.contentView = split

        let sidebar = ProjectSidebar()
        sidebar.orientation = .vertical
        sidebar.alignment = .leading
        sidebar.spacing = 12
        sidebar.edgeInsets = NSEdgeInsets(top: 18, left: 14, bottom: 18, right: 14)
        let heading = NSTextField(labelWithString: "Projects")
        heading.font = .systemFont(ofSize: 20, weight: .semibold)
        heading.alignment = .left
        sidebar.addArrangedSubview(heading)
        sidebar.addArrangedSubview(NSButton(title: "New Conversion…", target: self, action: #selector(newProject)))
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
        sidebar.addArrangedSubview(list)
        list.widthAnchor.constraint(equalTo: sidebar.widthAnchor, constant: -28).isActive = true
        sidebar.widthAnchor.constraint(equalToConstant: 260).isActive = true
        split.addArrangedSubview(sidebar)

        let detailPane = ProjectDetailPane()
        let main = detailHeader
        main.orientation = .vertical
        main.alignment = .leading
        main.distribution = .fill
        main.spacing = 10
        main.edgeInsets = NSEdgeInsets(top: 22, left: 24, bottom: 0, right: 24)
        headerHeight.isActive = true
        title.font = .systemFont(ofSize: 28, weight: .semibold)
        status.font = .systemFont(ofSize: 14, weight: .medium)
        status.textColor = .secondaryLabelColor
        pageHeading.font = .systemFont(ofSize: 17, weight: .semibold)
        for label in [title, status, pageHeading, summary] {
            label.alignment = .left
            main.addArrangedSubview(label)
            label.widthAnchor.constraint(equalTo: main.widthAnchor, constant: -48).isActive = true
        }
        steps.orientation = .vertical
        steps.alignment = .leading
        steps.distribution = .fill
        steps.spacing = 5
        main.addArrangedSubview(steps)
        steps.widthAnchor.constraint(equalTo: main.widthAnchor, constant: -48).isActive = true
        stepsHeight.isActive = true
        let buttons = NSStackView(views: [startButton, pauseButton, stopButton,
            NSButton(title: "Open Project", target: self, action: #selector(openProject)),
            openVaultButton])
        buttons.orientation = .horizontal
        buttons.alignment = .centerY
        buttons.heightAnchor.constraint(equalToConstant: 28).isActive = true
        main.addArrangedSubview(buttons)
        main.addArrangedSubview(completeReviewButton)
        main.addArrangedSubview(contradictionsButton)
        let tabs = NSSplitView()
        tabs.isVertical = false
        tabs.dividerStyle = .thin
        tabs.addArrangedSubview(textPanel("Review checkpoint", details))
        tabs.addArrangedSubview(textPanel("Live Codex activity", activity))
        main.translatesAutoresizingMaskIntoConstraints = false
        tabs.translatesAutoresizingMaskIntoConstraints = false
        detailPane.addSubview(main)
        detailPane.addSubview(tabs)
        NSLayoutConstraint.activate([
            main.topAnchor.constraint(equalTo: detailPane.topAnchor),
            main.leadingAnchor.constraint(equalTo: detailPane.leadingAnchor),
            main.trailingAnchor.constraint(equalTo: detailPane.trailingAnchor),
            tabs.topAnchor.constraint(equalTo: main.bottomAnchor, constant: 10),
            tabs.leadingAnchor.constraint(equalTo: detailPane.leadingAnchor, constant: 24),
            tabs.trailingAnchor.constraint(equalTo: detailPane.trailingAnchor, constant: -24),
            tabs.bottomAnchor.constraint(equalTo: detailPane.bottomAnchor, constant: -22),
            tabs.heightAnchor.constraint(greaterThanOrEqualToConstant: 180)
        ])
        split.addArrangedSubview(detailPane)
        split.setPosition(260, ofDividerAt: 0)
        refresh()
        if !names.isEmpty { table.selectRowIndexes(IndexSet(integer: 0), byExtendingSelection: false) }
        timer = Timer.scheduledTimer(withTimeInterval: 2, repeats: true) { [weak self] _ in self?.refresh() }
        window.makeKeyAndOrderFront(nil)
        window.contentView?.layoutSubtreeIfNeeded()
        tabs.setPosition(tabs.bounds.height / 2, ofDividerAt: 0)
        app.activate(ignoringOtherApps: true)
    }

    func textPanel(_ label: String, _ text: NSTextView) -> NSView {
        let stack = NSStackView()
        stack.orientation = .vertical
        stack.alignment = .leading
        stack.distribution = .fill
        stack.spacing = 6
        let heading = NSTextField(labelWithString: label)
        heading.font = .systemFont(ofSize: 13, weight: .semibold)
        stack.addArrangedSubview(heading)
        text.isEditable = false
        text.drawsBackground = true
        text.backgroundColor = .white
        text.textColor = .black
        text.font = .monospacedSystemFont(ofSize: 11, weight: .regular)
        text.isVerticallyResizable = true
        text.isHorizontallyResizable = false
        text.autoresizingMask = [.width]
        text.textContainer?.widthTracksTextView = true
        let scroll = NSScrollView()
        scroll.documentView = text
        scroll.drawsBackground = true
        scroll.backgroundColor = .white
        scroll.hasVerticalScroller = true
        scroll.borderType = .bezelBorder
        stack.addArrangedSubview(scroll)
        scroll.widthAnchor.constraint(equalTo: stack.widthAnchor).isActive = true
        scroll.heightAnchor.constraint(greaterThanOrEqualToConstant: 60).isActive = true
        return stack
    }

    func numberOfRows(in tableView: NSTableView) -> Int { navigationRows.count }

    func tableView(_ tableView: NSTableView, heightOfRow row: Int) -> CGFloat {
        navigationRows[row].destination == .overview ? 38 : 30
    }

    func phaseStatus(_ destination: Destination, _ state: [String: Any]) -> String {
        if state["error"] != nil { return "Blocked" }
        if destination == .vault && state["validated"] as? Bool != true { return "Pending" }
        let phases = state["steps"] as? [String: [[String: Any]]] ?? [:]
        let statuses = (phases[destination.key] ?? []).compactMap { $0["status"] as? String }
        if !statuses.isEmpty && statuses.allSatisfy({ $0 == "Done" }) { return "Done" }
        if statuses.contains("Blocked") { return "Blocked" }
        let run = state["appRun"] as? [String: Any] ?? [:]
        if run["phase"] as? String == destination.key && run["status"] as? String == "error" { return "Blocked" }
        let workStatuses = destination == .vault ? Array(statuses.dropFirst()) : statuses
        if workStatuses.contains("In progress") || workStatuses.contains("Done") { return "In progress" }
        return "Pending"
    }

    func statusIcon(_ state: String) -> NSImageView {
        let symbol: String
        let color: NSColor
        switch state {
        case "Done": symbol = "checkmark.circle.fill"; color = .systemGreen
        case "Blocked": symbol = "xmark.circle.fill"; color = .systemRed
        case "In progress": symbol = "circle.lefthalf.filled"; color = .systemBlue
        default: symbol = "circle"; color = .tertiaryLabelColor
        }
        let icon = NSImageView()
        icon.image = NSImage(systemSymbolName: symbol, accessibilityDescription: state)
        icon.contentTintColor = color
        icon.widthAnchor.constraint(equalToConstant: 22).isActive = true
        return icon
    }

    func tableView(_ tableView: NSTableView, viewFor tableColumn: NSTableColumn?, row: Int) -> NSView? {
        let item = navigationRows[row]
        let state = states[item.project] ?? [:]
        let isProject = item.destination == .overview
        let label = NSTextField(labelWithString: isProject ? item.project : item.destination.label)
        label.font = .systemFont(ofSize: 13, weight: isProject ? .semibold : .regular)
        label.lineBreakMode = .byTruncatingTail
        label.toolTip = isProject ? item.project : phaseStatus(item.destination, state)
        let cell = NSTableCellView()
        let stack = NSStackView()
        stack.orientation = .horizontal
        stack.alignment = .centerY
        stack.spacing = 5
        if !isProject { stack.addArrangedSubview(statusIcon(phaseStatus(item.destination, state))) }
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
        if !refreshing { showSelection() }
    }

    func stateLabel(_ name: String, _ state: [String: Any]) -> String {
        let control = state["control"] as? String ?? "run"
        if workers[name]?.isRunning == true || state["workerActive"] as? Bool == true {
            return control == "pause" ? "Pausing…" : control == "stop" ? "Stopping…" : "Running"
        }
        if (state["contradictions"] as? [[String: Any]] ?? []).contains(where: { ($0["ruling"] as? String ?? "").isEmpty }) { return "Needs source clarification" }
        if control == "pause" { return "Paused" }
        if control == "stop" { return "Stopped" }
        if state["validated"] as? Bool == true { return "Validated" }
        let run = state["appRun"] as? [String: Any]
        if run?["status"] as? String == "error" { return "Needs attention" }
        let count = state["total"] as? Int ?? 0
        return count == 0 ? "Ready to start" : "\(state["reviewed"] ?? 0)/\(count) reviewed · Ready to resume"
    }

    func refresh() {
        guard !refreshing else { return }
        refreshing = true
        defer { refreshing = false }
        let old = selectedRow
        do {
            names = try JSONSerialization.jsonObject(with: backend(["projects"])) as? [String] ?? []
            for name in names {
                do { states[name] = try JSONSerialization.jsonObject(with: backend(["snapshot", name])) as? [String: Any] }
                catch { states[name] = ["error": error.localizedDescription] }
            }
            table.reloadData()
            if let old, let index = navigationRows.firstIndex(of: old) {
                table.selectRowIndexes(IndexSet(integer: index), byExtendingSelection: false)
            }
            showSelection()
        } catch { status.stringValue = error.localizedDescription }
    }

    @objc func showSelection() {
        guard let selection = selectedRow else {
            completeReviewButton.isHidden = true
            completeReviewButton.isEnabled = false
            openVaultButton.isEnabled = false
            startButton.isEnabled = false; pauseButton.isEnabled = false; stopButton.isEnabled = false; contradictionsButton.isEnabled = false
            return
        }
        let name = selection.project
        openVaultButton.isEnabled = generatedVault(for: name) != nil
        let destination = selection.destination
        let overview = destination == .overview
        let state = states[name] ?? [:]
        let active = workers[name]?.isRunning == true || state["workerActive"] as? Bool == true
        let validated = state["validated"] as? Bool == true
        let vault = destination == .vault
        let control = state["control"] as? String ?? "run"
        func n(_ key: String) -> Int { state[key] as? Int ?? 0 }
        title.stringValue = name
        pageHeading.stringValue = destination.label
        status.stringValue = state["error"] as? String ?? stateLabel(name, state)
        let contradictions = state["contradictions"] as? [[String: Any]] ?? []
        let pending = contradictions.filter { ($0["ruling"] as? String ?? "").isEmpty }.count
        contradictionsButton.title = "Resolve Contradictions (\(contradictions.count - pending)/\(contradictions.count))"
        contradictionsButton.isEnabled = !active && !closing && !contradictions.isEmpty
        startButton.isHidden = overview
        startButton.isEnabled = !overview && pending == 0 && !closing && !active && state["error"] == nil && (vault ? validated : !validated)
        startButton.title = vault ? "Start / Resume Export" : (n("total") == 0 ? "Start Conversion" : "Start / Resume Conversion")
        let run = state["appRun"] as? [String: Any] ?? [:]
        let controlsCurrentRun = overview || run["phase"] as? String == destination.key
        pauseButton.isEnabled = active && controlsCurrentRun && control == "run" && !closing
        stopButton.isEnabled = active && controlsCurrentRun && control != "stop" && !closing
        if overview {
            summary.stringValue = "Markdown: \(phaseStatus(.conversion, state))  •  \(n("reviewed")) / \(n("total")) pages verified\nObsidian: \(phaseStatus(.vault, state))  •  \(n("notes")) notes  •  \(n("images")) images"
        } else if vault {
            let export = state["export"] as? [String: Any] ?? [:]
            summary.stringValue = "\(validated ? "Validated source" : "Requires Phase 1 validation")  •  \(n("selected")) crops configured  •  \(n("images")) images  •  \(n("notes")) notes\n\(export["step"] ?? "No export run")"
        } else {
            let next = (state["nextPages"] as? [Int] ?? []).map(String.init).joined(separator: ", ")
            summary.stringValue = "\(n("reviewed")) / \(n("total")) pages verified  •  \(n("triaged")) triaged  •  \(n("anchored")) extracted\nIndependent validation: \(validated ? "Promoted" : "Pending")  •  Next pages: \(next.isEmpty ? "—" : next)"
        }
        let phaseSteps = state["steps"] as? [String: [[String: Any]]] ?? [:]
        let vaultSteps = phaseSteps["vault"] ?? []
        let reviewDone = vaultSteps.last?["status"] as? String == "Done"
        let readyForReview = !vaultSteps.isEmpty && vaultSteps.dropLast().allSatisfy { $0["status"] as? String == "Done" }
        completeReviewButton.isHidden = !vault
        completeReviewButton.title = reviewDone ? "Obsidian Review Complete" : "Mark Review Complete"
        completeReviewButton.isEnabled = vault && readyForReview && !reviewDone && !active && !closing && state["error"] == nil
        completeReviewButton.toolTip = "Confirm your review of the vault in Obsidian after all earlier steps are complete."
        if vault && reviewDone {
            summary.stringValue = "Validated source  •  \(n("selected")) crops configured  •  \(n("images")) images  •  \(n("notes")) notes\nObsidian review complete"
            startButton.isEnabled = false
        }
        if overview {
            showSteps([Destination.conversion, .vault].map { item in
                ["title": item.label, "status": phaseStatus(item, state)]
            })
        } else {
            showSteps(phaseSteps[destination.key] ?? [])
        }
        updateHeaderHeight()
        let folder = root.appendingPathComponent("source-books").appendingPathComponent(name)
        let report = (try? FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil))?.first { $0.lastPathComponent.hasSuffix("_Validation_Report.md") }
        var checkpoint = state["tracker"] as? String ?? "No review checkpoint yet."
        if let report, let content = try? String(contentsOf: report, encoding: .utf8) {
            checkpoint += "\n\n" + String(content.suffix(12000))
        }
        if details.string != checkpoint { details.string = checkpoint }
        let log = folder.appendingPathComponent(".app-activity.log")
        if let handle = try? FileHandle(forReadingFrom: log) {
            let end = (try? handle.seekToEnd()) ?? 0
            try? handle.seek(toOffset: end > 100000 ? end - 100000 : 0)
            let raw = String(decoding: (try? handle.readToEnd()) ?? Data(), as: UTF8.self)
            try? handle.close()
            let formatted = raw.split(separator: "\n").compactMap { line -> String? in
                guard let event = (try? JSONSerialization.jsonObject(with: Data(line.utf8))) as? [String: Any] else { return String(line) }
                if let item = event["item"] as? [String: Any] {
                    if let message = item["text"] as? String { return message }
                    if let command = item["command"] as? String { return "Command: " + command }
                    if let type = item["type"] as? String, type.contains("agent") { return String(line) }
                    return nil
                }
                return event["message"] as? String
            }.joined(separator: "\n\n")
            if activity.string != formatted { activity.string = formatted; activity.scrollToEndOfDocument(nil) }
        } else { activity.string = "Activity will appear when a conversion starts." }
    }

    func updateHeaderHeight() {
        let views = detailHeader.arrangedSubviews.filter { !$0.isHidden }
        let width = max(200, detailHeader.bounds.width - 48)
        let contentHeight = views.reduce(CGFloat.zero) { height, view in
            if view === steps { return height + stepsHeight.constant }
            if view is NSStackView { return height + 28 }
            if view === summary {
                let bounds = NSRect(x: 0, y: 0, width: width, height: 1000)
                return height + (summary.cell?.cellSize(forBounds: bounds).height ?? summary.intrinsicContentSize.height)
            }
            return height + view.intrinsicContentSize.height
        }
        headerHeight.constant = ceil(contentHeight + 22 + CGFloat(max(0, views.count - 1)) * detailHeader.spacing)
    }

    func windowDidResize(_ notification: Notification) {
        updateHeaderHeight()
    }

    func showSteps(_ entries: [[String: Any]]) {
        let signature = (try? JSONSerialization.data(withJSONObject: entries, options: [.sortedKeys]))
            .map { String(decoding: $0, as: UTF8.self) } ?? ""
        guard signature != displayedSteps else { return }
        displayedSteps = signature
        stepsHeight.constant = CGFloat(entries.count * 28 + max(0, entries.count - 1) * 5)
        for view in steps.arrangedSubviews {
            steps.removeArrangedSubview(view)
            view.removeFromSuperview()
        }
        for entry in entries {
            let state = entry["status"] as? String ?? "Pending"
            let row = NSStackView()
            row.orientation = .horizontal
            row.alignment = .centerY
            row.spacing = 10
            row.heightAnchor.constraint(equalToConstant: 28).isActive = true
            let icon = statusIcon(state)
            row.addArrangedSubview(icon)
            let label = NSTextField(labelWithString: entry["title"] as? String ?? "")
            label.font = .systemFont(ofSize: 13, weight: .medium)
            label.setContentHuggingPriority(.defaultLow, for: .horizontal)
            row.addArrangedSubview(label)
            let done = entry["done"] as? Int
            let total = entry["total"] as? Int ?? 0
            if state == "In progress" {
                let bar = NSProgressIndicator()
                bar.style = .bar
                bar.controlSize = .small
                bar.isIndeterminate = total == 0
                bar.maxValue = Double(max(total, 1))
                bar.doubleValue = Double(done ?? 0)
                bar.widthAnchor.constraint(equalToConstant: 120).isActive = true
                row.addArrangedSubview(bar)
                if bar.isIndeterminate { bar.startAnimation(nil) }
            }
            let text = total > 0 && done != nil ? "\(done!) / \(total)" : state
            let badge = NSTextField(labelWithString: text)
            badge.font = .monospacedDigitSystemFont(ofSize: 11, weight: .medium)
            badge.textColor = state == "Blocked" ? .systemRed : .secondaryLabelColor
            badge.alignment = .right
            badge.widthAnchor.constraint(equalToConstant: 92).isActive = true
            badge.toolTip = state
            row.addArrangedSubview(badge)
            badge.trailingAnchor.constraint(equalTo: row.trailingAnchor).isActive = true
            steps.addArrangedSubview(row)
            row.widthAnchor.constraint(equalTo: steps.widthAnchor).isActive = true
        }
    }

    @objc func completeReview() {
        guard let selection = selectedRow, selection.destination == .vault, completeReviewButton.isEnabled else { return }
        let dialog = NSAlert()
        dialog.messageText = "Complete Obsidian review for \(selection.project)?"
        dialog.informativeText = "Confirm that you opened the generated vault in Obsidian and verified navigation, linked tables, embedded images, and multi-page image order."
        dialog.addButton(withTitle: "Mark Review Complete")
        dialog.addButton(withTitle: "Cancel")
        guard dialog.runModal() == .alertFirstButtonReturn else { return }
        do {
            _ = try backend(["complete-review", selection.project])
            refresh()
        } catch { alert(error.localizedDescription) }
    }

    @objc func resolveContradictions() {
        guard let name = selected, contradictionsButton.isEnabled else { return }
        var deferred = Set<String>()
        while let entries = states[name]?["contradictions"] as? [[String: Any]],
              let entry = entries.first(where: { ($0["ruling"] as? String ?? "").isEmpty && !deferred.contains($0["id"] as? String ?? "") }),
              let identifier = entry["id"] as? String {
            let remaining = entries.filter { ($0["ruling"] as? String ?? "").isEmpty }.count
            let dialog = NSAlert()
            dialog.messageText = "\(entry["title"] ?? identifier) — page \(entry["page"] ?? "?")"
            let proposed = entry["proposed"] as? String ?? ""
            dialog.informativeText = "\(entries.count - remaining + 1) of \(entries.count)\n\n\(entry["conflict"] ?? "")\n\nProposed ruling:"
            let ruling = NSTextField(wrappingLabelWithString: proposed)
            ruling.isEditable = true
            ruling.isSelectable = true
            ruling.isBezeled = true
            ruling.drawsBackground = true
            ruling.frame = NSRect(x: 0, y: 0, width: 420, height: 100)
            dialog.accessoryView = ruling
            dialog.addButton(withTitle: "Save Ruling")
            dialog.addButton(withTitle: "Defer")
            guard dialog.runModal() == .alertFirstButtonReturn else { deferred.insert(identifier); continue }
            let decision = ruling.stringValue.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !decision.isEmpty else { alert("Enter a ruling before saving."); continue }
            do {
                _ = try backend(["decide", name, identifier, decision])
                refresh()
            } catch { alert(error.localizedDescription); return }
        }
        if deferred.isEmpty {
            alert("All source rulings recorded. Start / Resume Conversion to continue independent validation.")
        } else {
            alert("Deferred rulings remain. Resolve them before resuming conversion.")
        }
    }

    @objc func newProject() {
        let picker = NSOpenPanel()
        picker.allowedContentTypes = [.pdf]
        picker.canChooseFiles = true
        picker.canChooseDirectories = false
        picker.allowsMultipleSelection = false
        picker.message = "Choose the source PDF for your new project."
        guard picker.runModal() == .OK, let pdf = picker.url else { return }
        var name = pdf.deletingPathExtension().lastPathComponent
        let sourceBooks = root.appendingPathComponent("source-books", isDirectory: true)
        while true {
            let dialog = NSAlert()
            dialog.messageText = "Name your project"
            dialog.informativeText = "The original PDF, “\(pdf.lastPathComponent)”, will be copied into a new project folder under source-books."
            let nameField = NSTextField(string: name)
            nameField.frame = NSRect(x: 0, y: 0, width: 340, height: 24)
            nameField.placeholderString = "Project name"
            nameField.setAccessibilityLabel("Project name")
            dialog.accessoryView = nameField
            dialog.addButton(withTitle: "Create Project")
            dialog.addButton(withTitle: "Cancel")
            dialog.window.initialFirstResponder = nameField
            guard dialog.runModal() == .alertFirstButtonReturn else { return }
            name = nameField.stringValue
            do {
                try createProject(named: name, from: pdf, in: sourceBooks)
            } catch {
                alert(error.localizedDescription)
                continue
            }
            refresh()
            if let index = navigationRows.firstIndex(of: NavigationRow(project: name, destination: .conversion)) {
                table.selectRowIndexes(IndexSet(integer: index), byExtendingSelection: false)
                table.scrollRowToVisible(index)
            }
            showSelection()
            return
        }
    }

    @objc func start() {
        guard let selection = selectedRow, selection.destination != .overview, startButton.isEnabled else { return }
        let name = selection.project
        let executable = ProcessInfo.processInfo.environment["RULEBOOK_CODEX"] ?? ""
        guard FileManager.default.isExecutableFile(atPath: executable) else {
            alert("Codex CLI was not found. Launch from a terminal with Codex on PATH."); return
        }
        let folder = root.appendingPathComponent("source-books").appendingPathComponent(name)
        let log = folder.appendingPathComponent(".app-activity.log")
        let worker = Process()
        worker.executableURL = URL(fileURLWithPath: "/usr/bin/env")
        worker.arguments = ["python3", root.appendingPathComponent("app_worker.py").path, name, selection.destination.key, executable]
        worker.currentDirectoryURL = root
        do {
            if !FileManager.default.fileExists(atPath: log.path) { FileManager.default.createFile(atPath: log.path, contents: nil) }
            let handle = try FileHandle(forWritingTo: log)
            try handle.seekToEnd()
            worker.standardOutput = handle
            worker.standardError = handle
            worker.terminationHandler = { [weak self] _ in
                try? handle.close()
                DispatchQueue.main.async {
                    self?.workers.removeValue(forKey: name)
                    self?.refresh()
                    self?.finishClosing()
                }
            }
            _ = try backend(["run", name])
            try worker.run()
            workers[name] = worker
            refresh()
        } catch { alert(error.localizedDescription) }
    }

    func setControl(_ action: String) {
        guard let name = selected else { return }
        do { _ = try backend([action, name]); refresh() }
        catch { alert(error.localizedDescription) }
    }
    @objc func pause() { setControl("pause") }
    @objc func stop() { setControl("stop") }
    @objc func openProject() {
        if let name = selected { NSWorkspace.shared.open(root.appendingPathComponent("source-books").appendingPathComponent(name)) }
    }
    func generatedVault(for name: String) -> URL? {
        let vault = root.appendingPathComponent("source-books").appendingPathComponent(name)
            .appendingPathComponent("output/obsidian-conversion", isDirectory: true)
        let files = FileManager.default
        var isDirectory: ObjCBool = false
        guard files.fileExists(atPath: vault.path, isDirectory: &isDirectory), isDirectory.boolValue,
              files.fileExists(atPath: vault.appendingPathComponent(".pdf-export.json").path),
              files.fileExists(atPath: vault.appendingPathComponent("Rulebook.md").path) else { return nil }
        return vault
    }

    @objc func openVault() {
        guard let name = selected, let vault = generatedVault(for: name) else {
            openVaultButton.isEnabled = false
            return
        }
        var components = URLComponents()
        components.scheme = "obsidian"
        components.host = "open"
        components.queryItems = [URLQueryItem(name: "path", value: vault.path)]
        if let url = components.url { NSWorkspace.shared.open(url) }
    }
    func alert(_ message: String) { let alert = NSAlert(); alert.messageText = message; alert.runModal() }

    func windowShouldClose(_ sender: NSWindow) -> Bool {
        app.terminate(nil)
        return false
    }
    func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
        if workers.isEmpty { return .terminateNow }
        do {
            for name in workers.keys { _ = try backend(["pause", name]) }
            closing = true
            refresh()
            window.title = "Rulebook Converter — Saving and pausing…"
            return .terminateLater
        } catch { alert(error.localizedDescription); return .terminateCancel }
    }
    func finishClosing() {
        if closing && workers.isEmpty { app.reply(toApplicationShouldTerminate: true) }
    }
}

let dashboard = Dashboard()
app.delegate = dashboard
app.setActivationPolicy(.regular)
app.run()
