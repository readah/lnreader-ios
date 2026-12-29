#if LNREADER_BLOOD
import LNReaderBlood

/// The SwiftData strings on disk are unchanged. Neither persisted data nor a
/// Swift enum's declaration order is used as a Blood ABI tag.
enum BloodDownloadPolicy {
    private static func tag(_ state: DownloadState) -> UInt8 {
        switch state {
        case .queued: 1
        case .downloading: 2
        case .paused: 3
        case .completed: 4
        case .failed: 5
        }
    }

    static func next(_ state: DownloadState, _ event: DownloadState.Event) -> DownloadState? {
        BloodRuntime.withCore {
            let result = lnr_blood_download_transition(tag(state), event.rawValue)
            guard blood_last_trap_code() == 0 else { return nil }
            switch result {
            case 1: return .queued
            case 2: return .downloading
            case 3: return .paused
            case 4: return .completed
            case 5: return .failed
            default: return nil
            }
        }
    }

    static func connection(work: Bool, connected: Bool, wifi: Bool, wifiOnly: Bool) -> DownloadConnectionAction {
        BloodRuntime.withCore {
            let result = lnr_blood_download_connection(work ? 1 : 0, connected ? 1 : 0, wifi ? 1 : 0, wifiOnly ? 1 : 0)
            // Unknown states must not start a cellular or unverified transfer.
            guard blood_last_trap_code() == 0 else { return .waitForNetwork }
            switch result {
            case 0: return .idle
            case 1: return .resume
            case 3: return .waitForWiFi
            default: return .waitForNetwork
            }
        }
    }
}
#endif
