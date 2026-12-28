import Foundation

struct ProjectPaths {
    let root: URL

    var sourceBooks: URL { root.appendingPathComponent("source-books", isDirectory: true) }

    func folder(_ name: String) -> URL {
        sourceBooks.appendingPathComponent(name, isDirectory: true)
    }

    static let outputSubfolders = ["output/markdown-conversion", "output/obsidian-conversion"]
}
