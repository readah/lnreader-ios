import Foundation

/// Existing preference key shared with the Blood root and Appearance settings.
/// No schema migration or separate SwiftUI minimal-mode page is required.
enum MinimalMode {
    static let enabledKey = "appearance.minimalMode"
}

/// A drag is not a cover tap, even if it is too short to change pages or hits
/// the first/last page. Keep release-time button callbacks suppressed briefly.
final class LibrarySwipeInteraction {
    private var hasDragged = false
    private var suppressUntil = -Double.infinity

    func changed(horizontal: Double, vertical: Double) {
        if hypot(horizontal, vertical) >= 12 { hasDragged = true }
    }

    func ended(at time: TimeInterval) {
        guard hasDragged else { return }
        hasDragged = false
        suppressUntil = time + 0.25
    }

    func allowsActivation(at time: TimeInterval) -> Bool {
        !hasDragged && time >= suppressUntil
    }

    static func isTitleSwipe(horizontal: Double, vertical: Double) -> Bool {
        abs(vertical) > 32 && abs(vertical) > abs(horizontal) * 1.5
    }

    static func pageStep(horizontal: Double, vertical: Double) -> Int {
        guard abs(horizontal) > 80, abs(horizontal) > abs(vertical) * 2 else { return 0 }
        return horizontal < 0 ? 1 : -1
    }
}

/// Only a finger release can refresh. Bounce, inset changes and programmatic
/// scrolling may change the indicator distance but never start work.
struct PullToRefreshState {
    static let threshold = 80.0
    private(set) var distance = 0.0
    private(set) var didRelease = false
    private var interacting = false
    private var allowed = false

    var progress: Double { min(1, distance / Self.threshold) }
    var isPulling: Bool { interacting && allowed }

    mutating func begin(enabled: Bool) {
        interacting = true
        allowed = enabled
        didRelease = false
    }

    mutating func changed(distance: Double) {
        self.distance = max(0, distance)
    }

    mutating func end(distance: Double, enabled: Bool) -> Bool {
        guard interacting else { return false }
        interacting = false
        changed(distance: distance)
        didRelease = allowed && enabled && self.distance >= Self.threshold
        allowed = false
        return didRelease
    }

    mutating func cancel() {
        interacting = false
        allowed = false
        didRelease = false
        distance = 0
    }
}

/// One upward swipe on the Minimal Mode pager moves exactly one page, however
/// far the finger travels or flicks. The pages do not slide: they lift off
/// their resting place against friction and come back down, and the page is
/// exchanged at the top of the lift. There is no downward direction: the pager
/// is a cycle, so there is always a page next, and a downward drag from the
/// bottom of an iPhone belongs to the system's one-handed mode.
enum MinimalPageSwipe {
    /// Finger distance that commits on release, without needing a flick.
    static let commitDistance = 70.0
    /// Predicted distance a shorter flick needs to commit.
    static let flickDistance = 160.0
    /// How far the pages can be lifted, at most. The lift approaches this and
    /// never passes it, however hard the finger pulls.
    static let maxLift = 64.0

    /// The drag must be mostly vertical to page at all; horizontal drags belong
    /// to the rows and the shelf.
    static func isVertical(horizontal: Double, vertical: Double) -> Bool {
        abs(vertical) >= abs(horizontal)
    }

    /// How far the pages lift for a given upward travel. One to one at first,
    /// then less and less — the component has weight, so the further it is
    /// pulled the harder it pulls back. Asymptotic: `maxLift` is a ceiling, not
    /// a clamp, so the pages never stop dead under the finger.
    static func lift(translation: Double) -> Double {
        let travel = max(0, -translation)
        return maxLift * travel / (travel + maxLift)
    }

    /// Whether an upward drag, on release, moves to the next page: past the
    /// drag threshold, or a flick predicted to travel further than it did.
    static func commits(translation: Double, predicted: Double) -> Bool {
        max(0, -translation) >= commitDistance || max(0, -predicted) >= flickDistance
    }
}

enum SheetDragDecision: Equatable {
    case dismiss, expand, restore

    static func resolve(translation: Double, predicted: Double, canDismiss: Bool) -> Self {
        if canDismiss && (translation > 90 || (translation > 24 && predicted > 180)) { return .dismiss }
        if translation < -40 || (translation < -16 && predicted < -120) { return .expand }
        return .restore
    }
}

