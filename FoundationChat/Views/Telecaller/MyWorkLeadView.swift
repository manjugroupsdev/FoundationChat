import SwiftUI

/// MMS-328: the customer behind a My Work row — the CURRENT Airix lead
/// workspace (Aivida-Airix-Ios eb1ecc5, AX-296), adapted for MMS like the
/// Android port (MyWorkLeadFragment). Compact header with Call (opens the MMS
/// dialer with the number filled in) and Save outcome, then the section bar:
/// Summary (review state, AI brief, details), Profile (read-only; MMS
/// real-estate fields), Calls, Call verification (read-only core
/// leads/getCallVerificationById, loaded only when picked) and History (saved
/// call outcomes). Call rows are read-only on MMS (no call-detail screen in
/// the app); there is no profile editor and no field-visit panel. Polls core
/// every 15 s while open and reloads 0 / 5 / 15 s after a call ends; an
/// account change retires the pane.
struct MyWorkLeadView: View {
    @Environment(AuthStore.self) private var authStore
    @ObservedObject private var calls = MyWorkCallMonitor.shared

    private let item: MissionItem
    @State private var store: MyWorkLeadStore?
    @State private var expanded: Set<String> = []
    @State private var outcomeRequest: OutcomeSheetRequest?
    @State private var dialRequest: MyWorkDialRequest?
    /// When Call was tapped here (to match the call that ends).
    @State private var callPlacedAt: Int64?
    /// The last dialer call this screen handled (snapshot seq), so each call ends once.
    @State private var handledCallSeq: Int64?
    @State private var visible = false
    @State private var outcomeSaved = false

    init(item: MissionItem) {
        self.item = item
    }

    private var state: MyWorkLeadUiState { store?.state ?? MyWorkLeadUiState() }
    private var lead: TimelineLead? { state.data?.lead }

