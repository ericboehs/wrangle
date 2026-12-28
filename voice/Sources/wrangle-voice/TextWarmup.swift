import Vision

/// Vision's first accurate read is slow even on a blank image. Its setup is
/// shared with the short-lived click process. Never capture or wait for it.
struct TextWarmup {
    private var next: ContinuousClock.Instant?

    mutating func speechStarted(at now: ContinuousClock.Instant = .now,
                                warm: @escaping @Sendable () -> Void = readBlank) {
        if let next, now < next { return }
        next = now + .seconds(60)
        DispatchQueue.global(qos: .utility).async(execute: warm)
    }

    private static func readBlank() {
        guard let context = CGContext(data: nil, width: 240, height: 80, bitsPerComponent: 8, bytesPerRow: 0,
                                     space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue),
            let image = context.makeImage() else { return }
        let request = VNRecognizeTextRequest()
        request.recognitionLevel = .accurate
        request.usesLanguageCorrection = true
        try? VNImageRequestHandler(cgImage: image, options: [:]).perform([request])
    }
}
