import Foundation

/// Owned by the click process. Only shutdown waits, even when the real picture is due first.
public struct PictureWarmup {
    private var started = false

    public init() {}

    public mutating func start(in pictures: DispatchGroup, _ work: @escaping @Sendable () async -> Void) {
        guard !started else { return }
        started = true
        // Reserve a place before scheduling: shutdown could otherwise miss a picture about to start.
        pictures.enter()
        Task.detached {
            defer { pictures.leave() }
            await work()
        }
    }
}
