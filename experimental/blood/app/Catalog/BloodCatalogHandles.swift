#if LNREADER_BLOOD
/// Renderer handles live only as long as one browse or catalog screen. No hash
/// collisions, no titles as keys, and no stale tap can open a different row
/// after search or sort changes. Nothing is persisted or sent to the provider.
final class BloodCatalogHandles {
    private var ids: [String: UInt64] = [:]
    private var keys: [UInt64: String] = [:]

    func id(for key: String) -> UInt64 {
        if let id = ids[key] { return id }
        let id = UInt64(ids.count) + 1
        ids[key] = id
        keys[id] = key
        return id
    }

    func key(for id: UInt64) -> String? { keys[id] }
}
#endif
