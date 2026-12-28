import Foundation

func projectImportError(_ message: String) -> NSError {
    NSError(domain: "Rulebook", code: 1, userInfo: [NSLocalizedDescriptionKey: message])
}

func createProject(named name: String, from pdf: URL, in sourceBooks: URL) throws {
    guard !name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
        throw projectImportError("Enter a project name.")
    }
    guard name != ".", name != "..", !name.contains("/"), !name.contains(":"),
          name.rangeOfCharacter(from: .controlCharacters) == nil else {
        throw projectImportError("Use a single folder name without slashes, colons or control characters.")
    }
    guard !name.hasPrefix("-") else {
        throw projectImportError("Choose a different name. This name is reserved by the conversion tools.")
    }

    let files = FileManager.default
    try files.createDirectory(at: sourceBooks, withIntermediateDirectories: true)
    let folder = sourceBooks.appendingPathComponent(name, isDirectory: true)
    guard !files.fileExists(atPath: folder.path) else {
        throw projectImportError("A folder named “\(name)” already exists. Choose another project name.")
    }

    // Stage beside source-books so a failed or incomplete copy never appears in the project list.
    let staging = sourceBooks.deletingLastPathComponent()
        .appendingPathComponent(".project-import-\(UUID().uuidString)", isDirectory: true)
    try files.createDirectory(at: staging, withIntermediateDirectories: false)
    defer { try? files.removeItem(at: staging) }
    try files.copyItem(at: pdf.resolvingSymlinksInPath(),
                       to: staging.appendingPathComponent(pdf.lastPathComponent))
    for subfolder in ProjectPaths.outputSubfolders {
        try files.createDirectory(at: staging.appendingPathComponent(subfolder, isDirectory: true),
                                  withIntermediateDirectories: true)
    }
    // moveItem fails if another import has already created the destination.
    try files.moveItem(at: staging, to: folder)
}

