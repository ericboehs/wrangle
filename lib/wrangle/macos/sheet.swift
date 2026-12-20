// Compose already masked screenshots in reading order. Captions contain only step metadata.
import CoreGraphics
import CoreText
import Foundation
import ImageIO
import UniformTypeIdentifiers

struct Tile: Decodable { let path: String; let label: String }
func fail(_ message: String) -> Never {
    FileHandle.standardError.write(Data(message.utf8))
    exit(1)
}

guard CommandLine.arguments.count == 2,
      let tiles = try? JSONDecoder().decode([Tile].self, from: FileHandle.standardInput.readDataToEndOfFile()),
      (2...8).contains(tiles.count) else { fail("expected 2–8 tiles and an output path") }
let columns = tiles.count > 4 ? 3 : 2
let rows = (tiles.count + columns - 1) / columns
let width = columns * 800, height = rows * 540
guard let canvas = CGContext(data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0,
                             space: CGColorSpaceCreateDeviceRGB(),
                             bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { fail("no canvas") }
canvas.setFillColor(gray: 0.1, alpha: 1)
canvas.fill(CGRect(x: 0, y: 0, width: width, height: height))
canvas.interpolationQuality = .high
let font = CTFontCreateWithName("Helvetica-Bold" as CFString, 22, nil)
for (i, tile) in tiles.enumerated() {
    guard let source = CGImageSourceCreateWithURL(URL(fileURLWithPath: tile.path) as CFURL, nil),
          let image = CGImageSourceCreateImageAtIndex(source, 0, nil) else { fail("cannot read tile") }
    let x = CGFloat(i % columns * 800), y = CGFloat(height - (i / columns + 1) * 540)
    let scale = min(784 / CGFloat(image.width), 492 / CGFloat(image.height))
    let w = CGFloat(image.width) * scale, h = CGFloat(image.height) * scale
    canvas.draw(image, in: CGRect(x: x + 400 - w / 2, y: y + 254 - h / 2, width: w, height: h))
    let caption = NSAttributedString(string: tile.label, attributes: [
        NSAttributedString.Key(kCTFontAttributeName as String): font,
        NSAttributedString.Key(kCTForegroundColorAttributeName as String): CGColor(gray: 1, alpha: 1),
    ])
    canvas.textPosition = CGPoint(x: x + 8, y: y + 509)
    CTLineDraw(CTLineCreateWithAttributedString(caption), canvas)
}
let url = URL(fileURLWithPath: CommandLine.arguments[1])
guard let output = canvas.makeImage(),
      let destination = CGImageDestinationCreateWithURL(url as CFURL, UTType.png.identifier as CFString, 1, nil)
      else { fail("cannot create sheet") }
CGImageDestinationAddImage(destination, output, nil)
guard CGImageDestinationFinalize(destination) else { fail("cannot write sheet") }
