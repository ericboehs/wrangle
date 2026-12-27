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
    private let closed = Atomic(false), opening = Atomic(true)
    private var tap: AudioObjectID = 0, device: AudioObjectID = 0
    private var proc: AudioDeviceIOProcID?
    private var capture: Capture?
    private let beat = Microphone.Beat()
    private let report: Report

    init(_ report: @escaping Report) {
        self.report = report
        // HAL may block waiting for permission. Never block the mic, and don't keep
        // queuing new attempts if the system never returns from an opening.
        DispatchQueue.main.asyncAfter(deadline: .now() + .seconds(30)) { [weak self] in
            guard let self, opening.load(ordering: .acquiring), !closed.load(ordering: .acquiring) else { return }
            report(.failed)
        }
        Self.queue.async { [self] in
            guard !closed.load(ordering: .acquiring) else { return }
            let route = Route()
            guard route.valid, #available(macOS 14.4, *) else { return end(.failed) }
            if !route.headphones, !start() { return end(.failed) }
            opening.store(false, ordering: .releasing)
            watch(route, since: .now)
        }
    }

    func stop() {
        closed.store(true, ordering: .releasing)
        Self.queue.async { [self] in tearDown() }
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
            let transport = Mic.read(output, kAudioDevicePropertyTransportType, UInt32(0))
            headphones = source == 0x6864706e /* hdpn */ || terminal == kAudioStreamTerminalTypeHeadphones
                || transport == kAudioDeviceTransportTypeBluetooth || transport == kAudioDeviceTransportTypeBluetoothLE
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
    private func start() -> Bool {
        var pid = getpid(), process: AudioObjectID = 0, size: UInt32 = 4
        var address = Mic.address(kAudioHardwarePropertyTranslatePIDToProcessObject)
        guard AudioObjectGetPropertyData(AudioObjectID(kAudioObjectSystemObject), &address, 4, &pid, &size, &process) == noErr,
              process != 0, !closed.load(ordering: .acquiring) else { return false }
        let description = CATapDescription(monoGlobalTapButExcludeProcesses: [process])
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
            kAudioAggregateDeviceIsPrivateKey: true, kAudioAggregateDeviceTapAutoStartKey: true,
            kAudioAggregateDeviceTapListKey: [[kAudioSubTapUIDKey: description.uuid.uuidString,
                                               kAudioSubTapDriftCompensationKey: true]]
        ]
        guard AudioHardwareCreateAggregateDevice(aggregate as CFDictionary, &device) == noErr,
              !closed.load(ordering: .acquiring) else { return false }
        let room = Microphone.room(device: Mic.read(device, kAudioDevicePropertyBufferFrameSize, UInt32(0)), unit: nil)
        capture = try? Capture(format: format, most: room) { [weak self] event in
            guard let self, !closed.load(ordering: .acquiring), case let .chunk(samples, at, _) = event else { return }
            beat.beat()
            send(.audio(samples, at))
        }
        guard let capture, AudioDeviceCreateIOProcIDWithBlock(&proc, device, nil, { [self] _, input, time, _, _ in
            if !closed.load(ordering: .acquiring) { capture.receive(input, time: time.pointee) }
        }) == noErr, !closed.load(ordering: .acquiring) else { return false }
        beat.beat()
        return AudioDeviceStart(device, proc) == noErr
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
