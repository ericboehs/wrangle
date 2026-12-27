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
}
