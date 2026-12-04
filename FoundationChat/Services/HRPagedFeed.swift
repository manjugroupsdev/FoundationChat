import Foundation

nonisolated struct HRReadPage<Row: Sendable>: Sendable {
    let rows: [Row]
    let nextCursor: String?
    let hasMore: Bool
}

/// One authorized HR query; fetch later pages only when the list requests them.
@MainActor final class HRPagedFeed<Row: Sendable> {
    nonisolated struct InvalidPage: LocalizedError {
        var errorDescription: String? { "Unable to load the next page. Please refresh this list." }
    }
    private var epoch = 0
    private var loading = false
    private var started = false
    private var more = false
    private var cursor: String?
    private var seenCursors: Set<String> = []
    private var rows: [Row] = []
    private let rowID: (Row) -> String?
    private var fetch: (@MainActor (String?) async throws -> HRReadPage<Row>)?

    init(rowID: @escaping (Row) -> String?) { self.rowID = rowID }

    func configure(_ read: @escaping @MainActor (String?) async throws -> HRReadPage<Row>) {
        epoch += 1; loading = false; started = false; more = false; cursor = nil
        seenCursors = []; rows = []; fetch = read
    }

    func loadNext() async throws -> [Row]? {
        guard let fetch, !loading, !started || more else { return nil }
        let generation = epoch
        let requestedCursor = cursor
        loading = true
        defer { if generation == epoch { loading = false } }
        let page = try await fetch(requestedCursor)
        try Task.checkCancellation()
        guard generation == epoch else { return nil }
        if page.hasMore && (page.nextCursor?.isEmpty != false || page.nextCursor == requestedCursor || seenCursors.contains(page.nextCursor ?? "")) {
            throw InvalidPage()
        }
        var ids = Set(rows.compactMap(rowID))
        rows += page.rows.filter { row in rowID(row).map { ids.insert($0).inserted } ?? true }
        cursor = page.nextCursor
        if let cursor { seenCursors.insert(cursor) }
        started = true; more = page.hasMore
        return rows
    }
}
