// Draws the full-bleed 1024x1024 iOS app icon and writes
// iOS/RunoutCompanion/Resources/Assets.xcassets/AppIcon.appiconset/AppIcon.png.
// Run: swift scripts/make-ios-icon.swift
import AppKit

func color(_ hex: String) -> NSColor {
    let v = UInt64(hex.dropFirst(), radix: 16)!
    return NSColor(
        srgbRed: CGFloat((v >> 16) & 0xff) / 255,
        green: CGFloat((v >> 8) & 0xff) / 255,
        blue: CGFloat(v & 0xff) / 255,
        alpha: 1
    )
}

let colors = ["#0a84ff", "#bf5af2", "#30d1b2", "#ff6482"].map(color)
let levels: [CGFloat] = [0.55, 0.30, 0.80, 0.45]

let size = 1024
let rep = NSBitmapImageRep(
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

NSGraphicsContext.saveGraphicsState()
NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: rep)

let s = CGFloat(size)
let full = NSRect(x: 0, y: 0, width: s, height: s)
NSGradient(starting: color("#333338"), ending: color("#121216"))!.draw(in: full, angle: -90)

let barWidth = s * 0.118
let gap = s * 0.068
let totalWidth = barWidth * 4 + gap * 3
var x = (s - totalWidth) / 2
let bottom = s * 0.21
let trackHeight = s * 0.58

for (barColor, level) in zip(colors, levels) {
    let trackRect = NSRect(x: x, y: bottom, width: barWidth, height: trackHeight)
    let trackPath = NSBezierPath(roundedRect: trackRect, xRadius: barWidth / 2, yRadius: barWidth / 2)
    NSColor(white: 1, alpha: 0.13).setFill()
    trackPath.fill()

    NSGraphicsContext.saveGraphicsState()
    trackPath.addClip()
    let fillRect = NSRect(x: x, y: bottom, width: barWidth, height: trackHeight * level)
    NSGradient(starting: barColor.blended(withFraction: 0.28, of: .white)!, ending: barColor)!
        .draw(in: fillRect, angle: -90)
    NSGraphicsContext.restoreGraphicsState()

    x += barWidth + gap
}

let dotSize = s * 0.046
let dotX = (s - totalWidth) / 2 + barWidth / 2 - dotSize / 2
let dotY = s * 0.115
NSColor.white.withAlphaComponent(0.95).setFill()
NSBezierPath(ovalIn: NSRect(x: dotX, y: dotY, width: dotSize, height: dotSize)).fill()

NSGraphicsContext.restoreGraphicsState()

let root = URL(fileURLWithPath: CommandLine.arguments[0])
    .deletingLastPathComponent()
    .deletingLastPathComponent()
let outURL = root.appendingPathComponent(
    "iOS/RunoutCompanion/Resources/Assets.xcassets/AppIcon.appiconset/AppIcon.png"
)
try FileManager.default.createDirectory(at: outURL.deletingLastPathComponent(), withIntermediateDirectories: true)
try rep.representation(using: .png, properties: [:])!.write(to: outURL)
print("Wrote \(outURL.path)")
