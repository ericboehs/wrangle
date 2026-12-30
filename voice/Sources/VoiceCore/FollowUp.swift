import Foundation

/// Speech intent is only a veto. Even a local candidate still needs a complete, checked preview.
public enum FollowUp: Equatable, Sendable {
    case control, correction, agent, local, remark, heard

    /// Cancel the tool on expiry, but keep exclusive input until its cleanup has returned.
    @MainActor public static func limited<Value: Sendable>(to limit: Duration = .seconds(15),
                                                           _ body: @escaping @MainActor () async -> Value) async -> Value? {
        let step = Task { @MainActor in await body() }
        let timer = Task {
            try? await Task.sleep(for: limit)
            if !Task.isCancelled { step.cancel() }
        }
        defer { timer.cancel() }
        return await withTaskCancellationHandler {
            let result = await step.value
            return step.isCancelled ? nil : result
        } onCancel: { step.cancel() }
    }

    /// Words that take something back, anywhere in a sentence. A false match only costs the agent one step.
    /// Apostrophes are gone by now: "shouldn't" is "shouldn t".
    private nonisolated(unsafe) static let takingBack = /^(?:please )?(?:actually|sorry|wait|hold on|hang on|but|start over|go back|the other one)\b|\b(?:no|nope|nah|not|cannot|never|(?:do|does|did|is|are|was|were|has|have|had|ca|wo|could|would|should|must|need|ai)n ?t|wrong|incorrect|cancel|abort|quit|undo|never ?mind|forget (?:it|that|this)|instead|i meant)\b/

    static func digitChord(_ words: String) -> Bool {
        words.wholeMatch(of: /(?:(?:ok(?:ay)?|alright) )?(?:(?:command|control|option) (?:[0-9]|zero|one|two|three|four|five|six|seven|eight|nine)|(?:command|option) (?:won|to|too|for|ate))/) != nil
    }

    public init(_ text: String) {
        let words = Heard.words(text).replacingOccurrences(of: Session.leadingFillers, with: "", options: .regularExpression)
        if Session.isYes(words) || Session.stops(words) || Session.holdsAgent(words) || words == "continue" {
            self = .control
        } else if words.wholeMatch(of: /(?:please )?aboard/) != nil {
            // A short “abort” can sound like “aboard”. Don't match it inside a label.
            self = .correction
        } else if Self.digitChord(words) || words.wholeMatch(of: /click (?:no|cancel)/) != nil {
            self = .local
        } else if words.contains(Self.takingBack) || Session.saysStop(words) {
            self = .correction
        } else if SpecialName.good(text) != nil {
            // Only the app can promote this remark after finding an exact destination.
            self = .remark
        } else if words.contains(/^(?:also|and|then|after|only|include|add|try|just|please just|do that|make|find|show|send|publish|post|type|paste|copy|cut|write|select|draw|delete|right click|double click|create|change|use|choose|the \w+ one)\b/) {
            self = .agent
        } else if words.contains(/^(?:previous|next|last|first|second|third|fourth|fifth|sixth|seventh|eighth)\b/), !words.contains(/\b(?:tab|window)\b/) {
            self = .remark
        } else if words.contains(/^(?:(?:can|could|would) you |please |we ll |you )*(?:open|launch|start|go|switch|focus|bring|click|scroll|play|pause|hit|press|skip|rewind|restart|mute|unmute|turn|volume|hide|move|put|place|center|maximize|minimize|resize|left|right|top|bottom|full|exit|leave|restore|next|previous|last|first|second|third|fourth|fifth|sixth|seventh|eighth|tab|new|close|reopen)\b/), !words.contains(/\b(?:then|and|instead|not|don t|but)\b/) {
            self = .local
        } else if words.contains(/\b(?:can you|could you|would you|click|type|draw|open|scroll|send|go to|add|include|change|choose|make|create|find|try)\b/) {
            self = .agent
        } else if words.wholeMatch(of: /(?:\w+|\w{1,2} \w{1,4}|\w+ (?:er|uh|um) \w+)/) != nil,
                  !words.contains(/^(?:there|here|that|this|it|again|other|more|less|back|forward|up|down|faster|slower|yes|skip|undo|redo|resume)$/) {
            self = .heard
        } else {
            self = .remark
        }
    }
}

extension Plan {
    public var asideAction: String? {
        guard FollowUp(request) == .local, !pastes, !asks(secretClipboard: false, pasted: true),
              let steps = try? JSONDecoder().decode([Step].self, from: Data(batch.utf8)), steps.count == 1,
              let step = steps.first else { return nil }
        let words = Heard.words(request)
        if let match = words.firstMatch(of: /\bclick (no|cancel)$/),
           step.action != "click" || Heard.words(step.says ?? "") != match.1 { return nil }
        if ["play", "pause", "seek", "mute", "unmute", "volume"].contains(step.action) { return step.action }
        guard !words.contains(/\b(?:it|that|this one|the other one|there|them|those|these)\b/) else { return nil }
        switch step.action {
        case "click":
            guard searchesOtherWindows || screenFallback, step.says?.isEmpty == false, words.contains(/\bclick\b/) else { return nil }
        case "key":
            if FollowUp.digitChord(words), step.key?.wholeMatch(of: /(?:ctrl|super|alt)\+[0-9]/) != nil { return "key" }
            guard words.contains(/\b(?:tab|window|minimize)\b/),
                  let key = step.key?.lowercased(),
                  key.wholeMatch(of: /(?:ctrl\+(?:shift\+)?tab|super\+(?:shift\+)?(?:[1-9twnm]|bracketleft|bracketright)|super\+alt\+(?:left|right))/) != nil else { return nil }
        case "wheel", "open", "hide", "settings", "place": break
        default: return nil
        }
        return step.action
    }
}
