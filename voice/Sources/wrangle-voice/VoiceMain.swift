import AppKit

@main
struct VoiceMain {
    // Not async: NSApp.run() inside an async main holds the main queue, and then no task on the main actor
    // ever runs, so the shortcut would be heard and nothing would follow it.
    @MainActor static func main() {
        do {
            let args = Array(CommandLine.arguments.dropFirst())
            if args.first == "--transcribe" {
                guard args.count == 2 else { throw Problem("Expected --transcribe FILE") }
                Task {
                    do {
                        print(try await Recognition().file(args[1]))
                        exit(0)
                    } catch {
                        fail(error)
                    }
                }
                dispatchMain()
            }
            _ = NSApplication.shared
            try App(args).run()
        } catch {
            fail(error)
        }
    }

    private static func fail(_ error: Error) -> Never {
        FileHandle.standardError.write(Data("\(error.localizedDescription)\n".utf8))
        exit(1)
    }
}
