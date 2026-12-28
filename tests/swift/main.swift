import Foundation

func expectError(_ operation: () throws -> Void) {
    do {
        try operation()
        fatalError("Expected operation to fail")
    } catch {}
}

let files = FileManager.default
let temp = files.temporaryDirectory.appendingPathComponent("rulebook-import-test-\(UUID())")
try files.createDirectory(at: temp, withIntermediateDirectories: false)
defer { try? files.removeItem(at: temp) }

let paths = ProjectPaths(root: temp)
let source = temp.appendingPathComponent("D&D5e_rules.pdf")
let bytes = Data("%PDF-1.4 fixture".utf8)
try bytes.write(to: source)

try createProject(named: "Dungeons and Dragons", from: source, in: paths.sourceBooks)
let folder = paths.folder("Dungeons and Dragons")
let copied = try Data(contentsOf: folder.appendingPathComponent("D&D5e_rules.pdf"))
precondition(copied == bytes)
for directory in ProjectPaths.outputSubfolders {
    var isDirectory: ObjCBool = false
    precondition(files.fileExists(atPath: folder.appendingPathComponent(directory).path, isDirectory: &isDirectory))
    precondition(isDirectory.boolValue)
}
for name in ["Dungeons and Dragons", "", "  ", ".", "..", "a/b", "a:b", "-invalid"] {
    expectError { try createProject(named: name, from: source, in: paths.sourceBooks) }
}
expectError {
    try createProject(named: "Missing PDF", from: temp.appendingPathComponent("missing.pdf"), in: paths.sourceBooks)
}
let projects = try files.contentsOfDirectory(atPath: paths.sourceBooks.path)
precondition(projects == ["Dungeons and Dragons"])
let tempContents = try files.contentsOfDirectory(atPath: temp.path)
precondition(!tempContents.contains(where: { $0.hasPrefix(".project-import-") }))

let log = folder.appendingPathComponent(".app-activity.log")
try """
{"item":{"text":"Reviewing page 1"}}
{"item":{"command":"python3 review.py next"}}
{"item":{"type":"ignored"}}
""".write(to: log, atomically: true, encoding: .utf8)
let panels = ActivityPanels.load(folder: folder, tracker: "Saved checkpoint")
precondition(panels.checkpoint == "Saved checkpoint")
precondition(panels.activity.contains("Reviewing page 1"))
precondition(panels.activity.contains("Command: python3 review.py next"))
precondition(!panels.activity.contains("ignored"))
print("Swift project import and activity parsing tests passed.")
