import AppKit

let directory = URL(fileURLWithPath: CommandLine.arguments[1], isDirectory: true)
let iconset = directory.appendingPathComponent("Chota.iconset", isDirectory: true)
try FileManager.default.createDirectory(at: iconset, withIntermediateDirectories: true)
let amplitudes: [CGFloat] = [86, 190, 305, 414, 282, 176, 76]

func wave(in context: CGContext, center: CGPoint, scale: CGFloat, color: NSColor) {
    context.setStrokeColor(color.cgColor)
    context.setLineCap(.round)
    context.setLineWidth(42 * scale)
    for (index, height) in amplitudes.enumerated() {
        let x = center.x + CGFloat(index - 3) * 76 * scale
        context.move(to: CGPoint(x: x, y: center.y - height * scale / 2))
        context.addLine(to: CGPoint(x: x, y: center.y + height * scale / 2))
    }
    context.strokePath()
}

func render(_ size: Int, width: Int? = nil, background: Bool) throws -> Data {
    let canvasWidth = width ?? size
    let context = CGContext(data: nil, width: canvasWidth, height: size, bitsPerComponent: 8,
                            bytesPerRow: canvasWidth * 4, space: CGColorSpaceCreateDeviceRGB(),
                            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
    let side = CGFloat(size)
    let center = CGPoint(x: CGFloat(canvasWidth) / 2, y: side / 2)
    if background {
        let rect = CGRect(x: side * 0.1, y: side * 0.1, width: side * 0.8, height: side * 0.8)
        let path = CGPath(roundedRect: rect, cornerWidth: side * 0.18,
                          cornerHeight: side * 0.18, transform: nil)
        context.addPath(path)
        context.clip()
        let gradient = CGGradient(
            colorsSpace: CGColorSpaceCreateDeviceRGB(),
            colors: [NSColor(srgbRed: 0.09, green: 0.17, blue: 0.23, alpha: 1).cgColor,
                     NSColor(srgbRed: 0.10, green: 0.43, blue: 0.41, alpha: 1).cgColor] as CFArray,
            locations: [0, 1]
        )!
        context.drawLinearGradient(gradient, start: .zero, end: CGPoint(x: side, y: side), options: [])
    }
    wave(in: context, center: center, scale: side / (background ? 1024 : 630),
         color: background ? NSColor(srgbRed: 0.72, green: 0.99, blue: 0.88, alpha: 1) : .black)
    return NSBitmapImageRep(cgImage: context.makeImage()!).representation(using: .png, properties: [:])!
}

for size in [16, 32, 128, 256, 512] {
    for multiplier in [1, 2] {
        let suffix = multiplier == 2 ? "@2x" : ""
        try render(size * multiplier, background: true)
            .write(to: iconset.appendingPathComponent("icon_\(size)x\(size)\(suffix).png"))
    }
}
try render(20, width: 26, background: false).write(to: directory.appendingPathComponent("MenuBarIcon.png"))
try render(40, width: 52, background: false).write(to: directory.appendingPathComponent("MenuBarIcon@2x.png"))
try render(256, background: true).write(to: directory.appendingPathComponent("BrandMark.png"))
