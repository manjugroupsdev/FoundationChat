import Foundation

// MMS-328: ported from Aivida Airix eb1ecc5 (AX-296 lead workspace).

/// My Work only. Unattributed legacy keys are neither read nor changed.
@MainActor struct ScopedMyWorkCache: MyWorkCache {
    let current: () -> MyWorkSessionIdentity?
    let read: (String) -> MyWorkJSON?
    let write: (String, MyWorkJSON) -> Void
    func load(_ viewKey: String) -> MyWorkJSON? { nil }
    func save(_ viewKey: String, _ page: MyWorkJSON) {}
    func load(_ viewKey: String, session: MyWorkSessionIdentity?) -> MyWorkJSON? {
        guard let session, current() == session else { return nil }
        let value = read(session.owner.cacheKey(viewKey))
        guard current() == session else { return nil }
        return value
    }
    func save(_ viewKey: String, _ page: MyWorkJSON, session: MyWorkSessionIdentity?) {
        guard let session, current() == session else { return }
        write(session.owner.cacheKey(viewKey), page)
    }
}
