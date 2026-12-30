import Foundation

enum ConversionPhase: String, Decodable {
    case conversion, vault
}

enum StepStatus: String, Decodable, Equatable {
    case pending = "Pending"
    case inProgress = "In progress"
    case blocked = "Blocked"
    case done = "Done"
}

enum Destination: CaseIterable {
    case overview, conversion, vault

    var label: String {
        switch self {
        case .overview: return "Project overview"
        case .conversion: return "Convert to Markdown"
        case .vault: return "Convert to Obsidian"
        }
    }

    var phase: ConversionPhase? {
        switch self {
        case .overview: return nil
        case .conversion: return .conversion
        case .vault: return .vault
        }
    }
}

struct NavigationRow: Equatable {
    let project: String
    let destination: Destination
}

struct ReviewStep: Decodable, Equatable {
    let title: String
    let status: StepStatus
    var done: Int? = nil
    var total: Int? = nil
    var detail: String? = nil

    var progressLabel: String {
        if let done, let total, total > 0 {
            return "\(done)/\(total)"
        }
        if title == "Resolve", total == 0 {
            return status == .done ? "No conflicts" : "None found"
        }
        return status.rawValue
    }
}

struct Contradiction: Decodable {
    let id: String
    let page: String
    let title: String
    let conflict: String
    let proposed: String
    let ruling: String
}

struct ExportProgress: Decodable {
    let step: String?
    let done: Int?
    let total: Int?
}

struct AppRun: Decodable {
    let phase: ConversionPhase?
    let status: String?
}

struct PhaseSteps: Decodable {
    let conversion: [ReviewStep]
    let vault: [ReviewStep]

    func forPhase(_ phase: ConversionPhase) -> [ReviewStep] {
        phase == .conversion ? conversion : vault
    }
}

struct PhaseStatuses: Decodable {
    let conversion: StepStatus
    let vault: StepStatus

    func forPhase(_ phase: ConversionPhase) -> StepStatus {
        phase == .conversion ? conversion : vault
    }
}

struct ProjectSnapshot: Decodable {
    let project: String
    let folderPath: String
    let vaultPath: String?
    let total: Int
    let anchored: Int
    let triaged: Int
    let reviewed: Int
    let validated: Bool
    let control: String
    let selected: Int
    let images: Int
    let notes: Int
    let export: ExportProgress
    let appRun: AppRun
    let workerActive: Bool
    let exportActive: Bool
    let contradictions: [Contradiction]
    let tracker: String
    let nextPages: [Int]
    let steps: PhaseSteps
    let phaseStatuses: PhaseStatuses
    let statusLabel: String
    let reviewReady: Bool

    var active: Bool { workerActive || exportActive }
    var activePhase: ConversionPhase? {
        if workerActive { return appRun.phase }
        return exportActive ? .vault : nil
    }
}

struct ProjectState: Decodable {
    let name: String
    let snapshot: ProjectSnapshot?
    let error: String?

    func status(for phase: ConversionPhase) -> StepStatus {
        if error != nil { return .blocked }
        return snapshot?.phaseStatuses.forPhase(phase) ?? .pending
    }
}

extension ProjectSnapshot {
    func conversionTracker(active: Bool) -> [ReviewStep] {
        let complete = validated
        let extracted = total > 0 && anchored >= total
        let converted = total > 0 && triaged >= total
        let verified = total > 0 && reviewed >= total
        let resolving = steps.conversion.first { $0.title == "Resolve source contradictions" }
        let validation = steps.conversion.first { $0.title == "Independent validation" }
        let unresolved = contradictions.filter { $0.ruling.isEmpty }.count
        let resolved = unresolved == 0 && (resolving?.status == .done ||
            (converted && verified && validation?.status == .inProgress))
        let failed = appRun.phase == .conversion && appRun.status == "error" && !active

        func stage(_ title: String, done: Bool, current: Bool, blocked: Bool = false,
                   count: Int? = nil, maximum: Int? = nil, detail: String) -> ReviewStep {
            let status: StepStatus = complete || done ? .done : blocked || (current && failed) ? .blocked : current ? .inProgress : .pending
            return ReviewStep(title: title, status: status, done: count, total: maximum, detail: detail)
        }

        return [
            stage("Extract", done: extracted, current: !extracted && (active || anchored > 0 || failed),
                  count: anchored, maximum: total, detail: "Extract text and create page anchors"),
            stage("Convert", done: converted, current: extracted && !converted,
                  count: triaged, maximum: total, detail: "Triage pages and reconstruct Markdown"),
            stage("Review", done: verified, current: extracted && !verified && (triaged > 0 || reviewed > 0),
                  count: reviewed, maximum: total, detail: "Compare all visible content with the PDF"),
            stage("Resolve", done: resolved, current: extracted && converted && verified && !resolved,
                  blocked: unresolved > 0 || resolving?.status == .blocked,
                  count: contradictions.count - unresolved, maximum: contradictions.count, detail: "Resolve source contradictions"),
            stage("Validate", done: complete, current: extracted && converted && verified && resolved,
                  blocked: resolved && validation?.status == .blocked, detail: "Independent validation and promotion")
        ]
    }
}

extension PhaseSteps {
    static func vaultTracker(from steps: [ReviewStep], active: Bool) -> [ReviewStep] {
        let milestones = [
            ("Select", "Review image candidates"),
            ("Configure", "Configure image crops"),
            ("Generate", "Generate Obsidian vault"),
            ("Inspect", "Inspect crops and embeds"),
            ("Review", "Review in Obsidian")
        ]
        var entries = milestones.map { title, name in
            let step = steps.first { $0.title == name }
            let detail = step?.detail.flatMap { $0.isEmpty ? nil : $0 } ?? name
            return ReviewStep(title: title, status: step?.status ?? .pending,
                              done: step?.done, total: step?.total, detail: detail)
        }
        if active, !entries.contains(where: { $0.status == .inProgress || $0.status == .blocked }),
           let next = entries.firstIndex(where: { $0.status == .pending }) {
            let entry = entries[next]
            entries[next] = ReviewStep(title: entry.title, status: .inProgress,
                                       done: entry.done, total: entry.total, detail: entry.detail)
        }
        return entries
    }
}
