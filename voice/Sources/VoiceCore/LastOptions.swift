/// How to listen and answer, as `wrangle voice` last said, for a start without options: macOS starts the app like that
/// after “Quit & Reopen”, and so does Finder. Any program can write what is remembered, as it can start the app with
/// options of its own, so nothing is taken here that Launch does not take from anyone, and never words to act on or a
/// folder to write to.
public enum LastOptions {
    public static let key = "LastOptions"
    static let plain = ["--key", "ctrl+option+space"]
    private static let alone: Set<String> = ["--no-vocabulary", "--no-speak", "--no-echo-filter", "--agent-direct", "--no-think-ahead", "--no-early-open", "--mouse", "--careful-clicks"]
    private static let valued: Set<String> = ["--speech", "--key", "--agent"]

    /// What to remember of a start that was accepted; nil for one that was only to try something.
    public static func toKeep(_ args: [String]) -> [String]? {
        var kept: [String] = []
        var rest = args[...]
        while let flag = rest.popFirst() {
            if alone.contains(flag) {
                kept.append(flag)
            } else if valued.contains(flag), let value = rest.popFirst() {
                kept += [flag, value]
            } else if flag == "--keep", rest.popFirst() != nil {
                continue
            } else {
                return nil
            }
        }
        return kept.isEmpty ? nil : kept
    }

    /// The options for a start without any. `stored`: what the app's preferences hold.
    public static func args(_ stored: Any?) throws -> [String] {
        guard let stored else { return plain }
        do {
            guard let args = stored as? [String], toKeep(args) == args else { throw Refusal("They are not options it keeps.") }
            // The app reads these first, and Launch takes them nowhere else.
            if args.first == "--speech" || args.first == "--no-vocabulary", let at = args.firstIndex(of: "--speech"),
               !["parakeet", "apple"].contains(args.dropFirst(at + 1).first ?? "") {
                throw Refusal("--speech is parakeet or apple.")
            }
            _ = try Launch(args.withoutHearing, test: false)
            return args
        } catch {
            throw Refusal("The options Wrangle Voice last started with cannot be used: \(error.localizedDescription) "
                + "Start it with `wrangle voice`.")
        }
    }
}

private extension [String] {
    /// Without the options about hearing, which come first and are not Launch's.
    var withoutHearing: [String] {
        var rest = self[...]
        while let flag = rest.first, ["--speech", "--no-vocabulary"].contains(flag) {
            rest = rest.dropFirst(flag == "--speech" ? 2 : 1)
        }
        return Array(rest)
    }
}
