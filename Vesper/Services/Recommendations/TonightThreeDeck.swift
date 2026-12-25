import Foundation

/// The first three picks and the remaining unseen pool for "Show three others".
struct TonightThreePlan: Equatable, Sendable {
    let initial: [TonightPick]
    let others: [TonightPick]
}

/// The three cards on screen. Pages through a `TonightThreePlan` in batches of
/// three without repeating a pick until the pool runs out, and keeps the cards
/// in place while the data behind them changes.
struct TonightThreeDeck: Equatable, Sendable {
    private(set) var current: [TonightPick]
    private(set) var remaining: [TonightPick]
    private(set) var seenIDs: Set<String>
    /// False once "Show three others" was used.
    private(set) var isFirstPage = true

    init(plan: TonightThreePlan) {
        current = plan.initial
        remaining = plan.others
        seenIDs = Set(plan.initial.map(\.id))
    }

    var canShowOthers: Bool { !remaining.isEmpty }

    @discardableResult
    mutating func showThreeOthers() -> Bool {
        guard !remaining.isEmpty else { return false }
        var fresh: [TonightPick] = []
        var skipped: [TonightPick] = []
        while fresh.count < 3, !remaining.isEmpty {
            let pick = remaining.removeFirst()
            if BlenderStudioCatalog.isBuiltIn(pick.title),
               fresh.contains(where: { BlenderStudioCatalog.isBuiltIn($0.title) }) {
                skipped.append(pick)
                continue
            }
            fresh.append(pick)
        }
        while fresh.count < 3, !skipped.isEmpty { fresh.append(skipped.removeFirst()) }
        remaining.insert(contentsOf: skipped, at: 0)
        current = fresh
        seenIDs.formUnion(fresh.map(\.id))
        isFirstPage = false
        return true
    }

    /// Takes in a new plan without moving cards from under the user's finger.
    /// What to finish and the next Episode follow Watch Progress. A new pick
    /// stays, also after it was added to the Library, until its Title is in
    /// `finishedKeys` (started, watched or judged). Gaps fill from the pool.
    mutating func refresh(with plan: TonightThreePlan, finishedKeys: Set<String>) {
        let fresh = plan.initial + plan.others
        let freshByID = Dictionary(fresh.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        let leading = isFirstPage ? plan.initial.filter { $0.kind != .newToYou } : []
        let leadingKeys = Set(leading.map(Self.key))
        let kept = current.filter { pick in
            pick.kind == .newToYou
                && !finishedKeys.contains(Self.key(pick))
                && !leadingKeys.contains(Self.key(pick))
        }.map { freshByID[$0.id] ?? $0 }

        var next = Array((leading + kept).prefix(3))
        seenIDs.formUnion(next.map(\.id))
        for pick in fresh where next.count < 3 && pick.kind == .newToYou && !seenIDs.contains(pick.id) {
            if BlenderStudioCatalog.isBuiltIn(pick.title),
               next.contains(where: { BlenderStudioCatalog.isBuiltIn($0.title) }) {
                continue
            }
            next.append(pick)
            seenIDs.insert(pick.id)
        }
        current = next
        remaining = fresh.filter { $0.kind == .newToYou && !seenIDs.contains($0.id) }
    }

    private static func key(_ pick: TonightPick) -> String {
        TitleIdentity(title: pick.title).key
    }
}

/// Remembers tonight's three while Home is off screen, so another tab or a
/// Title page never changes them. A new day, another Profile or pull to
/// refresh makes a new choice.
struct TonightThreeSession: Equatable, Sendable {
    var deck: TonightThreeDeck?
    private var isSettled = false
    private var profileID: UUID?
    private var day: String?

    init() {}

    func hasSettledDeck(profileID: UUID?) -> Bool {
        isSettled && deck != nil && self.profileID == profileID
    }

    /// `isComplete` is false while parts of Home still load. A settled choice
    /// ignores such a half-filled plan.
    mutating func update(
        plan: TonightThreePlan,
        finishedKeys: Set<String>,
        profileID: UUID?,
        day: String?,
        isComplete: Bool
    ) {
        if hasSettledDeck(profileID: profileID) {
            guard isComplete else { return }
            if self.day == day {
                deck?.refresh(with: plan, finishedKeys: finishedKeys)
                return
            }
        }
        deck = TonightThreeDeck(plan: plan)
        isSettled = isComplete
        self.profileID = profileID
        self.day = day
    }

    /// The next update chooses again.
    mutating func startOver() {
        isSettled = false
    }
}
