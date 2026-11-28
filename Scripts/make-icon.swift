// Renders the app icon. Usage: swift Scripts/make-icon.swift out.png
import AppKit

let px = 1024
let rep = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: px, pixelsHigh: px, bitsPerSample: 8,
                           samplesPerPixel: 4, hasAlpha: true, isPlanar: false,
                           colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0)!
NSGraphicsContext.saveGraphicsState()
NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: rep)

let body = NSRect(x: 100, y: 100, width: 824, height: 824)
let shape = NSBezierPath(roundedRect: body, xRadius: 185, yRadius: 185)
NSGradient(colors: [NSColor(red: 0.16, green: 0.42, blue: 0.96, alpha: 1),
                    NSColor(red: 0.50, green: 0.27, blue: 0.88, alpha: 1)])!.draw(in: shape, angle: -90)

let heights: [CGFloat] = [0.38, 0.62, 0.47, 0.85, 0.56]
let barWidth: CGFloat = 92, gap: CGFloat = 38
let total = CGFloat(heights.count) * barWidth + CGFloat(heights.count - 1) * gap
var x = (CGFloat(px) - total) / 2
NSColor.white.withAlphaComponent(0.95).setFill()
for h in heights {
    NSBezierPath(roundedRect: NSRect(x: x, y: 250, width: barWidth, height: 520 * h), xRadius: 22, yRadius: 22).fill()
    x += barWidth + gap
}
NSGraphicsContext.restoreGraphicsState()
try! rep.representation(using: .png, properties: [:])!.write(to: URL(fileURLWithPath: CommandLine.arguments[1]))
