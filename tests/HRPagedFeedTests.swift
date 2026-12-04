import Foundation

@main struct HRPagedFeedTests {
    @MainActor static func main() async throws {
        let feed = HRPagedFeed<String>(rowID: { $0 })
        var requested: [String?] = []
        feed.configure { cursor in
            requested.append(cursor)
            return cursor == nil
                ? HRReadPage(rows: (1...100).map { "row-\($0)" }, nextCursor: "100", hasMore: true)
                : HRReadPage(rows: ["row-100", "row-101"], nextCursor: nil, hasMore: false)
        }
        let first = try await feed.loadNext()
        let second = try await feed.loadNext()
        let ended = try await feed.loadNext()
        precondition(first?.count == 100 && second?.count == 101 && ended == nil)
        precondition(requested.count == 2 && requested[0] == nil && requested[1] == "100")
        feed.configure { _ in HRReadPage(rows: ["one"], nextCursor: "100", hasMore: true) }
        _ = try await feed.loadNext()
        do { _ = try await feed.loadNext(); preconditionFailure("Repeated cursor must not loop") }
        catch is HRPagedFeed<String>.InvalidPage { }
        feed.configure { _ in
            feed.configure { _ in HRReadPage(rows: ["new"], nextCursor: nil, hasMore: false) }
            await Task.yield()
            return HRReadPage(rows: ["old"], nextCursor: nil, hasMore: false)
        }
        let stale = try await feed.loadNext()
        precondition(stale == nil)
        let fresh = try await feed.loadNext()
        precondition(fresh == ["new"])
        print("HRPagedFeedTests passed")
    }
}