    /// Outcome shows for an outcome-pending row or the viewer's open call review.
    private var outcomeTarget: OutcomeTarget? {
        outcomeSaved || state.requiresReopen ? nil : OutcomeTarget.forLead(item: item, timeline: state.data)
    }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 12) {
                if calls.snapshot.isLive {
                    MyWorkActiveCallBar(title: MyWorkActiveCallBar.title(calls.snapshot)) {
                        dialRequest = MyWorkCalls.showDialer()
                    }
                }
                if !state.requiresReopen { headerCard }
                if let error = state.errorText {
                    MyWorkInlineError(message: error)
                }
                if state.loading && state.data == nil {
                    ForEach(0..<3, id: \.self) { _ in MyWorkSkeletonCard() }
                }
                if let data = state.data, let store {
                    sectionNavigation(data, store: store)
                    sectionContent(data, store: store)
                }
            }
            .padding(.horizontal, 16)
            .padding(.top, 8)
            .padding(.bottom, 24)
        }
        .refreshable { await store?.refreshVisibleSection() }
        .background(Color.appScreenBackground.ignoresSafeArea())
        .navigationTitle("Customer")
        .navigationBarTitleDisplayMode(.inline)
        .toolbarBackground(Color.appElevatedSurface, for: .navigationBar)
        .toolbarBackground(.visible, for: .navigationBar)
        .sheet(item: $outcomeRequest) { request in
            CallOutcomeSheet(target: request.target, source: CoreOutcomeSource(auth: authStore)) { receipt in
                guard store?.canUsePane() == true else { return }
                Floater.shared.success(OutcomeRules.savedMessage(receipt))
                outcomeSaved = true
                store?.load()
            }
        }
        .navigationDestination(item: $dialRequest) { request in
            DialerView(initialNumber: request.number)
        }
        .onChange(of: calls.snapshot) { _, _ in handleCallIfVisible() }
        .onChange(of: authStore.currentSession?.token) { _, _ in primarySessionChanged() }
        .onChange(of: authStore.currentSession?.user.staffId) { _, _ in primarySessionChanged() }
        .onAppear {
            visible = true
            MyWorkCallMonitor.shared.attach()
            handleCallIfVisible()
        }
        .onDisappear { visible = false; store?.pauseSection() }
        .task {
            if store == nil {
                let auth = authStore
                store = MyWorkLeadStore(
                    source: CoreMyWorkSource(auth: auth),
                    leadId: MyWorkFormat.leadId(item) ?? "",
                    session: { MyWorkSessionIdentity.live(auth) }
                )
            }
            // web: the lead pane polls every 15 s while open (the task ends when covered).
            while !Task.isCancelled {
                store?.load()
                try? await Task.sleep(nanoseconds: UInt64(MyWorkLeadStore.pollMs) * 1_000_000)
            }
        }
    }

    // MARK: - Sections

    private func sectionNavigation(_ data: LeadTimelineData, store: MyWorkLeadStore) -> some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 6) {
                ForEach(LeadWorkspaceSection.allCases) { section in
                    Button {
                        store.selectSection(section)
                    } label: {
                        Text(section == .calls ? "Calls (\(data.totalCalls))" : section.rawValue)
                            .font(.subheadline.weight(.semibold)).fixedSize(horizontal: true, vertical: false)
                            .padding(.horizontal, 12).frame(minHeight: 48)
                            .foregroundStyle(store.section == section ? MconnectButtonStyle.primaryColor : Color.appSecondaryText)
                            .background(store.section == section ? MconnectButtonStyle.primaryColor.opacity(0.10) : .clear,
                                in: RoundedRectangle(cornerRadius: 8, style: .continuous))
                    }.buttonStyle(.plain)
                        .accessibilityAddTraits(store.section == section ? .isSelected : [])
                }
            }
        }.accessibilityLabel("Customer sections")
    }

    @ViewBuilder private func sectionContent(_ data: LeadTimelineData, store: MyWorkLeadStore) -> some View {
        switch store.section {
        case .summary:
            let call = LeadWorkspaceReview.call(data, entryID: item.callEntryId)
            if let banner = LeadWorkspaceReview.banner(item.reviewStatus, call: call) {
                VStack(alignment: .leading, spacing: 6) {
                    Label(banner.title, systemImage: "sparkles").font(.subheadline.weight(.semibold))
                    Text(banner.description).font(.subheadline).foregroundStyle(Color.appSecondaryText)
                }.frame(maxWidth: .infinity, alignment: .leading).padding(16)
                    .background(Color.appElevatedSurface, in: RoundedRectangle(cornerRadius: 12, style: .continuous))
            }
            if let summary = MyWorkFormat.nonBlank(call?.summary) ?? (data.calls.isEmpty ? data.summary : nil) {
                aiCard(summary: summary, action: call?.aiAction.map(Self.suggestedLine))
            }
            let details = MyWorkLeadFormat.details(data)
            if !details.isEmpty { detailsCard(details) }
        case .profile:
            if let profile = data.profile, !profile.filled.isEmpty { profileCard(profile) }
            else { Text("No profile details captured yet.").foregroundStyle(Color.appSecondaryText) }
        case .calls:
            if data.calls.isEmpty { Text("No calls yet").foregroundStyle(Color.appSecondaryText) }
            ForEach(Array(data.calls.prefix(MyWorkLeadFormat.maxCalls).enumerated()), id: \.offset) { _, call in
                MyWorkCallHistoryRow(call: call)
            }
        case .verification:
            LeadVerificationPanel(store: store.verification)
        case .history:
            outcomeHistory(data)
        }
    }

    private static func suggestedLine(_ action: String) -> String {
        "Suggested: " + MyWorkFormat.capitalizedFirst(action.replacingOccurrences(of: "_", with: " ").lowercased())
    }

    private func outcomeHistory(_ data: LeadTimelineData) -> some View {
        let rows = LeadOutcomeHistory.rows(data.calls)
        return VStack(alignment: .leading, spacing: 12) {
            if rows.isEmpty {
                VStack(alignment: .leading, spacing: 8) {
                    Label("No saved call outcomes", systemImage: "clock").font(.headline)
                    Text("No saved outcome is present in the available call history. AI suggestions are not saved decisions.")
                        .font(.subheadline).foregroundStyle(Color.appSecondaryText)
                }.frame(maxWidth: .infinity, alignment: .leading).padding(16)
                    .background(Color.appElevatedSurface, in: RoundedRectangle(cornerRadius: 12))
            }
            ForEach(Array(rows.enumerated()), id: \.offset) { _, row in
                VStack(alignment: .leading, spacing: 8) {
                    Label(MyWorkFormat.outcomeLabel(row.outcome) ?? row.outcome.replacingOccurrences(of: "_", with: " "), systemImage: "checkmark.circle")
                        .font(.headline)
                    if let at = row.savedAt { Text("Saved · \(MyWorkFormat.clock(at))").font(.subheadline) }
                    if let at = row.callAt { Text("Call · \(MyWorkFormat.clock(at))").font(.subheadline) }
                    if let staff = row.savedBy { Text("Saved by \(staff)").font(.subheadline) }
                    if let notes = row.notes { Text(notes).font(.body).fixedSize(horizontal: false, vertical: true) }
                }.frame(maxWidth: .infinity, alignment: .leading).padding(16)
                    .background(Color.appElevatedSurface, in: RoundedRectangle(cornerRadius: 12))
            }
        }
    }

    // MARK: - Header

    private var headerCard: some View {
        let name = MyWorkLeadFormat.name(lead, item: item)
        return VStack(alignment: .leading, spacing: 14) {
            HStack(alignment: .center, spacing: 12) {
                MyWorkAvatar(initial: MyWorkLeadFormat.initial(name), size: 52)
                VStack(alignment: .leading, spacing: 3) {
                    Text(name)
                        .font(.system(size: 17, weight: .semibold))
                        .foregroundStyle(Color.appPrimaryText)
                        .lineLimit(2)
                    if let org = MyWorkLeadFormat.orgLine(lead, item: item) {
                        Text(org)
                            .font(.system(size: 13, weight: .medium))
                            .foregroundStyle(Color.appSecondaryText)
                            .lineLimit(1)
                    }
                    Text(MyWorkLeadFormat.codeLine(lead, item: item))
                        .font(.system(size: 12, weight: .medium))
                        .foregroundStyle(Color.appTertiaryText)
                        .lineLimit(1)
                }
                .frame(maxWidth: .infinity, alignment: .leading)
            }
            MyWorkChipFlow(chips: MyWorkLeadFormat.headerChips(lead, item: item, nowMs: MyWorkFormat.nowMillis()))
            let canCall = MyWorkLeadFormat.canCall(lead, item: item)
            let target = outcomeTarget
            if canCall || target != nil {
                HStack(spacing: 40) {
                    if canCall {
                        VStack(spacing: 6) {
                            MyWorkCallButton(size: 64, accessibilityName: name) { call() }
                            Text("Call")
                                .font(.system(size: 13, weight: .semibold))
                                .foregroundStyle(Color.appSecondaryText)
                        }
                    }
                    if let target {
                        MyWorkOutcomeButton { outcomeRequest = OutcomeSheetRequest(target: target) }
                    }
                }
                .frame(maxWidth: .infinity)
            }
        }
        .myWorkCard()
    }

    private func aiCard(summary: String, action: String?) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            Label("AI brief", systemImage: "sparkles")
                .font(.system(size: 13, weight: .semibold))
                .foregroundStyle(MyWorkPalette.brand)
            Text(summary)
                .font(.system(size: 14))
                .foregroundStyle(Color.appPrimaryText)
                .fixedSize(horizontal: false, vertical: true)
            if let action {
                Text(action)
                    .font(.system(size: 12, weight: .semibold))
                    .foregroundStyle(Color.appSecondaryText)
            }
        }
        .myWorkCard()
    }

    /// Read-only: saved staff values vs AI suggestions (no editor on MMS).
    private func profileCard(_ profile: LeadProfileSnapshot) -> some View {
        VStack(alignment: .leading, spacing: 12) {
            Label("Profile", systemImage: "person.text.rectangle")
                .font(.system(size: 15, weight: .semibold))
                .foregroundStyle(Color.appPrimaryText)
            Text("Saved staff details and available suggestions")
                .font(.system(size: 13))
                .foregroundStyle(Color.appSecondaryText)
            ForEach(profile.filled, id: \.field.key) { entry in
                VStack(alignment: .leading, spacing: 3) {
                    HStack(spacing: 6) {
                        Text(entry.field.label)
                        if entry.value.origin == .manual { Text("· Staff edited") }
                        else if entry.value.origin == .ai { Text("· AI suggestion") }
                        else if entry.value.origin == .suggested { Text("· Suggested") }
                    }
                    .font(.system(size: 12, weight: .medium))
                    .foregroundStyle(Color.appTertiaryText)
                    Text(entry.value.text)
                        .font(.system(size: 14))
                        .foregroundStyle(Color.appPrimaryText)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .myWorkCard()
    }

    private func detailsCard(_ details: [MyWorkLeadFormat.Detail]) -> some View {
        VStack(alignment: .leading, spacing: 0) {
            ForEach(Array(details.enumerated()), id: \.offset) { index, detail in
                let open = expanded.contains(detail.label)
                VStack(alignment: .leading, spacing: 2) {
                    Text(detail.label)
                        .font(.system(size: 12, weight: .medium))
                        .foregroundStyle(Color.appTertiaryText)
                    Text(detail.value)
                        .font(.system(size: 14))
                        .foregroundStyle(Color.appPrimaryText)
                        .lineLimit(detail.isLong && !open ? MyWorkLeadFormat.clampedLines : nil)
                        .fixedSize(horizontal: false, vertical: true)
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(.vertical, 8)
                .contentShape(Rectangle())
                .onTapGesture {
                    guard detail.isLong else { return }
                    withAnimation(.easeInOut(duration: 0.2)) {
                        if open { expanded.remove(detail.label) } else { expanded.insert(detail.label) }
                    }
                }
                .accessibilityHint(detail.isLong ? (open ? "Collapse" : "Expand") : "")
                if index != details.count - 1 {
                    Divider()
                }
            }
        }
        .myWorkCard()
    }

    // MARK: - Call

    private func call() {
        guard store?.canUsePane() == true else { return }
        let request = MyWorkCallRequest(
            leadId: lead?.id ?? MyWorkFormat.leadId(item),
            knownPhone: lead?.mobileNumber ?? item.phone,
            displayName: lead?.contactName ?? item.clientName,
            isFollowUp: MyWorkFormat.isFollowUp(item)
        )
        guard let dial = MyWorkCalls.dial(request) else { return }
        callPlacedAt = MyWorkFormat.nowMillis()
        dialRequest = dial
    }

    private func primarySessionChanged() {
        store?.bindSession()
        if state.requiresReopen {
            outcomeRequest = nil
            callPlacedAt = nil
        }
    }

    /// A dialer call ended (seen once per call, only while this screen shows):
    /// reload at 0 / 5 / 15 s; a call placed from here that was answered
    /// opens the outcome right away (web flow).
    private func handleCallIfVisible() {
        guard visible, let store, store.canUsePane() else { return }
        let snapshot = calls.snapshot
        guard snapshot.phase == .ended, snapshot.seq != handledCallSeq else { return }
        handledCallSeq = snapshot.seq
        store.onCallEnded()
        guard let placedAt = callPlacedAt else { return }
        callPlacedAt = nil
        guard MyWorkCallTracker.isPlaced(snapshot, placedAt: placedAt, leadId: lead?.id ?? MyWorkFormat.leadId(item)),
              snapshot.answeredAt != nil else { return }
        let target = (item.kind != "call_review" ? OutcomeTarget.from(item) : nil)
            ?? lead.map(OutcomeTarget.forLead)
        if let target { outcomeRequest = OutcomeSheetRequest(target: target) }
    }
}

/// One past call: direction, time, status · talk/ring · agent, outcome chips
/// and the AI summary. Read-only on MMS (Airix opens a call-detail screen).
private struct MyWorkCallHistoryRow: View {
    let call: TimelineCall

    var body: some View {
        let answered = CallTalkTime.isAnswered(call)
        let tint = answered ? MyWorkPalette.success : MyWorkPalette.error
        HStack(alignment: .top, spacing: 12) {
            Image(systemName: icon)
                .font(.system(size: 14, weight: .semibold))
                .foregroundStyle(tint)
                .frame(width: 34, height: 34)
                .background(tint.opacity(0.12), in: Circle())
            VStack(alignment: .leading, spacing: 4) {
                Text(CallTalkTime.title(call))
                    .font(.system(size: 14, weight: .semibold))
                    .foregroundStyle(Color.appPrimaryText)
                    .lineLimit(2)
                Text(CallTalkTime.meta(call))
                    .font(.system(size: 12, weight: .medium))
                    .foregroundStyle(Color.appSecondaryText)
                    .lineLimit(1)
                MyWorkChipFlow(chips: CallTalkTime.chips(call))
                if let summary = MyWorkFormat.nonBlank(call.summary) {
                    Text(summary)
                        .font(.system(size: 13))
                        .foregroundStyle(Color.appPrimaryText)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .myWorkCard()
        .accessibilityElement(children: .combine)
    }

    private var icon: String {
        switch CallTalkTime.directionLabel(call) {
        case "Incoming": return "phone.arrow.down.left"
        case "Outgoing": return "phone.arrow.up.right"
        default: return "phone"
        }
    }
}
