import Foundation

/// These requests are only candidates. The app must still find one exact, allowed target.
public enum SpecialName {
    private static func name(_ text: String, after prefix: String) -> String? {
        guard text.lowercased().hasPrefix(prefix) else { return nil }
        let name = String(text.dropFirst(prefix.count)).replacingOccurrences(of: #"[.!?]$"#, with: "", options: .regularExpression)
        guard ScreenNames.usable(name) == name, !Risk.mentions(name),
              !Heard.words(name).contains(/\b(?:and|then|but|no|not|never|instead|cancel|wait|stop|actually|please)\b/) else { return nil }
        return name
    }

    public static func good(_ text: String) -> String? {
        guard let name = name(text, after: "good "),
              !Heard.words(name).contains(/^(?:morning|afternoon|evening|night|bye|job|work|luck|enough|one|idea|news|day|thing)\b/)
        else { return nil }
        return name
    }

    public static func close(_ text: String) -> String? {
        guard let name = name(text, after: "close "),
              !["enough", "it", "this", "that", "window", "tab", "all"].contains(name.lowercased()) else { return nil }
        return name
    }

    public static func canClose(active: Bool, windows: Int) -> Bool { windows == 1 || active && windows > 1 }
}
