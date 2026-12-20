// Read a top-left pixel box from the already masked PNG. No screen access needed.
import Foundation
import CoreGraphics
import ImageIO

struct Bucket {
    var count = 0, red = 0, green = 0, blue = 0

    mutating func add(_ r: Int, _ g: Int, _ b: Int) {
        count += 1
        red += r
        green += g
        blue += b
    }

    var mean: String {
        let channels = [red, green, blue].map { ($0 + count / 2) / count }
        return String(format: "#%02X%02X%02X", channels[0], channels[1], channels[2])
    }
}

let args = CommandLine.arguments
let box = args.dropFirst(2).compactMap { Int($0) }
guard args.count == 6, box.count == 4, box[2] > 0, box[3] > 0,
      let source = CGImageSourceCreateWithURL(URL(fileURLWithPath: args[1]) as CFURL, nil),
      let image = CGImageSourceCreateImageAtIndex(source, 0, nil),
      let crop = image.cropping(to: CGRect(x: box[0], y: box[1], width: box[2], height: box[3])),
      let space = CGColorSpace(name: CGColorSpace.sRGB),
      let context = CGContext(data: nil, width: crop.width, height: crop.height, bitsPerComponent: 8,
                              bytesPerRow: crop.width * 4, space: space,
                              bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue | CGBitmapInfo.byteOrder32Big.rawValue),
      let data = context.data else { exit(1) }
context.draw(crop, in: CGRect(x: 0, y: 0, width: crop.width, height: crop.height))
let pixels = data.assumingMemoryBound(to: UInt8.self)
let total = crop.width * crop.height
var buckets = Array(repeating: Bucket(), count: 4096)
let centerIndex = (crop.height / 2) * crop.width + crop.width / 2
var center = ""
for i in 0..<total {
    let r = Int(pixels[i * 4]), g = Int(pixels[i * 4 + 1]), b = Int(pixels[i * 4 + 2])
    let index = (r >> 4) * 256 + (g >> 4) * 16 + (b >> 4)
    buckets[index].add(r, g, b)
    if i == centerIndex { center = String(format: "#%02X%02X%02X", r, g, b) }
}
let dominant: [[String: Any]] = buckets.filter { $0.count * 50 >= total }
    .sorted { $0.count > $1.count }.prefix(5)
    .map { ["hex": $0.mean, "share": Double($0.count) / Double(total)] }
let result: [String: Any] = ["dominant": dominant, "center": center]
FileHandle.standardOutput.write(try JSONSerialization.data(withJSONObject: result))
