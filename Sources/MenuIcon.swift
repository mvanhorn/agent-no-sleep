import AppKit

enum MenuIcon {
    static func make(awake: Bool) -> NSImage {
        if !awake, let idle = NSImage(systemSymbolName: "zzz", accessibilityDescription: "Agent No Sleep, normal sleep") {
            idle.isTemplate = true
            return idle
        }
        let icon = NSImage(size: NSSize(width: 22, height: 18), flipped: false) { _ in
            NSColor.black.set()
            NSBezierPath(ovalIn: NSRect(x: 3.25, y: 1.25, width: 15.5, height: 15.5)).fill()

            let slash = NSBezierPath()
            slash.move(to: NSPoint(x: 4, y: 2))
            slash.line(to: NSPoint(x: 18, y: 16))
            slash.lineCapStyle = .round
            // Cut the crescent and leave a clear gap either side of the slash.
            NSGraphicsContext.saveGraphicsState()
            NSGraphicsContext.current?.cgContext.setBlendMode(.clear)
            NSBezierPath(ovalIn: NSRect(x: 9.5, y: 6.7, width: 13.5, height: 13.5)).fill()
            slash.lineWidth = 4
            slash.stroke()
            NSGraphicsContext.restoreGraphicsState()
            slash.lineWidth = 1.9
            slash.stroke()
            return true
        }
        icon.isTemplate = true
        icon.accessibilityDescription = "Agent No Sleep, Never Sleep on"
        return icon
    }
}
