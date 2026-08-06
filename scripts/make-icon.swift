#!/usr/bin/env swift
// Generates Support/AppIcon.iconset + Support/AppIcon-1024.png deterministically:
// indigo-violet gradient squircle with the wand.and.stars SF Symbol.
// Run from the repo root: swift scripts/make-icon.swift
// Then: iconutil -c icns Support/AppIcon.iconset -o Support/AppIcon.icns

import AppKit

func renderIcon(pixels: Int) -> NSBitmapImageRep {
    let rep = NSBitmapImageRep(
        bitmapDataPlanes: nil, pixelsWide: pixels, pixelsHigh: pixels,
        bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false,
        colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0
    )!
    rep.size = NSSize(width: pixels, height: pixels)

    NSGraphicsContext.saveGraphicsState()
    NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: rep)
    defer { NSGraphicsContext.restoreGraphicsState() }

    let s = CGFloat(pixels)

    // macOS icon grid: content occupies ~80% of the canvas.
    let inset = s * 0.098
    let rect = NSRect(x: inset, y: inset, width: s - 2 * inset, height: s - 2 * inset)
    let squircle = NSBezierPath(roundedRect: rect, xRadius: s * 0.185, yRadius: s * 0.185)

    let gradient = NSGradient(
        starting: NSColor(calibratedRed: 0.15, green: 0.09, blue: 0.40, alpha: 1.0),
        ending: NSColor(calibratedRed: 0.47, green: 0.30, blue: 0.96, alpha: 1.0)
    )!
    gradient.draw(in: squircle, angle: 90)

    let configuration = NSImage.SymbolConfiguration(pointSize: s * 0.4, weight: .medium)
        .applying(.init(paletteColors: [.white]))
    if let symbol = NSImage(systemSymbolName: "wand.and.stars", accessibilityDescription: nil)?
        .withSymbolConfiguration(configuration) {
        let natural = symbol.size
        let scale = min((rect.width * 0.64) / natural.width, (rect.height * 0.64) / natural.height)
        let drawSize = NSSize(width: natural.width * scale, height: natural.height * scale)
        let origin = NSPoint(x: (s - drawSize.width) / 2, y: (s - drawSize.height) / 2)
        symbol.draw(in: NSRect(origin: origin, size: drawSize))
    }

    return rep
}

let entries: [(name: String, pixels: Int)] = [
    ("icon_16x16", 16), ("icon_16x16@2x", 32),
    ("icon_32x32", 32), ("icon_32x32@2x", 64),
    ("icon_128x128", 128), ("icon_128x128@2x", 256),
    ("icon_256x256", 256), ("icon_256x256@2x", 512),
    ("icon_512x512", 512), ("icon_512x512@2x", 1024),
]

let iconsetPath = "Support/AppIcon.iconset"
let fileManager = FileManager.default
try? fileManager.removeItem(atPath: iconsetPath)
try fileManager.createDirectory(atPath: iconsetPath, withIntermediateDirectories: true)

for entry in entries {
    let rep = renderIcon(pixels: entry.pixels)
    let png = rep.representation(using: .png, properties: [:])!
    try png.write(to: URL(fileURLWithPath: "\(iconsetPath)/\(entry.name).png"))
}

let master = renderIcon(pixels: 1024)
try master.representation(using: .png, properties: [:])!
    .write(to: URL(fileURLWithPath: "Support/AppIcon-1024.png"))

print("Wrote \(iconsetPath) and Support/AppIcon-1024.png")
