// Draws the app icon at every size: six petals on a neutral rounded square.
// usage: swift scripts/mac/icon.swift Aster.iconset
import AppKit

let folder = URL(filePath: CommandLine.arguments[1], directoryHint: .isDirectory)
try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)

func draw(_ pixels: Int) -> Data? {
    guard let bitmap = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: pixels, pixelsHigh: pixels, bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0),
          let context = NSGraphicsContext(bitmapImageRep: bitmap)?.cgContext else { return nil }
    let side = Double(pixels), small = pixels <= 32
    // Apple's grid: the tile takes 824 of 1024 points. At 16 px it grows a little so the mark can breathe.
    let tile = side * (small ? 0.88 : 0.8047), inset = (side - tile) / 2
    let shape = CGPath(roundedRect: CGRect(x: inset, y: inset, width: tile, height: tile), cornerWidth: tile * 0.2237, cornerHeight: tile * 0.2237, transform: nil)
    if !small {
        context.saveGState()
        context.setShadow(offset: CGSize(width: 0, height: -side * 0.01), blur: side * 0.02, color: CGColor(gray: 0, alpha: 0.28))
        context.addPath(shape); context.setFillColor(CGColor(gray: 0.12, alpha: 1)); context.fillPath()
        context.restoreGState()
    }
    context.addPath(shape); context.setFillColor(CGColor(srgbRed: 0.11, green: 0.11, blue: 0.118, alpha: 1)); context.fillPath()
    // Same proportions as AsterMark.swift; thicker petals and a tighter center when there are few pixels.
    let mark = tile * (small ? 0.80 : 0.66), length = mark * 0.36, width = mark * (small ? 0.18 : 0.17), gap = mark * (small ? 0.10 : 0.13)
    context.setFillColor(CGColor(gray: 1, alpha: 1))
    for index in 0..<6 {
        context.saveGState()
        context.translateBy(x: side / 2, y: side / 2); context.rotate(by: Double(index) * .pi / 3)
        context.addPath(CGPath(roundedRect: CGRect(x: -width / 2, y: gap, width: width, height: length), cornerWidth: width / 2, cornerHeight: width / 2, transform: nil))
        context.fillPath(); context.restoreGState()
    }
    return bitmap.representation(using: .png, properties: [:])
}
for size in [16, 32, 128, 256, 512] {
    for scale in [1, 2] {
        guard let png = draw(size * scale) else { fatalError("cannot draw \(size)") }
        try png.write(to: folder.appending(path: "icon_\(size)x\(size)\(scale == 2 ? "@2x" : "").png"))
    }
}
