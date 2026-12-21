import AppKit

let folder = URL(fileURLWithPath: CommandLine.arguments[1])
try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
func color(_ rgb: Int) -> NSColor {
    NSColor(srgbRed: CGFloat(rgb >> 16) / 255, green: CGFloat((rgb >> 8) & 255) / 255,
            blue: CGFloat(rgb & 255) / 255, alpha: 1)
}
for size in [16, 32, 128, 256, 512] {
    for scale in [1, 2] {
        let pixels = size * scale
        let bitmap = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: pixels, pixelsHigh: pixels,
            bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB,
            bytesPerRow: 0, bitsPerPixel: 0)!
        NSGraphicsContext.saveGraphicsState()
        NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: bitmap)
        let factor = CGFloat(pixels) / 1024
        NSGraphicsContext.current!.cgContext.scaleBy(x: factor, y: factor)
        let tile = NSBezierPath(roundedRect: NSRect(x: 91, y: 91, width: 842, height: 842), xRadius: 192, yRadius: 192)
        NSGradient(starting: color(0x101427), ending: color(0x233e57))!.draw(in: tile, angle: 65)
        for i in 0..<3 {
            let cy = CGFloat(350 + i * 150)
            let shape = NSBezierPath()
            shape.move(to: NSPoint(x: 225, y: cy))
            shape.line(to: NSPoint(x: 512, y: cy + 148))
            shape.line(to: NSPoint(x: 799, y: cy))
            shape.line(to: NSPoint(x: 512, y: cy - 148))
            shape.close()
            shape.lineJoinStyle = .round
            shape.lineWidth = 50
            color([0x379dcc, 0x43e6d6, 0xccfff9][i]).setStroke()
            color([0x135278, 0x137f96, 0x29bcb7][i]).setFill()
            shape.fill()
            shape.stroke()
        }
        NSGraphicsContext.restoreGraphicsState()
        let name = "icon_\(size)x\(size)" + (scale == 2 ? "@2x" : "") + ".png"
        try bitmap.representation(using: .png, properties: [:])!.write(to: folder.appendingPathComponent(name))
    }
}
