import AppKit

@main
struct VoiceMain {
    @MainActor static func main() async {
        do {
            let args = Array(CommandLine.arguments.dropFirst())
            if args.first == "--transcribe" {
                guard args.count == 2 else { throw Problem("Expected --transcribe FILE") }
                print(try await Recognition().file(args[1]))
                return
            }
            _ = NSApplication.shared
            try App(args).run()
        } catch {
            FileHandle.standardError.write(Data("\(error.localizedDescription)\n".utf8))
            exit(1)
        }
    }
}
