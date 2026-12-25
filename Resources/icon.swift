// Draws the app icon: source on the left, page on the right. Usage: swift icon.swift out.png
import AppKit

let size = 1024
let bitmap = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: size, pixelsHigh: size, bitsPerSample: 8, samplesPerPixel: 4,
                              hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0)!
NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: bitmap)
let dark = NSColor(srgbRed: 0.11, green: 0.20, blue: 0.32, alpha: 1)
let tile = NSBezierPath(roundedRect: NSRect(x: 100, y: 100, width: 824, height: 824), xRadius: 185, yRadius: 185)
tile.addClip()
dark.setFill(); NSRect(x: 100, y: 100, width: 412, height: 824).fill()
NSColor.white.setFill(); NSRect(x: 512, y: 100, width: 412, height: 824).fill()
let slash = NSBezierPath()
slash.move(to: NSPoint(x: 225, y: 700)); slash.line(to: NSPoint(x: 387, y: 324))
slash.lineWidth = 62; slash.lineCapStyle = .round
NSColor.white.setStroke(); slash.stroke()
for (index, width) in [250, 200, 250, 225, 140].enumerated() {
    (index == 0 ? dark : NSColor(white: 0.72, alpha: 1)).setFill()
    NSBezierPath(roundedRect: NSRect(x: 590, y: 676 - index * 88, width: width, height: 38), xRadius: 19, yRadius: 19).fill()
}
try bitmap.representation(using: .png, properties: [:])!.write(to: URL(fileURLWithPath: CommandLine.arguments[1]))
