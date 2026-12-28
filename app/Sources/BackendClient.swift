import Foundation

struct BackendClient {
    let paths: ProjectPaths

    @discardableResult
    func run(_ arguments: [String]) throws -> Data {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/env")
        process.arguments = ["python3", paths.root.appendingPathComponent("progress_state.py").path] + arguments
        process.currentDirectoryURL = paths.root
        let pipe = Pipe()
        process.standardOutput = pipe
        process.standardError = pipe
        try process.run()
        let data = pipe.fileHandleForReading.readDataToEndOfFile()
        process.waitUntilExit()
        guard process.terminationStatus == 0 else {
            throw NSError(domain: "Rulebook", code: 1,
                          userInfo: [NSLocalizedDescriptionKey: String(decoding: data, as: UTF8.self)])
        }
        return data
    }

    func projects() throws -> [ProjectState] {
        try JSONDecoder().decode([ProjectState].self, from: run(["snapshots"]))
    }
}

struct ActivityPanels {
    let checkpoint: String
    let activity: String

    static let empty = ActivityPanels(checkpoint: "No review checkpoint yet.",
                                      activity: "Activity will appear when a conversion starts.")

    static func load(folder: URL, tracker: String) -> ActivityPanels {
        let report = (try? FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil))?
            .first { $0.lastPathComponent.hasSuffix("_Validation_Report.md") }
        var checkpoint = tracker.isEmpty ? empty.checkpoint : tracker
        if let report, let content = try? String(contentsOf: report, encoding: .utf8) {
            checkpoint += "\n\n" + String(content.suffix(12000))
        }
        let log = folder.appendingPathComponent(".app-activity.log")
        guard let handle = try? FileHandle(forReadingFrom: log) else {
            return ActivityPanels(checkpoint: checkpoint, activity: empty.activity)
        }
        defer { try? handle.close() }
        let end = (try? handle.seekToEnd()) ?? 0
        try? handle.seek(toOffset: end > 100000 ? end - 100000 : 0)
        let raw = String(decoding: (try? handle.readToEnd()) ?? Data(), as: UTF8.self)
        let formatted = raw.split(separator: "\n").compactMap { line -> String? in
            guard let event = (try? JSONSerialization.jsonObject(with: Data(line.utf8))) as? [String: Any] else {
                return String(line)
            }
            if let item = event["item"] as? [String: Any] {
                if let message = item["text"] as? String { return message }
                if let command = item["command"] as? String { return "Command: " + command }
                if let type = item["type"] as? String, type.contains("agent") { return String(line) }
                return nil
            }
            return event["message"] as? String
        }.joined(separator: "\n\n")
        return ActivityPanels(checkpoint: checkpoint, activity: formatted)
    }
}
