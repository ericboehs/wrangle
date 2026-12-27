import Accelerate

/// One 16 kHz stream pair. Works on the microphone's existing ~64 ms batches, without lookahead.
/// Re-estimate the path each batch: even independent clocks differing by 100 ppm slip less than
/// a fifth of a sample during a batch. Discard this state on gaps or a device change.
struct Echo {
    private static let span = 4800
    private var history = [Float](repeating: 0, count: span)
    private(set) var delay: Int?

    mutating func clean(_ microphone: [Float], playback: [Float]) -> [Float] {
        precondition(microphone.count == playback.count)
        let n = microphone.count
        history += playback
        defer { history.removeFirst(n) }
        guard n >= 512, vDSP.maximumMagnitude(history) > 0.0001 else { return microphone }
        // First difference to keep a loud vowel's fundamental from dominating the delay search.
        let x = vDSP.subtract(Array(history.dropFirst()), Array(history.dropLast()))
        let y = vDSP.subtract(Array(microphone.dropFirst()), Array(microphone.dropLast()))
        let power = vDSP.sumOfSquares(y)
        guard power > 1e-7 else { return microphone }
        var dots = [Float](repeating: 0, count: Self.span + 1)
        vDSP_conv(x, 1, y, 1, &dots, 1, vDSP_Length(dots.count), vDSP_Length(y.count))
        var energy = vDSP.sumOfSquares(Array(x.prefix(y.count)))
        var best: Float = 0, offset = 0
        for i in dots.indices {
            if i > 0 { energy += x[i + y.count - 1] * x[i + y.count - 1] - x[i - 1] * x[i - 1] }
            let score = dots[i] * dots[i] / (power * max(energy, 1e-6))
            if score > best { best = score; offset = i }
        }
        guard best > 0.09 else { return microphone }
        delay = Self.span - offset
        // Fit the direct sound and its neighbours (fractional delay and speaker coloration).
        // Only accept a subtraction that also explains the unwhitened microphone signal.
        var residual = microphone
        let taps = (max(0, offset - 3)...min(Self.span, offset + 3)).map { Array(history[$0..<($0 + n)]) }
        for _ in 0..<6 {
            var gain: Float = 0, improvement: Float = 0, selected = 0
            for (i, tap) in taps.enumerated() {
                let dot = vDSP.dot(residual, tap)
                let coefficient = dot / max(vDSP.sumOfSquares(tap), 1e-8)
                if dot * coefficient > improvement {
                    improvement = dot * coefficient; selected = i; gain = coefficient
                }
            }
            residual = vDSP.add(multiplication: (taps[selected], -gain), residual)
        }
        let remaining = vDSP.sumOfSquares(residual) / max(vDSP.sumOfSquares(microphone), 1e-8)
        if remaining > 0.9 { return microphone }
        // Strong match with little independent sound: suppress reflections and nonlinear residue.
        if remaining < 0.23 { return [Float](repeating: 0, count: n) }
        return residual
    }
}
