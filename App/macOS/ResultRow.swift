import AppKit

/// One line of the list. The rows are created once and reused for every search.
final class ResultRow: NSView {
    var onClick: () -> Void = {}
    var isSelected = false { didSet { if isSelected != oldValue { refreshColors() } } }

    private let icon = NSImageView()
    private let name = NSTextField(labelWithString: "")

    override init(frame: NSRect) {
        super.init(frame: frame)
        wantsLayer = true
        layer?.cornerRadius = 14
        layer?.cornerCurve = .continuous
        let side = LauncherLayout.iconSize
        icon.frame = NSRect(x: 10, y: (frame.height - side) / 2, width: side, height: side)
        name.frame = NSRect(x: 54, y: (frame.height - 20) / 2, width: frame.width - 66, height: 20)
        name.font = .systemFont(ofSize: 15)
        name.lineBreakMode = .byTruncatingTail
        icon.contentTintColor = .secondaryLabelColor
        addSubview(icon)
        addSubview(name)
        setAccessibilityElement(true)
        setAccessibilityRole(.button)
    }
    required init?(coder: NSCoder) { fatalError("not used") }

    func show(_ title: String, icon image: NSImage) {
        if name.stringValue != title { name.stringValue = title }
        if icon.image !== image { icon.image = image }
        setAccessibilityLabel(title)
    }

    private func refreshColors() {
        effectiveAppearance.performAsCurrentDrawingAppearance {
            layer?.backgroundColor = isSelected ? NSColor.controlAccentColor.cgColor : nil
        }
        icon.contentTintColor = isSelected ? .alternateSelectedControlTextColor : .secondaryLabelColor // only tints window actions
        name.textColor = isSelected ? .alternateSelectedControlTextColor : .labelColor
        setAccessibilitySelected(isSelected)
    }

    override func viewDidChangeEffectiveAppearance() { refreshColors() }
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
    override func mouseUp(with event: NSEvent) {
        if bounds.contains(convert(event.locationInWindow, from: nil)) { onClick() }
    }
    override func accessibilityPerformPress() -> Bool { onClick(); return true }
}
