#if LNREADER_BLOOD
import Foundation
import LNReaderBlood

/// Blood's error record and allocation arena belong to the current OS thread.
/// There is intentionally no async overload: a suspended task may resume elsewhere.
enum BloodRuntime {
    private static let applicationScope = "org.readah.lnreader.blood.core.active"

    static func withCore<T>(_ work: () throws -> T) rethrows -> T {
        let thread = Thread.current.threadDictionary
        if thread[applicationScope] != nil { return try work() }
        // Entry is a side effect: never put the call inside a potentially
        // disabled assertion. A failed registration cannot safely run Blood.
        let status = blood_thread_enter()
        precondition(status == 0, "Could not enter the LNReader Blood runtime")
        thread[applicationScope] = true
        defer {
            thread.removeObject(forKey: applicationScope)
            blood_thread_leave()
        }
        return try work()
    }

    static func validateLinkedCore() {
        let compatible = withCore {
            let version = lnr_blood_abi_version()
            return blood_last_trap_code() == 0 && version == 1
        }
        precondition(compatible, "Incompatible LNReader Blood core")
    }
}
#endif
