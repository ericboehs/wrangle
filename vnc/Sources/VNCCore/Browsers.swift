import Foundation

/// The apps an opened address ends up in. The default "browser" may only hand addresses on to one of these.
public enum Browsers {
    /// The same list as AgentGuard::BROWSERS in Ruby (keep them together).
    static let known: Set<String> = [
        "com.apple.safari", "com.apple.safaritechnologypreview", "com.google.chrome", "org.chromium.chromium",
        "org.mozilla.firefox", "com.microsoft.edgemac", "com.brave.browser", "company.thebrowser.browser",
        "company.thebrowser.dia", "com.vivaldi.vivaldi", "com.operasoftware.opera", "com.kagi.kagimacos",
        "app.zen-browser.zen",
    ]

    public static func isKnown(_ bundle: String?) -> Bool { known.contains((bundle ?? "").lowercased()) }

    /// Routing is deliberately broader than the permission to open a URL (AgentSite in Ruby).
    public static func canReadSite(_ bundle: String?) -> Bool {
        guard let id = bundle?.lowercased() else { return false }
        func matches(_ family: String) -> Bool { id == family || id.hasPrefix(family + ".") }
        return known.contains(where: matches) || ["com.duckduckgo.macos.browser", "org.mozilla.nightly",
            "org.mozilla.firefoxdeveloperedition", "org.waterfox.waterfox", "io.gitlab.librewolf-community.librewolf",
            "net.imput.helium", "com.pushplaylabs.sidekick", "com.operasoftware.operagx",
            "com.operasoftware.operadeveloper", "com.operasoftware.operanext", "com.vivaldi.vivaldisnapshot",
        ].contains(where: matches)
    }

    /// How long the app in front has to have been there before the address counts as opened in it, when the app that
    /// took the address is not a known browser. Nil: it is not a place an address opens in. A browser that just came
    /// to the front is it, and so is one whose front window changed; one where nothing changed may still be about to
    /// give way to another.
    public static func settles(after front: String?, wasThere: Bool, changed: Bool, isHandler: Bool) -> Double? {
        if isKnown(front) { return !wasThere ? 0.25 : changed ? 0.5 : 3 }
        return isHandler ? 1.5 : nil
    }

    /// Whether a front window (its number, title and address) that changed did so for this address: a page may change its
    /// own title. A browser that does not tell the address is taken at its new window or title.
    public static func opened(_ url: URL, was: [String], now: [String]) -> Bool {
        guard was != now, let shown = now.last, let host = url.host else { return false }
        guard !shown.isEmpty else { return was.last?.isEmpty == true || was.first != now.first }
        // The same address in the same window with another title is the page's own doing.
        guard was.last != shown || was.first != now.first else { return false }
        func site(_ host: String) -> String { host.lowercased().hasPrefix("www.") ? String(host.lowercased().dropFirst(4)) : host.lowercased() }
        return URL(string: shown)?.host.map { site($0) == site(host) } ?? false
    }

    /// Whether the address is known to have opened there, so that further steps may follow.
    public static func isSure(_ front: String?, wasThere: Bool, changed: Bool) -> Bool {
        isKnown(front) && (!wasThere || changed)
    }

    /// What the report ends with when it is not. `AgentTool` in Ruby looks for it (keep them together).
    public static let unsure = "ok, but it may still open in another app"
}
