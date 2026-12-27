import AVFoundation
import AudioToolbox
import CoreAudio
import Synchronization
import VoiceCore

/// One opening of the microphone: the default input device alone, through an audio unit with its output switched
/// off. AVAudioEngine and voice processing both tie the input to the default output, which with some USB devices
/// takes macOS many seconds. Made, started, looked at and closed only on its queue, never on the main thread.
/// Openings take turns, so one that was closed is gone before the next begins.
final class Mic: @unchecked Sendable {
    typealias Chunk = (samples: [Float], at: ContinuousClock.Instant, mic: Int)

    let id: Int
    let beat = Microphone.Beat()

    private static let queue = DispatchQueue(label: "wrangle.voice.mic", qos: .userInitiated)

    private let source: AsyncStream<Chunk>.Continuation
    private let level: @MainActor @Sendable (Int, Float) -> Void
    private let changed: @MainActor @Sendable (Int) -> Void
    /// Set at once by `close`, from any thread: nothing is heard after it, and an opening under way ends there.
    private let closed = Mutex(false)

    // Only on the queue.
    private var unit: AudioUnit?
    private var started = false
    private var capture: Capture?
    private var device = AudioObjectID(kAudioObjectUnknown)
    private var rate = 0.0
    private var listeners = [(object: AudioObjectID, address: AudioObjectPropertyAddress, block: AudioObjectPropertyListenerBlock)]()

    init(id: Int, source: AsyncStream<Chunk>.Continuation, level: @escaping @MainActor @Sendable (Int, Float) -> Void,
         changed: @escaping @MainActor @Sendable (Int) -> Void) {
        self.id = id; self.source = source; self.level = level; self.changed = changed
    }

    /// Connects to macOS's audio server ahead of the first session. Opens nothing.
    static func warm() { queue.async { _ = defaultInput() } }

    /// Returns once the device runs. Sound comes a moment later.
    func open() async throws {
        try await withCheckedThrowingContinuation { (done: CheckedContinuation<Void, Error>) in
            Self.queue.async { [self] in
                do {
                    try start()
                    done.resume()
                } catch {
                    tearDown()
                    done.resume(throwing: error)
                }
            }
        }
    }

    /// After something changed: it still runs as it was opened, and is still the input device chosen in macOS.
    func good() async -> Bool {
        await withCheckedContinuation { done in
            Self.queue.async { [self] in
                var running: UInt32 = 0
                var size = UInt32(MemoryLayout<UInt32>.size)
                guard let unit, AudioUnitGetProperty(unit, kAudioOutputUnitProperty_IsRunning, kAudioUnitScope_Global, 0,
                                                     &running, &size) == noErr else { return done.resume(returning: false) }
                let alive: UInt32? = Self.read(device, kAudioDevicePropertyDeviceIsAlive, 0)
                let now: Double? = Self.read(device, kAudioDevicePropertyNominalSampleRate, 0)
                done.resume(returning: running != 0 && alive == 1 && now == rate && Self.defaultInput() == device)
            }
        }
    }

    /// Nothing is heard from now on. The device is let go as soon as macOS is done with whatever it is doing to it.
    func close() {
        closed.withLock { $0 = true }
        Self.queue.async { [self] in tearDown() }
    }

    private func stillWanted() throws {
        if closed.withLock({ $0 }) { throw CancellationError() }
    }

