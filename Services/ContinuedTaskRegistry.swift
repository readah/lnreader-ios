// ContinuedTaskRegistry.swift
// The identifier, registration and lifetime rules for foreground-started work.

import Foundation

@MainActor
struct ContinuedTaskRegistry {
    enum Kind: String { case downloads, libraryUpdate }
    struct Work {
        let title: String
        let progress: @MainActor () -> (done: Double, total: Int, detail: String)?
        let stop: @MainActor () -> Void
    }
    enum Rejection: LocalizedError {
        case notForeground, notPermitted, registrationFailed
        var errorDescription: String? {
            switch self {
            case .notForeground: "The app is no longer in the foreground."
            case .notPermitted: "The running bundle does not permit continued processing."
            case .registrationFailed: "iOS could not register the continued processing task."
            }
        }
    }

    private struct Job {
        let kind: Kind
        let work: Work
    }
    private var jobs: [String: Job] = [:]
    func isContinuing(_ kind: Kind) -> Bool { jobs.values.contains { $0.kind == kind } }
    func work(for identifier: String) -> Work? { jobs[identifier]?.work }

    /// Wildcards are declarations, not launch-handler identifiers. iOS needs
    /// the same concrete identifier at registration and submission. A fresh
    /// suffix also prevents registering the same launch handler twice.
    mutating func begin(_ kind: Kind, work: Work, bundleID: String?, permitted: [String],
                        foreground: Bool, register: (String) -> Bool,
                        submit: (String) throws -> Void) throws {
        guard !isContinuing(kind) else { return }
        guard foreground else { throw Rejection.notForeground }
        guard let bundleID, !bundleID.isEmpty,
              permitted.contains(bundleID + ".continued.*") else { throw Rejection.notPermitted }
        let identifier = bundleID + ".continued." + kind.rawValue + "." + UUID().uuidString
        guard register(identifier) else { throw Rejection.registrationFailed }
        jobs[identifier] = Job(kind: kind, work: work)
        do {
            try submit(identifier)
        } catch {
            jobs[identifier] = nil
            throw error
        }
    }

    /// Remove only this run, never a newer refresh of the same kind.
    @discardableResult
    mutating func remove(_ identifier: String) -> Work? { jobs.removeValue(forKey: identifier)?.work }

    mutating func finish(_ kind: Kind) -> [String] {
        let identifiers = jobs.filter { $0.value.kind == kind }.map(\.key)
        for identifier in identifiers { jobs[identifier] = nil }
        return identifiers
    }
}
