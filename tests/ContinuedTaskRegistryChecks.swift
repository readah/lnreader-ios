import Foundation

@main
struct ContinuedTaskRegistryChecks {
    @MainActor static func main() throws {
        var registry = ContinuedTaskRegistry()
        let bundleID = "com.lnreader.app.debug"
        enum TestError: Error { case rejected }
        var registered: [String] = []
        var submitted: [String] = []
        var stops = 0
        let work = ContinuedTaskRegistry.Work(title: "Update", progress: { (0, 3, "0 of 3") }, stop: { stops += 1 })

        func start(_ kind: ContinuedTaskRegistry.Kind, foreground: Bool = true,
                   bundle: String? = "com.lnreader.app.debug", allowed: [String] = ["com.lnreader.app.debug.continued.*"],
                   registrationSucceeds: Bool = true, submissionSucceeds: Bool = true) throws {
            try registry.begin(kind, work: work, bundleID: bundle, permitted: allowed, foreground: foreground,
                               register: { id in
                registered.append(id)
                return registrationSucceeds
            }, submit: { id in
                precondition(registered.last == id, "iOS requires the same concrete ID registered before submission")
                submitted.append(id)
                if !submissionSucceeds { throw TestError.rejected }
            })
        }

        do { try start(.libraryUpdate, foreground: false); preconditionFailure("Background submit must not construct an iOS request") }
        catch ContinuedTaskRegistry.Rejection.notForeground {}
        do { try start(.libraryUpdate, bundle: "sideloaded.app"); preconditionFailure("A re-signed bundle with a mismatched plist must fall back") }
        catch ContinuedTaskRegistry.Rejection.notPermitted {}
        do { try start(.libraryUpdate, bundle: nil); preconditionFailure("Missing bundle ID must not construct an iOS request") }
        catch ContinuedTaskRegistry.Rejection.notPermitted {}
        precondition(registered.isEmpty && submitted.isEmpty && !registry.isContinuing(.libraryUpdate))

        do { try start(.libraryUpdate, registrationSucceeds: false); preconditionFailure("A refused registration must not submit") }
        catch ContinuedTaskRegistry.Rejection.registrationFailed {}
        precondition(registered.count == 1 && submitted.isEmpty && !registry.isContinuing(.libraryUpdate))

        do { try start(.libraryUpdate, submissionSucceeds: false); preconditionFailure("Failed submission must release the slot") }
        catch TestError.rejected {}
        precondition(!registry.isContinuing(.libraryUpdate))
        precondition(registry.work(for: submitted[0]) == nil, "Failed submission must not leave work attached")

        try start(.libraryUpdate)
        let first = submitted.last!
        precondition(first.hasPrefix(bundleID + ".continued.libraryUpdate.") && !first.contains("*"))
        precondition(registry.isContinuing(.libraryUpdate) && registry.work(for: first) != nil)
        try start(.libraryUpdate)
        precondition(submitted.filter { $0 == first }.count == 1 && submitted.last == first, "A second pull cannot register another task")

        try start(.downloads)
        let download = submitted.last!
        precondition(download.hasPrefix(bundleID + ".continued.downloads.") && registry.isContinuing(.downloads))
        precondition(registry.finish(.libraryUpdate) == [first] && registry.work(for: first) == nil)
        precondition(registry.isContinuing(.downloads), "Leaving refresh must not cancel downloads")

        try start(.libraryUpdate)
        let second = submitted.last!
        precondition(second != first && registry.isContinuing(.libraryUpdate))
        registry.remove(first)?.stop()
        precondition(stops == 0 && registry.work(for: second) != nil, "An old expiration must not stop a new refresh")
        registry.remove(second)?.stop()
        precondition(stops == 1 && !registry.isContinuing(.libraryUpdate))
        precondition(registry.finish(.downloads) == [download] && !registry.isContinuing(.downloads))
        print("PASS: foreground continued-processing registration, fallback, independent jobs and refresh restart")
    }
}
