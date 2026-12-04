import AppKit

let size = NSSize(width: 646, height: 396)
let guide = NSImage(size: size)

for scale in [1, 2] {
    let bitmap = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: 646 * scale,
        pixelsHigh: 396 * scale, bitsPerSample: 8, samplesPerPixel: 4,
        hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB,
        bytesPerRow: 0, bitsPerPixel: 0)!
    NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: bitmap)
    NSGraphicsContext.current!.cgContext.scaleBy(x: CGFloat(scale), y: CGFloat(scale))

    let center = NSMutableParagraphStyle()
    center.alignment = .center
    func draw(_ text: String, at y: CGFloat, size: CGFloat, weight: NSFont.Weight) {
        (text as NSString).draw(in: NSRect(x: 0, y: y, width: 646, height: size * 1.5),
            withAttributes: [.font: NSFont.systemFont(ofSize: size, weight: weight),
                .paragraphStyle: center, .foregroundColor: NSColor(white: 0.35, alpha: 1),
                .strokeColor: NSColor(white: 0.94, alpha: 1), .strokeWidth: -3.0])
    }
    draw("安装 SONO MUSIC", at: 290, size: 28, weight: .semibold)
    draw("将左侧的 SONO 拖入右侧的「应用程序」文件夹", at: 252, size: 17, weight: .medium)
    draw("→", at: 187, size: 38, weight: .medium)
    bitmap.size = size
    guide.addRepresentation(bitmap)
}
try guide.tiffRepresentation!.write(to: URL(fileURLWithPath: CommandLine.arguments[1]))