    private func start() throws {
        try stillWanted()
        device = Self.defaultInput()
        guard device != kAudioObjectUnknown else { throw Problem("No usable microphone.") }
        rate = Self.read(device, kAudioDevicePropertyNominalSampleRate, 0) ?? 0
        guard rate > 0 else { throw Problem("No usable microphone.") }
        listen()

        var kind = AudioComponentDescription(componentType: kAudioUnitType_Output, componentSubType: kAudioUnitSubType_HALOutput,
                                             componentManufacturer: kAudioUnitManufacturer_Apple, componentFlags: 0,
                                             componentFlagsMask: 0)
        guard let component = AudioComponentFindNext(nil, &kind) else { throw Problem("No usable microphone.") }
        try check(AudioComponentInstanceNew(component, &unit))
        guard let unit else { throw Problem("No usable microphone.") }
        // Element 1 is the input, element 0 the output, which is never touched. Before the device is chosen.
        try set(unit, kAudioOutputUnitProperty_EnableIO, kAudioUnitScope_Input, 1, UInt32(1))
        try set(unit, kAudioOutputUnitProperty_EnableIO, kAudioUnitScope_Output, 0, UInt32(0))
        try set(unit, kAudioOutputUnitProperty_CurrentDevice, kAudioUnitScope_Global, 0, device)
        // The device's own rate, as this unit does not change it for an input, and its first channel only.
        guard let format = AVAudioFormat(commonFormat: .pcmFormatFloat32, sampleRate: rate, channels: 1, interleaved: false)
        else { throw Problem("No usable microphone.") }
        try set(unit, kAudioUnitProperty_StreamFormat, kAudioUnitScope_Output, 1, format.streamDescription.pointee)
        // Both only confirm what the unit does by itself.
        try? set(unit, kAudioOutputUnitProperty_ChannelMap, kAudioUnitScope_Output, 1, Int32(0))
        let buffer: UInt32? = Self.read(device, kAudioDevicePropertyBufferFrameSize, 0)
        try? set(unit, kAudioUnitProperty_MaximumFramesPerSlice, kAudioUnitScope_Global, 0,
                 UInt32(Microphone.room(device: buffer, unit: nil)))
        // What the unit made of it.
        var most: UInt32 = 0
        var size = UInt32(MemoryLayout<UInt32>.size)
        let known = AudioUnitGetProperty(unit, kAudioUnitProperty_MaximumFramesPerSlice, kAudioUnitScope_Global, 0,
                                         &most, &size) == noErr
        let room = Microphone.room(device: buffer, unit: known ? most : nil)
        let capture = try Capture(unit: unit, format: format, most: room) { [weak self] in self?.heard($0) }
        self.capture = capture
        try set(unit, kAudioOutputUnitProperty_SetInputCallback, kAudioUnitScope_Global, 0, capture.callback)
        try check(AudioUnitInitialize(unit))
        // Each step may have taken long: a microphone closed meanwhile is never started.
        try stillWanted()
        started = true
        try check(AudioOutputUnitStart(unit))
        try stillWanted()
    }

    private func tearDown() {
        for var listener in listeners {
            AudioObjectRemovePropertyListenerBlock(listener.object, &listener.address, Self.queue, listener.block)
        }
        listeners = []
        if let unit {
            // Returns once no callback runs any more; only then may what it writes to go.
            if started { AudioOutputUnitStop(unit) }
            AudioUnitUninitialize(unit)
            AudioComponentInstanceDispose(unit)
        }
        unit = nil
        started = false
        capture?.end()
        capture = nil
    }

    /// On the capture's queue.
    private func heard(_ event: Capture.Event) {
        guard !closed.withLock({ $0 }) else { return }
        switch event {
        case .sound: beat.beat()
        case let .chunk(samples, at, loudness):
            source.yield((samples, at, id))
            Task { @MainActor [id, level] in level(id, loudness) }
        }
    }

    /// Another input device was chosen, or this one went away or changed.
    private func listen() {
        for (object, selector) in [(AudioObjectID(kAudioObjectSystemObject), kAudioHardwarePropertyDefaultInputDevice),
                                   (device, kAudioDevicePropertyDeviceIsAlive),
                                   (device, kAudioDevicePropertyNominalSampleRate)] {
            var address = Self.address(selector)
            let block: AudioObjectPropertyListenerBlock = { [id, changed] _, _ in Task { @MainActor in changed(id) } }
            if AudioObjectAddPropertyListenerBlock(object, &address, Self.queue, block) == noErr {
                listeners.append((object, address, block))
            }
        }
    }

    private func check(_ status: OSStatus) throws {
        if status != noErr { throw Problem("The microphone could not be opened (error \(status)).") }
    }

