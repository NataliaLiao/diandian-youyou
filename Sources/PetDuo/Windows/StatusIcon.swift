import AppKit

enum StatusIcon {
    static func make() -> NSImage? {
        // Two staggered tracks, like the original emoji, with native menu-bar contrast.
        let image = NSImage(size: NSSize(width: 24, height: 20), flipped: false) { _ in
            NSColor.black.setFill()
            for center in [NSPoint(x: 6.5, y: 13), NSPoint(x: 17.5, y: 7)] {
                NSGraphicsContext.saveGraphicsState()
                let transform = NSAffineTransform()
                transform.translateX(by: center.x, yBy: center.y)
                transform.rotate(byDegrees: 15)
                transform.translateX(by: -5.75, yBy: -5.75)
                transform.concat()
                for toe in [NSRect(x: 0.3, y: 5.6, width: 2.5, height: 3.2),
                            NSRect(x: 3.0, y: 8.0, width: 2.5, height: 3.2),
                            NSRect(x: 6.0, y: 8.0, width: 2.5, height: 3.2),
                            NSRect(x: 8.7, y: 5.6, width: 2.5, height: 3.2)] {
                    NSBezierPath(ovalIn: toe).fill()
                }
                let pad = NSBezierPath()
                pad.move(to: NSPoint(x: 5.75, y: 6.7))
                pad.curve(to: NSPoint(x: 2.2, y: 2.7), controlPoint1: NSPoint(x: 3.8, y: 6.7), controlPoint2: NSPoint(x: 3.1, y: 4.2))
                pad.curve(to: NSPoint(x: 4.3, y: 0.8), controlPoint1: NSPoint(x: 0.9, y: 0.7), controlPoint2: NSPoint(x: 2.8, y: -0.1))
                pad.curve(to: NSPoint(x: 7.2, y: 0.8), controlPoint1: NSPoint(x: 5.4, y: 1.4), controlPoint2: NSPoint(x: 6.1, y: 1.4))
                pad.curve(to: NSPoint(x: 9.3, y: 2.7), controlPoint1: NSPoint(x: 8.7, y: -0.1), controlPoint2: NSPoint(x: 10.6, y: 0.7))
                pad.curve(to: NSPoint(x: 5.75, y: 6.7), controlPoint1: NSPoint(x: 8.4, y: 4.2), controlPoint2: NSPoint(x: 7.7, y: 6.7))
                pad.close()
                pad.fill()
                NSGraphicsContext.restoreGraphicsState()
            }
            return true
        }
        image.isTemplate = true
        image.accessibilityDescription = "点点与悠悠，两个小脚印"
        return image
    }
}
