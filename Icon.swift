import AppKit

// Pack PNG representations directly to avoid relying on iconutil in headless builds.
let output = URL(fileURLWithPath: CommandLine.arguments[1])
func chunk(_ type: String, _ data: Data) -> Data {
    var size = UInt32(data.count + 8).bigEndian
    return Data(type.utf8) + withUnsafeBytes(of: &size) { Data($0) } + data
}
var icons = Data()
let types = [16: ["icp4", "ic11"], 32: ["icp5", "ic12"], 128: ["ic07", "ic13"],
             256: ["ic08", "ic14"], 512: ["ic09", "ic10"]]

for n in [16, 32, 128, 256, 512] {
    for scale in [1, 2] {
        let size = n * scale
        let b = NSBitmapImageRep(
            bitmapDataPlanes: nil,
            pixelsWide: size,
            pixelsHigh: size,
            bitsPerSample: 8,
            samplesPerPixel: 4,
            hasAlpha: true,
            isPlanar: false,
            colorSpaceName: .deviceRGB,
            bytesPerRow: 0,
            bitsPerPixel: 0
        )!
        let c = NSGraphicsContext(bitmapImageRep: b)!
        NSGraphicsContext.current = c
        c.imageInterpolation = .high
        c.cgContext.scaleBy(x: CGFloat(size) / 100, y: CGFloat(size) / 100)

        // macOS squircle base with airy sakura-cream to pale-mint gradient
        let bg = NSBezierPath(roundedRect: NSRect(x: 6, y: 6, width: 88, height: 88), xRadius: 21, yRadius: 21)
        NSGradient(
            starting: NSColor(srgbRed: 1.0, green: 0.945, blue: 0.96, alpha: 1),
            ending: NSColor(srgbRed: 0.87, green: 0.97, blue: 0.945, alpha: 1)
        )!.draw(in: bg, angle: -45)

        // Subtle inner rim for macOS icon depth
        NSColor(srgbRed: 0.93, green: 0.45, blue: 0.56, alpha: 0.22).setStroke()
        let rim = NSBezierPath(roundedRect: NSRect(x: 6.8, y: 6.8, width: 86.4, height: 86.4), xRadius: 20.2, yRadius: 20.2)
        rim.lineWidth = 1.4
        rim.stroke()

        // Three cards and the completed checkmark.
        for (i, color) in [NSColor.systemTeal, NSColor.systemIndigo, NSColor.systemOrange].enumerated() {
            let x = CGFloat(21 + i * 21)
            let height: CGFloat = [52, 39, 28][i]
            color.setFill()
            NSBezierPath(roundedRect: NSRect(x: x, y: 76 - height, width: 16, height: height),
                         xRadius: 6, yRadius: 6).fill()
        }
        let tick = NSBezierPath()
        tick.move(to: NSPoint(x: 51, y: 24))
        tick.line(to: NSPoint(x: 60, y: 16))
        tick.line(to: NSPoint(x: 78, y: 35))
        tick.lineWidth = 6
        tick.lineCapStyle = .round
        tick.lineJoinStyle = .round
        NSColor(srgbRed: 0.04, green: 0.28, blue: 0.29, alpha: 1).setStroke()
        tick.stroke()

        NSGraphicsContext.current = nil
        let png = b.representation(using: .png, properties: [:])!
        icons.append(chunk(types[n]![scale - 1], png))
    }
}
try chunk("icns", icons).write(to: output)