    private func set<T: BitwiseCopyable>(_ unit: AudioUnit, _ property: AudioUnitPropertyID, _ scope: AudioUnitScope,
                                         _ element: AudioUnitElement, _ value: T) throws {
        var value = value
        try check(AudioUnitSetProperty(unit, property, scope, element, &value, UInt32(MemoryLayout<T>.size)))
    }

    private static func defaultInput() -> AudioObjectID {
        read(AudioObjectID(kAudioObjectSystemObject), kAudioHardwarePropertyDefaultInputDevice,
             AudioObjectID(kAudioObjectUnknown)) ?? AudioObjectID(kAudioObjectUnknown)
    }

    static func address(_ selector: AudioObjectPropertySelector) -> AudioObjectPropertyAddress {
        AudioObjectPropertyAddress(mSelector: selector, mScope: kAudioObjectPropertyScopeGlobal,
                                   mElement: kAudioObjectPropertyElementMain)
    }

    static func read<T: BitwiseCopyable>(_ object: AudioObjectID, _ selector: AudioObjectPropertySelector,
                                                 _ empty: T) -> T? {
        var address = address(selector), value = empty
        var size = UInt32(MemoryLayout<T>.size)
        return AudioObjectGetPropertyData(object, &address, 0, nil, &size, &value) == noErr ? value : nil
    }
}

/// Takes the sound off the audio thread, which must never wait or allocate: it copies each buffer into a slot made
/// beforehand, and a queue puts them together, at 16 kHz.
final class Capture: @unchecked Sendable {
    enum Event { case sound, chunk([Float], ContinuousClock.Instant, loudness: Float) }

    /// Frames in one buffer at most, and how many buffers may wait.
    private let most: Int
    private static let slots = 64

    private let unit: AudioUnit?
    private let format: AVAudioFormat
    private let converter: AVAudioConverter
    private let deliver: (Event) -> Void
    private let frames: UnsafeMutablePointer<Float>
    /// Each slot's length, and the hardware's time of its first sample (0: not known).
    private let about = UnsafeMutablePointer<(count: Int, time: UInt64)>.allocate(capacity: slots)
    private let written = Atomic<Int>(0), taken = Atomic<Int>(0)
    private let signal: DispatchSourceUserDataAdd

    // Only on the signal's queue.
    private var pending = [Float]()
    private var pendingAt = ContinuousClock.now

    init(unit: AudioUnit? = nil, format: AVAudioFormat, most: Int, deliver: @escaping (Event) -> Void) throws {
        guard let mono = AVAudioFormat(commonFormat: .pcmFormatFloat32, sampleRate: 16_000, channels: 1, interleaved: false),
              let converter = AVAudioConverter(from: format, to: mono) else { throw Problem("No usable microphone.") }
        self.unit = unit; self.format = format; self.converter = converter; self.deliver = deliver
        self.most = most
        frames = .allocate(capacity: most * Self.slots)
        about.initialize(repeating: (0, 0), count: Self.slots)
        signal = DispatchSource.makeUserDataAddSource(queue: DispatchQueue(label: "wrangle.voice.sound", qos: .userInitiated))
        signal.setEventHandler { [weak self] in self?.drain() }
        signal.activate()
    }

    deinit {
        frames.deallocate()
        about.deallocate()
    }

    func end() { signal.cancel() }

    /// Its owner keeps this object until the unit has stopped.
    var callback: AURenderCallbackStruct {
        AURenderCallbackStruct(inputProc: { context, flags, time, _, count, _ in
            Unmanaged<Capture>.fromOpaque(context).takeUnretainedValue().render(flags, time, count)
        }, inputProcRefCon: Unmanaged.passUnretained(self).toOpaque())
    }

