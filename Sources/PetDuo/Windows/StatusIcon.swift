import AppKit

enum StatusIcon {
    static func make() -> NSImage? {
        let image = NSImage(systemSymbolName: "pawprint.fill", accessibilityDescription: "点点与悠悠")?
            .withSymbolConfiguration(NSImage.SymbolConfiguration(pointSize: 17, weight: .semibold))
        image?.isTemplate = true
        return image
    }
}
