import AppKit
import Foundation

// Обрезает сгенерированную иконку по содержимому, делает скруглённую
// маску и раскладывает финальный PNG 1024×1024 для iconutil.

let root = URL(fileURLWithPath: CommandLine.arguments.count > 1 ? CommandLine.arguments[1] : ".")
let source = root.appendingPathComponent("Assets/icon-raw.jpg")
let output = root.appendingPathComponent("Assets/icon-1024.png")

guard let image = NSImage(contentsOf: source),
      let tiff = image.tiffRepresentation,
      let sourceRep = NSBitmapImageRep(data: tiff) else {
    print("не читается \(source.path)")
    exit(1)
}

let width = sourceRep.pixelsWide
let height = sourceRep.pixelsHigh

var minX = width, minY = height, maxX = 0, maxY = 0
for y in 0..<height {
    for x in 0..<width {
        guard let color = sourceRep.colorAt(x: x, y: y)?.usingColorSpace(.deviceRGB) else { continue }
        let luminance = 0.2126 * color.redComponent + 0.7152 * color.greenComponent + 0.0722 * color.blueComponent
        if luminance < 0.60 {
            if x < minX { minX = x }
            if x > maxX { maxX = x }
            if y < minY { minY = y }
            if y > maxY { maxY = y }
        }
    }
}

guard maxX > minX, maxY > minY else {
    print("не нашёл иконку на картинке")
    exit(1)
}

let padding = -3
minX = max(0, minX - padding)
minY = max(0, minY - padding)
maxX = min(width - 1, maxX + padding)
maxY = min(height - 1, maxY + padding)

guard let cropped = sourceRep.cgImage?.cropping(to: CGRect(x: minX, y: minY, width: maxX - minX + 1, height: maxY - minY + 1)) else {
    print("не удалось обрезать")
    exit(1)
}

let canvasSide: CGFloat = 1024
let contentSide: CGFloat = 824          // сетка macOS: 100 px полей
let inset = (canvasSide - contentSide) / 2
let radius = contentSide * 0.2237

let canvas = NSBitmapImageRep(
    bitmapDataPlanes: nil,
    pixelsWide: Int(canvasSide),
    pixelsHigh: Int(canvasSide),
    bitsPerSample: 8,
    samplesPerPixel: 4,
    hasAlpha: true,
    isPlanar: false,
    colorSpaceName: .deviceRGB,
    bytesPerRow: 0,
    bitsPerPixel: 0
)!

NSGraphicsContext.saveGraphicsState()
NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: canvas)
NSColor.clear.setFill()
NSRect(x: 0, y: 0, width: canvasSide, height: canvasSide).fill()

let contentRect = NSRect(x: inset, y: inset, width: contentSide, height: contentSide)
NSBezierPath(roundedRect: contentRect, xRadius: radius, yRadius: radius).addClip()
NSGraphicsContext.current?.imageInterpolation = .high
NSImage(cgImage: cropped, size: contentRect.size).draw(in: contentRect)

NSGraphicsContext.restoreGraphicsState()

try? canvas.representation(using: .png, properties: [:])?.write(to: output)
print("готово: \(output.path) \(Int(canvasSide))×\(Int(canvasSide))")
