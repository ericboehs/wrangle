import AVFoundation
import CoreAudio
import Synchronization
import VoiceCore

/// HAL setup can wait for permission. Never put it on the microphone or UI queue.
final class PlaybackTap: @unchecked Sendable {
    enum Event: Sendable {
        case audio([Float], ContinuousClock.Instant), changed, failed
    }
    typealias Report = @MainActor @Sendable (Event) -> Void
    private static let queue = DispatchQueue(label: "wrangle.voice.tap")
    private let closed = Atomic(false)
    private static let prompted = Atomic(false)
    private let question = Mutex<Pipe?>(nil)
    private var tap: AudioObjectID = 0, device: AudioObjectID = 0
    private var proc: AudioDeviceIOProcID?
    private var capture: Capture?
    private let beat = Microphone.Beat()
    private let report: Report

    init(_ report: @escaping Report) {
        self.report = report
        Self.queue.async { [self] in
            guard !closed.load(ordering: .acquiring) else { return }
            let route = Route()
            guard route.valid, #available(macOS 14.4, *) else { return end(.failed) }
            if route.headphones { return watch(route, since: .now) }
            guard askIfNeeded(), !closed.load(ordering: .acquiring) else { return end(.failed) }
            guard Route() == route else { return end(.changed) }
            guard prepare(), let proc, !closed.load(ordering: .acquiring), AudioDeviceStart(device, proc) == noErr,
                  !closed.load(ordering: .acquiring) else { return end(.failed) }
            watch(route, since: .now)
        }
    }

    func stop() {
        closed.store(true, ordering: .releasing)
        question.withLock { try? $0?.fileHandleForWriting.close() }
        Self.queue.async { [self] in tearDown() }
    }

    // The permission dialog blocks AudioDeviceStart *and* concurrent HAL destruction.
    // Isolate that first start in a disposable copy of this signed executable. Its
    // callback ignores the buffers; only exit status comes back. Closing the pipe
    // (including on parent exit) cancels even an unanswered question.
    private func askIfNeeded() -> Bool {
        if Self.prompted.load(ordering: .acquiring) { return true }
        let child = Process(), pipe = Pipe()
        child.executableURL = Bundle.main.executableURL
        child.arguments = [Self.promptArgument]
        child.standardInput = pipe
        question.withLock { $0 = pipe }
        defer { question.withLock { $0 = nil } }
        guard !closed.load(ordering: .acquiring) else { return false }
        guard (try? Seal.own()) != nil else { return false }
        do { try child.run() } catch { return false }
        child.waitUntilExit()
        guard child.terminationReason == .exit, child.terminationStatus == 0 else { return false }
        Self.prompted.store(true, ordering: .releasing)
        return true
    }

    private static let promptArgument = "--playback-permission"
    private init() { report = { _ in } }

    @MainActor static func handlePermissionRequest() {
        guard CommandLine.arguments.dropFirst().elementsEqual([promptArgument]) else { return }
        var parent = [UInt8](repeating: 0, count: 4096)
        guard proc_pidpath(getppid(), &parent, UInt32(parent.count)) > 0,
              let executable = Bundle.main.executableURL else { _exit(1) }
        let path = String(decoding: parent.prefix { $0 != 0 }, as: UTF8.self)
        guard URL(fileURLWithPath: path).resolvingSymlinksInPath() == executable.resolvingSymlinksInPath() else { _exit(1) }
        DispatchQueue.global().async {
            var byte: UInt8 = 0
            _ = read(STDIN_FILENO, &byte, 1)
            _exit(1)
        }
        let probe = PlaybackTap()
        let started = probe.prepare(questionOnly: true) && AudioDeviceStart(probe.device, probe.proc) == noErr
        probe.tearDown()
        _exit(started ? 0 : 1)
    }

    private func send(_ event: Event) {
        Task { @MainActor [weak self] in
            guard let self, !closed.load(ordering: .acquiring) else { return }
            report(event)
        }
    }

    private func end(_ event: Event) {
        tearDown()
        send(event)
    }

    private struct Route: Equatable {
        let id: AudioObjectID, rate: Double, headphones: Bool
        var valid: Bool { id != 0 && rate > 0 }

        init() {
            let output = Mic.read(AudioObjectID(kAudioObjectSystemObject), kAudioHardwarePropertyDefaultOutputDevice, UInt32(0)) ?? 0
            id = output
            rate = Mic.read(output, kAudioDevicePropertyNominalSampleRate, 0.0) ?? 0
            var address = Mic.address(kAudioDevicePropertyDataSource)
            address.mScope = kAudioDevicePropertyScopeOutput
            var source: UInt32 = 0, size: UInt32 = 4
            AudioObjectGetPropertyData(output, &address, 0, nil, &size, &source)
            address.mSelector = kAudioDevicePropertyStreams
            var stream: UInt32 = 0
            size = 4
            AudioObjectGetPropertyData(output, &address, 0, nil, &size, &stream)
            let terminal = Mic.read(stream, kAudioStreamPropertyTerminalType, UInt32(0))
            // Bluetooth is a transport, not a terminal type: speakers use it too.
            headphones = source == 0x6864706e /* hdpn */ || terminal == kAudioStreamTerminalTypeHeadphones
        }
    }

