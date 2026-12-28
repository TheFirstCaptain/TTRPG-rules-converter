import AppKit
import UniformTypeIdentifiers

extension Dashboard {
    @objc func newProject() {
        guard !importing && !closing else { return }
        let picker = NSOpenPanel()
        picker.allowedContentTypes = [.pdf]
        picker.canChooseFiles = true
        picker.canChooseDirectories = false
        picker.allowsMultipleSelection = false
        picker.message = "Choose the source PDF for your new project."
        guard picker.runModal() == .OK, let pdf = picker.url else { return }
        promptForProjectName(pdf: pdf, name: pdf.deletingPathExtension().lastPathComponent)
    }

    private func promptForProjectName(pdf: URL, name: String) {
        guard !closing else { return }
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

        let chosenName = nameField.stringValue
        let books = paths.sourceBooks
        importing = true
        showSelection()
        DispatchQueue.global(qos: .userInitiated).async { [weak self] in
            let result = Result { try createProject(named: chosenName, from: pdf, in: books) }
            DispatchQueue.main.async {
                guard let self else { return }
                self.importing = false
                switch result {
                case .success:
                    self.preferredSelection = NavigationRow(project: chosenName, destination: .conversion)
                    self.refreshAfterChange()
                case .failure(let error):
                    self.showSelection()
                    self.alert(error.localizedDescription)
                    if !self.closing { self.promptForProjectName(pdf: pdf, name: chosenName) }
                }
                self.finishClosing()
            }
        }
    }

    @objc func start() {
        guard let selection = selectedRow, let phase = selection.destination.phase,
              detail.startButton.isEnabled else { return }
        do {
            try workers.start(name: selection.project, phase: phase)
            refreshAfterChange()
        } catch { alert(error.localizedDescription) }
    }

    @objc func pause() { setControl("pause") }
    @objc func stop() { setControl("stop") }

    private func setControl(_ action: String) {
        guard let name = selected else { return }
        do {
            try workers.setControl(action, project: name)
            refreshAfterChange()
        } catch { alert(error.localizedDescription) }
    }

    @objc func openProject() {
        if let name = selected { NSWorkspace.shared.open(paths.folder(name)) }
    }

    @objc func openVault() {
        guard let name = selected, let path = state(for: name)?.snapshot?.vaultPath else { return }
        let vault = URL(fileURLWithPath: path, isDirectory: true)
        guard FileManager.default.fileExists(atPath: vault.appendingPathComponent(".pdf-export.json").path),
              FileManager.default.fileExists(atPath: vault.appendingPathComponent("Rulebook.md").path) else {
            refreshAfterChange()
            return
        }
        var components = URLComponents()
        components.scheme = "obsidian"
        components.host = "open"
        components.queryItems = [URLQueryItem(name: "path", value: vault.path)]
        if let url = components.url { NSWorkspace.shared.open(url) }
    }

    @objc func completeReview() {
        guard let selection = selectedRow, selection.destination == .vault,
              detail.completeReviewButton.isEnabled else { return }
        let dialog = NSAlert()
        dialog.messageText = "Complete Obsidian review for \(selection.project)?"
        dialog.informativeText = "Confirm that you opened the generated vault in Obsidian and verified navigation, linked tables, embedded images, and multi-page image order."
        dialog.addButton(withTitle: "Mark Review Complete")
        dialog.addButton(withTitle: "Cancel")
        guard dialog.runModal() == .alertFirstButtonReturn else { return }
        let name = selection.project
        let client = backend
        busyProjects.insert(name)
        showSelection()
        DispatchQueue.global(qos: .userInitiated).async { [weak self] in
            let result = Result { try client.run(["complete-review", name]) }
            DispatchQueue.main.async {
                guard let self else { return }
                self.busyProjects.remove(name)
                if case .failure(let error) = result { self.alert(error.localizedDescription) }
                self.refreshAfterChange()
                self.finishClosing()
            }
        }
    }

    @objc func resolveContradictions() {
        guard let name = selected, detail.contradictionsButton.isEnabled,
              let entries = state(for: name)?.snapshot?.contradictions else { return }
        busyProjects.insert(name)
        showSelection()
        defer {
            busyProjects.remove(name)
            refreshAfterChange()
            finishClosing()
        }

        let unresolved = entries.filter { $0.ruling.isEmpty }
        let resolved = entries.count - unresolved.count
        var deferred = false
        for (index, entry) in unresolved.enumerated() {
            if closing { return }
            let dialog = NSAlert()
            dialog.messageText = "\(entry.title) — page \(entry.page)"
            dialog.informativeText = "\(resolved + index + 1) of \(entries.count)\n\n\(entry.conflict)\n\nProposed ruling:"
            let ruling = NSTextField(wrappingLabelWithString: entry.proposed)
            ruling.isEditable = true
            ruling.isSelectable = true
            ruling.isBezeled = true
            ruling.drawsBackground = true
            ruling.frame = NSRect(x: 0, y: 0, width: 420, height: 100)
            dialog.accessoryView = ruling
            dialog.addButton(withTitle: "Save Ruling")
            dialog.addButton(withTitle: "Defer")
            while true {
                guard dialog.runModal() == .alertFirstButtonReturn else { deferred = true; break }
                let decision = ruling.stringValue.trimmingCharacters(in: .whitespacesAndNewlines)
                guard !decision.isEmpty else { alert("Enter a ruling before saving."); continue }
                do {
                    try backend.run(["decide", name, entry.id, decision])
                    break
                } catch { alert(error.localizedDescription); return }
            }
        }
        if deferred {
            alert("Deferred rulings remain. Resolve them before resuming conversion.")
        } else {
            alert("All source rulings recorded. Start / Resume Conversion to continue independent validation.")
        }
    }
}
