// Draws numbered boxes onto a screenshot, so a model can see which ref is which control.
//
// Usage: annotate <input.png> <output.png>, with a JSON array on stdin:
//   [{"ref": 3, "x": 10, "y": 20, "w": 100, "h": 30}, ...]   (image pixels, origin top-left)
// The boxes are data. Nothing on stdin is ever executed or interpreted as anything but numbers.
import CoreGraphics
import CoreText
import Foundation
import ImageIO
import UniformTypeIdentifiers

struct Box: Decodable { let ref: Int; let x: Double; let y: Double; let w: Double; let h: Double; let mask: Bool? }

func fail(_ message: String) -> Never {
    FileHandle.standardError.write((message + "\n").data(using: .utf8)!)
    exit(1)
}

let arguments = CommandLine.arguments
guard arguments.count == 3 else { fail("usage: annotate <input.png> <output.png>") }
let boxes: [Box]
do {
    boxes = try JSONDecoder().decode([Box].self, from: FileHandle.standardInput.readDataToEndOfFile())
} catch {
    fail("boxes must be a JSON array of {ref,x,y,w,h}")
}

guard let source = CGImageSourceCreateWithURL(URL(fileURLWithPath: arguments[1]) as CFURL, nil),
      let image = CGImageSourceCreateImageAtIndex(source, 0, nil) else { fail("cannot read \(arguments[1])") }
let width = image.width, height = image.height
guard let context = CGContext(data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0,
                              space: CGColorSpaceCreateDeviceRGB(),
                              bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { fail("no context") }
context.draw(image, in: CGRect(x: 0, y: 0, width: width, height: height))

// A fixed, high-contrast palette cycled by ref, so neighbouring boxes are easy to tell apart.
let palette: [(CGFloat, CGFloat, CGFloat)] = [
    (0.90, 0.10, 0.20), (0.00, 0.45, 0.85), (0.10, 0.60, 0.20), (0.85, 0.45, 0.00),
    (0.55, 0.20, 0.75), (0.00, 0.55, 0.55), (0.80, 0.10, 0.55), (0.35, 0.35, 0.35),
]
let scale = max(1.0, Double(width) / 1400.0)
let fontSize = CGFloat(13.0 * scale)
let font = CTFontCreateWithName("Helvetica-Bold" as CFString, fontSize, nil)

for box in boxes {
    // CoreGraphics counts y from the bottom; the boxes count it from the top, as screens do.
    let rect = CGRect(x: box.x, y: Double(height) - box.y - box.h, width: box.w, height: box.h)
    if box.mask == true {
        // A secret: covered completely (with a margin), then named, never drawn.
        context.setFillColor(red: 0, green: 0, blue: 0, alpha: 1)
        context.fill(rect.insetBy(dx: CGFloat(-2.0 * scale), dy: CGFloat(-2.0 * scale)))
        let label = NSAttributedString(string: box.ref > 0 ? "secret \(box.ref)" : "secret", attributes: [
            NSAttributedString.Key(kCTFontAttributeName as String): font,
            NSAttributedString.Key(kCTForegroundColorAttributeName as String): CGColor(red: 1, green: 1, blue: 1, alpha: 1),
        ])
        let line = CTLineCreateWithAttributedString(label)
        context.textPosition = CGPoint(x: rect.minX + CGFloat(4.0 * scale), y: rect.midY - fontSize / 3)
        CTLineDraw(line, context)
        continue
    }
    let (r, g, b) = palette[abs(box.ref) % palette.count]
    context.setStrokeColor(red: r, green: g, blue: b, alpha: 0.95)
    context.setLineWidth(CGFloat(2.0 * scale))
    context.stroke(rect)

    let text = NSAttributedString(string: String(box.ref), attributes: [
        NSAttributedString.Key(kCTFontAttributeName as String): font,
        NSAttributedString.Key(kCTForegroundColorAttributeName as String): CGColor(red: 1, green: 1, blue: 1, alpha: 1),
    ])
    let line = CTLineCreateWithAttributedString(text)
    let bounds = CTLineGetBoundsWithOptions(line, .useOpticalBounds)
    let pad = CGFloat(3.0 * scale)
    let badgeWidth = bounds.width + pad * 2, badgeHeight = fontSize + pad
    // The badge sits on the box's top-left corner, inside the image.
    var badgeX = rect.minX, badgeY = rect.maxY - badgeHeight
    badgeX = min(max(0, badgeX), CGFloat(width) - badgeWidth)
    badgeY = min(max(0, badgeY), CGFloat(height) - badgeHeight)
    context.setFillColor(red: r, green: g, blue: b, alpha: 0.95)
    context.fill(CGRect(x: badgeX, y: badgeY, width: badgeWidth, height: badgeHeight))
    context.textPosition = CGPoint(x: badgeX + pad - bounds.minX, y: badgeY + pad / 2 + (badgeHeight - fontSize) / 2 + 1)
    CTLineDraw(line, context)
}

guard let output = context.makeImage(),
      let destination = CGImageDestinationCreateWithURL(URL(fileURLWithPath: arguments[2]) as CFURL,
                                                        UTType.png.identifier as CFString, 1, nil) else {
    fail("cannot write \(arguments[2])")
}
CGImageDestinationAddImage(destination, output, nil)
guard CGImageDestinationFinalize(destination) else { fail("cannot write \(arguments[2])") }
