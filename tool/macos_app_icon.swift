import AppKit
import QuartzCore

let assets = URL(fileURLWithPath: "macos/Runner/AppIcon.icon/Assets")
let output = URL(fileURLWithPath: CommandLine.arguments[1]).appendingPathComponent("AppIcon.appiconset")
try FileManager.default.createDirectory(at: output, withIntermediateDirectories: false)

// The pre-26 macOS template places an 824 px plate in a 1024 px canvas.
let canvas = CALayer()
canvas.frame = CGRect(x: 0, y: 0, width: 1024, height: 1024)
let plate = CALayer()
plate.frame = canvas.bounds.insetBy(dx: 100, dy: 100)
plate.cornerRadius = 185
plate.cornerCurve = .continuous
plate.masksToBounds = true
canvas.addSublayer(plate)

for name in ["plate", "art"] {
    let url = assets.appendingPathComponent("\(name).png")
    guard let image = NSBitmapImageRep(data: try Data(contentsOf: url))?.cgImage else {
        throw CocoaError(.fileReadCorruptFile, userInfo: [NSURLErrorKey: url])
    }
    let layer = CALayer()
    layer.frame = plate.bounds
    layer.contents = image
    plate.addSublayer(layer)
}

func render(_ canvas: CALayer, pixels: Int) throws -> Data {
    guard let bitmap = NSBitmapImageRep(
        bitmapDataPlanes: nil, pixelsWide: pixels, pixelsHigh: pixels,
        bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false,
        colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0
    ), let context = NSGraphicsContext(bitmapImageRep: bitmap)?.cgContext else {
        throw CocoaError(.fileWriteUnknown)
    }
    let ratio = CGFloat(pixels) / canvas.bounds.width
    context.interpolationQuality = .high
    context.scaleBy(x: ratio, y: ratio)
    context.setShadow(
        offset: CGSize(width: 0, height: -10 * ratio), blur: 18 * ratio,
        color: NSColor.black.withAlphaComponent(0.28).cgColor
    )
    context.beginTransparencyLayer(auxiliaryInfo: nil)
    canvas.render(in: context)
    context.endTransparencyLayer()
    guard let png = bitmap.representation(using: .png, properties: [:]) else {
        throw CocoaError(.fileWriteUnknown)
    }
    return png
}

var images = [[String: String]]()
for points in [16, 32, 128, 256, 512] {
    for scale in 1...2 {
        let file = "icon_\(points)@\(scale)x.png"
        try render(canvas, pixels: points * scale).write(to: output.appendingPathComponent(file))
        images.append(["idiom": "mac", "size": "\(points)x\(points)", "scale": "\(scale)x", "filename": file])
    }
}
let catalog: [String: Any] = ["info": ["author": "xcode", "version": 1], "images": images]
try JSONSerialization.data(withJSONObject: catalog).write(to: output.appendingPathComponent("Contents.json"))
