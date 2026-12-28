import AppKit

final class Dashboard: NSObject, NSApplicationDelegate, NSWindowDelegate {
    let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 1080, height: 900),
                          styleMask: [.titled, .closable, .miniaturizable, .resizable],
                          backing: .buffered, defer: false)
    let paths = ProjectPaths(root: root)
    lazy var backend = BackendClient(paths: paths)
    lazy var workers = WorkerController(backend: backend)
    lazy var sidebar = ProjectSidebar(target: self, action: #selector(newProject))
    lazy var detail = ProjectDetailView(target: self)

    private var states: [String: ProjectState] = [:]
    private var timer: Timer?
    private let snapshotQueue = DispatchQueue(label: "rulebook.snapshots", qos: .userInitiated)
    private let activityQueue = DispatchQueue(label: "rulebook.activity", qos: .utility)
    private var refreshing = false
    private var refreshRequested = false
    private var revision = 0
    private var panelRequest = 0
    private var panelProject: String?
    var preferredSelection: NavigationRow?
    var closing = false
    var importing = false
    var busyProjects = Set<String>()

    var selectedRow: NavigationRow? { sidebar.selected }
    var selected: String? { selectedRow?.project }
    func state(for project: String) -> ProjectState? { states[project] }

    func applicationDidFinishLaunching(_ notification: Notification) {
        if let iconURL = Bundle.main.url(forResource: "AppIcon", withExtension: "icns"),
           let icon = NSImage(contentsOf: iconURL) {
            app.applicationIconImage = icon
        }
        let menu = NSMenu()
        let appMenu = NSMenuItem()
        let actions = NSMenu()
        actions.addItem(withTitle: "Quit Rulebook Converter", action: #selector(NSApplication.terminate(_:)), keyEquivalent: "q")
        appMenu.submenu = actions
        menu.addItem(appMenu)
        app.mainMenu = menu

        window.title = "Rulebook Converter"
        window.minSize = NSSize(width: 900, height: 780)
        window.delegate = self
        window.center()
        let split = NSSplitView()
        split.isVertical = true
        split.dividerStyle = .thin
        window.contentView = split
        split.addArrangedSubview(sidebar)
        split.addArrangedSubview(detail)
        split.setPosition(260, ofDividerAt: 0)
        sidebar.onSelection = { [weak self] in self?.showSelection() }
        workers.onExit = { [weak self] in
            self?.refreshAfterChange()
            self?.finishClosing()
        }

        window.makeKeyAndOrderFront(nil)
        window.contentView?.layoutSubtreeIfNeeded()
        detail.layoutPanels()
        app.activate(ignoringOtherApps: true)
        refresh()
        timer = Timer.scheduledTimer(withTimeInterval: 2, repeats: true) { [weak self] _ in self?.refresh() }
    }

    func refresh() {
        if refreshing {
            refreshRequested = true
            return
        }
        refreshing = true
        refreshRequested = false
        let requestedRevision = revision
        let client = backend
        snapshotQueue.async { [weak self] in
            let result = Result { try client.projects() }
            DispatchQueue.main.async {
                guard let self else { return }
                self.refreshing = false
                if requestedRevision == self.revision {
                    switch result {
                    case .success(let projects):
                        self.states = Dictionary(uniqueKeysWithValues: projects.map { ($0.name, $0) })
                        let preferred = self.preferredSelection.flatMap { wanted in
                            self.states[wanted.project] != nil ? wanted : nil
                        }
                        self.sidebar.update(projects, preferred: preferred)
                        if preferred != nil { self.preferredSelection = nil }
                        self.showSelection()
                    case .failure(let error):
                        self.detail.showError(error.localizedDescription)
                    }
                }
                if self.refreshRequested { self.refresh() }
            }
        }
    }

    func refreshAfterChange() {
        // A response started before a mutation must never overwrite newer state.
        revision += 1
        showSelection()
        refresh()
    }

    func showSelection() {
        let selection = selectedRow
        let project = selection.flatMap { states[$0.project] }
        sidebar.setImportEnabled(!importing && !closing)
        detail.render(selection: selection, project: project,
                      localPhase: selection.flatMap { workers.phase(for: $0.project) },
                      busy: selection.map { busyProjects.contains($0.project) } ?? false,
                      closing: closing)
        panelRequest += 1
        guard let selection else {
            panelProject = nil
            detail.setPanels(.empty)
            return
        }
        if panelProject != selection.project {
            panelProject = selection.project
            detail.setPanels(.empty)
        }
        let request = panelRequest
        let folder = project?.snapshot.map { URL(fileURLWithPath: $0.folderPath) } ?? paths.folder(selection.project)
        let tracker = project?.snapshot?.tracker ?? ""
        activityQueue.async { [weak self] in
            let panels = ActivityPanels.load(folder: folder, tracker: tracker)
            DispatchQueue.main.async {
                guard let self, self.panelRequest == request else { return }
                self.detail.setPanels(panels)
            }
        }
    }

    func windowDidResize(_ notification: Notification) {
        detail.updateHeaderHeight()
    }

    func alert(_ message: String) {
        let alert = NSAlert()
        alert.messageText = message
        alert.runModal()
    }

    func windowShouldClose(_ sender: NSWindow) -> Bool {
        app.terminate(nil)
        return false
    }

    func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
        if workers.isEmpty && !importing && busyProjects.isEmpty { return .terminateNow }
        if closing { return .terminateLater }
        do {
            try workers.pauseAll()
            closing = true
            refreshAfterChange()
            window.title = "Rulebook Converter — Saving and pausing…"
            return .terminateLater
        } catch {
            alert(error.localizedDescription)
            return .terminateCancel
        }
    }

    func finishClosing() {
        if closing && workers.isEmpty && !importing && busyProjects.isEmpty {
            timer?.invalidate()
            app.reply(toApplicationShouldTerminate: true)
        }
    }
}
