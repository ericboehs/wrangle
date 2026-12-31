import Foundation
import Synchronization
import VoiceCore

/// The watcher keeps dates and one peak per question. Keep evidence beyond the timeline's one-second window,
/// even if a route change empties it before the answer. Never infer silence from missing buffers.
final class PlaybackActivity: Sendable {
    typealias Instant = ContinuousClock.Instant
    private struct Span {
        var first, end, lastSound, question: Instant?
        var peak: Float?
    }
    private let span = Mutex(Span())

    func beginQuestion(_ start: Instant?) {
        span.withLock { $0.question = start; $0.peak = nil }
    }

    func append(_ samples: [Float], at: Instant) {
        guard !samples.isEmpty else { return }
        // -80 dBFS peak: allow dither, but never count NaN as silence.
        let last = samples.lastIndex { !(abs($0) <= 0.0001) }
        let until = at + .seconds(Double(samples.count) / 16_000)
        span.withLock { span in
            if let start = span.question, until > start {
                let first = at >= start ? 0 : samples.indices.first { at + .seconds(Double($0) / 16_000) >= start } ?? samples.count
                for sample in samples[first...] {
                    let level = abs(sample)
                    if level.isNaN || level > (span.peak ?? -1) { span.peak = level }
                }
            }
            if let last {
                let when = at + .seconds(Double(last) / 16_000)
                span.lastSound = max(when, span.lastSound ?? when)
            }
            // Allow sub-sample clock rounding, not a missing 16 kHz sample.
            if let end = span.end, at < end + .nanoseconds(62_500) {
                guard until > end else { return }
            } else { span.first = at }
            span.end = until
        }
    }

    func reset() { span.withLock { $0.first = nil; $0.end = nil } }

    /// The hint describes the present, not the high-water mark used for approval.
    func audible(since start: Instant, now: Instant = .now) -> Bool {
        span.withLock { $0.lastSound.map { $0 >= start && now - $0 < .milliseconds(250) } ?? false }
    }

    /// An open output is not proof of sound. Nor are zero buffers without permission proof of silence.
    func decision(output: String?, since start: Instant, through end: Instant, authorized: Bool, now: Instant = .now) -> Sound {
        let tap = evidence(since: start, through: end, now: now)
        if tap.heard == true { return .playing(output ?? "Another app") }
        guard output != nil else { return .quiet }
        guard authorized, tap.covered, let peak = tap.peak, peak <= 0.0001 else { return .unknown }
        return .quiet
    }

    // A late callback can catch up. Require complete coverage at decision time, not on each poll.
    func poll(since start: Instant, now: Instant = .now) -> Bool {
        heard(since: start, now: now) ?? false
    }

    func evidence(since start: Instant, through: Instant? = nil, now: Instant = .now)
        -> (peak: Float?, covered: Bool, heard: Bool?) {
        span.withLock { span in
            let covered = span.first.map { $0 <= start } == true && span.end.map { end in
                now - end <= SoundLog.gap && (through.map { end >= $0 } ?? true)
            } == true
            let sound = span.lastSound.map { $0 >= start } == true
            return (span.question == start ? span.peak : nil, covered, sound ? true : covered ? false : nil)
        }
    }

    func heard(since start: Instant, through: Instant? = nil, now: Instant = .now) -> Bool? {
        evidence(since: start, through: through, now: now).heard
    }
}

/// Both captures date the first sample from the HAL host clock. Re-anchor at every
/// buffer, rather than accumulating drift between independent hardware clocks.
struct PlaybackTimeline {
    typealias Instant = ContinuousClock.Instant
    private var blocks = [(samples: [Float], at: Instant)]()

    mutating func append(_ samples: [Float], at: Instant) {
        guard !samples.isEmpty, blocks.last.map({ $0.at < at }) ?? true else { return }
        while let first = blocks.first, at - first.at > .seconds(1) { blocks.removeFirst() }
        blocks.append((samples, at))
    }

