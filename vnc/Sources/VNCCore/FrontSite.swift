import Foundation

/// The host of a page, as `this-mac --front-site` prints it: only the host, lower case, and only for http(s).
public enum FrontSite {
    public static func host(of address: String) -> String {
        let trimmed = address.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, let url = URL(string: trimmed),
              let scheme = url.scheme?.lowercased(), scheme == "http" || scheme == "https",
              let host = url.host, !host.isEmpty else { return "" }
        return host.lowercased()
    }

    /// As Ruby's AgentSite.normalize: no "www." and no trailing dot.
    public static func normalize(_ host: String) -> String {
        var value = host.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        if value.hasPrefix("www.") { value.removeFirst(4) }
        while value.hasSuffix(".") { value.removeLast() }
        return value
    }

    public static func same(_ one: String, _ other: String) -> Bool {
        normalize(one) == normalize(other)
    }

    /// Why the press must not go ahead, or nil. Only a step that has sent nothing may say nothing was clicked.
    public static func refusal(required: String, host: String, sent: Bool) -> String? {
        guard !same(required, host) else { return nil }
        return sent ? "the page is not on \(required) any more"
            : "the page is not on \(required) any more; nothing was clicked"
    }
}

/// With --require-site: how often typing may read the page again.
public enum SiteCheck {
    public static let typingInterval: TimeInterval = 0.25

    /// Before the first character, before Return or Tab, else at most every interval.
    public static func typingDue(sent: Bool, character: String, sinceLast: TimeInterval) -> Bool {
        !sent || character == "\n" || character == "\t" || sinceLast >= typingInterval
    }
}
