import Foundation

// MMS-328: ported from Aivida Airix eb1ecc5 (AX-296 lead workspace).
// MMS: the keypad only fills in a number and links the matched lead; the
// call itself always opens the existing DialerView through MyWorkCalls.
import Observation

nonisolated struct KeypadMatchedLead: Equatable, Sendable, Identifiable {
    let coreLeadID: String
    let name: String
    let number: String
    var id: String { coreLeadID }
}

nonisolated enum KeypadLookupFailure: Error, Equatable { case malformed, forbidden, unavailable }
nonisolated enum KeypadLookupStatus: Equatable { case idle, loading, found, choose, noMatch, failed(KeypadLookupFailure) }

nonisolated enum KeypadPanelMode { case keypad, recents }
nonisolated struct KeypadPanelState {
    private(set) var mode: KeypadPanelMode = .keypad
    /// Only a deliberate transition into Recents requests its one owned read.
    mutating func select(_ next: KeypadPanelMode) -> Bool {
        guard mode != next else { return false }
        mode = next
        return next == .recents
    }
}

nonisolated struct KeypadLookupContext: Equatable, Sendable {
    let session: MyWorkSessionIdentity
    let sheetID: UUID
    let viewReceipt: Int
    let draft: String
    var number: String? { KeypadLeadDecoder.canonical(draft) }
}

nonisolated enum KeypadLeadDecoder {
    private struct Projection: Equatable { let name: String?; let number: String?; let masked: Bool }

    static func canonical(_ raw: String?) -> String? {
        guard let parsed = MyWorkDialNumber.parse(raw) else { return nil }
        return MyWorkDialNumber.normalize(parsed).filter { ("0"..."9").contains($0) }
    }

    /// Validate the envelope and every row before the existing lenient mission parser.
    /// Other lead IDs, masked phones and missing names never become an identity fallback.
    static func matches(_ raw: MyWorkJSON, number: String) throws -> [KeypadMatchedLead] {
        guard let array = raw.array else { throw KeypadLookupFailure.malformed }
        func text(_ object: [String: MyWorkJSON], _ key: String) throws -> String? {
            guard let value = object[key], value != .null else { return nil }
            guard case .string(let string) = value else { throw KeypadLookupFailure.malformed }
            let trimmed = string.trimmingCharacters(in: .whitespacesAndNewlines)
            return trimmed.isEmpty ? nil : trimmed
        }
        for element in array {
            guard let object = element.object, try text(object, "id") != nil else { throw KeypadLookupFailure.malformed }
            for key in ["coreLeadId", "clientName", "phone"] { _ = try text(object, key) }
            if let masked = object["phoneMasked"], masked != .null {
                guard case .bool = masked else { throw KeypadLookupFailure.malformed }
            }
        }
        let rows = MissionParser.items(raw)
        guard rows.count == array.count else { throw KeypadLookupFailure.malformed }
        var projected: [String: Projection] = [:]
        var order: [String] = []
        for (row, element) in zip(rows, array) {
            guard let object = element.object, let coreID = try text(object, "coreLeadId") else { continue }
            let masked = object["phoneMasked"] == .bool(true)
            let projection = Projection(name: row.clientName?.trimmingCharacters(in: .whitespacesAndNewlines),
                number: canonical(row.phone), masked: masked)
            if let previous = projected[coreID], previous != projection { throw KeypadLookupFailure.malformed }
            if projected[coreID] == nil { order.append(coreID) }
            projected[coreID] = projection
        }
        return order.compactMap { id in
            guard let value = projected[id], !value.masked, let name = value.name, !name.isEmpty,
                  value.number == number else { return nil }
            return KeypadMatchedLead(coreLeadID: id, name: name, number: number)
        }
    }
}

/// Sheet-local metadata only. Stable valid input can query accessible work; it never places calls.
@MainActor @Observable final class KeypadLeadLookup {
    struct Request {
        fileprivate let context: KeypadLookupContext
        fileprivate let generation: Int
    }
    struct Selection {
        let lead: KeypadMatchedLead
        fileprivate let context: KeypadLookupContext
        fileprivate let generation: Int
        fileprivate let inputRevision: Int
    }
    struct ChoiceReceipt {
        fileprivate let context: KeypadLookupContext
        fileprivate let generation: Int
        fileprivate let inputRevision: Int
    }
    private(set) var status: KeypadLookupStatus = .idle
    private(set) var candidates: [KeypadMatchedLead] = []
    private(set) var selected: KeypadMatchedLead?
    private var generation = 0
    private var inputRevision = 0
    private var context: KeypadLookupContext?
    var loading: Bool { status == .loading }
    var requiresChoice: Bool { status == .choose }

    func clear() {
        generation += 1; inputRevision += 1; context = nil; candidates = []; selected = nil; status = .idle
    }

    /// Covering the keypad retires unfinished work, not an already validated
    /// same-context projection. Context changes still use unconditional clear().
    func retirePending() -> Bool {
        guard loading else { return false }
        clear()
        return true
    }