    func samples(at: Instant, count: Int) -> [Float]? {
        // Find the last block starting at or before this chunk.
        var low = 0, high = blocks.count
        while low < high {
            let mid = (low + high) / 2
            if blocks[mid].at <= at { low = mid + 1 } else { high = mid }
        }
        var result = [Float]()
        result.reserveCapacity(count)
        for block in blocks.dropFirst(max(0, low - 1)) {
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

/// One tap per live, unmuted microphone. Retry transient failures within the
/// session. Neither the reference nor a transcript leaves here.
@MainActor final class Playback {
    typealias Open = (@escaping PlaybackTap.Report) -> () -> Void
    var enabled = true
    var unavailable: () -> Void = {}
    private let open: Open
    private var close: (() -> Void)?
    private var generation = 0
    private var failures = 0, warned = false, listening = false
    private var recoveredSince: ContinuousClock.Instant?
    let activity = PlaybackActivity()
    private var timeline = PlaybackTimeline()
    private var filter: PlaybackFilter?
    private var silence = 0
    private var running = false
    private var misses = [(at: ContinuousClock.Instant, samples: Int)]()
    private var bypassRemainder = 0
    private var tail = PlaybackFilter.Audio()
    private(set) var latency = 0

    init(open: @escaping Open = { report in
        let tap = PlaybackTap(report)
        return { tap.stop() }
    }) { self.open = open }

    func listen(_ active: Bool) {
        guard active, enabled else {
            listening = false
            failures = 0
            return stop()
        }
        guard !listening else { return }
        listening = true
        begin()
    }

    private func begin() {
        generation += 1
        close = open { [weak self, generation] event in
            guard let self, generation == self.generation else { return }
            switch event {
            case let .audio(samples, at):
                activity.append(samples, at: at)
                timeline.append(samples, at: at)
                running = true
                if recoveredSince == nil { recoveredSince = at }
                if let recoveredSince, at - recoveredSince > .seconds(5) { failures = 0 }
            case .failed:
                failed()
            case .changed:
                stop(flush: true)
                retry(after: .milliseconds(300))
            }
        }
    }

    private func failed() {
        stop(flush: true)
        guard failures < 3 else {
            if !warned { warned = true; unavailable() }
            return
        }
        retry(after: .milliseconds(300 << failures))
        failures += 1
    }

    private func retry(after delay: Duration) {
        let deadline = ContinuousClock.now + delay
        Task { [weak self, generation] in
            try? await Task.sleep(until: deadline, clock: .continuous)
            guard let self, generation == self.generation, enabled else { return }
            begin()
        }
    }

    private func stop(flush: Bool = false) {
        recoveredSince = nil
        generation += 1
        close?(); close = nil
        timeline = PlaybackTimeline()
        activity.reset()
        running = false
        misses.removeAll()
        bypassRemainder = 0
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
            // Budget from the end of the captured chunk, never from dequeue time.
            // A backlog (including short chunks around a gap) must not add more lag.
            let deadline = at + .seconds(Double(samples.count) / 16_000) + .milliseconds(24)
            try? await Task.sleep(until: min(deadline, .now + .milliseconds(24)), clock: .continuous)
            if generation == current {
                reference = timeline.samples(at: at, count: samples.count)
                // Repeated gaps keep restarting the filter's evidence hold even
                // when callbacks still arrive. Flush once and retry on raw audio.
                if reference == nil {
                    misses.removeAll { at - $0.at > .seconds(2) }
                    misses.append((at, samples.count))
                    // Three old 64 ms pieces, independent of microphone callback size.
                    if misses.reduce(0, { $0 + $1.samples }) >= 3 * 1024 { failed() }
                }
            } else if !listening {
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
            bypassRemainder = 0
            audio.append(filter.process(microphone: samples, reference: reference))
            // Let the room tail decay, then return to bit-exact bypass.
            if silence >= 8_000 {
                audio.append(filter.finish())
                self.filter = nil
            }
        } else {
            for end in stride(from: 160 - bypassRemainder, through: samples.count, by: 160) {
                audio.evidence.append((audio.detector.count + end, 1))
            }
            bypassRemainder = (bypassRemainder + samples.count) % 160
            audio.detector += samples
            audio.transcription += samples
        }
        audio.microphone = samples
        audio.render = reference ?? [Float](repeating: .nan, count: samples.count)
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
        microphone += audio.microphone
        render += audio.render
    }

    mutating func take(_ count: Int) -> (strong: [Float], speech: [Float], ratios: [Float]) {
        var result = (Array(detector.prefix(count)), Array(transcription.prefix(count)),
                      evidence.prefix { $0.end <= count }.map(\.ratio))
        if microphone.count >= count, render.count >= count {
            if PlaybackFilter.tonal(render.prefix(count)) {
                let raw = Array(microphone.prefix(count))
                result = (raw, raw, [])
            }
            microphone.removeFirst(count)
            render.removeFirst(count)
        }
        detector.removeFirst(count)
        transcription.removeFirst(count)
        evidence = evidence.compactMap { $0.end > count ? ($0.end - count, $0.ratio) : nil }
        return result
    }
}
