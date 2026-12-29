import AppKit

final class ProjectDetailView: NSView {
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
    private let title = NSTextField(labelWithString: "Select a project")
    private let status = NSTextField(labelWithString: "")
    private let conversionTracker = ConversionTracker()
    private let trackerStatus = NSTextField(labelWithString: "")
    private let summary = NSTextField(wrappingLabelWithString: "")
    private let pageHeading = NSTextField(labelWithString: "")
    private let detailHeader = NSStackView()
    private lazy var headerHeight = detailHeader.heightAnchor.constraint(equalToConstant: 240)
    private let steps = NSStackView()
    private lazy var stepsHeight = steps.heightAnchor.constraint(equalToConstant: 0)
    private var displayedSteps: [ReviewStep] = []
    private let details = NSTextView()
    private let activity = NSTextView()
    private let tabs = NSSplitView()
    let startButton: NSButton
    let pauseButton: NSButton
    let stopButton: NSButton
    let openVaultButton: NSButton
    let completeReviewButton: NSButton
    let contradictionsButton: NSButton
    private let openProjectButton: NSButton

    init(target: Dashboard) {
        startButton = NSButton(title: "Start / Resume", target: target, action: #selector(Dashboard.start))
        pauseButton = NSButton(title: "Pause", target: target, action: #selector(Dashboard.pause))
        stopButton = NSButton(title: "Stop", target: target, action: #selector(Dashboard.stop))
        openVaultButton = NSButton(title: "Open Vault", target: target, action: #selector(Dashboard.openVault))
        completeReviewButton = NSButton(title: "Mark Review Complete", target: target, action: #selector(Dashboard.completeReview))
        contradictionsButton = NSButton(title: "Resolve Contradictions", target: target, action: #selector(Dashboard.resolveContradictions))
        openProjectButton = NSButton(title: "Open Project", target: target, action: #selector(Dashboard.openProject))
        super.init(frame: .zero)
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
        for label in [title, status, pageHeading] {
            label.alignment = .left
            main.addArrangedSubview(label)
            label.widthAnchor.constraint(equalTo: main.widthAnchor, constant: -48).isActive = true
        }
        main.addArrangedSubview(conversionTracker)
        conversionTracker.widthAnchor.constraint(equalTo: main.widthAnchor, constant: -48).isActive = true
        trackerStatus.font = .systemFont(ofSize: 14, weight: .semibold)
        main.addArrangedSubview(trackerStatus)
        trackerStatus.widthAnchor.constraint(equalTo: main.widthAnchor, constant: -48).isActive = true
        main.addArrangedSubview(summary)
        summary.widthAnchor.constraint(equalTo: main.widthAnchor, constant: -48).isActive = true
        steps.orientation = .vertical
        steps.alignment = .leading
        steps.distribution = .fill
        steps.spacing = 5
        main.addArrangedSubview(steps)
        steps.widthAnchor.constraint(equalTo: main.widthAnchor, constant: -48).isActive = true
        stepsHeight.isActive = true
        let buttons = NSStackView(views: [startButton, pauseButton, stopButton,
            openProjectButton,
            openVaultButton])
        buttons.orientation = .horizontal
        buttons.alignment = .centerY
        buttons.heightAnchor.constraint(equalToConstant: 28).isActive = true
        main.addArrangedSubview(buttons)
        main.addArrangedSubview(completeReviewButton)
        main.addArrangedSubview(contradictionsButton)
        tabs.isVertical = false
        tabs.dividerStyle = .thin
        tabs.addArrangedSubview(textPanel("Review checkpoint", details))
        tabs.addArrangedSubview(textPanel("Live Codex activity", activity))
        main.translatesAutoresizingMaskIntoConstraints = false
        tabs.translatesAutoresizingMaskIntoConstraints = false
        addSubview(main)
        addSubview(tabs)
        NSLayoutConstraint.activate([
            main.topAnchor.constraint(equalTo: topAnchor),
            main.leadingAnchor.constraint(equalTo: leadingAnchor),
            main.trailingAnchor.constraint(equalTo: trailingAnchor),
            tabs.topAnchor.constraint(equalTo: main.bottomAnchor, constant: 10),
            tabs.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 24),
            tabs.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -24),
            tabs.bottomAnchor.constraint(equalTo: bottomAnchor, constant: -22),
            tabs.heightAnchor.constraint(greaterThanOrEqualToConstant: 180)
        ])
        render(selection: nil, project: nil, localPhase: nil, busy: false, closing: false)
    }

    required init?(coder: NSCoder) { fatalError("Use init(target:)") }

    func layoutPanels() {
        layoutSubtreeIfNeeded()
        tabs.setPosition(tabs.bounds.height / 2, ofDividerAt: 0)
        updateHeaderHeight()
    }

    func showError(_ message: String) { status.stringValue = message }

    func setPanels(_ panels: ActivityPanels) {
        if details.string != panels.checkpoint { details.string = panels.checkpoint }
        if activity.string != panels.activity {
            activity.string = panels.activity
            activity.scrollToEndOfDocument(nil)
        }
    }

    func render(selection: NavigationRow?, project: ProjectState?, localPhase: ConversionPhase?,
                busy: Bool, closing: Bool) {
        guard let selection else {
            title.stringValue = "Select a project"
            pageHeading.stringValue = ""
            status.stringValue = ""
            summary.stringValue = ""
            startButton.isHidden = true
            completeReviewButton.isHidden = true
            for button in [startButton, pauseButton, stopButton, openProjectButton, openVaultButton,
                           completeReviewButton, contradictionsButton] { button.isEnabled = false }
            conversionTracker.isHidden = true
            trackerStatus.isHidden = true
            showSteps([])
            setPanels(.empty)
            updateHeaderHeight()
            return
        }

        let state = project?.snapshot
        let destination = selection.destination
        let overview = destination == .overview
        let vault = destination == .vault
        conversionTracker.isHidden = vault
        trackerStatus.isHidden = vault
        let active = localPhase != nil || state?.active == true
        let activePhase = localPhase ?? state?.activePhase
        let validated = state?.validated == true
        let control = state?.control ?? "run"
        let pending = state?.contradictions.filter { $0.ruling.isEmpty }.count ?? 0
        let count = state?.contradictions.count ?? 0
        let ready = state != nil && project?.error == nil && !busy && !closing
        let conversionStatus = project?.status(for: .conversion) ?? .pending
        let vaultStatus = project?.status(for: .vault) ?? .pending

        title.stringValue = selection.project
        pageHeading.stringValue = destination.label
        status.stringValue = project?.error ?? (localPhase != nil && state?.active != true
            ? "Running" : state?.statusLabel ?? "Loading project…")
        openProjectButton.isEnabled = true
        openVaultButton.isEnabled = state?.vaultPath != nil
        contradictionsButton.title = "Resolve Contradictions (\(count - pending)/\(count))"
        contradictionsButton.isEnabled = ready && !active && count > 0
        startButton.isHidden = overview
        startButton.isEnabled = ready && !overview && pending == 0 && !active &&
            (vault ? validated && vaultStatus != .done : !validated)
        startButton.title = vault ? "Start / Resume Export" : ((state?.total ?? 0) == 0 ? "Start Conversion" : "Start / Resume Conversion")
        let controlsCurrentRun = overview || activePhase == destination.phase
        pauseButton.isEnabled = active && controlsCurrentRun && control == "run" && !closing
        stopButton.isEnabled = active && controlsCurrentRun && control != "stop" && !closing

        let total = state?.total ?? 0
        let reviewed = state?.reviewed ?? 0
        let notes = state?.notes ?? 0
        let images = state?.images ?? 0
        if overview {
            summary.stringValue = "Markdown: \(conversionStatus.rawValue)  •  \(reviewed) / \(total) pages verified\nObsidian: \(vaultStatus.rawValue)  •  \(notes) notes  •  \(images) images"
            let markdownStage = localPhase == .conversion && conversionStatus == .pending ? .inProgress : conversionStatus
            let obsidianStage = localPhase == .vault && vaultStatus == .pending ? .inProgress : vaultStatus
            conversionTracker.update([
                ReviewStep(title: "Convert to Markdown", status: markdownStage),
                ReviewStep(title: "Convert to Obsidian", status: obsidianStage)
            ])
            if markdownStage == .done && obsidianStage == .done {
                trackerStatus.stringValue = "Project complete"
            } else if project?.error != nil {
                trackerStatus.stringValue = "Needs attention"
            } else if markdownStage == .blocked {
                trackerStatus.stringValue = "Markdown conversion needs attention"
            } else if obsidianStage == .blocked {
                trackerStatus.stringValue = "Obsidian conversion needs attention"
            } else if markdownStage == .inProgress {
                trackerStatus.stringValue = "Converting to Markdown — \(reviewed) of \(total) pages verified"
            } else if obsidianStage == .inProgress {
                trackerStatus.stringValue = "Converting to Obsidian"
            } else if markdownStage == .done {
                trackerStatus.stringValue = "Ready for Obsidian conversion"
            } else {
                trackerStatus.stringValue = "Ready to start"
            }
            showSteps([])
        } else if vault {
            let exportStatus = vaultStatus == .done ? "Obsidian review complete" : state?.export.step ?? "No export run"
            summary.stringValue = "\(validated ? "Validated source" : "Requires Phase 1 validation")  •  \(state?.selected ?? 0) crops configured  •  \(images) images  •  \(notes) notes\n\(exportStatus)"
            showSteps(state?.steps.vault ?? [])
        } else {
            func pageProgress(_ count: Int) -> String {
                let percent = total > 0 ? Int(Double(count) / Double(total) * 100) : 0
                return "\(count)/\(total) (\(percent)%)"
            }
            summary.stringValue = "Total pages: \(total)  •  Extracted: \(pageProgress(state?.anchored ?? 0))  •  Triaged: \(pageProgress(state?.triaged ?? 0))  •  Verified: \(pageProgress(reviewed))"
            let entries = state?.conversionTracker(active: active && activePhase == .conversion) ??
                ["Extract", "Convert", "Review", "Resolve", "Validate"].map { ReviewStep(title: $0, status: .pending) }
            conversionTracker.update(entries)
            if validated {
                trackerStatus.stringValue = "Validated Markdown ready"
            } else if let stage = entries.first(where: { $0.status == .inProgress || $0.status == .blocked }) {
                let count = stage.done.flatMap { done in stage.total.flatMap { $0 > 0 ? " — \(done) of \($0)" : nil } } ?? ""
                trackerStatus.stringValue = (stage.status == .blocked ? "Needs attention — " + stage.title : stage.detail ?? stage.title) + count
            } else {
                trackerStatus.stringValue = project?.error == nil ? "Ready to start" : "Needs attention"
            }
            showSteps([])
        }

        let reviewDone = state?.steps.vault.last?.status == .done
        completeReviewButton.isHidden = !vault
        completeReviewButton.title = reviewDone ? "Obsidian Review Complete" : "Mark Review Complete"
        completeReviewButton.isEnabled = vault && ready && !active && state?.reviewReady == true
        completeReviewButton.toolTip = "Confirm your review of the vault in Obsidian after all earlier steps are complete."
        updateHeaderHeight()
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

    func showSteps(_ entries: [ReviewStep]) {
        guard entries != displayedSteps else { return }
        displayedSteps = entries
        stepsHeight.constant = CGFloat(entries.count * 28 + max(0, entries.count - 1) * 5)
        for view in steps.arrangedSubviews {
            steps.removeArrangedSubview(view)
            view.removeFromSuperview()
        }
        for entry in entries {
            let state = entry.status
            let row = NSStackView()
            row.orientation = .horizontal
            row.alignment = .centerY
            row.spacing = 10
            row.heightAnchor.constraint(equalToConstant: 28).isActive = true
            let icon = statusIcon(state)
            row.addArrangedSubview(icon)
            let label = NSTextField(labelWithString: entry.title)
            label.font = .systemFont(ofSize: 13, weight: .medium)
            label.setContentHuggingPriority(.defaultLow, for: .horizontal)
            row.addArrangedSubview(label)
            let done = entry.done
            let total = entry.total ?? 0
            if state == .inProgress {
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
            let text = done.flatMap { total > 0 ? "\($0) / \(total)" : nil } ?? state.rawValue
            let badge = NSTextField(labelWithString: text)
            badge.font = .monospacedDigitSystemFont(ofSize: 11, weight: .medium)
            badge.textColor = state == .blocked ? .systemRed : .secondaryLabelColor
            badge.alignment = .right
            badge.widthAnchor.constraint(equalToConstant: 92).isActive = true
            badge.toolTip = state.rawValue
            row.addArrangedSubview(badge)
            badge.trailingAnchor.constraint(equalTo: row.trailingAnchor).isActive = true
            steps.addArrangedSubview(row)
            row.widthAnchor.constraint(equalTo: steps.widthAnchor).isActive = true
        }
    }

}
