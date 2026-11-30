import Foundation

/// OS badge writes are asynchronous. Keep the final clear behind any pending
/// write, and read the latest quiz state when each write actually starts.
@MainActor final class NotificationBadgeQueue {
    private var pending: Task<Void, Never>?
    private let write: @MainActor (Int) async -> Void

    init(write: @escaping @MainActor (Int) async -> Void) { self.write = write }

    func update(_ currentCount: @escaping @MainActor () -> Int?) async {
        let previous = pending
        let next = Task { @MainActor in
            await previous?.value
            guard let count = currentCount() else { return }
            await write(count)
        }
        pending = next
        await next.value
    }
}
