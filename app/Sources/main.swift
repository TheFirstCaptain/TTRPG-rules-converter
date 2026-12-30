import AppKit

let bundle = Bundle.main.bundleURL.resolvingSymlinksInPath()
let contents = bundle.appendingPathComponent("Contents/Resources")
func launchSetting(_ name: String) -> String? {
    try? String(contentsOf: contents.appendingPathComponent(name), encoding: .utf8)
        .trimmingCharacters(in: .newlines)
}
if let path = launchSetting("cli-path") { setenv("PATH", path, 1) }
if let codex = launchSetting("codex-path") { setenv("RULEBOOK_CODEX", codex, 1) }
let root = bundle.pathExtension == "app"
    ? bundle.deletingLastPathComponent().deletingLastPathComponent()
    : URL(fileURLWithPath: FileManager.default.currentDirectoryPath)
let app = NSApplication.shared
setenv("PYTHONDONTWRITEBYTECODE", "1", 1)

let dashboard = Dashboard()
app.delegate = dashboard
app.setActivationPolicy(.regular)
app.run()
