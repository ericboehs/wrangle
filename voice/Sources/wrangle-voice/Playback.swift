import Foundation
import VoiceCore

/// Both captures date the first sample from the HAL host clock. Re-anchor at every
/// buffer, rather than accumulating drift between independent hardware clocks.
struct PlaybackTimeline {
    typealias Instant = ContinuousClock.Instant
    private var blocks = [(samples: [Float], at: Instant)]()

    mutating func append(_ samples: [Float], at: Instant) {
        blocks.removeAll { at - $0.at > .seconds(1) }
        blocks.append((samples, at))
    }

    func samples(at: Instant, count: Int) -> [Float]? {
        var result = [Float]()
        for block in blocks {
            let d = (block.at - at).components
            let offset = Int(((Double(d.seconds) + Double(d.attoseconds) / 1e18) * 16_000).rounded())
            if offset + block.samples.count <= result.count { continue }
            // A single sample of skew is normal at buffer boundaries.
            guard offset <= result.count + 1 else { return nil }
            if offset > result.count { result.append(block.samples[0]) }
            let first = result.count - offset
            result += block.samples.dropFirst(first).prefix(count - result.count)
            if result.count == count { return result }
        }
        return nil
    }
}

/// One tap per live, unmuted microphone. A failed opening disables further
/// attempts until relaunch. Neither the reference nor a transcript leaves here.
@MainActor final class Playback {
    typealias Open = (@escaping PlaybackTap.Report) -> () -> Void
    var enabled = true
    var unavailable: () -> Void = {}
    private let open: Open
    private var close: (() -> Void)?
    private var generation = 0
    private var failed = false
    private var timeline = PlaybackTimeline()
    private var filter: PlaybackFilter?
    private var silence = 0
    private var running = false
    private var tail = PlaybackFilter.Audio()
    private(set) var latency = 0

    init(open: @escaping Open = { report in
        let tap = PlaybackTap(report)
        return { tap.stop() }
    }) { self.open = open }

    func listen(_ active: Bool) {
        guard active, enabled, !failed else { return stop() }
        guard close == nil else { return }
        generation += 1
        close = open { [weak self, generation] event in
            guard let self, generation == self.generation else { return }
            switch event {
            case let .audio(samples, at):
                timeline.append(samples, at: at)
                running = true
            case .failed:
                failed = true
                stop(flush: true)
                unavailable()
            case .changed:
                stop(flush: true)
                let next = self.generation
                Task { [weak self] in
                    try? await Task.sleep(for: .milliseconds(300))
                    guard let self, next == self.generation else { return }
                    listen(true)
                }
            }
        }
    }

    private func stop(flush: Bool = false) {
        generation += 1
        close?(); close = nil
        timeline = PlaybackTimeline()
        running = false
        silence = 0
        if flush {
            if let filter { tail = filter.finish() }
        } else {
            tail = PlaybackFilter.Audio()
            latency = 0
        }
        filter = nil
    }

    func process(_ samples: [Float], at: ContinuousClock.Instant) async -> PlaybackFilter.Audio {
        var reference = running ? timeline.samples(at: at, count: samples.count) : nil
        if running, reference == nil {
            // The last output callback can trail the microphone by a device buffer.
            let current = generation
            try? await Task.sleep(for: .milliseconds(24))
            if generation == current {
                reference = timeline.samples(at: at, count: samples.count)
            } else if tail.detector.isEmpty {
                return .init(detector: samples, transcription: samples)
            }
        }
        var audio = tail
        tail = PlaybackFilter.Audio()
        if reference?.contains(where: { $0 != 0 }) == true {
            if filter == nil { filter = PlaybackFilter() }
            silence = 0
        } else if filter != nil { silence += samples.count }
        if let filter {
            audio.append(filter.process(microphone: samples, reference: reference))
            // Let the room tail decay, then return to bit-exact bypass.
            if silence >= 8_000 {
                audio.append(filter.finish())
                self.filter = nil
            }
        } else {
            audio.detector += samples
            audio.transcription += samples
        }
        latency += samples.count - audio.detector.count
        return audio
    }
}

extension PlaybackFilter.Audio {
    mutating func append(_ audio: Self) {
        let base = detector.count
        evidence += audio.evidence.map { ($0.end + base, $0.ratio) }
        detector += audio.detector
        transcription += audio.transcription
    }

    mutating func take(_ count: Int) -> (strong: [Float], speech: [Float], ratios: [Float]) {
        let result = (Array(detector.prefix(count)), Array(transcription.prefix(count)),
                      evidence.prefix { $0.end <= count }.map(\.ratio))
        detector.removeFirst(count)
        transcription.removeFirst(count)
        evidence = evidence.compactMap { $0.end > count ? ($0.end - count, $0.ratio) : nil }
        return result
    }
}