enum ChapterPages {
    static func count(total: Int, size: Int = 50) -> Int { max(1, (max(0, total) + max(1, size) - 1) / max(1, size)) }
    static func bounds(total: Int, page: Int, size: Int = 50) -> Range<Int> {
        let length = max(0, total), width = max(1, size)
        let safePage = min(max(0, page), count(total: length, size: width) - 1)
        let start = min(safePage * width, length)
        return start..<min(start + width, length)
    }
}

/// All available tabs in the main navigation
enum AppTab: String, CaseIterable, Identifiable {
    case library
    case updates
    case history
    case browse
    case more

    static let openingKey = "general.openingTab"
    static let lastKey = "navigation.lastTab"
    static let lastUsedChoice = "lastUsed"

    static func openingTab(in defaults: UserDefaults = .standard) -> Self {
        let setting = defaults.string(forKey: openingKey)
        let raw = setting == lastUsedChoice ? defaults.string(forKey: lastKey) : setting
        return raw.flatMap(Self.init(rawValue:)) ?? .library
    }

    static func remember(_ tab: Self, in defaults: UserDefaults = .standard) {
        guard defaults.string(forKey: openingKey) == lastUsedChoice else { return }
        defaults.set(tab.rawValue, forKey: lastKey)
    }

    var id: String { rawValue }

    var title: String {
        switch self {
        case .library: "Library"
        case .updates: "Updates"
        case .history: "History"
        case .browse: "Browse"
        case .more: "More"
        }
    }

    var icon: String {
        switch self {
        case .library: "books.vertical"
        case .updates: "bell"
        case .history: "clock"
        case .browse: "safari"
        case .more: "ellipsis"
        }
    }
}


/// Resolve a reader step from the authoritative page containing the active
/// chapter, not from an array that may concatenate distant loaded ranges.
/// A changed directory must not silently open a different chapter.
enum ChapterDirectoryStep: Equatable {
    case chapter(Int)
    case end(position: Int)
    case stale

    /// A sparse saved cache may hold chapters from different catalog revisions.
    /// Neither a conflicting current position nor a conflicting adjacent
    /// position can safely establish reading order without the provider.
    static func uniqueSavedNeighbor(path: String, position: Int, direction: Int,
                                    storedPositions: [Int: [String]]) -> String? {
        let (target, overflow) = position.addingReportingOverflow(direction)
        guard position >= 0, !overflow, target >= 0, (direction == -1 || direction == 1),
              storedPositions[position] == [path],
              let candidates = storedPositions[target],
              candidates.count == 1, candidates[0] != path else { return nil }
        return candidates[0]
    }

    static func resolve(path: String, pageOffset: Int, paths: [String],
                        total: Int, direction: Int) -> Self {
        guard let index = paths.firstIndex(of: path) else { return .stale }
        return BloodReading.directoryStep(offset: pageOffset, count: paths.count, index: index,
                                          total: total, direction: direction)
    }
}

/// A one-shot request to a specific chapter identity. Repeating the same
/// chapter intentionally creates a new token, so late callbacks cannot consume it.
struct ChapterScrollRequest: Equatable {
    let id: String
    let token = UUID()
    var preserveAnchor = false
}

/// Tracks the user's current scroll intention across asynchronous directory
/// fetches and SwiftUI row refreshes. Ordinary data changes never create a
/// scroll request. An actual finger drag invalidates both pending and active
/// intentions, even if the chapter's page arrives much later.
struct ChapterScrollState {
    private(set) var intent = UUID()
    private(set) var active: ChapterScrollRequest?
    private var pending: ChapterScrollRequest?

    var hasRequest: Bool { active != nil || pending != nil }

    @discardableResult
    mutating func beginIntent() -> UUID {
        cancel()
        return intent
    }

    mutating func cancel() {
        intent = UUID()
        active = nil
        pending = nil
    }

    mutating func request(_ request: ChapterScrollRequest, intent expected: UUID, waitingForRows: Bool) {
        guard expected == intent else { return }
        active = waitingForRows ? nil : request
        pending = waitingForRows ? request : nil
    }

    mutating func rowsReady() {
        guard let pending else { return }
        active = pending
        self.pending = nil
    }

    mutating func consume(token: UUID) -> ChapterScrollRequest? {
        guard let active, active.token == token else { return nil }
        self.active = nil
        return active
    }
}
