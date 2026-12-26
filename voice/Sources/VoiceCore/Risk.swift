import Foundation

/// Which steps of a plain voice command ask first: only what sends, deletes, buys or posts.
public enum Risk {
    /// Click labels. The agent guard's WORDS (lib/wrangle/agent_guard.rb; test/voice_command_test.rb checks that
    /// none is missing here), and signing out, which plain commands have always asked about.
    static let words = ["move[[:space:]]+to[[:space:]]+bin", "empty[[:space:]]+bin", "force[[:space:]-]+push",
                        "revoke", "terminate", "donate", "wipe", "roll[[:space:]]+back", "clear[[:space:]]+(?:history|data)",
                        "block[[:space:]]+(?:user|sender|contact|caller|this|and[[:space:]]+report)",
                        "(?:book|reserve)[[:space:]]+now", "place[[:space:]]+bid", "start[[:space:]]+(?:free[[:space:]]+)?trial",
                        "make[[:space:]]+(?:public|private)", "transfer[[:space:]]+ownership",
                        "delete", "remove", "erase", "empty", "trash", "discard", "reset", #"don['’]t\s+save"#, "send",
                        "submit", "post", "reply", "publish", "repost", "retweet", "buy", "pay", "purchase", "order",
                        #"check\s*out"#, "subscribe", "unsubscribe", "transfer", "install", "uninstall", "allow",
                        "trust", "authorize", #"shut\s+down"#, "restart", #"force\s+quit"#, "merge", "deploy",
                        "(?:cancel|end|close|deactivate)[[:space:]]+(?:[^[:space:]]+[[:space:]]+){0,4}(?:subscription|membership|account|trial|booking|reservation|appointment)s?",
                        "cancel[[:space:]]+(?:[^[:space:]]+[[:space:]]+){0,4}plan",
                        #"sign\s+out"#, #"log\s*out"#]
    private static let label = #"(?i)\b(?:"# + words.joined(separator: "|") + #")\b"#

    /// The Claude and ChatGPT apps can run code on this Mac, so there an approval asks too, and so does a key that may
    /// press one. The apps and words of lib/wrangle/agent_ai_apps.rb; test/voice_command_test.rb compares them.
    static let approvals = ["approve", "accept", "agree", "allow", "always", "run", "execute", "proceed", "confirm",
                            "continue", "connect", "enable", "yes", "ok", "okay", "retry", "regenerate",
                            #"try\s+again"#]
    private static let approval = #"(?i)\b(?:"# + approvals.joined(separator: "|") + #")\b"#
    static let ais: Set<String> = ["claude", "chatgpt", "codex"]
    static let aiBundles: Set<String> = ["com.anthropic.claudefordesktop", "com.openai.chat", "com.openai.codex",
                                         "com.t3tools.t3code", "sh.paseo.desktop"]

    /// Apps where Return sends, by the words of their names: "Microsoft Teams" and "teams" alike.
    static let chats: Set<String> = ["messages", "imessage", "slack", "teams", "mail", "outlook", "discord", "whatsapp",
                                     "signal", "telegram"]
    static let chatBundles: Set<String> = [
        "com.apple.mobilesms", "com.tinyspeck.slackmacgap", "com.microsoft.teams", "com.microsoft.teams2",
        "com.apple.mail", "com.microsoft.outlook", "com.hnc.discord", "net.whatsapp.whatsapp",
        "org.whispersystems.signal-desktop", "ru.keepcoder.telegram", "org.telegram.desktop",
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
            ai || chatBundles.contains(bundle.lowercased()) || words.contains(where: chats.contains)
                || chats.contains(words.joined())
        }
        /// However the name is spaced: speech gives "Chat GPT" as often as "ChatGPT".
        var ai: Bool {
            let joined = words.joined()
            return aiBundles.contains(bundle.lowercased()) || ais.contains(where: joined.contains)
        }
        var terminal: Bool {
            terminalBundles.contains(bundle.lowercased()) || words.contains(where: terminals.contains)
        }
        var mail: Bool { bundle.lowercased() == "com.apple.mail" || name.lowercased() == "mail" }
        var writer: Bool { writers.contains(bundle.isEmpty ? words.joined(separator: " ") : bundle.lowercased()) }
    }

    static func click(_ says: String, in app: App) -> Bool {
        says.range(of: label, options: .regularExpression) != nil
            || (app.ai && says.range(of: approval, options: .regularExpression) != nil)
    }

    /// A word that asks anywhere, or approves something in the apps above.
    /// The last ones a click does not ask about when they are said, but nothing is to be heard as them either.
    static func mentions(_ name: String) -> Bool {
        [label, approval, #"(?i)\b(?:quit|clear|archive|disable|cut|paste)\b"#].contains { name.range(of: $0, options: .regularExpression) != nil }
    }

    static func key(_ combo: String, in app: App) -> Bool {
        let parts = combo.lowercased().split(separator: "+").map(String.init)
        guard let key = parts.last else { return false }
        let held = Set(parts.dropLast())
        if held.contains("super"), ["delete", "backspace"].contains(key) { return true }
        // Shift-Command-D sends the message in Mail.
        if app.mail, key == "d", held.isSuperset(of: ["super", "shift"]) { return true }
        // Space presses the button that has the keyboard, and a bare letter or digit may pick an answer.
        if app.ai, key == "space" || (key.count == 1 && held.isDisjoint(with: ["super", "ctrl"])) { return true }
        guard key == "return" else { return false }
        if held.contains("super"), !app.writer { return true }
        // Shift or Option with Return only starts a new line.
        return app.chat && (held.isEmpty || !held.isSubset(of: ["shift", "alt"]))
    }

    /// The Mac tool also types the two characters backslash-n as Return.
    static func typing(_ text: String, in app: App) -> Bool {
        // One character alone is that same key.
        if app.ai, text.trimmingCharacters(in: .whitespacesAndNewlines).count <= 1 { return true }
        return app.chat && (text.contains(where: \.isNewline) || text.contains("\\n"))
    }
}
