import AppKit
import FluidAudio
import VoiceCore

@main
struct VoiceMain {
    // Not async: NSApp.run() inside an async main holds the main queue, and then no task on the main actor
    // ever runs, so the shortcut would be heard and nothing would follow it.
    @MainActor static func main() {
        PlaybackTap.handlePermissionRequest()
        SpeechModel.forgetVariables()
        do {
            var given = Array(CommandLine.arguments.dropFirst())
            #if !WRANGLE_VOICE_TEST
            if given.isEmpty {
                // Opened by macOS or from Finder. The copy that runs already is the one to use.
                if olderCopyStays() { exit(0) }
                given = try LastOptions.args(UserDefaults.standard.object(forKey: LastOptions.key))
            }
            #endif
            let args = try Hearing.shared.configure(given)
            if args.first == "--transcribe" {
                guard args.count == 2 else { throw Problem("Expected --transcribe FILE") }
                Task {
                    do {
                        print(try await transcribe(args[1]))
                        exit(0)
                    } catch {
                        fail(error)
                    }
                }
                dispatchMain()
            }
            _ = NSApplication.shared
            #if WRANGLE_VOICE_TEST
            let launch = try Launch(args, test: true)
            #else
            let launch = try Launch(args, test: false)
            #endif
            let app = try App(launch, Runner(Seal.own()))
            #if !WRANGLE_VOICE_TEST
            if let kept = LastOptions.toKeep(given) { UserDefaults.standard.set(kept, forKey: LastOptions.key) }
            #endif
            app.run()
        } catch let refusal as Refusal {
            // Before the dialog, which waits for a click. `open` shows nobody what the app prints.
            complain(refusal)
            let alert = NSAlert()
            alert.messageText = "Wrangle Voice did not start"
            alert.informativeText = refusal.localizedDescription
            NSApplication.shared.activate()
            alert.runModal()
            exit(1)
        } catch {
            fail(error)
        }
    }

    #if !WRANGLE_VOICE_TEST
    /// Whether a copy started before this one is still there after five seconds: “Quit & Reopen” may start the new one
    /// while the old one is quitting.
    @MainActor private static func olderCopyStays() -> Bool {
        guard let bundle = Bundle.main.bundleIdentifier else { return false }
        let mine = NSRunningApplication.current
        let deadline = Date().addingTimeInterval(5)
        while true {
            let older = NSRunningApplication.runningApplications(withBundleIdentifier: bundle).contains { other in
                guard other.processIdentifier != mine.processIdentifier, !other.isTerminated else { return false }
                guard let theirs = other.launchDate, let own = mine.launchDate else { return true }
                return theirs == own ? other.processIdentifier < mine.processIdentifier : theirs < own
            }
            if !older { return false }
            if Date() >= deadline { return true }
            // The list of running apps is only kept up to date while the run loop runs.
            RunLoop.current.run(until: Date().addingTimeInterval(0.2))
        }
    }
    #endif

    /// The chosen recognizer's words for a file, and on stderr how long it took.
    @MainActor private static func transcribe(_ path: String) async throws -> String {
        let clock = ContinuousClock()
        guard Hearing.shared.engine == .parakeet else {
            let start = clock.now
            let text = try await Recognition().file(path)
            FileHandle.standardError.write(Data("apple: \(clock.now - start)\n".utf8))
            return text
        }
        let names = Hearing.shared.vocabulary ? Parakeet.appNames() : nil
        var start = clock.now
        let parakeet = try await Parakeet.load(names: names) { progress in
            if case .downloading = progress.phase {
                FileHandle.standardError.write(Data("downloading Parakeet Ultra: \(Int(progress.fractionCompleted * 100))%\n".utf8))
            }
        }
        let loaded = clock.now - start
        let samples = try AudioConverter().resampleAudioFile(path: path)
        start = clock.now
        let text = try await parakeet.transcribe(samples, names: names)
        let took = clock.now - start
        FileHandle.standardError.write(Data("parakeet: load \(loaded), transcribe \(took)\(names == nil ? ", no vocabulary" : "")\n".utf8))
        return text
    }

    private static func complain(_ error: Error) {
        FileHandle.standardError.write(Data("\(error.localizedDescription)\n".utf8))
    }

    private static func fail(_ error: Error) -> Never {
        complain(error)
        exit(1)
    }
}
