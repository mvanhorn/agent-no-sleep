import AppKit

enum MenuIcon {
    static func make(awake: Bool) -> NSImage {
        if !awake, let idle = NSImage(systemSymbolName: "zzz", accessibilityDescription: "Agent No Sleep, normal sleep") {
            idle.isTemplate = true
            return idle
        }
        let icon = NSImage(size: NSSize(width: 18, height: 18), flipped: false) { _ in
            NSColor.black.setStroke()
            let ring = NSBezierPath(ovalIn: NSRect(x: 1, y: 1, width: 16, height: 16))
            ring.lineWidth = 1.55

            let z = NSBezierPath()
            z.move(to: NSPoint(x: 5.8, y: 12))
            z.line(to: NSPoint(x: 12.4, y: 12))
            z.line(to: NSPoint(x: 5.6, y: 6))
            z.line(to: NSPoint(x: 12.2, y: 6))
            z.lineCapStyle = .round
            z.lineJoinStyle = .round
            z.lineWidth = 1.65
            z.stroke()

            let slash = NSBezierPath()
            slash.move(to: NSPoint(x: 3.4, y: 14.6))
            slash.line(to: NSPoint(x: 14.6, y: 3.4))
            NSGraphicsContext.saveGraphicsState()
            NSGraphicsContext.current?.cgContext.setBlendMode(.clear)
            slash.lineWidth = 3.0
            slash.stroke()
            NSGraphicsContext.restoreGraphicsState()
            ring.stroke()
            slash.lineWidth = 1.5
            slash.stroke()
            return true
        }
        icon.isTemplate = true
        icon.accessibilityDescription = "Agent No Sleep, Never Sleep on"
        return icon
    }
}
