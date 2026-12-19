// SPDX-License-Identifier: GPL-3.0-only
// Draws the app icon into an .iconset folder: swift App/icon.swift <folder>
import AppKit

let folder = URL(fileURLWithPath: CommandLine.arguments[1], isDirectory: true)
try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)

func draw(pixels: Int) -> Data {
    let bitmap = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: pixels, pixelsHigh: pixels, bitsPerSample: 8,
                                  samplesPerPixel: 4, hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB,
                                  bytesPerRow: 0, bitsPerPixel: 0)!
    NSGraphicsContext.saveGraphicsState()
    NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: bitmap)
    let unit = CGFloat(pixels) / 1024
    // The macOS icon grid: an 824-point rounded square on a 1024-point canvas.
    let plate = NSRect(x: 100 * unit, y: 100 * unit, width: 824 * unit, height: 824 * unit)
    let shape = NSBezierPath(roundedRect: plate, xRadius: 185 * unit, yRadius: 185 * unit)
    NSGradient(starting: NSColor(red: 0.17, green: 0.18, blue: 0.26, alpha: 1),
               ending: NSColor(red: 0.06, green: 0.06, blue: 0.10, alpha: 1))!.draw(in: shape, angle: -90)
    NSColor(red: 0.36, green: 0.86, blue: 0.56, alpha: 1).setFill()
    let heights: [CGFloat] = [0.22, 0.46, 0.78, 0.34, 0.62, 0.40, 0.18]
    let width = 54 * unit, gap = 38 * unit
    let total = CGFloat(heights.count) * width + CGFloat(heights.count - 1) * gap
    for (index, height) in heights.enumerated() {
        let tall = 560 * unit * height
        let bar = NSRect(x: plate.midX - total / 2 + CGFloat(index) * (width + gap), y: plate.midY - tall / 2,
                         width: width, height: tall)
        NSBezierPath(roundedRect: bar, xRadius: width / 2, yRadius: width / 2).fill()
    }
    NSGraphicsContext.restoreGraphicsState()
    return bitmap.representation(using: .png, properties: [:])!
}

for points in [16, 32, 128, 256, 512] {
    try draw(pixels: points).write(to: folder.appending(path: "icon_\(points)x\(points).png"))
    try draw(pixels: points * 2).write(to: folder.appending(path: "icon_\(points)x\(points)@2x.png"))
}
