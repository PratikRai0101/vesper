import Foundation

struct TMDBFailoverSnapshot: Sendable {
    let rememberedHostKey: String?
    let epoch: Int
}

/// Lock-protected failover memory shared by every copy of a `TMDBClient`
/// struct. It remembers which default TMDB host last answered and forgets it
/// when that host fails or when the network path changes.
final class TMDBHostFailoverState: @unchecked Sendable {
    private let lock = NSLock()
    private var rememberedHostKey: String?
    private var epoch = 0
    private var observerToken: UUID?
    private weak var observer: NetworkPathObserver?

    init(observer: NetworkPathObserver? = nil) {
        self.observer = observer
        if let observer {
            observerToken = observer.addObserver { [weak self] _ in
                self?.forgetOnPathChange()
            }
        }
    }

    deinit {
        if let observer, let observerToken {
            observer.removeObserver(observerToken)
        }
    }

    func snapshot() -> TMDBFailoverSnapshot {
        lock.lock()
        defer { lock.unlock() }
        return TMDBFailoverSnapshot(rememberedHostKey: rememberedHostKey, epoch: epoch)
    }

    /// Remembers the winning host unless the network path changed since the
    /// request that observed it started.
    func remember(hostKey: String, epoch: Int) {
        lock.lock()
        defer { lock.unlock() }
        guard self.epoch == epoch else { return }
        rememberedHostKey = hostKey
    }

    func forget(hostKey: String) {
        lock.lock()
        defer { lock.unlock() }
        if rememberedHostKey == hostKey {
            rememberedHostKey = nil
        }
    }

    func forgetOnPathChange() {
        lock.lock()
        defer { lock.unlock() }
        epoch += 1
        rememberedHostKey = nil
    }
}
