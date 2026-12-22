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

    func shouldResume(includingPaused: Bool) -> Bool {
        self == .failed || (includingPaused && self == .paused)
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
