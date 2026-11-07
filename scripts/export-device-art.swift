#!/usr/bin/env swift
import AppKit
import UniformTypeIdentifiers
import Foundation

/// Exports Apple device icons from CoreTypes (com.apple.device-model-code)
/// into Sources/RouterPilotKit/Resources/DeviceArt/ for the iOS bundle.
/// Run on a Mac: `swift scripts/export-device-art.swift`

let root = URL(fileURLWithPath: FileManager.default.currentDirectoryPath)
let outDir = root.appendingPathComponent("Sources/RouterPilotKit/Resources/DeviceArt")
try? FileManager.default.createDirectory(at: outDir, withIntermediateDirectories: true)

/// Codes from AppleModels.names plus a few family stand-ins.
let codes: [String] = [
    // Mac mini
    "Macmini8,1", "Macmini9,1", "Mac14,3", "Mac14,12", "Mac16,10", "Mac16,11",
    // MacBook Air / Pro (one per generation family is enough for look)
    "MacBookAir10,1", "Mac14,2", "Mac14,15", "Mac15,12", "Mac16,12",
    "MacBookPro17,1", "Mac14,9", "Mac15,6", "Mac16,1", "Mac16,7",
    // iMac / Studio / Pro
    "iMac21,1", "Mac15,4", "Mac16,2", "Mac13,1", "Mac14,13", "Mac16,9", "Mac14,8",
    // iPhone (generic recent + Pro models)
    "iPhone14,5", "iPhone15,2", "iPhone15,3", "iPhone15,4", "iPhone16,1", "iPhone16,2",
    "iPhone17,1", "iPhone17,2", "iPhone17,3", "iPhone18,1", "iPhone18,2", "iPhone18,3",
    // iPad stand-ins (family only in lookup; export a couple if UTType knows them)
    "iPad13,18", "iPad14,1",
    // Apple TV / HomePod
    "AppleTV5,3", "AppleTV6,2", "AppleTV11,1", "AppleTV14,1",
    "AudioAccessory1,1", "AudioAccessory5,1", "AudioAccessory6,1",
    // Watch / Vision
    "Watch6,18", "RealityDevice14,1",
]

func fileName(_ code: String) -> String {
    code.replacingOccurrences(of: ",", with: "_")
}

func icon(for code: String) -> NSImage? {
    guard let t = UTType(tag: code, tagClass: UTTagClass(rawValue: "com.apple.device-model-code"), conformingTo: nil),
          !t.isDynamic else { return nil }
    return NSWorkspace.shared.icon(for: t)
}

func writePNG(_ image: NSImage, to url: URL, edge: CGFloat = 512) -> Bool {
    // Ask the icon for a large representation so the device fills the canvas.
    let src = image.copy() as! NSImage
    src.size = NSSize(width: edge, height: edge)
    let scaled = NSImage(size: NSSize(width: edge, height: edge))
    scaled.lockFocus()
    NSGraphicsContext.current?.imageInterpolation = .high
    src.draw(in: NSRect(origin: .zero, size: NSSize(width: edge, height: edge)),
             from: .zero, operation: .copy, fraction: 1)
    scaled.unlockFocus()
    guard let tiff = scaled.tiffRepresentation,
          let rep = NSBitmapImageRep(data: tiff),
          let png = rep.representation(using: .png, properties: [:]) else { return false }
    do {
        try png.write(to: url)
        return true
    } catch {
        fputs("write \(url.lastPathComponent): \(error)\n", stderr)
        return false
    }
}

var ok = 0, miss = 0
for code in codes {
    let dest = outDir.appendingPathComponent(fileName(code) + ".png")
    guard let img = icon(for: code) else {
        fputs("skip \(code): no UTType icon\n", stderr)
        miss += 1
        continue
    }
    if writePNG(img, to: dest) {
        print("wrote \(dest.lastPathComponent)")
        ok += 1
    } else {
        miss += 1
    }
}

// Family aliases: copy a representative PNG under a short family name.
let aliases: [(String, String)] = [
    ("macmini", "Mac16_10"),
    ("macbookair", "Mac16_12"),
    ("macbookpro", "Mac16_1"),
    ("imac", "Mac16_2"),
    ("macstudio", "Mac16_9"),
    ("macpro", "Mac14_8"),
    ("iphone", "iPhone17_3"),
    ("ipad", "iPad13_18"),
    ("appletv", "AppleTV14_1"),
    ("homepod", "AudioAccessory6_1"),
    ("homepodmini", "AudioAccessory5_1"),
    ("applewatch", "Watch6_18"),
    ("visionpro", "RealityDevice14_1"),
]
let fm = FileManager.default
for (alias, base) in aliases {
    let src = outDir.appendingPathComponent(base + ".png")
    let dest = outDir.appendingPathComponent(alias + ".png")
    guard fm.fileExists(atPath: src.path) else {
        fputs("alias \(alias): missing \(base).png\n", stderr)
        continue
    }
    try? fm.removeItem(at: dest)
    try? fm.copyItem(at: src, to: dest)
    print("alias \(alias).png ← \(base).png")
}

print("done: \(ok) icons, \(miss) skipped → \(outDir.path)")
