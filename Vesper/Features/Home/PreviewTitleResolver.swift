import Foundation

/// Resolves a single Title from TMDB with a bounded Cinemeta fallback.
///
/// Used when opening a Stremio Catalog entry that is not yet a canonical
/// Vesper Title. Without a TMDB key (or when TMDB fails) Cinemeta answers;
/// with a key, Cinemeta starts after `hedgeDelay` unless TMDB already
/// settled, and the first non-nil Title wins.
enum PreviewTitleResolver {
    private enum Event: @unchecked Sendable {
        case tmdb(Result<Title?, Error>)
        case cinemeta(Result<Title?, Error>)
    }

    private final class SettledFlag: @unchecked Sendable {
        private let lock = NSLock()
        private var settled = false

        var isSettled: Bool {
            lock.lock()
            defer { lock.unlock() }
            return settled
        }

        func markSettled() {
            lock.lock()
            settled = true
            lock.unlock()
        }
    }

    static func resolve(
        hasTMDBKey: Bool,
        hedgeDelay: TimeInterval = 1.0,
        tmdb: @escaping @Sendable () async throws -> Title?,
        cinemeta: @escaping @Sendable () async throws -> Title?
    ) async -> Title? {
        if !hasTMDBKey {
            return try? await cinemeta()
        }

        let settled = SettledFlag()
        let delay = max(0, hedgeDelay)

        return await withTaskGroup(of: Event?.self) { group in
            group.addTask {
                do {
                    return .tmdb(.success(try await tmdb()))
                } catch {
                    return .tmdb(.failure(error))
                }
            }
            group.addTask {
                let deadline = Date().addingTimeInterval(delay)
                while Date() < deadline, !settled.isSettled {
                    do {
                        try await Task.sleep(nanoseconds: 20_000_000)
                    } catch {
                        return nil
                    }
                }
                do {
                    return .cinemeta(.success(try await cinemeta()))
                } catch {
                    return .cinemeta(.failure(error))
                }
            }

            var tmdbFinished = false
            var cinemetaFinished = false

            while let next = await group.next() {
                guard let event = next else { continue }
                switch event {
                case .tmdb(let result):
                    tmdbFinished = true
                    settled.markSettled()
                    if case .success(let title) = result, let title {
                        group.cancelAll()
                        return title
                    }
                case .cinemeta(let result):
                    cinemetaFinished = true
                    if case .success(let title) = result, let title {
                        group.cancelAll()
                        return title
                    }
                }
                if tmdbFinished && cinemetaFinished {
                    break
                }
            }
            return nil
        }
    }
}
