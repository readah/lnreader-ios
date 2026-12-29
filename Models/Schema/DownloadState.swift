// DownloadState.swift - Lifecycle of one chapter download.

import Foundation

/// State of a single chapter download in the persisted queue.
///
/// Raw values are stored, so append only.
enum DownloadState: String, Codable, CaseIterable, Sendable, Hashable {
    /// Waiting for a slot in the queue.
    case queued
    /// Currently fetching pages.
    case downloading
    /// Paused by the user.
    case paused
    /// Finished and on disk.
    case completed
    /// Gave up after retries; `DownloadItem.error` holds the reason.
    case failed

    /// Event tags cross the Blood C boundary, not the SwiftData schema.
    enum Event: UInt8 {
        case interrupted = 1, retryFailed = 2, resume = 3, pause = 4
        case claim = 5, installed = 6, failed = 7, missingFiles = 8
    }

    /// Reject a stale worker's terminal events after a pause/retry. Only an
    /// actual missing manifest can move an already completed chapter to failed.
    func next(_ event: Event) -> Self? {
        #if LNREADER_BLOOD
        return BloodDownloadPolicy.next(self, event)
        #else
        switch (self, event) {
        case (.downloading, .interrupted), (.failed, .retryFailed), (.failed, .resume), (.paused, .resume): return .queued
        case (.queued, .pause), (.downloading, .pause): return .paused
        case (.queued, .claim): return .downloading
        case (.downloading, .installed): return .completed
        case (.downloading, .failed), (.completed, .missingFiles): return .failed
        default: return nil
        }
        #endif
    }

    var afterInterruption: Self { next(.interrupted) ?? self }

    func shouldResume(includingPaused: Bool) -> Bool {
        next(includingPaused ? .resume : .retryFailed) == .queued
    }

    var isTerminal: Bool {
        self == .completed || self == .failed
    }
}

/// Ordered candidates for one drain. Enqueue/retry/reorder advances the revision.
/// Pause and removal do not need a refetch: eligibility is rechecked before each claim.
struct DownloadQueueCursor<Item> {
    private var revision: UInt64?
    private var remaining: ArraySlice<Item> = []

    mutating func next(revision current: UInt64, load: () throws -> [Item],
                       eligible: (Item) -> Bool) rethrows -> Item? {
        if revision != current {
            remaining = try load()[...]
            revision = current
        }
        while let item = remaining.popFirst() {
            if eligible(item) { return item }
        }
        return nil
    }
}

enum DownloadConnectionAction: Equatable {
    case idle, resume, waitForNetwork, waitForWiFi

    static func evaluate(hasWork: Bool, connected: Bool, onWiFi: Bool, wifiOnly: Bool) -> Self {
        #if LNREADER_BLOOD
        return BloodDownloadPolicy.connection(work: hasWork, connected: connected, wifi: onWiFi, wifiOnly: wifiOnly)
        #else
        guard hasWork else { return .idle }
        guard connected else { return .waitForNetwork }
        return wifiOnly && !onWiFi ? .waitForWiFi : .resume
        #endif
    }
    var waitMessage: String? {
        switch self {
        case .waitForNetwork: "Waiting for a network connection."
        case .waitForWiFi: "Waiting for Wi-Fi."
        case .idle, .resume: nil
        }
    }
}

/// What a chapter row shows for its download.
enum ChapterDownloadStatus: Equatable {
    case none, queued, downloading(Double), paused, failed, downloaded
}

extension ChapterDownloadStatus {
    /// Identity is independent of progress: updating bytes/pages never replays a state change.
    enum Phase: Equatable { case available, queued, transferring, paused, failed, complete }

    var phase: Phase {
        switch self {
        case .none: .available
        case .queued: .queued
        case .downloading: .transferring
        case .paused: .paused
        case .failed: .failed
        case .downloaded: .complete
        }
    }

    /// A zero from the worker means no measured pages yet (also the case for novels).
    /// No fabricated sweep, spinner, or timestamp-driven progress.
    var measuredFraction: Double? {
        guard case .downloading(let value) = self, value.isFinite, value > 0 else { return nil }
        return min(value, 1)
    }

    init(queueState: DownloadState, progress: Double) {
        switch queueState {
        case .queued: self = .queued
        case .paused: self = .paused
        case .failed: self = .failed
        case .completed: self = .downloaded
        case .downloading: self = .downloading(progress)
        }
    }
}
