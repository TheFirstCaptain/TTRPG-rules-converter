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
