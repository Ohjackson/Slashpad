#!/usr/bin/env swift
// Draws the app icon and writes Resources/AppIcon.icns and docs/icon.png.
// Usage: swift scripts/make-icon.swift   (run from the repo root)
import AppKit

func color(_ hex: UInt32, _ alpha: CGFloat = 1) -> NSColor {
    NSColor(srgbRed: CGFloat((hex >> 16) & 0xFF) / 255, green: CGFloat((hex >> 8) & 0xFF) / 255, blue: CGFloat(hex & 0xFF) / 255, alpha: alpha)
}

func roundedRect(_ x: CGFloat, _ y: CGFloat, _ w: CGFloat, _ h: CGFloat, _ r: CGFloat) -> NSBezierPath {
    NSBezierPath(roundedRect: NSRect(x: x, y: y, width: w, height: h), xRadius: r, yRadius: r)
}

/// Drawn on a 1024pt canvas (macOS icon grid: 824pt body, 100pt margin for the shadow).
func drawIcon() {
    // Body: indigo, with the standard drop shadow.
    let body = roundedRect(100, 100, 824, 824, 185)
    NSGraphicsContext.saveGraphicsState()
    let shadow = NSShadow()
    shadow.shadowColor = color(0x000000, 0.28)
    shadow.shadowBlurRadius = 28
    shadow.shadowOffset = NSSize(width: 0, height: -12)
    shadow.set()
    color(0x3A3FD8).setFill()
    body.fill()
    NSGraphicsContext.restoreGraphicsState()
    NSGradient(starting: color(0x6C7BFF), ending: color(0x3A3FD8))!.draw(in: body, angle: -90)

    // Speech bubble.
    let bubble = roundedRect(236, 318, 552, 440, 130)
    let tail = NSBezierPath()
    tail.move(to: NSPoint(x: 330, y: 380))
    tail.line(to: NSPoint(x: 318, y: 226))
    tail.line(to: NSPoint(x: 500, y: 330))
    tail.close()
    bubble.append(tail)
    NSGraphicsContext.saveGraphicsState()
    let bubbleShadow = NSShadow()
    bubbleShadow.shadowColor = color(0x14186B, 0.35)
    bubbleShadow.shadowBlurRadius = 24
    bubbleShadow.shadowOffset = NSSize(width: 0, height: -10)
    bubbleShadow.set()
    color(0xFFFFFF).setFill()
    bubble.fill()
    NSGraphicsContext.restoreGraphicsState()

    // The slash.
    let slash = NSBezierPath()
    slash.move(to: NSPoint(x: 446, y: 428))
    slash.line(to: NSPoint(x: 578, y: 648))
    slash.lineWidth = 78
    slash.lineCapStyle = .round
    color(0x3F45DD).setStroke()
    slash.stroke()
}

func png(size: Int) -> Data {
    let rep = NSBitmapImageRep(
        bitmapDataPlanes: nil, pixelsWide: size, pixelsHigh: size, bitsPerSample: 8, samplesPerPixel: 4,
        hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0
    )!
    rep.size = NSSize(width: size, height: size)
    NSGraphicsContext.saveGraphicsState()
    NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: rep)
    NSGraphicsContext.current!.imageInterpolation = .high
    let scale = CGFloat(size) / 1024
    NSGraphicsContext.current!.cgContext.scaleBy(x: scale, y: scale)
    drawIcon()
    NSGraphicsContext.restoreGraphicsState()
    return rep.representation(using: .png, properties: [:])!
}

let fm = FileManager.default
let iconset = URL(fileURLWithPath: NSTemporaryDirectory()).appendingPathComponent("AppIcon-\(UUID().uuidString).iconset")
try fm.createDirectory(at: iconset, withIntermediateDirectories: true)
for base in [16, 32, 128, 256, 512] {
    try png(size: base).write(to: iconset.appendingPathComponent("icon_\(base)x\(base).png"))
    try png(size: base * 2).write(to: iconset.appendingPathComponent("icon_\(base)x\(base)@2x.png"))
}

try fm.createDirectory(atPath: "Resources", withIntermediateDirectories: true)
try fm.createDirectory(atPath: "docs", withIntermediateDirectories: true)
let iconutil = Process()
iconutil.executableURL = URL(fileURLWithPath: "/usr/bin/iconutil")
iconutil.arguments = ["-c", "icns", iconset.path, "-o", "Resources/AppIcon.icns"]
try iconutil.run()
iconutil.waitUntilExit()
guard iconutil.terminationStatus == 0 else { fatalError("iconutil failed") }
try png(size: 512).write(to: URL(fileURLWithPath: "docs/icon.png"))
try? fm.removeItem(at: iconset)
print("Wrote Resources/AppIcon.icns and docs/icon.png")
