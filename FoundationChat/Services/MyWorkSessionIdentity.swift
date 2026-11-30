import Foundation

// MMS-328: ported from Aivida Airix eb1ecc5 (AX-296 lead workspace).

nonisolated struct MyWorkSessionOwner: Equatable, Sendable {
    let staffID: String
    let origin: String
    func cacheKey(_ viewKey: String) -> String {
        func hex(_ value: String) -> String { value.utf8.map { String(format: "%02x", $0) }.joined() }
        return "mywork_v2_\(hex(origin))_\(hex(staffID))_\(viewKey)"
    }
}

nonisolated struct MyWorkSessionIdentity: Equatable, Sendable {
    let token: String
    let staffID: String
    let origin: String
    var owner: MyWorkSessionOwner { MyWorkSessionOwner(staffID: staffID, origin: origin) }
    private init(token: String, staffID: String, origin: String) {
        self.token = token; self.staffID = staffID; self.origin = origin
    }
    static func create(token: String?, staffID: String?, authority: String) -> Self? {
        guard let token, !token.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
              let staffID, staffID.range(of: "^[A-Za-z0-9:_-]{1,256}$", options: .regularExpression)
                .map({ $0 == (staffID.startIndex..<staffID.endIndex) }) == true,
              let origin = Self.origin(authority) else { return nil }
        return Self(token: token, staffID: staffID, origin: origin)
    }
}

extension MyWorkSessionIdentity {
    /// `https://host:port` of the API authority (Airix OptionalWorkHttpPolicy.origin).
    nonisolated static func origin(_ raw: String) -> String? {
        guard let parts = URLComponents(string: raw), parts.scheme?.lowercased() == "https", parts.user == nil, parts.password == nil,
              let host = parts.host, !host.isEmpty, !host.contains(where: \.isWhitespace), parts.url != nil,
              parts.port.map({ (1...65535).contains($0) }) ?? true else { return nil }
        return "https://\(host.lowercased()):\(parts.port ?? 443)"
    }
}

nonisolated enum MyWorkSessionChange: Equatable, Sendable { case unchanged, renewed, ownerChanged }

