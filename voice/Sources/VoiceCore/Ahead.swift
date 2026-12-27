/// Work begun before anyone knows that it is wanted: in the quiet that may be the end of a sentence. It only reads and
/// plans. What comes of it is handed out once, for the very thing it was begun for, and otherwise thrown away.
@MainActor
public final class Ahead<Key: Equatable & Sendable, Value: Sendable> {
    private var begun: (number: Int, key: Key, task: Task<Value?, Never>)?
    private var number = 0

    public init() {}

    /// Starts `work` in place of what was begun before. Dropped before its first moment, it never begins.
    public func begin(_ key: Key, _ work: @escaping @MainActor () async -> Value?) {
        drop()
        number += 1
        begun = (number, key, Task { Task.isCancelled ? nil : await work() })
    }

    /// What was begun for exactly this, once it is done. Nil when there is none, when it came to nothing or when it was
    /// dropped meanwhile: then it is done as if nobody had begun.
    public func take(_ key: Key) async -> Value? {
        guard let begun, begun.key == key else { drop(); return nil }
        let value = await withTaskCancellationHandler { await begun.task.value } onCancel: { begun.task.cancel() }
        guard self.begun?.number == begun.number else { return nil }
        self.begun = nil
        return Task.isCancelled ? nil : value
    }

    public func drop() {
        begun?.task.cancel()
        begun = nil
    }
}

/// What a plan worked out in a pause was for. In another app, or for other words, it is worth nothing.
public struct PlanKey: Equatable, Sendable {
    let request, app, bundle: String
    let process: Int32
    public init(request: String, app: String, bundle: String, process: Int32) {
        self.request = request; self.app = app; self.bundle = bundle; self.process = process
    }
}

extension Session {
    /// The request these words would be if the sentence ended here, when it is one to plan for: nothing runs and nothing
    /// is asked. Changes nothing. An answer to the agent goes to it as it is, and a question to the user's agents has no
    /// plan either.
    public func request(in text: String) -> String? {
        guard phase == .listening, !micBusy, !asked, !device.might(text) else { return nil }
        var tried = self
        guard case let .act(request, answering)? = tried.heard(Heard(text, started: .now, ended: .now)).first, !answering,
              !Agents.might(request) else { return nil }
        return request
    }
}