    /// Called by actual input changes, before launching an async task. Formatting
    /// stays within the current canonical query but retires all captured UI actions.
    func edited(context next: KeypadLookupContext?, allowed: Bool, purposeful: Bool) -> Request? {
        guard allowed, !purposeful, let next, next.number != nil else { clear(); return nil }
        if let previous = context, sameQuery(previous, next) {
            if previous != next { inputRevision += 1; context = next }
            return nil
        }
        clear()
        return begin(context: next, allowed: allowed, purposeful: purposeful)
    }

    func performDebounced(_ receipt: Request, now: Int64,
                          current: @escaping @MainActor () -> KeypadLookupContext?,
                          sleep: @escaping @Sendable (UInt64) async throws -> Void = { try await Task.sleep(nanoseconds: $0) },
                          fetch: @escaping @Sendable (MissionSearchRequest, MyWorkSessionIdentity) async throws -> MyWorkJSON) async {
        guard owns(receipt, current: current()) else { return }
        do { try await sleep(450_000_000) } catch { return }
        guard !Task.isCancelled, owns(receipt, current: current()) else { return }
        await perform(receipt, now: now, current: current, fetch: fetch)
    }

    /// Reserve synchronously before creating the owned async task, so an old Call
    /// callback cannot race a Search tap into an unlinked manual call.
    func begin(context: KeypadLookupContext?, allowed: Bool, purposeful: Bool) -> Request? {
        guard !loading, allowed, !purposeful, let context, context.number != nil else { return nil }
        clear()
        self.context = context; status = .loading
        return Request(context: context, generation: generation)
    }

    func search(context: KeypadLookupContext?, allowed: Bool, purposeful: Bool, now: Int64,
                current: @escaping @MainActor () -> KeypadLookupContext?,
                fetch: @escaping @Sendable (MissionSearchRequest, MyWorkSessionIdentity) async throws -> MyWorkJSON) async {
        guard current() == context, let receipt = begin(context: context, allowed: allowed, purposeful: purposeful) else { return }
        await perform(receipt, now: now, current: current, fetch: fetch)
    }

    func perform(_ receipt: Request, now: Int64,
                 current: @escaping @MainActor () -> KeypadLookupContext?,
                 fetch: @escaping @Sendable (MissionSearchRequest, MyWorkSessionIdentity) async throws -> MyWorkJSON) async {
        let context = receipt.context
        guard !Task.isCancelled, loading, owns(receipt, current: current()), let number = context.number else { return }
        let request = MissionSearchRequest(now: now, query: number, limit: 50,
            selectedStaffId: context.session.staffID, organizationType: nil)
        do {
            let raw = try await fetch(request, context.session)
            guard !Task.isCancelled, owns(receipt, current: current()) else { return }
            let matches = try KeypadLeadDecoder.matches(raw, number: number)
            candidates = matches; selected = matches.count == 1 ? matches[0] : nil
            status = matches.isEmpty ? .noMatch : (matches.count == 1 ? .found : .choose)
        } catch {
            guard !Task.isCancelled, owns(receipt, current: current()) else { return }
            candidates = []; selected = nil
            status = .failed(Self.failure(error))
        }
    }

    func choiceReceipt(current: KeypadLookupContext?) -> ChoiceReceipt? {
        guard (status == .choose || status == .found), let context, context == current else { return nil }
        return ChoiceReceipt(context: context, generation: generation, inputRevision: inputRevision)
    }

    func select(_ id: String, receipt: ChoiceReceipt?, current: KeypadLookupContext?) {
        guard (status == .choose || status == .found), let context, context == current,
              let receipt, receipt.context == context, receipt.generation == generation, receipt.inputRevision == inputRevision,
              let lead = candidates.first(where: { $0.coreLeadID == id }) else { return }
        selected = lead; status = .found
    }

    func snapshot(current: KeypadLookupContext?) -> Selection? {
        guard status == .found, let context, context == current, let selected else { return nil }
        return Selection(lead: selected, context: context, generation: generation, inputRevision: inputRevision)
    }

    /// Preparation changes the view generation itself; the immutable identity, sheet,
    /// raw draft and lookup generation still have to be the original ones afterward.
    func acceptsCall(_ selection: Selection, session: MyWorkSessionIdentity?, sheetID: UUID, draft: String) -> Bool {
        status == .found && generation == selection.generation && inputRevision == selection.inputRevision && selected == selection.lead &&
            selection.context.session == session && selection.context.sheetID == sheetID && selection.context.draft == draft
    }

    private func owns(_ receipt: Request, current: KeypadLookupContext?) -> Bool {
        guard receipt.generation == generation, let context, context == current else { return false }
        return sameQuery(receipt.context, context)
    }

    private func sameQuery(_ lhs: KeypadLookupContext, _ rhs: KeypadLookupContext) -> Bool {
        lhs.session == rhs.session && lhs.sheetID == rhs.sheetID && lhs.viewReceipt == rhs.viewReceipt &&
            lhs.number != nil && lhs.number == rhs.number
    }

    private static func failure(_ error: Error) -> KeypadLookupFailure {
        if let error = error as? KeypadLookupFailure { return error }
        if MyWorkErrors.isForbidden(error) { return .forbidden }
        if case .core(_, let raw)? = error as? MyWorkCoreError, raw.caseInsensitiveCompare("forbidden") == .orderedSame { return .forbidden }
        return .unavailable
    }
}
