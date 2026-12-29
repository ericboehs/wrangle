import AppKit
import CoreAudio
import Synchronization
import VoiceCore

/// Diagnostic identity only. Never used for the panel or spoken feedback.
struct AudioSource: Equatable, Sendable, CustomStringConvertible {
    let bundle: String?
    let pid: pid_t
    var description: String { "\(bundle ?? "?") pid \(pid)" }
}

/// Another process recording from a microphone (a call, a dictation app): found through CoreAudio's process
/// objects, only those with an input device (Microphone.Recorder), polled once a second while a session is on.
@MainActor
final class MicWatch {
    enum Recording: Equatable, Sendable {
        case unknown, idle, busy(String)
        var other: String? { if case let .busy(name) = self { name } else { nil } }
    }
    var changed: (Recording) -> Void = { _ in }
    private var task: Task<Void, Never>?
    private var last: Recording?
    private(set) var source: AudioSource?
    private var devices = Microphone.Devices()

    func start() {
        stop()
        task = Task { [weak self] in
            while !Task.isCancelled {
                guard var devices = self?.devices else { return }
                let other: Recording
                let source: AudioSource?
                (other, devices, source) = await Task.detached { [devices] in
                    var devices = devices, source: AudioSource?
                    let recording = MicWatch.otherRecording(&devices) { source = $0 }
                    return (recording, devices, source)
                }.value
                guard let self, !Task.isCancelled else { return }
                self.devices = devices
                if other != self.last || source != self.source {
                    self.source = source
                    self.last = other
                    self.changed(other)
                }
                try? await Task.sleep(for: .seconds(1))
            }
        }
    }

    func stop() {
        task?.cancel()
        task = nil
        last = nil
        source = nil
        devices = Microphone.Devices()
    }

    /// A missing process list cannot establish that opening the playback tap is safe.
    nonisolated static func otherRecording(_ devices: inout Microphone.Devices, objects: [AudioObjectID]? = processes(),
                                             found: (AudioSource) -> Void = { _ in }) -> Recording {
        guard let objects, !objects.isEmpty else { return .unknown }
        devices.keep(objects)
        for object in objects {
            var running: UInt32 = 0
            guard read(object, kAudioProcessPropertyIsRunningInput, &running), running != 0 else { continue }
            var pid: pid_t = -1
            guard read(object, kAudioProcessPropertyPID, &pid), pid > 0 else { continue }
            let bundle = bundleID(object).flatMap { $0.isEmpty ? nil : $0 }
            let name = bundle ?? "process \(pid)"
            let recorder = Microphone.Recorder(name: name, running: true, ours: InputWatch.ours(pid),
                                               devices: devices.count(object, inputDevices(object)))
            if recorder.takesTheMicrophone {
                found(AudioSource(bundle: bundle, pid: pid))
                let app = NSRunningApplication(processIdentifier: pid)?.localizedName
                return .busy(name == Sound.callBundle ? "a call" : Sound.displayName(app))
            }
        }
        return .idle
    }

    /// Every process CoreAudio knows; nil when it does not say.
    nonisolated fileprivate static func processes() -> [AudioObjectID]? {
        var address = AudioObjectPropertyAddress(mSelector: kAudioHardwarePropertyProcessObjectList,
                                                 mScope: kAudioObjectPropertyScopeGlobal,
                                                 mElement: kAudioObjectPropertyElementMain)
        var size: UInt32 = 0
        let system = AudioObjectID(kAudioObjectSystemObject)
        guard AudioObjectGetPropertyDataSize(system, &address, 0, nil, &size) == noErr, size > 0 else { return nil }
        var objects = [AudioObjectID](repeating: 0, count: Int(size) / MemoryLayout<AudioObjectID>.size)
        guard AudioObjectGetPropertyData(system, &address, 0, nil, &size, &objects) == noErr else { return nil }
        return Array(objects.prefix(Int(size) / MemoryLayout<AudioObjectID>.size))
    }

    /// How many input devices the process uses; nil when CoreAudio does not say.
    nonisolated private static func inputDevices(_ object: AudioObjectID) -> Int? {
        var address = AudioObjectPropertyAddress(mSelector: kAudioProcessPropertyDevices,
                                                 mScope: kAudioObjectPropertyScopeInput,
                                                 mElement: kAudioObjectPropertyElementMain)
        var size: UInt32 = 0
        guard AudioObjectGetPropertyDataSize(object, &address, 0, nil, &size) == noErr else { return nil }
        return Int(size) / MemoryLayout<AudioObjectID>.size
    }

