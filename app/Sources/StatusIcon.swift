import AppKit

func statusIcon(_ status: StepStatus) -> NSImageView {
    let symbol: String
    let color: NSColor
    switch status {
    case .done: symbol = "checkmark.circle.fill"; color = .systemGreen
    case .blocked: symbol = "xmark.circle.fill"; color = .systemRed
    case .inProgress: symbol = "circle.lefthalf.filled"; color = .systemBlue
    case .pending: symbol = "circle"; color = .tertiaryLabelColor
    }
    let icon = NSImageView()
    icon.image = NSImage(systemSymbolName: symbol, accessibilityDescription: status.rawValue)
    icon.contentTintColor = color
    icon.widthAnchor.constraint(equalToConstant: 22).isActive = true
    return icon
}
