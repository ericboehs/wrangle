import Accelerate
import CEcho

/// One serial pair of 16 kHz mono streams. No audio device, session or permission.
/// Feed detector to the main VAD, transcription to the sensitive VAD and ASR.
/// Recreate on a route change. No samples are withheld until playback starts.
final class PlaybackFilter {
    struct Audio {
        var detector = [Float]()
        var transcription = [Float]()
        // End offsets (exclusive) of complete 10 ms evidence frames in this output.
        var evidence = [(end: Int, ratio: Float)]()
        // Inputs queue ahead of the delayed outputs, in the same sample order.
        var microphone = [Float]()
        var render = [Float]()
    }

    // A sustained, nearly periodic tone is poor evidence of a competing voice.
    // Look for a repeated 40 ms waveform 20–40 ms later, allowing gain decay.
    // Require a closer match at shorter lags (more overlap between windows).
    // Never infer a tone from silence, an incomplete reference or a short pitch cycle.
    static func tonal(_ render: ArraySlice<Float>) -> Bool {
        guard render.count >= 960, render.allSatisfy(\.isFinite) else { return false }
        for i in stride(from: render.startIndex, through: render.endIndex - 960, by: 80) {
            let x = render[i..<i+640]
            let xx = vDSP.sumOfSquares(x)
            guard xx > 0.00064 else { continue }
            for lag in 320...min(640, render.endIndex - i - 640) {
                let y = render[i+lag..<i+lag+640]
                let xy = vDSP.dot(x, y)
                let threshold: Float = lag < 480 ? 0.999 : 0.996
                if xy > 0, xy * xy > threshold * xx * vDSP.sumOfSquares(y) { return true }
            }
        }
        return false
    }

    static func vote(strong: Float, sensitive: Float, ratios: [Float]) -> (probability: Float, votes: Int) {
        let independent = ratios.count { $0 > 0.18 }
        let probability = independent >= 2 ? max(strong, sensitive) : strong
        return (probability, probability >= 0.5 ? independent : 0)
    }

    static func keep(votes: Int) -> Bool { votes >= 16 }

    private let state = create_split()!
    private var active = false, finished = false
    private var mic = [Float](), ref = [Float](), missing = [Bool]()
    private var strong = [Float](repeating: 0, count: 224 - 128)
    private var skip = 224, pending = 0, bypassRemainder = 0

    deinit { destroy_split(state) }

    /// Supply zero reference for silence; nil marks a missing reference chunk.
    func process(microphone: [Float], reference: [Float]?) -> Audio {
        precondition(!finished && (reference == nil || reference?.count == microphone.count))
        if !active {
            active = reference?.contains { $0 != 0 } == true
            if !active {
                let first = 160 - bypassRemainder
                bypassRemainder = (bypassRemainder + microphone.count) % 160
                return Audio(detector: microphone, transcription: microphone,
                             evidence: stride(from: first, through: microphone.count, by: 160).map { ($0, 1) })
            }
        }
        pending += microphone.count
        mic += microphone
        ref += reference ?? [Float](repeating: 0, count: microphone.count)
        missing += repeatElement(reference == nil, count: microphone.count)
        return drain()
    }

    /// Flush the overlap and partial frame. Call only at end of stream.
    func finish() -> Audio {
        precondition(!finished)
        finished = true
        guard pending > 0 else { return Audio() }
        mic += repeatElement(0, count: 480)
        ref += repeatElement(0, count: 480)
        missing += repeatElement(false, count: 480)
        return drain()
    }

    private func drain() -> Audio {
        var audio = Audio()
        var a = [Float](repeating: 0, count: 160), b = a
        var i = 0
        while i + 160 <= mic.count && pending > 0 {
            let gap = missing[i..<i+160].contains(true)
            let ratio = mic.withUnsafeBufferPointer { x in
                ref.withUnsafeBufferPointer { y in
                    split_frame(state, x.baseAddress! + i, y.baseAddress! + i, gap ? 1 : 0, &a, &b)
                }
            }
            strong += a
            let first = min(skip, 160), end = min(160, first + pending)
            audio.detector += strong[first..<end]
            audio.transcription += b[first..<end]
            if end == 160, first < end { audio.evidence.append((audio.detector.count, ratio)) }
            strong.removeFirst(160)
            skip -= first
            pending -= end - first
            i += 160
        }
        mic.removeFirst(i); ref.removeFirst(i); missing.removeFirst(i)
        return audio
    }
}