    nonisolated fileprivate static func bundleID(_ object: AudioObjectID) -> String? {
        var address = AudioObjectPropertyAddress(mSelector: kAudioProcessPropertyBundleID,
                                                 mScope: kAudioObjectPropertyScopeGlobal,
                                                 mElement: kAudioObjectPropertyElementMain)
        var size = UInt32(MemoryLayout<Unmanaged<CFString>?>.size)
        var value: Unmanaged<CFString>?
        let status = withUnsafeMutablePointer(to: &value) {
            AudioObjectGetPropertyData(object, &address, 0, nil, &size, $0)
        }
        guard status == noErr else { return nil }
        return value?.takeRetainedValue() as String?
    }

    nonisolated fileprivate static func read<T: BitwiseCopyable>(_ object: AudioObjectID, _ selector: AudioObjectPropertySelector,
                                            _ value: inout T) -> Bool {
        var address = AudioObjectPropertyAddress(mSelector: selector, mScope: kAudioObjectPropertyScopeGlobal,
                                                 mElement: kAudioObjectPropertyElementMain)
        var size = UInt32(MemoryLayout<T>.size)
        return AudioObjectGetPropertyData(object, &address, 0, nil, &size, &value) == noErr
    }
}

/// Whether the Mac plays sound while a question is up: every other process CoreAudio lists with its output running.
/// This app's own voice is known without asking (AgentDesk.spoke), and its open microphone, on a device that also has
/// an output, could look like sound. An app that holds an output open in silence counts too, as CoreAudio cannot tell the
/// two apart; so does one that plays only into a virtual device, as that may pass it on to a speaker.
@MainActor
final class SoundWatch {
    /// What plays is no longer the same.
    var changed: () -> Void = {}
    private var watch: Watch?

    /// One question's watch, on a thread of its own: reading every process takes about a tenth of a second.
    private final class Watch: Sendable {
        let log = Mutex(SoundLog())
        let ended = Mutex(false)
        let call = Mutex<AudioSource?>(nil)
        let firstPlaying = Mutex<AudioSource?>(nil)
        let activity: PlaybackActivity
        let since: ContinuousClock.Instant

        init(_ activity: PlaybackActivity, since: ContinuousClock.Instant) {
            self.activity = activity
            self.since = since
        }
    }

    func start(_ activity: PlaybackActivity, since: ContinuousClock.Instant) {
        guard watch?.since != since else { return }
        stop()
        activity.beginQuestion(since)
        let watch = Watch(activity, since: since)
        self.watch = watch
        let thread = Thread { [weak self] in
            var last: String?
            while !watch.ended.withLock({ $0 }) {
                let began = ContinuousClock.now
                let playing = SoundWatch.playing(watch)
                watch.log.withLock { $0.note(playing, began: began, ended: .now) }
                let name: String? = if case let .playing(name) = playing { name } else { nil }
                if name != last {
                    last = name
                    Task { @MainActor in
                        guard let self, self.watch === watch else { return }
                        self.changed()
                    }
                }
                Thread.sleep(forTimeInterval: 0.02)
            }
        }
        thread.qualityOfService = .userInitiated
        thread.start()
    }

    func stop() {
        watch?.ended.withLock { $0 = true }
        watch?.activity.beginQuestion(nil)
        watch = nil
    }

    func during(_ from: ContinuousClock.Instant, _ to: ContinuousClock.Instant) -> Sound {
        guard let watch else { return .unknown }
        let sound = watch.log.withLock { $0.during(from, to) }
        // A tap callback may have arrived since the last poll.
        guard sound == .quiet, watch.call.withLock({ $0 != nil }) else { return sound }
        guard let heard = watch.activity.heard(since: from, through: to) else { return .unknown }
        return heard ? .playing("a call") : .quiet
    }

    func diagnostics(through end: ContinuousClock.Instant) -> String {
        guard let watch else { return "" }
        let source = watch.firstPlaying.withLock { $0 }
        var detail = source.map { ", source: \($0)" } ?? ""
        if let call = watch.call.withLock({ $0 }) {
            let tap = watch.activity.evidence(since: watch.since, through: end)
            if call != source { detail += ", call: \(call)" }
            detail += ", peak: \(tap.peak.map { String($0) } ?? "unknown"), covered: \(tap.covered)"
        }
        return detail
    }

