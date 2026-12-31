import Foundation

public enum DirectWords {
    public static func otherWindow(_ text: String, app: String) -> Bool {
        let words = Heard.words(text)
        guard let match = words.wholeMatch(of: /(?:switch to )?(?:the )?(?:next|other) (?:(.+) )?window/) else { return false }
        return match.1.map { String($0) == Heard.words(app) } ?? true
    }

    public static func pointer(_ text: String) -> String? {
        guard let match = Heard.words(text).wholeMatch(of: /move (?:the )?(?:mouse|pointer|cursor) to (?:the )?(menu bar|top|bottom|left|right|middle|center|corner|(?:top|bottom) (?:left|right)(?: corner)?)/) else { return nil }
        return String(match.1)
    }

    public static func destination(_ text: String) -> (app: String, row: String)? {
        guard let match = clean(text).wholeMatch(of: /(?i)open ([\p{L}\p{N}][\p{L}\p{N} _-]{0,40}?)(?:,? and |, )go to ([\p{L}\p{N}][\p{L}\p{N} _’-]{0,79})/),
              !Heard.words(text).contains(/\b(?:no|not|instead|but|actually|or|stop|cancel|wait|then|don t)\b/),
              !match.1.contains(/(?i)\band\b/), !match.2.contains(/(?i)\band\b/) else { return nil }
        return (String(match.1), String(match.2))
    }

    /// The name alone: "the Blue River tab" is Blue River.
    public static func name(_ row: String) -> String {
        row.replacing(/(?i) (?:tab|chat|window)$/, with: "").replacing(/(?i)^the\s/, with: "")
    }

    /// `names` may be cut short: `none` is then no proof that the row is missing, `several` is one that it is unclear.
    public enum Row: Equatable { case one(String), several, none }

    public static func row(_ row: String, in names: [String]) -> Row {
        let short = row.replacing(/(?i) (?:tab|chat|window)$/, with: "")
        let choices = [row, row.replacing(/(?i)^the\s/, with: ""), short, name(row)]
        for choice in choices {
            let found = names.filter { $0.caseInsensitiveCompare(choice) == .orderedSame }
            if !found.isEmpty { return found.count == 1 ? .one(found[0]) : .several }
        }
        return .none
    }
}

extension Plan {
    var lastScroll: String? {
        guard let steps = try? JSONDecoder().decode([Step].self, from: Data(batch.utf8)),
              let step = steps.last, step.action == "wheel", let direction = step.to, ["up", "down"].contains(direction) else { return nil }
        return step.words.lowercased()
    }
}
