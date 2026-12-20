// Reads the text in a screenshot with Apple's on-device Vision framework. Nothing leaves the Mac.
//
// Usage: ocr <image.png>
// Prints a JSON array of lines in reading order (top to bottom, then left to right):
//   [{"text": "Reply to thread…", "confidence": 0.98, "x": 10, "y": 20, "w": 200, "h": 18}, ...]
// Boxes are image pixels with the origin at the top-left, the way screens count.
import CoreGraphics
import Foundation
import ImageIO
import Vision

func fail(_ message: String) -> Never {
    FileHandle.standardError.write((message + "\n").data(using: .utf8)!)
    exit(1)
}

let arguments = CommandLine.arguments
guard arguments.count == 2 else { fail("usage: ocr <image.png>") }
guard let source = CGImageSourceCreateWithURL(URL(fileURLWithPath: arguments[1]) as CFURL, nil),
      let image = CGImageSourceCreateImageAtIndex(source, 0, nil) else { fail("cannot read \(arguments[1])") }
let width = Double(image.width), height = Double(image.height)

let request = VNRecognizeTextRequest()
request.recognitionLevel = .accurate
request.usesLanguageCorrection = true
do {
    try VNImageRequestHandler(cgImage: image, options: [:]).perform([request])
} catch {
    fail("text recognition failed: \(error.localizedDescription)")
}

struct Line: Encodable { let text: String; let confidence: Double; let x: Double; let y: Double; let w: Double; let h: Double }
var lines: [Line] = []
for observation in request.results ?? [] {
    guard let best = observation.topCandidates(1).first else { continue }
    let text = best.string.trimmingCharacters(in: .whitespacesAndNewlines)
    if text.isEmpty { continue }
    // Vision's boxes are normalised with the origin at the bottom-left.
    let box = observation.boundingBox
    lines.append(Line(text: text, confidence: (Double(best.confidence) * 100).rounded() / 100,
                      x: (box.minX * width).rounded(), y: ((1 - box.maxY) * height).rounded(),
                      w: (box.width * width).rounded(), h: (box.height * height).rounded()))
}
// Reading order: rows top to bottom (lines whose centres are within half a line share a row), then
// left to right within a row.
lines.sort { a, b in
    let rowTolerance = max(4, min(a.h, b.h) / 2)
    if abs((a.y + a.h / 2) - (b.y + b.h / 2)) > rowTolerance { return a.y < b.y }
    return a.x < b.x
}
let encoder = JSONEncoder()
encoder.outputFormatting = [.withoutEscapingSlashes]
FileHandle.standardOutput.write(try! encoder.encode(lines))
