import AppKit
import Foundation

let root = URL(fileURLWithPath: CommandLine.arguments[0]).standardizedFileURL.deletingLastPathComponent()
let app = NSApplication.shared
app.setActivationPolicy(.regular)

func command(_ args: [String]) -> (Data, String) {
    let process = Process()
    process.executableURL = URL(fileURLWithPath: "/usr/bin/env")
    var environment = ProcessInfo.processInfo.environment
    environment["PYTHONDONTWRITEBYTECODE"] = "1"
    process.environment = environment
    process.arguments = ["python3", root.appendingPathComponent("progress_state.py").path] + args
    let output = Pipe()
    process.standardOutput = output
    process.standardError = output
    do {
        try process.run()
        let data = output.fileHandleForReading.readDataToEndOfFile()
        process.waitUntilExit()
        return (data, process.terminationStatus == 0 ? "" : String(decoding: data, as: UTF8.self))
    } catch { return (Data(), error.localizedDescription) }
}

final class Dashboard: NSObject {
    let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 660, height: 530),
                          styleMask: [.titled, .closable, .miniaturizable], backing: .buffered, defer: false)
    let projects = NSPopUpButton()
    let phase = NSSegmentedControl(labels: ["Phase 1 · Conversion", "Phase 2 · Vault"], trackingMode: .selectOne, target: nil, action: nil)
    let title = NSTextField(labelWithString: "")
    let subtitle = NSTextField(wrappingLabelWithString: "")
    let bar = NSProgressIndicator()
    let steps = (0..<5).map { _ in NSTextField(wrappingLabelWithString: "") }
    let status = NSTextField(wrappingLabelWithString: "")
    var timer: Timer?

    func start() {
        window.title = "Rulebook Conversion"
        window.center()
        let stack = NSStackView()
        stack.orientation = .vertical
        stack.alignment = .leading
        stack.spacing = 14
        stack.edgeInsets = NSEdgeInsets(top: 24, left: 28, bottom: 24, right: 28)
        window.contentView = stack
        let (data, _) = command(["projects"])
        projects.addItems(withTitles: (try? JSONSerialization.jsonObject(with: data) as? [String]) ?? [])
        projects.target = self
        projects.action = #selector(refresh)
        if CommandLine.arguments.count > 1 { projects.selectItem(withTitle: CommandLine.arguments[1]) }
        stack.addArrangedSubview(projects)
        phase.selectedSegment = 0
        phase.target = self
        phase.action = #selector(refresh)
        stack.addArrangedSubview(phase)
        title.font = .systemFont(ofSize: 26, weight: .semibold)
        stack.addArrangedSubview(title)
        stack.addArrangedSubview(subtitle)
        bar.isIndeterminate = false
        bar.maxValue = 1
        stack.addArrangedSubview(bar)
        bar.widthAnchor.constraint(equalTo: stack.widthAnchor, constant: -56).isActive = true
        for step in steps {
            step.font = .systemFont(ofSize: 14)
            stack.addArrangedSubview(step)
        }
        status.textColor = .secondaryLabelColor
        stack.addArrangedSubview(status)
        let buttons = NSStackView()
        for (label, action) in [("Pause", #selector(pause)), ("Resume", #selector(resume)), ("Stop", #selector(stop))] {
            buttons.addArrangedSubview(NSButton(title: label, target: self, action: action))
        }
        stack.addArrangedSubview(buttons)
        refresh()
        timer = Timer.scheduledTimer(timeInterval: 2, target: self, selector: #selector(refresh), userInfo: nil, repeats: true)
        window.makeKeyAndOrderFront(nil)
        app.activate(ignoringOtherApps: true)
    }

    @objc func refresh() {
        guard let project = projects.titleOfSelectedItem else { return }
        let (data, error) = command(["snapshot", project])
        guard let state = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any] else {
            status.stringValue = error
            return
        }
        func number(_ key: String) -> Int { state[key] as? Int ?? 0 }
        let total = number("total")
        let validated = state["validated"] as? Bool ?? false
        let reviewed = number("reviewed")
        let control = state["control"] as? String ?? "run"
        title.stringValue = project
        if phase.selectedSegment == 0 {
            subtitle.stringValue = "\(reviewed) of \(total) physical pages verified"
            bar.doubleValue = total > 0 ? Double(reviewed) / Double(total) : 0
            let next = (state["nextPages"] as? [Int] ?? []).map(String.init).joined(separator: ", ")
            let lines = [
                "Source and extraction    \(number("anchored")) / \(total) pages",
                "Page triage    \(number("triaged")) / \(total) pages",
                "Reconstruction and visual review    \(reviewed) / \(total) confirmed",
                "Independent validation    " + (validated ? "Promoted" : "Pending"),
                next.isEmpty ? "Review queue empty" : "Next physical pages    " + next
            ]
            for (label, line) in zip(steps, lines) { label.stringValue = line }
        } else {
            let export = state["export"] as? [String: Any] ?? [:]
            let done = export["done"] as? Int ?? 0
            let count = export["total"] as? Int ?? 0
            subtitle.stringValue = validated ? "\(total) validated source pages" : "Waiting for Phase 1 validation"
            bar.doubleValue = validated && count > 0 ? Double(done) / Double(count) : 0
            let lines = [
                "Image selection    \(number("selected")) configured crops",
                "Image preparation    \(number("images")) images in existing vault",
                "Note generation    \(number("notes")) notes in existing vault",
                "Export    " + (export["step"] as? String ?? "No recorded run") + (count > 0 ? "  \(done)/\(count)" : ""),
                "Final Obsidian inspection    See Progress.md"
            ]
            for (label, line) in zip(steps, lines) { label.stringValue = line }
        }
        status.stringValue = control == "run" ? "Ready · Live project updates every 2 seconds" : "\(control.capitalized) requested · Takes effect at a safe checkpoint"
    }

    func setControl(_ value: String) {
        guard let project = projects.titleOfSelectedItem else { return }
        let (_, error) = command([value, project])
        refresh()
        if !error.isEmpty { status.stringValue = error }
    }
    @objc func pause() { setControl("pause") }
    @objc func resume() { setControl("run") }
    @objc func stop() { setControl("stop") }
}

let dashboard = Dashboard()
dashboard.start()
app.run()
