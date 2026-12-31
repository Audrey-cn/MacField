#!/usr/bin/env swift
// Run from tools/XeControl. Package the approved original artwork for Finder and Dock.
import AppKit
import Foundation

let base = URL(fileURLWithPath: FileManager.default.currentDirectoryPath)
func artwork(_ name: String) throws -> CGImage {
    let data = try Data(contentsOf: base.appendingPathComponent("Artwork/XeControl-\(name).png"))
    guard let image = NSBitmapImageRep(data: data)?.cgImage, image.width == image.height,
          image.width >= 1024 else { fatalError("Missing or invalid master: \(name)") }
    return image
}

let glass = try artwork("A2")
let flat = try artwork("A1")
let temp = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
let iconset = temp.appendingPathComponent("AppIcon.iconset")
try FileManager.default.createDirectory(at: iconset, withIntermediateDirectories: true)
defer { try? FileManager.default.removeItem(at: temp) }

for points in [16, 32, 128, 256, 512] {
    for scale in [1, 2] {
        let pixels = points * scale
        let context = CGContext(data: nil, width: pixels, height: pixels, bitsPerComponent: 8,
            bytesPerRow: 0, space: CGColorSpace(name: CGColorSpace.sRGB)!,
            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
        context.interpolationQuality = .high
        // A1 has a wider silhouette at the smallest logical size on both display scales.
        context.draw(points == 16 ? flat : glass, in: CGRect(x: 0, y: 0, width: pixels, height: pixels))
        let rep = NSBitmapImageRep(cgImage: context.makeImage()!)
        let name = "icon_\(points)x\(points)" + (scale == 2 ? "@2x" : "") + ".png"
        try rep.representation(using: .png, properties: [:])!.write(to: iconset.appendingPathComponent(name))
    }
}
let task = Process()
task.executableURL = URL(fileURLWithPath: "/usr/bin/iconutil")
let output = temp.appendingPathComponent("AppIcon.icns")
task.arguments = ["-c", "icns", iconset.path, "-o", output.path]
try task.run()
task.waitUntilExit()
guard task.terminationStatus == 0 else { fatalError("iconutil failed") }
try Data(contentsOf: output).write(to: base.appendingPathComponent("XeControl.app/Contents/Resources/AppIcon.icns"), options: .atomic)
