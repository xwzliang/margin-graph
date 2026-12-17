// Usage from the repository root: swift scripts/make-mac-icon.swift path/to/MarginGraph.icns
import AppKit

let files = FileManager.default
let source = "iOS/App/Assets.xcassets/AppIcon.appiconset/AppIcon.png"
guard CommandLine.arguments.count == 2, let artwork = NSImage(contentsOfFile: source) else {
    fatalError("Run from the repository root with an output .icns path")
}

let output = URL(fileURLWithPath: CommandLine.arguments[1])
let iconset = files.temporaryDirectory.appendingPathComponent(UUID().uuidString + ".iconset")
try files.createDirectory(at: iconset, withIntermediateDirectories: false)
defer { try? files.removeItem(at: iconset) }

// The iOS source is full bleed. Match the inset of a macOS Dock icon.
let tile = NSRect(x: 100, y: 100, width: 824, height: 824)
let mask = NSBezierPath(roundedRect: tile, xRadius: 188, yRadius: 188)
for points in [16, 32, 128, 256, 512] {
    for scale in [1, 2] {
        let pixels = points * scale
        let bitmap = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: pixels, pixelsHigh: pixels,
            bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false,
            colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0)!
        let context = NSGraphicsContext(bitmapImageRep: bitmap)!
        NSGraphicsContext.saveGraphicsState()
        NSGraphicsContext.current = context
        let ratio = CGFloat(pixels) / 1024
        context.cgContext.scaleBy(x: ratio, y: ratio)
        context.cgContext.saveGState()
        context.cgContext.setShadow(offset: CGSize(width: 0, height: -12), blur: 27,
                                    color: NSColor.black.withAlphaComponent(0.3).cgColor)
        mask.fill()
        context.cgContext.restoreGState()
        mask.addClip()
        context.imageInterpolation = .high
        artwork.draw(in: tile)
        NSGraphicsContext.restoreGraphicsState()

        let suffix = scale == 2 ? "@2x" : ""
        let name = "icon_\(points)x\(points)\(suffix).png"
        try bitmap.representation(using: .png, properties: [:])!.write(to: iconset.appendingPathComponent(name))
    }
}

let compiler = Process()
compiler.executableURL = URL(fileURLWithPath: "/usr/bin/iconutil")
compiler.arguments = ["-c", "icns", "-o", output.path, iconset.path]
try compiler.run()
compiler.waitUntilExit()
guard compiler.terminationStatus == 0 else { throw CocoaError(.fileWriteUnknown) }
