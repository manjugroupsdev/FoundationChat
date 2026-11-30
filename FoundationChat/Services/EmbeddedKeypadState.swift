import Foundation

// MMS-328: ported from Aivida Airix eb1ecc5 (AX-296 lead workspace).

/// Modal receipts only; on MMS the existing DialerView (opened through
/// MyWorkCalls) remains the only outbound authority.
nonisolated struct EmbeddedKeypadState {
    enum Modal: Equatable { case none, keypad, filters, outcome, reschedule }
    private(set) var modal: Modal
    var hostVisible = false {
        didSet { if oldValue != hostVisible { invalidatePreparation() } }
    }
    private var actor: String?
    private var bound = false
    private var generation = 0
    private var preparation: Int?
    private var workActivated = false
    init(openOnEntry: Bool = false) { modal = openOnEntry ? .keypad : .none }
    var workAllowed = true
    var workVisible: Bool { hostVisible && modal == .none && workAllowed }
    var preparing: Bool { preparation != nil }
    mutating func resetWorkActivation() { workActivated = false }
    func viewReceipt() -> Int { generation }
    func ownsView(_ ticket: Int, actor value: String?) -> Bool {
        hostVisible && modal == .keypad && generation == ticket && actor == value && Self.hasActor(value)
    }
    mutating func bindActor(_ value: String?) -> Bool {
        if !bound { bound = true; actor = value; return false }
        guard actor != value else { return false }
        actor = value; modal = .none; invalidatePreparation()
        return true
    }
    mutating func request(_ value: Modal, callBusy: Bool = false) -> Bool {
        guard hostVisible, modal == .none, value != .none,
              !(value == .keypad && (callBusy || !Self.hasActor(actor))) else { return false }
        modal = value; return true
    }
    @discardableResult mutating func dismiss(_ value: Modal) -> Bool {
        guard modal == value else { return false }
        modal = .none
        if value == .keypad { invalidatePreparation() }
        return true
    }
    mutating func activateWorkOnce() -> Bool {
        guard workVisible, !workActivated else { return false }
        workActivated = true; return true
    }
    func viewLeaseWanted(automationArmed: Bool) -> Bool { automationArmed || (hostVisible && modal == .keypad) }
    mutating func beginPreparation(_ value: String?) -> Int? {
        guard hostVisible, modal == .keypad, Self.hasActor(value), actor == value, !preparing else { return nil }
        generation += 1; preparation = generation; return generation
    }
    func accepts(_ ticket: Int, actor value: String?) -> Bool {
        hostVisible && modal == .keypad && preparation == ticket && generation == ticket && Self.hasActor(value) && actor == value
    }
    mutating func finishPreparation(_ ticket: Int) { if preparation == ticket { preparation = nil } }
    private mutating func invalidatePreparation() { generation += 1; preparation = nil }
    private static func hasActor(_ value: String?) -> Bool {
        value?.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty == false
    }
}
