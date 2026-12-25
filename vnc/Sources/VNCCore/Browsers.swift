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

    /// How long the app in front has to have been there before the address counts as opened in it, when the app that
    /// took the address is not a known browser. Nil: it is not a place an address opens in. A browser that just came
    /// to the front is it; one that was there before may still be about to give way to another.
    public static func settles(after front: String?, wasThere: Bool, isHandler: Bool) -> Double? {
        if isKnown(front), !wasThere { return 0.25 }
        return isKnown(front) || isHandler ? 1.5 : nil
    }
}
