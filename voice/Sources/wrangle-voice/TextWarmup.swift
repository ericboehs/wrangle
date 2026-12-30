import CoreText
import Synchronization
import Vision

/// Prime Vision once per launch, without reading the display or waiting on the microphone.
final class TextWarmup {
    private let queue: DispatchQueue
    private let started = Atomic(false)
    private var pending: DispatchWorkItem?

    init(queue: DispatchQueue = .global(qos: .utility)) { self.queue = queue }

    func start(warm: @escaping @Sendable () -> Void = readWords) {
        guard pending == nil, !started.load(ordering: .relaxed) else { return }
        let work = DispatchWorkItem { [weak self] in
            guard self?.started.exchange(true, ordering: .relaxed) == false else { return }
            warm()
        }
        pending = work
        queue.async(execute: work)
    }

    func stop() {
        pending?.cancel()
        pending = nil
    }

    static func readWords() {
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
        try? VNImageRequestHandler(cgImage: image).perform([request])
    }
}
