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

final class Dashboard: NSObject, NSApplicationDelegate, NSWindowDelegate, NSTableViewDataSource, NSTableViewDelegate {
    let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 1080, height: 900),
                          styleMask: [.titled, .closable, .miniaturizable, .resizable], backing: .buffered, defer: false)
    let table = NSTableView()
    let title = NSTextField(labelWithString: "Select a project")
    let status = NSTextField(labelWithString: "")
    let summary = NSTextField(wrappingLabelWithString: "")
    let steps = NSStackView()
    var displayedSteps = ""
    let details = NSTextView()
    let activity = NSTextView()
    let phase = NSSegmentedControl(labels: ["Conversion", "Obsidian vault"], trackingMode: .selectOne, target: nil, action: nil)
    lazy var startButton = NSButton(title: "Start / Resume", target: self, action: #selector(start))
    lazy var pauseButton = NSButton(title: "Pause", target: self, action: #selector(pause))
    lazy var stopButton = NSButton(title: "Stop", target: self, action: #selector(stop))
    lazy var contradictionsButton = NSButton(title: "Resolve Contradictions", target: self, action: #selector(resolveContradictions))
    var names: [String] = []
    var states: [String: [String: Any]] = [:]
    var workers: [String: Process] = [:]
    var timer: Timer?
    var closing = false
    var refreshing = false

    var selected: String? {
        names.indices.contains(table.selectedRow) ? names[table.selectedRow] : nil
    }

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

        let sidebar = NSStackView()
        sidebar.orientation = .vertical
        sidebar.alignment = .width
        sidebar.spacing = 12
        sidebar.edgeInsets = NSEdgeInsets(top: 18, left: 14, bottom: 18, right: 14)
        let heading = NSTextField(labelWithString: "Projects")
        heading.font = .systemFont(ofSize: 20, weight: .semibold)
        sidebar.addArrangedSubview(heading)
        sidebar.addArrangedSubview(NSButton(title: "New Conversion…", target: self, action: #selector(newProject)))
        let column = NSTableColumn(identifier: NSUserInterfaceItemIdentifier("project"))
        column.title = "Rulebooks"
        table.addTableColumn(column)
        table.headerView = nil
        table.rowHeight = 48
        table.dataSource = self
        table.delegate = self
        let list = NSScrollView()
        list.documentView = table
        list.hasVerticalScroller = true
        sidebar.addArrangedSubview(list)
        sidebar.widthAnchor.constraint(greaterThanOrEqualToConstant: 220).isActive = true
        split.addArrangedSubview(sidebar)

        let main = NSStackView()
        main.orientation = .vertical
        main.alignment = .width
        main.spacing = 10
        main.edgeInsets = NSEdgeInsets(top: 22, left: 24, bottom: 22, right: 24)
        title.font = .systemFont(ofSize: 28, weight: .semibold)
        status.font = .systemFont(ofSize: 14, weight: .medium)
        status.textColor = .secondaryLabelColor
        phase.selectedSegment = 0
        phase.target = self
        phase.action = #selector(showSelection)
        for view in [title, status, phase, summary] as [NSView] { main.addArrangedSubview(view) }
        steps.orientation = .vertical
        steps.alignment = .width
        steps.spacing = 5
        main.addArrangedSubview(steps)
        let buttons = NSStackView(views: [startButton, pauseButton, stopButton,
            NSButton(title: "Open Project", target: self, action: #selector(openProject)),
            NSButton(title: "Open Vault", target: self, action: #selector(openVault))])
        main.addArrangedSubview(buttons)
        main.addArrangedSubview(contradictionsButton)
        let tabs = NSSplitView()
        tabs.isVertical = false
        tabs.dividerStyle = .thin
        tabs.addArrangedSubview(textPanel("Review checkpoint", details))
        tabs.addArrangedSubview(textPanel("Live Codex activity", activity))
        main.addArrangedSubview(tabs)
        tabs.heightAnchor.constraint(greaterThanOrEqualToConstant: 180).isActive = true
        split.addArrangedSubview(main)
        split.setPosition(260, ofDividerAt: 0)
        refresh()
        if !names.isEmpty { table.selectRowIndexes(IndexSet(integer: 0), byExtendingSelection: false) }
        timer = Timer.scheduledTimer(withTimeInterval: 2, repeats: true) { [weak self] _ in self?.refresh() }
        window.makeKeyAndOrderFront(nil)
        app.activate(ignoringOtherApps: true)
    }

    func textPanel(_ label: String, _ text: NSTextView) -> NSView {
        let stack = NSStackView()
        stack.orientation = .vertical
        stack.alignment = .width
        let heading = NSTextField(labelWithString: label)
        heading.font = .systemFont(ofSize: 13, weight: .semibold)
        stack.addArrangedSubview(heading)
        text.isEditable = false
        text.font = .monospacedSystemFont(ofSize: 11, weight: .regular)
        text.isVerticallyResizable = true
        text.autoresizingMask = [.width]
        text.textContainer?.widthTracksTextView = true
        let scroll = NSScrollView()
        scroll.documentView = text
        scroll.hasVerticalScroller = true
        scroll.borderType = .bezelBorder
        stack.addArrangedSubview(scroll)
        return stack
    }

    func numberOfRows(in tableView: NSTableView) -> Int { names.count }
    func tableView(_ tableView: NSTableView, viewFor tableColumn: NSTableColumn?, row: Int) -> NSView? {
        let name = names[row]
        let state = states[name] ?? [:]
        let label = NSTextField(wrappingLabelWithString: "\(name)\n\(stateLabel(name, state))")
        label.font = .systemFont(ofSize: 13)
        return label
    }
    func tableViewSelectionDidChange(_ notification: Notification) {
        if !refreshing {
            if let name = selected, let run = states[name]?["appRun"] as? [String: Any] {
                phase.selectedSegment = run["phase"] as? String == "vault" ? 1 : 0
            }
            showSelection()
        }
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
        let old = selected
        do {
            names = try JSONSerialization.jsonObject(with: backend(["projects"])) as? [String] ?? []
            for name in names {
                do { states[name] = try JSONSerialization.jsonObject(with: backend(["snapshot", name])) as? [String: Any] }
                catch { states[name] = ["error": error.localizedDescription] }
            }
            table.reloadData()
            if let old, let index = names.firstIndex(of: old) {
                table.selectRowIndexes(IndexSet(integer: index), byExtendingSelection: false)
            }
            showSelection()
        } catch { status.stringValue = error.localizedDescription }
    }

    @objc func showSelection() {
        guard let name = selected else {
            startButton.isEnabled = false; pauseButton.isEnabled = false; stopButton.isEnabled = false; contradictionsButton.isEnabled = false
            return
        }
        let state = states[name] ?? [:]
        let active = workers[name]?.isRunning == true || state["workerActive"] as? Bool == true
        let validated = state["validated"] as? Bool == true
        let vault = phase.selectedSegment == 1
        let control = state["control"] as? String ?? "run"
        func n(_ key: String) -> Int { state[key] as? Int ?? 0 }
        title.stringValue = name
        status.stringValue = state["error"] as? String ?? stateLabel(name, state)
        let contradictions = state["contradictions"] as? [[String: Any]] ?? []
        let pending = contradictions.filter { ($0["ruling"] as? String ?? "").isEmpty }.count
        contradictionsButton.title = "Resolve Contradictions (\(contradictions.count - pending)/\(contradictions.count))"
        contradictionsButton.isEnabled = !active && !closing && !contradictions.isEmpty
        startButton.isEnabled = pending == 0 && !closing && !active && state["error"] == nil && (vault ? validated : !validated)
        startButton.title = vault ? "Start / Resume Export" : "Start / Resume Conversion"
        pauseButton.isEnabled = active && control == "run" && !closing
        stopButton.isEnabled = active && control != "stop" && !closing
        phase.isEnabled = !active
        if vault {
            let export = state["export"] as? [String: Any] ?? [:]
            summary.stringValue = "\(validated ? "Validated source" : "Requires Phase 1 validation")  •  \(n("selected")) crops configured  •  \(n("images")) images  •  \(n("notes")) notes\n\(export["step"] ?? "No export run")"
        } else {
            let next = (state["nextPages"] as? [Int] ?? []).map(String.init).joined(separator: ", ")
            summary.stringValue = "\(n("reviewed")) / \(n("total")) pages verified  •  \(n("triaged")) triaged  •  \(n("anchored")) extracted\nIndependent validation: \(validated ? "Promoted" : "Pending")  •  Next pages: \(next.isEmpty ? "—" : next)"
        }
        let phaseSteps = state["steps"] as? [String: [[String: Any]]] ?? [:]
        showSteps(phaseSteps[vault ? "vault" : "conversion"] ?? [])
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

    func showSteps(_ entries: [[String: Any]]) {
        let signature = (try? JSONSerialization.data(withJSONObject: entries, options: [.sortedKeys]))
            .map { String(decoding: $0, as: UTF8.self) } ?? ""
        guard signature != displayedSteps else { return }
        displayedSteps = signature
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
            row.heightAnchor.constraint(greaterThanOrEqualToConstant: 28).isActive = true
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
            steps.addArrangedSubview(row)
        }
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
        picker.allowsMultipleSelection = false
        guard picker.runModal() == .OK, let pdf = picker.url else { return }
        let name = pdf.deletingPathExtension().lastPathComponent
        let folder = root.appendingPathComponent("source-books").appendingPathComponent(name)
        do {
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: false)
            do { try FileManager.default.copyItem(at: pdf, to: folder.appendingPathComponent(pdf.lastPathComponent)) }
            catch { try? FileManager.default.removeItem(at: folder); throw error }
            refresh()
            if let index = names.firstIndex(of: name) { table.selectRowIndexes(IndexSet(integer: index), byExtendingSelection: false) }
            phase.selectedSegment = 0
            showSelection()
        } catch { alert(error.localizedDescription) }
    }

    @objc func start() {
        guard let name = selected, startButton.isEnabled else { return }
        let executable = ProcessInfo.processInfo.environment["RULEBOOK_CODEX"] ?? ""
        guard FileManager.default.isExecutableFile(atPath: executable) else {
            alert("Codex CLI was not found. Launch from a terminal with Codex on PATH."); return
        }
        let folder = root.appendingPathComponent("source-books").appendingPathComponent(name)
        let log = folder.appendingPathComponent(".app-activity.log")
        let worker = Process()
        worker.executableURL = URL(fileURLWithPath: "/usr/bin/env")
        worker.arguments = ["python3", root.appendingPathComponent("app_worker.py").path, name, phase.selectedSegment == 0 ? "conversion" : "vault", executable]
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
    @objc func openVault() {
        if let name = selected {
            let vault = root.appendingPathComponent("source-books").appendingPathComponent(name).appendingPathComponent("obsidian")
            if FileManager.default.fileExists(atPath: vault.path) {
                var components = URLComponents()
                components.scheme = "obsidian"
                components.host = "open"
                components.queryItems = [URLQueryItem(name: "path", value: vault.path)]
                if let url = components.url { NSWorkspace.shared.open(url) }
            } else { alert("No vault has been generated yet.") }
        }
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