    private func watch(_ route: Route, since: ContinuousClock.Instant) {
        Self.queue.asyncAfter(deadline: .now() + .milliseconds(300)) { [weak self] in
            guard let self, !closed.load(ordering: .acquiring) else { return }
            let now = ContinuousClock.now
            if Route() != route || now - since > .seconds(2) { return end(.changed) }
            if !route.headphones, let last = beat.last, now - last > .seconds(2) { return end(.failed) }
            watch(route, since: now)
        }
    }

    @available(macOS 14.4, *)
    private func prepare(questionOnly: Bool = false) -> Bool {
        var pid = getpid(), process: AudioObjectID = 0, size: UInt32 = 4
        var address = Mic.address(kAudioHardwarePropertyTranslatePIDToProcessObject)
        guard AudioObjectGetPropertyData(AudioObjectID(kAudioObjectSystemObject), &address, 4, &pid, &size, &process) == noErr,
              process != 0, !closed.load(ordering: .acquiring) else { return false }
        var excluded = [process]
        if questionOnly {
            pid = getppid()
            if AudioObjectGetPropertyData(AudioObjectID(kAudioObjectSystemObject), &address, 4, &pid, &size, &process) == noErr,
               process != 0 { excluded.append(process) }
        }
        let description = CATapDescription(monoGlobalTapButExcludeProcesses: excluded)
        description.name = "Wrangle Voice"
        description.isPrivate = true
        description.muteBehavior = .unmuted
        guard AudioHardwareCreateProcessTap(description, &tap) == noErr, !closed.load(ordering: .acquiring),
              let stream = Mic.read(tap, kAudioTapPropertyFormat, AudioStreamBasicDescription()),
              stream.mFormatID == kAudioFormatLinearPCM, stream.mFormatFlags & kAudioFormatFlagIsFloat != 0,
              stream.mBitsPerChannel == 32, stream.mChannelsPerFrame == 1, stream.mSampleRate > 0,
              let format = AVAudioFormat(commonFormat: .pcmFormatFloat32, sampleRate: stream.mSampleRate,
                                         channels: 1, interleaved: false) else { return false }
        let aggregate: [String: Any] = [
            kAudioAggregateDeviceNameKey: "Wrangle Voice", kAudioAggregateDeviceUIDKey: UUID().uuidString,
            // Tap auto-start waits for a player. Run a tap-only clock even in silence.
            kAudioAggregateDeviceIsPrivateKey: true, kAudioAggregateDeviceSubDeviceListKey: [],
            kAudioAggregateDeviceTapListKey: [[kAudioSubTapUIDKey: description.uuid.uuidString,
                                               kAudioSubTapDriftCompensationKey: true]]
        ]
        guard AudioHardwareCreateAggregateDevice(aggregate as CFDictionary, &device) == noErr,
              !closed.load(ordering: .acquiring) else { return false }
        if questionOnly {
            return AudioDeviceCreateIOProcIDWithBlock(&proc, device, nil, { _, _, _, _, _ in }) == noErr
        }
        let room = Microphone.room(device: Mic.read(device, kAudioDevicePropertyBufferFrameSize, UInt32(0)), unit: nil)
        capture = try? Capture(format: format, most: room) { [weak self] event in
            guard let self, !closed.load(ordering: .acquiring), case let .chunk(samples, at, _) = event else { return }
            beat.beat()
            send(.audio(samples, at))
        }
        guard let capture, AudioDeviceCreateIOProcIDWithBlock(&proc, device, nil, { [self] _, input, time, _, _ in
            if !closed.load(ordering: .acquiring) { capture.receive(input, time: time.pointee) }
        }) == noErr, !closed.load(ordering: .acquiring) else { return false }
        // No first buffer yet is not a stall: permission may still be pending.
        return true
    }

    private func tearDown() {
        if let proc {
            AudioDeviceStop(device, proc)
            AudioDeviceDestroyIOProcID(device, proc)
        }
        proc = nil
        capture?.end()
        capture = nil
        if device != 0 { AudioHardwareDestroyAggregateDevice(device); device = 0 }
        if #available(macOS 14.4, *), tap != 0 { AudioHardwareDestroyProcessTap(tap); tap = 0 }
    }
}