    /// On the audio thread.
    private func render(_ flags: UnsafeMutablePointer<AudioUnitRenderActionFlags>, _ time: UnsafePointer<AudioTimeStamp>,
                        _ count: UInt32) -> OSStatus {
        let next = written.load(ordering: .relaxed)
        // Full: this buffer is lost, and the gap shows in the times.
        guard count <= most, next - taken.load(ordering: .acquiring) < Self.slots else { return noErr }
        let slot = next % Self.slots
        var list = AudioBufferList(mNumberBuffers: 1, mBuffers: AudioBuffer(
            mNumberChannels: 1, mDataByteSize: count * UInt32(MemoryLayout<Float>.size), mData: frames + slot * most))
        guard let unit else { return noErr }
        let status = AudioUnitRender(unit, flags, time, 1, count, &list)
        guard status == noErr else { return status }
        about[slot] = (Int(count), time.pointee.mFlags.contains(.hostTimeValid) ? time.pointee.mHostTime : 0)
        written.store(next + 1, ordering: .releasing)
        signal.add(data: 1)
        return noErr
    }

    /// The process tap supplies a mono Float32 input buffer instead of an audio unit.
    func receive(_ input: UnsafePointer<AudioBufferList>, time: AudioTimeStamp) {
        let next = written.load(ordering: .relaxed)
        let buffer = input.pointee.mBuffers
        let count = Int(buffer.mDataByteSize) / MemoryLayout<Float>.size
        guard input.pointee.mNumberBuffers == 1, buffer.mNumberChannels == 1, let data = buffer.mData,
              time.mFlags.contains(.hostTimeValid), count > 0, count <= most,
              next - taken.load(ordering: .acquiring) < Self.slots else { return }
        let slot = next % Self.slots
        (frames + slot * most).update(from: data.assumingMemoryBound(to: Float.self), count: count)
        about[slot] = (count, time.mHostTime)
        written.store(next + 1, ordering: .releasing)
        signal.add(data: 1)
    }

    private func drain() {
        var next = taken.load(ordering: .relaxed)
        while next < written.load(ordering: .acquiring) {
            let slot = next % Self.slots
            let (count, time) = about[slot]
            // Without a sure time it could pass for newer than it is, so it is dropped.
            let ago = time == 0 ? nil : AVAudioTime.seconds(forHostTime: mach_absolute_time()) - AVAudioTime.seconds(forHostTime: time)
            let now = ContinuousClock.now
            if count > 0, let ago, let captured = Microphone.captured(ago: ago, now: now) {
                // A render timestamp can be slightly in the future. Preserve it for alignment;
                // microphone times retain their conservative clamp for spoken approvals.
                let at = unit == nil ? now - .seconds(ago) : captured
                deliver(.sound)
                add(UnsafeBufferPointer(start: frames + slot * most, count: count), at)
            }
            next += 1
            taken.store(next, ordering: .releasing)
        }
    }

    /// Passed on every 64 ms, or sooner when some sound is missing in between, so each piece has its right time.
    private func add(_ samples: UnsafeBufferPointer<Float>, _ at: ContinuousClock.Instant) {
        let due = pendingAt + .seconds(Double(pending.count) / format.sampleRate)
        if !pending.isEmpty, at - due > .milliseconds(30) || due - at > .milliseconds(30) { flush() }
        if pending.isEmpty { pendingAt = at }
        pending += samples
        if unit == nil || Double(pending.count) >= format.sampleRate * 0.064 { flush() }
    }

    private func flush() {
        defer { pending.removeAll(keepingCapacity: true) }
        guard let buffer = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: AVAudioFrameCount(pending.count)),
              let channel = buffer.floatChannelData?[0] else { return }
        buffer.frameLength = AVAudioFrameCount(pending.count)
        channel.update(from: pending, count: pending.count)
        guard let output = convert(buffer, converter), let samples = output.floatChannelData else { return }
        deliver(.chunk(Array(UnsafeBufferPointer(start: samples[0], count: Int(output.frameLength))), pendingAt,
                       loudness: Self.loudness(pending)))
    }

    /// From 0 (a quiet room) to 1 (speaking up).
    private static func loudness(_ samples: [Float]) -> Float {
        let sum = samples.reduce(Float(0)) { $0 + $1 * $1 }
        let decibels = 10 * log10(max(sum / Float(max(samples.count, 1)), 1e-10))
        return min(max((decibels + 50) / 38, 0), 1)
    }
}
