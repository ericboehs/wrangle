import AppKit
import CoreAudio
import VoiceCore

/// Another process recording from a microphone (a call, a dictation app): found through CoreAudio's process
/// objects, only those with an input device (Microphone.Recorder), polled once a second while a session is on.
@MainActor
final class MicWatch {
    var changed: (_ other: String?) -> Void = { _ in }
    private var task: Task<Void, Never>?
    private var last: String?
    private var devices = Microphone.Devices()

    func start() {
        stop()
        task = Task { [weak self] in
            while !Task.isCancelled {
                guard var devices = self?.devices else { return }
                let other: String?
                (other, devices) = await Task.detached { [devices] in
                    var devices = devices
                    return (MicWatch.otherRecording(&devices), devices)
                }.value
                guard let self, !Task.isCancelled else { return }
                self.devices = devices
                if other != self.last {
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
        devices = Microphone.Devices()
    }

    /// The bundle id (or pid) of a process taking the microphone, other than this app and what it started, or nil.
    nonisolated static func otherRecording(_ devices: inout Microphone.Devices) -> String? {
        var address = AudioObjectPropertyAddress(mSelector: kAudioHardwarePropertyProcessObjectList,
                                                 mScope: kAudioObjectPropertyScopeGlobal,
                                                 mElement: kAudioObjectPropertyElementMain)
        var size: UInt32 = 0
        let system = AudioObjectID(kAudioObjectSystemObject)
        guard AudioObjectGetPropertyDataSize(system, &address, 0, nil, &size) == noErr, size > 0 else { return nil }
        var objects = [AudioObjectID](repeating: 0, count: Int(size) / MemoryLayout<AudioObjectID>.size)
        guard AudioObjectGetPropertyData(system, &address, 0, nil, &size, &objects) == noErr else { return nil }
        devices.keep(objects)
        for object in objects {
            var running: UInt32 = 0
            guard read(object, kAudioProcessPropertyIsRunningInput, &running), running != 0 else { continue }
            var pid: pid_t = -1
            guard read(object, kAudioProcessPropertyPID, &pid), pid > 0 else { continue }
            let name = bundleID(object).flatMap { $0.isEmpty ? nil : $0 } ?? "process \(pid)"
            let recorder = Microphone.Recorder(name: name, running: true, ours: InputWatch.ours(pid),
                                               devices: devices.count(object, inputDevices(object)))
            if recorder.takesTheMicrophone { return name }
        }
        return nil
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

    nonisolated private static func bundleID(_ object: AudioObjectID) -> String? {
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

    nonisolated private static func read<T: BitwiseCopyable>(_ object: AudioObjectID, _ selector: AudioObjectPropertySelector,
                                            _ value: inout T) -> Bool {
        var address = AudioObjectPropertyAddress(mSelector: selector, mScope: kAudioObjectPropertyScopeGlobal,
                                                 mElement: kAudioObjectPropertyElementMain)
        var size = UInt32(MemoryLayout<T>.size)
        return AudioObjectGetPropertyData(object, &address, 0, nil, &size, &value) == noErr
    }
}

/// The user's own mouse or keyboard. Only that something happened is used: never which key, what was typed or
/// where the pointer went, and nothing is kept or logged. Input this app's own tools sent (their process is this
/// one or one of its descendants, or has already exited) is not the user's.
@MainActor
final class InputWatch {
    var used: () -> Void = {}
    private var monitor: Any?

    func start() {
        guard monitor == nil else { return }
        let kinds: NSEvent.EventTypeMask = [.mouseMoved, .leftMouseDown, .rightMouseDown, .otherMouseDown,
                                            .leftMouseDragged, .rightMouseDragged, .otherMouseDragged, .scrollWheel, .keyDown]
        monitor = NSEvent.addGlobalMonitorForEvents(matching: kinds) { [weak self] event in
            let source = event.cgEvent?.getIntegerValueField(.eventSourceUnixProcessID) ?? 0
            MainActor.assumeIsolated {
                guard let self, !InputWatch.ours(pid_t(truncatingIfNeeded: source)) else { return }
                self.used()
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
