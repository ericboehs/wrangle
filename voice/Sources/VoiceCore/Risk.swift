import Foundation

/// Which steps of a plain voice command ask first: only what sends, deletes, buys or posts.
public enum Risk {
    /// Click labels. The agent guard's WORDS (lib/wrangle/agent_guard.rb; test/voice_command_test.rb checks that
    /// none is missing here), and signing out, which plain commands have always asked about.
    static let words = ["delete", "remove", "erase", "empty", "trash", "discard", "reset", #"don['’]t\s+save"#, "send",
                        "submit", "post", "reply", "publish", "repost", "retweet", "buy", "pay", "purchase", "order",
                        #"check\s*out"#, "subscribe", "unsubscribe", "transfer", "install", "uninstall", "allow",
                        "trust", "authorize", #"shut\s+down"#, "restart", #"force\s+quit"#, "merge", "deploy",
                        #"sign\s+out"#, #"log\s*out"#]
    private static let label = #"(?i)\b(?:"# + words.joined(separator: "|") + #")\b"#

    /// Apps where Return sends, by the words of their names: "Microsoft Teams" and "teams" alike.
    static let chats: Set<String> = ["messages", "imessage", "slack", "teams", "mail", "outlook", "discord", "whatsapp",
                                     "signal", "telegram", "claude", "chatgpt"]
    static let chatBundles: Set<String> = [
        "com.apple.mobilesms", "com.tinyspeck.slackmacgap", "com.microsoft.teams", "com.microsoft.teams2",
        "com.apple.mail", "com.microsoft.outlook", "com.hnc.discord", "net.whatsapp.whatsapp",
        "org.whispersystems.signal-desktop", "ru.keepcoder.telegram", "org.telegram.desktop",
        "com.anthropic.claudefordesktop", "com.openai.chat", "com.openai.codex",
    ]
    /// Command-Return sends in most apps that take it at all, but not in these.
    static let writers: Set<String> = ["textedit", "notes", "com.apple.textedit", "com.apple.notes"]

    /// Apps that run what is pasted into them.
    static let terminals: Set<String> = ["terminal", "iterm", "iterm2", "ghostty", "kitty", "alacritty", "wezterm",
                                         "warp", "hyper", "tabby", "rex"]
    static let terminalBundles: Set<String> = [
        "com.apple.terminal", "com.googlecode.iterm2", "com.mitchellh.ghostty", "net.kovidgoyal.kitty",
        "org.alacritty", "com.github.wez.wezterm", "dev.warp.warp-stable", "co.zeit.hyper", "org.tabby",
    ]

    /// The marks password managers put on what they copy (VNCCore's ClipboardKey has the same).
    static let secretTypes: Set<String> = ["org.nspasteboard.concealedtype", "com.agilebits.onepassword"]

    public static func secret(_ types: [String]) -> Bool { types.contains { secretTypes.contains($0.lowercased()) } }

    /// An app as a plan knows it: the front one with its bundle id, or one the plan opens, by the name said.
    struct App {
        let name: String
        var bundle = ""

        private var words: [String] {
            name.lowercased().split { !$0.isLetter && !$0.isNumber }.map(String.init)
        }
        var chat: Bool {
            chatBundles.contains(bundle.lowercased()) || words.contains(where: chats.contains)
                || chats.contains(words.joined())
        }
        var terminal: Bool {
            terminalBundles.contains(bundle.lowercased()) || words.contains(where: terminals.contains)
        }
        var mail: Bool { bundle.lowercased() == "com.apple.mail" || name.lowercased() == "mail" }
        var writer: Bool { writers.contains(bundle.isEmpty ? words.joined(separator: " ") : bundle.lowercased()) }
    }

    static func click(_ says: String) -> Bool { says.range(of: label, options: .regularExpression) != nil }

    static func key(_ combo: String, in app: App) -> Bool {
        let parts = combo.lowercased().split(separator: "+").map(String.init)
        guard let key = parts.last else { return false }
        let held = Set(parts.dropLast())
        if held.contains("super"), ["delete", "backspace"].contains(key) { return true }
        // Shift-Command-D sends the message in Mail.
        if app.mail, key == "d", held.isSuperset(of: ["super", "shift"]) { return true }
        guard key == "return" else { return false }
        if held.contains("super"), !app.writer { return true }
        // Shift or Option with Return only starts a new line.
        return app.chat && (held.isEmpty || !held.isSubset(of: ["shift", "alt"]))
    }

    /// The Mac tool also types the two characters backslash-n as Return.
    static func typing(_ text: String, in app: App) -> Bool {
        app.chat && (text.contains(where: \.isNewline) || text.contains("\\n"))
    }
}
