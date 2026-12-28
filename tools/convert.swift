#!/usr/bin/swift

import AppKit
import CryptoKit
import Foundation
import PDFKit

struct HarnessError: Error, CustomStringConvertible {
    let description: String
    init(_ message: String) { description = message }
}

let usage = """
Usage:
  swift convert.swift init <project-folder>
  swift convert.swift render <project-folder> <first-page> <last-page> <output-directory>
  swift convert.swift check <project-folder>
"""

let files = FileManager.default
let root = URL(fileURLWithPath: #filePath).resolvingSymlinksInPath().deletingLastPathComponent().deletingLastPathComponent()

let sourceBooks = root.appendingPathComponent("source-books", isDirectory: true).resolvingSymlinksInPath()

struct Project {
    let folder: URL
    let source: URL
    let pdf: PDFDocument

    var stem: String { source.deletingPathExtension().lastPathComponent }
    var markdownName: String { "\(stem)_Draft.md" }
    var markdownOutput: URL {
        folder.appendingPathComponent("output/markdown-conversion", isDirectory: true)
    }

    init(_ path: String) throws {
        let explicitFolder = URL(fileURLWithPath: path, isDirectory: true).resolvingSymlinksInPath()
        folder = explicitFolder.path.hasPrefix(sourceBooks.path + "/")
            ? explicitFolder
            : URL(fileURLWithPath: path, isDirectory: true, relativeTo: sourceBooks).resolvingSymlinksInPath()
        guard folder.path.hasPrefix(sourceBooks.path + "/") else {
            throw HarnessError("Use a project folder under source-books in this workspace.")
        }
        let candidates = try files.contentsOfDirectory(
            at: folder, includingPropertiesForKeys: [.isRegularFileKey], options: [.skipsHiddenFiles]
        ).filter {
            $0.pathExtension.lowercased() == "pdf" &&
                (try? $0.resourceValues(forKeys: [.isRegularFileKey]).isRegularFile) == true
        }
        guard candidates.count == 1, let source = candidates.first else {
            throw HarnessError("Expected one source PDF directly inside \(folder.path).")
        }
        self.source = source
        guard let pdf = PDFDocument(url: source), !pdf.isLocked, pdf.pageCount > 0 else {
            throw HarnessError("Cannot read an unlocked, nonempty PDF at \(source.path).")
        }
        self.pdf = pdf
    }

    func page(_ number: Int) throws -> PDFPage {
        guard let page = pdf.page(at: number - 1) else {
            throw HarnessError("Cannot read physical PDF page \(number).")
        }
        return page
    }

    func existingOutput(endingWith suffixes: [String]) throws -> URL {
        var candidates = try files.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil)
        if suffixes.contains("_Validated.md"), files.fileExists(atPath: markdownOutput.path) {
            candidates += try files.contentsOfDirectory(at: markdownOutput, includingPropertiesForKeys: nil)
                .filter { $0.lastPathComponent.hasSuffix("_Validated.md") }
        }
        let matches = candidates.filter { url in suffixes.contains { url.lastPathComponent.hasSuffix($0) } }
        guard matches.count == 1, let match = matches.first else {
            throw HarnessError("Expected one output with suffix \(suffixes.joined(separator: " or ")).")
        }
        return match
    }

    func initialize() throws {
        var existing = try files.contentsOfDirectory(atPath: folder.path)
        if files.fileExists(atPath: markdownOutput.path) {
            existing += try files.contentsOfDirectory(atPath: markdownOutput.path)
        }
        let outputSuffixes = ["_Draft.md", "_Validated.md", "_Validation_Checklist.md", "_Validation_Report.md"]
        guard !existing.contains(where: { name in outputSuffixes.contains { name.hasSuffix($0) } }) else {
            throw HarnessError("Project outputs already exist. Resume review using the existing files.")
        }

        var draft = "# \(stem)\n\nSource PDF: \(source.lastPathComponent)\n\n"
        draft += "> Extraction draft. Review coverage is recorded in the validation checklist.\n"
        var archive = "# Initial text extraction\n\nSource PDF: \(source.lastPathComponent)\n"
        var checklist = """
        # Validation Checklist

        Page numbers refer to physical PDF pages. Triage records the page type
        and features that need reconstruction or closer inspection.

        | PDF page | Text extraction | Triage | Visual review | Scope and open issues |
        | --- | --- | --- | --- | --- |

        """
        for number in 1...pdf.pageCount {
            let text = try page(number).string?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
            let section = "\n<a id=\"page-\(number)\"></a>\n## PDF page \(number)\n\n"
            archive += section + text + "\n"
            if text.isEmpty {
                draft += section + "*No text returned by extraction. Inspect the rendered page.*\n"
            } else {
                // Keep Markdown syntax in extracted text from overriding page structure.
                let lines = text.split(separator: "\n", omittingEmptySubsequences: false)
                draft += section + lines.map { $0.isEmpty ? ">" : "> \($0)" }.joined(separator: "\n") + "\n"
            }
            let extraction = text.isEmpty ? "No text returned" : "Text returned"
            let triage = text.isEmpty ? "Pending (no text layer output)" : "Pending"
            checklist += "| \(number) | \(extraction) | \(triage) | Pending | |\n"
        }

        let input = try FileHandle(forReadingFrom: source)
        defer { try? input.close() }
        var hash = SHA256()
        while let chunk = try input.read(upToCount: 1024 * 1024), !chunk.isEmpty {
            hash.update(data: chunk)
        }
        let digest = hash.finalize().map { String(format: "%02x", $0) }.joined()

        let report = """
        # Validation Report

        Source PDF: \(source.lastPathComponent)

        SHA-256: `\(digest)`

        Physical PDF page count: \(pdf.pageCount)

        ## Coverage

        Initial extraction covers physical pages 1–\(pdf.pageCount). Page triage and visual review are pending.

        ## Review batches

        Record the exact physical pages, content compared, and corrections for each batch.

        ## Unresolved issues

        Record the page, location, source reading, and any ambiguity.

        """
        let outputs = [
            ("source/\(stem)_Initial_Extract.md", archive),
            (markdownName, draft),
            ("\(stem)_Validation_Checklist.md", checklist),
            ("\(stem)_Validation_Report.md", report)
        ]
        for (path, _) in outputs {
            guard !files.fileExists(atPath: folder.appendingPathComponent(path).path) else {
                throw HarnessError("Output already exists: \(path)")
            }
        }

        let staging = folder.appendingPathComponent(".conversion-\(UUID().uuidString)", isDirectory: true)
        try files.createDirectory(at: staging, withIntermediateDirectories: false)
        defer { try? files.removeItem(at: staging) }
        for (index, (_, content)) in outputs.enumerated() {
            try content.write(to: staging.appendingPathComponent(String(index)), atomically: true, encoding: .utf8)
        }
        try files.createDirectory(at: folder.appendingPathComponent("source"), withIntermediateDirectories: true)
        try files.createDirectory(at: markdownOutput, withIntermediateDirectories: true)
        try files.createDirectory(at: folder.appendingPathComponent("output/obsidian-conversion", isDirectory: true),
                                  withIntermediateDirectories: true)
        var installed: [URL] = []
        do {
            for (index, (path, _)) in outputs.enumerated() {
                let destination = folder.appendingPathComponent(path)
                try files.moveItem(at: staging.appendingPathComponent(String(index)), to: destination)
                installed.append(destination)
            }
        } catch {
            for destination in installed { try? files.removeItem(at: destination) }
            throw error
        }
        print("Created an extraction draft and review records for \(pdf.pageCount) physical pages.")
    }

    func render(first: Int, last: Int, to output: URL) throws {
        guard first >= 1, last >= first, last <= pdf.pageCount else {
            throw HarnessError("Choose a physical page range inside 1–\(pdf.pageCount).")
        }
        try files.createDirectory(at: output, withIntermediateDirectories: true)
        for number in first...last {
            let page = try page(number)
            let bounds = page.bounds(for: .cropBox)
            let scale = 200.0 / 72.0
            let size = NSSize(width: ceil(bounds.width * scale), height: ceil(bounds.height * scale))
            let image = page.thumbnail(of: size, for: .cropBox)
            guard let tiff = image.tiffRepresentation,
                  let bitmap = NSBitmapImageRep(data: tiff),
                  let png = bitmap.representation(using: .png, properties: [:]) else {
                throw HarnessError("Cannot encode physical PDF page \(number) as PNG.")
            }
            try png.write(to: output.appendingPathComponent("page-\(number).png"), options: .withoutOverwriting)
        }
        print("Rendered physical pages \(first)–\(last) to \(output.path).")
    }

    func check() throws {
        let markdown = try existingOutput(endingWith: ["_Draft.md", "_Validated.md"])
        let checklist = try existingOutput(endingWith: ["_Validation_Checklist.md"])
        _ = try existingOutput(endingWith: ["_Validation_Report.md"])
        try checkPages(in: markdown, pattern: #"(?m)^<a id="page-(\d+)""#)
        try checkPages(in: checklist, pattern: #"(?m)^\|\s*(\d+)\s*\|"#)
        print("Found ordered Markdown anchors and checklist rows for all \(pdf.pageCount) physical pages.")
        print("Visual review status comes from the checklist.")
    }

    private func checkPages(in url: URL, pattern: String) throws {
        let content = try String(contentsOf: url, encoding: .utf8)
        let regex = try NSRegularExpression(pattern: pattern)
        let actual = regex.matches(in: content, range: NSRange(content.startIndex..., in: content)).compactMap {
            Range($0.range(at: 1), in: content).flatMap { Int(content[$0]) }
        }
        let expected = Array(1...pdf.pageCount)
        guard actual == expected else {
            let missing = expected.filter { !actual.contains($0) }
            let suffix = missing.isEmpty ? "" : " Missing pages: \(missing.map(String.init).joined(separator: ", "))."
            throw HarnessError("Unexpected page sequence in \(url.lastPathComponent).\(suffix)")
        }
    }
}

do {
    let arguments = Array(CommandLine.arguments.dropFirst())
    switch arguments.first {
    case "--help", "-h":
        print(usage)
    case "init" where arguments.count == 2:
        try Project(arguments[1]).initialize()
    case "check" where arguments.count == 2:
        try Project(arguments[1]).check()
    case "render" where arguments.count == 5:
        guard let first = Int(arguments[2]), let last = Int(arguments[3]) else {
            throw HarnessError("Page numbers must be integers.")
        }
        try Project(arguments[1]).render(first: first, last: last, to: URL(fileURLWithPath: arguments[4]))
    default:
        throw HarnessError(usage)
    }
} catch {
    FileHandle.standardError.write(Data("\(error)\n".utf8))
    exit(1)
}
