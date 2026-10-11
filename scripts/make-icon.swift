#!/usr/bin/env swift
import AppKit

/// Renders SF Symbol `wifi.router.fill` into a macOS .icns.
/// Background fills the square; the system applies the squircle mask.

let symbolName = "wifi.router.fill"
let outDir = URL(fileURLWithPath: CommandLine.arguments[1])

let iconset = outDir.appendingPathComponent("AppIcon.iconset")
try? FileManager.default.removeItem(at: iconset)
try FileManager.default.createDirectory(at: iconset, withIntermediateDirectories: true)

struct Slot {
    let name: String
    let pixels: Int
}

let slots: [Slot] = [
    .init(name: "icon_16x16.png", pixels: 16),
    .init(name: "icon_16x16@2x.png", pixels: 32),
    .init(name: "icon_32x32.png", pixels: 32),
    .init(name: "icon_32x32@2x.png", pixels: 64),
    .init(name: "icon_128x128.png", pixels: 128),
    .init(name: "icon_128x128@2x.png", pixels: 256),
    .init(name: "icon_256x256.png", pixels: 256),
    .init(name: "icon_256x256@2x.png", pixels: 512),
    .init(name: "icon_512x512.png", pixels: 512),
    .init(name: "icon_512x512@2x.png", pixels: 1024),
]

func render(pixels: Int) -> NSBitmapImageRep {
    let size = CGFloat(pixels)
    guard let rep = NSBitmapImageRep(
        bitmapDataPlanes: nil,
        pixelsWide: pixels,
        pixelsHigh: pixels,
        bitsPerSample: 8,
        samplesPerPixel: 4,
        hasAlpha: true,
        isPlanar: false,
        colorSpaceName: .deviceRGB,
        bytesPerRow: 0,
        bitsPerPixel: 0
    ) else {
        fatalError("bitmap")
    }
    rep.size = NSSize(width: pixels, height: pixels)

    NSGraphicsContext.saveGraphicsState()
    let ctx = NSGraphicsContext(bitmapImageRep: rep)!
    ctx.imageInterpolation = .high
    NSGraphicsContext.current = ctx

    let top = NSColor(srgbRed: 0.31, green: 0.64, blue: 1.00, alpha: 1)
    let bot = NSColor(srgbRed: 0.05, green: 0.37, blue: 0.88, alpha: 1)
    let gradient = NSGradient(starting: top, ending: bot)!
    gradient.draw(in: NSRect(x: 0, y: 0, width: size, height: size), angle: 270)

    let point = size * (pixels <= 32 ? 0.58 : 0.54)
    let base = NSImage(systemSymbolName: symbolName, accessibilityDescription: nil)!
    let config = NSImage.SymbolConfiguration(pointSize: point, weight: .semibold)
        .applying(NSImage.SymbolConfiguration(paletteColors: [.white]))
    let symbol = base.withSymbolConfiguration(config)!
    let s = symbol.size
    let rect = NSRect(
        x: ((size - s.width) / 2).rounded(.toNearestOrAwayFromZero),
        y: ((size - s.height) / 2 - size * 0.02).rounded(.toNearestOrAwayFromZero),
        width: s.width,
        height: s.height
    )
    symbol.draw(in: rect, from: .zero, operation: .sourceOver, fraction: 1)

    NSGraphicsContext.restoreGraphicsState()
    return rep
}

for slot in slots {
    let rep = render(pixels: slot.pixels)
    let data = rep.representation(using: .png, properties: [:])!
    try data.write(to: iconset.appendingPathComponent(slot.name))
}

let icns = outDir.appendingPathComponent("AppIcon.icns")
let proc = Process()
proc.executableURL = URL(fileURLWithPath: "/usr/bin/iconutil")
proc.arguments = ["-c", "icns", "-o", icns.path, iconset.path]
try proc.run()
proc.waitUntilExit()
guard proc.terminationStatus == 0 else { fatalError("iconutil failed") }
try FileManager.default.removeItem(at: iconset)
FileHandle.standardError.write(Data("wrote \(icns.path)\n".utf8))
