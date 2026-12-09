import AppKit

enum StatusBarIcon {
    static func makeImage() -> NSImage {
        let image = NSImage(size: NSSize(width: 16, height: 16), flipped: true) { _ in
            let mark = NSBezierPath()
            mark.move(to: NSPoint(x: 8, y: 1.4))
            mark.curve(to: NSPoint(x: 14, y: 4),
                       controlPoint1: NSPoint(x: 11.5, y: 3.7), controlPoint2: NSPoint(x: 14, y: 2.4))
            mark.line(to: NSPoint(x: 14, y: 8))
            mark.curve(to: NSPoint(x: 8, y: 14.6),
                       controlPoint1: NSPoint(x: 14, y: 11.1), controlPoint2: NSPoint(x: 11.6, y: 13.2))
            mark.curve(to: NSPoint(x: 2, y: 8),
                       controlPoint1: NSPoint(x: 4.4, y: 13.2), controlPoint2: NSPoint(x: 2, y: 11.1))
            mark.line(to: NSPoint(x: 2, y: 4))
            mark.curve(to: NSPoint(x: 8, y: 1.4),
                       controlPoint1: NSPoint(x: 2, y: 2.4), controlPoint2: NSPoint(x: 4.5, y: 3.7))
            mark.close()

            mark.move(to: NSPoint(x: 4.7, y: 9.7))
            mark.line(to: NSPoint(x: 6.2, y: 7.6))
            mark.line(to: NSPoint(x: 7.7, y: 9.8))
            mark.line(to: NSPoint(x: 9.1, y: 7.9))
            mark.line(to: NSPoint(x: 10.3, y: 9.3))
            mark.line(to: NSPoint(x: 11.5, y: 6.7))

            NSColor.black.setStroke()
            mark.lineWidth = 1.35
            mark.lineCapStyle = .round
            mark.lineJoinStyle = .round
            mark.stroke()
            return true
        }
        image.isTemplate = true
        return image
    }
}
