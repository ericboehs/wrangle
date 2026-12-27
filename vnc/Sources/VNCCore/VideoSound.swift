import Foundation

public enum VideoSound: Equatable, Sendable {
    case muted(Bool)
    case volume(Int)

    public var hint: String {
        switch self {
        case .muted(let mute): return "Say \"\(mute ? "mute" : "unmute") the video\"."
        case .volume(let points): return "Say \"turn \(points < 0 ? "down" : "up") YouTube\"."
        }
    }

    public static func parse(_ item: [String: Any]) throws -> VideoSound? {
        switch item["action"] as? String {
        case "mute", "unmute":
            guard item.count == 1 else { throw VNCUsageError("mute and unmute take no arguments") }
            return .muted(item["action"] as? String == "mute")
        case "volume":
            guard item.count == 2, let points = item["points"] as? Int, [-40, -20, -10, 10, 20, 40].contains(points)
            else { throw VNCUsageError("video volume takes a change of 10, 20 or 40 points") }
            return .volume(points)
        default: return nil
        }
    }

    /// Only the exact player labels, including the shortcut. Conflicting labels are not a state.
    public static func muted(title: String?, description: String?) -> Bool? {
        let states = Set([title, description].compactMap { $0 }.filter { !$0.isEmpty }.map { name -> Bool? in
            switch name {
            case "Mute keyboard shortcut m", "Mute (m)": false
            case "Unmute keyboard shortcut m", "Unmute (m)": true
            default: nil
            }
        })
        return states.count == 1 ? states.first ?? nil : nil
    }
}
