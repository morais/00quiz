import Foundation

/// Badge callbacks must never hold up answering, refreshing or registration.
/// Coalesce identical requests, send a changed value immediately, and correct
/// a late callback if an older write could have restored a stale badge.
@MainActor final class NotificationBadgeQueue {
    typealias Completion = @Sendable () -> Void
    private let write: @MainActor (Int, @escaping Completion) -> Void
    private let timeout: Duration
    private var currentCount: (@MainActor () -> Int?)?
    private var active: (id: Int, count: Int)?
    private var nextID = 0
    private var watchdog: Task<Void, Never>?

    init(timeout: Duration = .seconds(2), write: @escaping @MainActor (Int, @escaping Completion) -> Void) {
        self.timeout = timeout
        self.write = write
    }

    func update(_ currentCount: @escaping @MainActor () -> Int?) {
        self.currentCount = currentCount
        guard let count = currentCount(), active?.count != count else { return }
        start(count)
    }

    private func start(_ count: Int) {
        watchdog?.cancel()
        nextID += 1
        let id = nextID
        active = (id, count)
        watchdog = Task { @MainActor [weak self, timeout] in
            do { try await Task.sleep(for: timeout) } catch { return }
            // A missing callback must not prevent a later refresh from retrying.
            if self?.active?.id == id { self?.active = nil }
        }
        write(count) { [weak self] in
            Task { @MainActor in self?.finished(id: id, count: count) }
        }
    }

    private func finished(id: Int, count: Int) {
        if active?.id == id {
            watchdog?.cancel()
            active = nil
        }
        guard let latest = currentCount?(), latest != count else { return }
        // Even if a newer clear is in flight, repeat it after this stale write:
        // the OS may have applied the newer value before completing its callback.
        start(latest)
    }
}