    /// The latest look.
    var now: Sound { watch?.log.withLock { $0.last } ?? .unknown }

    nonisolated private static func playing(_ watch: Watch) -> Sound {
        guard let objects = MicWatch.processes() else { return .unknown }
        var sure = true
        for object in objects {
            var running: UInt32 = 0
            guard MicWatch.read(object, kAudioProcessPropertyIsRunningOutput, &running) else { sure = false; continue }
            guard running != 0 else { continue }
            var pid: pid_t = -1
            _ = MicWatch.read(object, kAudioProcessPropertyPID, &pid)
            if pid == getpid() { continue }
            let bundle = MicWatch.bundleID(object)
            if Sound.passesOn(bundle) { continue }
            let source = AudioSource(bundle: bundle, pid: pid)
            if let bundle, bundle == Sound.callBundle {
                var buffer = [UInt8](repeating: 0, count: 4096)
                let path = pid > 0 && proc_pidpath(pid, &buffer, UInt32(buffer.count)) > 0
                    ? String(decoding: buffer.prefix { $0 != 0 }, as: UTF8.self) : nil
                var input: UInt32 = 0
                let recording = MicWatch.read(object, kAudioProcessPropertyIsRunningInput, &input) ? input != 0 : nil
                // Include hidden and minimized calls, but not the always-on message store or XPC services.
                // High-performance Screen Sharing may also use this relay, but counting every open
                // Screen Sharing window as a call would block quiet sessions too.
                let apps = NSWorkspace.shared.runningApplications
                let client = apps.isEmpty ? nil : apps.contains { Sound.callClient($0.bundleIdentifier) }
                watch.call.withLock { $0 = source }
                let call = Sound.call(bundle, path: path, input: recording, client: client,
                                      heard: watch.activity.poll(since: watch.since))
                if case .playing = call {
                    watch.firstPlaying.withLock { $0 = $0 ?? source }
                    return call
                }
                if call == .unknown { sure = false }
                continue
            }
            watch.firstPlaying.withLock { $0 = $0 ?? source }
            return .playing(Sound.displayName(NSRunningApplication(processIdentifier: pid)?.localizedName))
        }
        return sure ? .quiet : .unknown
    }
}

/// The user's own mouse or keyboard. Only that something happened is used: never which key, what was typed or
/// where the pointer went, and nothing is kept or logged. Input this app's own tools sent (their process is this
/// one or one of its descendants, or has already exited) is not the user's.
@MainActor
final class InputWatch {
    /// `moved`: only the pointer.
    var used: (_ moved: Bool) -> Void = { _ in }
    private var monitor: Any?

    func start() {
        guard monitor == nil else { return }
        let kinds: NSEvent.EventTypeMask = [.mouseMoved, .leftMouseDown, .rightMouseDown, .otherMouseDown,
                                            .leftMouseDragged, .rightMouseDragged, .otherMouseDragged, .scrollWheel, .keyDown]
        monitor = NSEvent.addGlobalMonitorForEvents(matching: kinds) { [weak self] event in
            let source = event.cgEvent?.getIntegerValueField(.eventSourceUnixProcessID) ?? 0, moved = event.type == .mouseMoved
            MainActor.assumeIsolated {
                guard let self, !InputWatch.ours(pid_t(truncatingIfNeeded: source)) else { return }
                self.used(moved)
            }
        }
    }

    func stop() {
        if let monitor { NSEvent.removeMonitor(monitor) }
        monitor = nil
    }

    /// Sent by this app or a process it started. Hardware input carries no process (0).
    nonisolated static func ours(_ pid: pid_t) -> Bool {
        guard pid > 0 else { return false }
        let mine = getpid()
        var current = pid
        for _ in 0..<12 {
            if current == mine { return true }
            guard let parent = parent(of: current) else { return current == pid }
            if parent <= 1 { return false }
            current = parent
        }
        return false
    }

    /// nil when the process is gone: a tool that posted its input and exited before the event was read.
    nonisolated private static func parent(of pid: pid_t) -> pid_t? {
        var info = kinfo_proc()
        var size = MemoryLayout<kinfo_proc>.size
        var name: [Int32] = [CTL_KERN, KERN_PROC, KERN_PROC_PID, pid]
        guard sysctl(&name, 4, &info, &size, nil, 0) == 0, size > 0 else { return nil }
        return info.kp_eproc.e_ppid
    }
}
