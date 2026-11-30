import Foundation

// MMS-328: ported from Aivida Airix eb1ecc5 tests and adapted to the MMS layers.

@main struct EmbeddedKeypadStateTests {
    static func main() {
        var count = 0
        func check(_ value: Bool, _ message: String) { precondition(value, message); count += 1 }
        var state = EmbeddedKeypadState(openOnEntry: true)
        _ = state.bindActor("a"); state.hostVisible = true
        var queueStarts = 0; var claims = 0
        let armed = true
        for _ in 0..<3 {
            if state.activateWorkOnce() { queueStarts += 1 }
            if state.workVisible && armed { claims += 1 }
        }
        check(queueStarts == 0 && claims == 0, "cold keypad must not load hidden work or claim")
        check(state.viewLeaseWanted(automationArmed: false), "visible keypad uses parent lease")
        state.dismiss(.keypad)
        for _ in 0..<3 { if state.activateWorkOnce() { queueStarts += 1 } }
        check(queueStarts == 1, "queue starts once after actual visibility")
        check(state.request(.keypad), "open keypad")
        check(!state.workVisible && armed, "coverage pauses visibility without changing armed policy")
        check(!state.request(.filters), "one modal")
        let first = state.beginPreparation("a")!
        check(state.beginPreparation("a") == nil, "double tap coalesced")
        state.dismiss(.keypad)
        check(!state.accepts(first, actor: "a"), "dismiss invalidates delayed callback")
        check(state.request(.outcome), "outcome can open after dismissal")
        check(!state.dismiss(.keypad) && state.modal == .outcome, "old dismissal cannot replace outcome draft")
        state.dismiss(.outcome)
        _ = state.request(.keypad)
        let second = state.beginPreparation("a")!
        state.finishPreparation(first)
        check(state.preparing && !state.accepts(first, actor: "a"), "old receipt cannot finish new preparation")
        state.hostVisible = false
        check(!state.accepts(second, actor: "a"), "background cannot issue new call")
        state.hostVisible = true
        check(!state.accepts(second, actor: "a"), "returning foreground cannot revive backgrounded preparation")
        check(state.bindActor("b") && !state.accepts(second, actor: "b"), "actor switch invalidates callback and modal")
        check(!state.activateWorkOnce(), "do not reinitialize work/catalogue on modal cycle")
        _ = state.request(.keypad)
        let valid = state.beginPreparation("b")!
        var dispatches = 0
        if state.accepts(valid, actor: "b") { dispatches += 1 }
        state.finishPreparation(valid)
        check(dispatches == 1, "valid control dispatches once")
        state.dismiss(.keypad)
        check(!state.viewLeaseWanted(automationArmed: false), "dismissed manual presentation releases only its view lease")
        check(state.viewLeaseWanted(automationArmed: true), "existing automation lease policy preserved")
        _ = state.request(.keypad)
        let oldConfig = state.viewReceipt()
        state.dismiss(.keypad)
        _ = state.request(.keypad)
        check(!state.ownsView(oldConfig, actor: "b"), "old config cannot repaint reopened sheet")
        check(state.ownsView(state.viewReceipt(), actor: "b"), "fresh same-actor view receipt")
        state.hostVisible = false
        check(!state.ownsView(state.viewReceipt(), actor: "b"), "hidden config cannot load/register")
        let hiddenConfig = state.viewReceipt()
        state.hostVisible = true
        check(!state.ownsView(oldConfig, actor: "b"), "old config remains stale after foreground return")
        check(!state.ownsView(hiddenConfig, actor: "b"), "hidden receipt cannot revive on foreground return")
        check(state.ownsView(state.viewReceipt(), actor: "b"), "current foreground can obtain a new receipt")

        var callOnly = EmbeddedKeypadState(openOnEntry: true)
        _ = callOnly.bindActor("caller")
        callOnly.hostVisible = true
        callOnly.workAllowed = false
        callOnly.dismiss(.keypad)
        var hiddenReads = 0
        for _ in 0..<4 { if callOnly.activateWorkOnce() { hiddenReads += 1 } }
        check(hiddenReads == 0 && !callOnly.workVisible, "call-only entry never claims queue IAM on close")
        check(callOnly.request(.keypad), "queue denial does not deny legitimate keypad presentation")
        let manual = callOnly.beginPreparation("caller")!
        check(callOnly.accepts(manual, actor: "caller"), "call-only manual path retains original actor")
        callOnly.finishPreparation(manual)
        callOnly.dismiss(.keypad)
        callOnly.workAllowed = true
        check(callOnly.activateWorkOnce(), "later actual queue permission can activate work once")
        check(!callOnly.activateWorkOnce(), "queue activation remains single-shot")

        var blank = EmbeddedKeypadState()
        blank.hostVisible = true
        _ = blank.bindActor(" \n")
        check(!blank.request(.keypad), "blank actor cannot open a new calling presentation")

        var modals = EmbeddedKeypadState()
        _ = modals.bindActor("staff"); modals.hostVisible = true
        check(modals.request(.filters) && !modals.workVisible, "filters pause work visibility")
        check(!modals.request(.reschedule), "reschedule cannot replace an existing filter draft")
        check(modals.dismiss(.filters) && modals.request(.reschedule), "reschedule opens after real dismissal")
        check(!modals.dismiss(.outcome) && modals.modal == .reschedule, "late outcome dismissal preserves reschedule")
        var edited = EmbeddedKeypadState(openOnEntry: true)
        _ = edited.bindActor("a"); edited.hostVisible = true
        let oldView = edited.viewReceipt()
        let edit = KeypadNumberEdit.replace(KeypadEditState(text: "1234", selectionStart: 1, selectionEnd: 3), with: "9")
        check(edit == KeypadEditState(text: "194", selectionStart: 2, selectionEnd: 2), "native edit uses selected range")
        check(!edited.preparing && !edited.workVisible, "editing cannot prepare a call or load covered work")
        _ = edited.bindActor("b")
        check(!edited.ownsView(oldView, actor: "b"), "late old actor edit receipt is rejected")
        print("EmbeddedKeypadStateTests: \(count) checks passed")
    }
}
