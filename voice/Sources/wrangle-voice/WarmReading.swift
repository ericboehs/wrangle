import CoreText
import Vision

/// Exercise the same accurate Vision reader used by the click tool. No display or file is opened.
enum WarmReading {
    static func run() throws {
        guard let context = CGContext(data: nil, width: 360, height: 96, bitsPerComponent: 8, bytesPerRow: 0,
                                      space: CGColorSpaceCreateDeviceGray(), bitmapInfo: CGImageAlphaInfo.none.rawValue) else { return }
        context.setFillColor(gray: 1, alpha: 1)
        context.fill(CGRect(x: 0, y: 0, width: 360, height: 96))
        context.setFillColor(gray: 0, alpha: 1)
        context.textPosition = CGPoint(x: 20, y: 32)
        let font = CTFontCreateWithName("Helvetica" as CFString, 32, nil)
        let text = NSAttributedString(string: "Seven green hills", attributes: [NSAttributedString.Key(kCTFontAttributeName as String): font])
        CTLineDraw(CTLineCreateWithAttributedString(text), context)
        guard let image = context.makeImage() else { return }
        let request = VNRecognizeTextRequest()
        request.recognitionLevel = .accurate
        request.usesLanguageCorrection = true
        try VNImageRequestHandler(cgImage: image).perform([request])
    }
}
