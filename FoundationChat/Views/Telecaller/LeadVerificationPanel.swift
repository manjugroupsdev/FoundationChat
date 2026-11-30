import SwiftUI

// MMS-328: ported from Aivida Airix eb1ecc5. Read-only; MMS has no call-detail
// screen in the app, so call cards don't open one (Android parity).
struct LeadVerificationPanel: View {
    let store: LeadVerificationStore
    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            switch store.state.status {
            case .idle, .loading:
                MyWorkSkeletonCard()
                Text("Getting saved call feedback and outcomes…").font(.subheadline).foregroundStyle(Color.appSecondaryText)
            case .unavailable, .forbidden:
                MyWorkInlineError(message: store.state.message ?? "Call verification isn't available.")
                Button("Try again") { store.activate(force: true) }.buttonStyle(.mconnect(.secondary, size: .medium))
            case .ready:
                if let data = store.state.data {
                    if data.calls.isEmpty && data.legacy.isEmpty {
                        block("No call verification yet") { Text("Saved feedback and outcomes will appear here after a call is reviewed.") }
                    }
                    ForEach(data.calls) { call in callCard(call) }
                    ForEach(data.legacy) { row in
                        block("Imported outcome") {
                            Text([row.kind, row.status].compactMap { $0?.replacingOccurrences(of: "_", with: " ") }.joined(separator: " · ")).fontWeight(.semibold)
                            Text(row.notes ?? "No notes recorded")
                            if let due = row.dueDate { field("Due date", due) }
                            if let staff = row.staff { field("Entered by", staff) }
                        }
                    }
                }
            }
        }
        .onAppear { store.activate() }
        .onDisappear { store.deactivate() }
        .onChange(of: store.state.status) { _, status in if status == .idle { store.resumeIfVisible() } }
    }
    private func callCard(_ call: VerifiedCall) -> some View {
        block("Call verification") {
            Text([call.status, call.agent].compactMap { $0 }.joined(separator: " · ")).fontWeight(.semibold)
            if let at = call.at {
                Text(Date(timeIntervalSince1970: Double(at) / 1000), format: .dateTime.day().month().hour().minute())
                    .font(.caption).foregroundStyle(Color.appSecondaryText)
            }
            if let seconds = call.talkSeconds { field("Talk time", "\(seconds / 60)m \(seconds % 60)s") }
            field("AI feedback", call.feedback ?? "AI feedback isn't available for this call.")
            if let outcome = call.confirmedOutcome {
                field("Confirmed outcome", MyWorkFormat.outcomeLabel(outcome) ?? outcome.replacingOccurrences(of: "_", with: " "))
                if let notes = call.confirmedNotes { field("Staff decision", notes) }
                if let staff = call.confirmedBy { field("Confirmed by", staff) }
                if let due = call.followupDate { field("Follow-up due", [due, call.followupStatus].compactMap { $0 }.joined(separator: " · ")) }
            }
            if !call.objections.isEmpty { field("Objections", call.objections.joined(separator: " · ")) }
            if call.feedback == nil, let preview = call.transcriptPreview { field("Transcript preview", preview) }
        }
    }
    private func field(_ title: String, _ value: String) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(title).font(.caption.weight(.semibold)).foregroundStyle(Color.appSecondaryText)
            Text(value).font(.subheadline).foregroundStyle(Color.appPrimaryText).textSelection(.enabled)
        }
    }
    private func block<Content: View>(_ title: String, @ViewBuilder content: () -> Content) -> some View {
        VStack(alignment: .leading, spacing: 12) {
            Text(title).font(.headline).foregroundStyle(Color.appPrimaryText)
            content().foregroundStyle(Color.appSecondaryText)
        }.frame(maxWidth: .infinity, alignment: .leading).padding(16)
            .background(Color.appElevatedSurface, in: RoundedRectangle(cornerRadius: 12, style: .continuous))
    }
}
