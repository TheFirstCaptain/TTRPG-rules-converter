import Foundation

final class WorkerController {
    private struct Worker {
        let process: Process
        let phase: ConversionPhase
    }

    private let backend: BackendClient
    private var workers: [String: Worker] = [:]
    var onExit: (() -> Void)?

    init(backend: BackendClient) {
        self.backend = backend
    }

    var isEmpty: Bool { workers.isEmpty }
    func phase(for name: String) -> ConversionPhase? { workers[name]?.phase }

    func start(name: String, phase: ConversionPhase) throws {
        guard workers[name] == nil else { return }
        let executable = ProcessInfo.processInfo.environment["RULEBOOK_CODEX"] ?? ""
        guard FileManager.default.isExecutableFile(atPath: executable) else {
            throw projectImportError("Codex CLI was not found. Launch from a terminal with Codex on PATH.")
        }
        let log = backend.paths.folder(name).appendingPathComponent(".app-activity.log")
        if !FileManager.default.fileExists(atPath: log.path) {
            FileManager.default.createFile(atPath: log.path, contents: nil)
        }
        let handle = try FileHandle(forWritingTo: log)
        let worker = Process()
        worker.executableURL = URL(fileURLWithPath: "/usr/bin/env")
        worker.arguments = ["python3", backend.paths.root.appendingPathComponent("app_worker.py").path,
                            name, phase.rawValue, executable]
        worker.currentDirectoryURL = backend.paths.root
        do {
            try handle.seekToEnd()
            worker.standardOutput = handle
            worker.standardError = handle
            worker.terminationHandler = { [weak self] _ in
                try? handle.close()
                DispatchQueue.main.async {
                    self?.workers.removeValue(forKey: name)
                    self?.onExit?()
                }
            }
            try backend.run(["run", name])
            try worker.run()
            workers[name] = Worker(process: worker, phase: phase)
        } catch {
            try? handle.close()
            throw error
        }
    }

    func setControl(_ action: String, project: String) throws {
        try backend.run([action, project])
    }

    func pauseAll() throws {
        for name in workers.keys {
            try setControl("pause", project: name)
        }
    }
}
