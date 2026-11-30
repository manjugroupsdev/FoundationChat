import SwiftUI

/// Opens the outcome sheet for one target (`.sheet(item:)`).
struct OutcomeSheetRequest: Identifiable {
    let id = UUID()
    let target: OutcomeTarget
}

/// MMS-328: the call outcome sheet (Android ui/telecaller/outcome/
/// CallOutcomeSheet.kt, ported from Airix). One tap picks the result (the AI
/// suggestion is pre-picked when it is an MMS card), a few fields appear for
/// it, Save runs the web's call order (OutcomeSaver). SV / CP open the app's
/// own create-site-visit / create-CP-visit screens unchanged; once the visit
/// exists the outcome saves with its id. `onSaved` gets the receipt so the
/// caller refreshes.
struct CallOutcomeSheet: View {
    @Environment(\.dismiss) private var dismiss

    let target: OutcomeTarget
    let onSaved: (OutcomeReceipt) -> Void
    private let source: any OutcomeSource

    @State private var draft: OutcomeDraft?
    @State private var slots: [FollowUpSlot]?
    @State private var slotsStatus: String?
    @State private var slotsTask: Task<Void, Never>?
    @State private var error: String?
    @State private var saving = false
    @State private var didPrepick = false
    /// The SV / CP create screen open for this outcome.
    @State private var creating: OutcomeFlow?
    /// The visit was created: save the outcome once its screen has closed.
    @State private var saveAfterCreate = false

    init(target: OutcomeTarget, source: any OutcomeSource, onSaved: @escaping (OutcomeReceipt) -> Void) {
        self.target = target
        self.source = source
        self.onSaved = onSaved
    }

    private var flows: [OutcomeFlow] { OutcomeRules.visibleFlows() }

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 18) {
                    VStack(alignment: .leading, spacing: 4) {
                        Text(target.customerName)
                            .font(.system(size: 17, weight: .semibold))
                            .foregroundStyle(Color.appPrimaryText)
                        if let ai = OutcomeRules.aiSuggestionLine(target) {
                            Label(ai, systemImage: "sparkles")
                                .font(.system(size: 13, weight: .semibold))
                                .foregroundStyle(MyWorkPalette.brand)
                        }
                    }
                    if target.aiPending {
                        Label(OutcomeRules.aiLockMessage, systemImage: "lock")
                            .font(.system(size: 13, weight: .medium))
                            .foregroundStyle(MyWorkPalette.warning)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                    section("What happened?") {
                        MyWorkFlowLayout(spacing: 8) {
                            ForEach(flows) { flow in
                                MyWorkChoicePill(title: flow.label, isActive: draft?.flow == flow) { choose(flow) }
                                    .disabled(target.aiPending || saving)
                            }
                        }
                        if let hint = draft?.flow.hint, !hint.isEmpty {
                            Text(hint)
                                .font(.system(size: 12, weight: .medium))
                                .foregroundStyle(Color.appSecondaryText)
                        }
                    }
                    if let draft {
                        form(draft)
                    }
                    if let error {
                        MyWorkInlineError(message: error)
                    }
                }
                .padding(16)
            }
            .dismissKeyboardOnScroll()
            .background(Color.appScreenBackground.ignoresSafeArea())
            .safeAreaInset(edge: .bottom) {
                // Save shows once a result is picked. SV / CP save themselves
                // once the visit is created; Save shows then only to retry.
                if let draft, !OutcomeRules.isVisit(draft.flow) || draft.visitSummary != nil {
                    Button {
                        save()
                    } label: {
                        ButtonLoadingLabel("Save outcome", loading: saving, loadingTitle: "Saving…",
                                           font: .system(size: 16, weight: .semibold))
                    }
                    .buttonStyle(.mconnect(.cta))
                    .disabled(saving || target.aiPending)
                    .padding(.horizontal, 16)
                    .padding(.vertical, 12)
                    .background(Color.appElevatedSurface)
                }
            }
            .navigationTitle("Call outcome")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Cancel") { dismiss() }
                        .disabled(saving)
                }
            }
        }
        .presentationDetents([.medium, .large])
        .interactiveDismissDisabled(saving)
        .sheet(item: $creating, onDismiss: {
            guard saveAfterCreate else { return }
            saveAfterCreate = false
            save()
        }) { flow in
            createScreen(flow)
        }
        .onAppear { prepick() }
        .onDisappear { slotsTask?.cancel() }
    }

    // MARK: - Form

    @ViewBuilder
    private func form(_ d: OutcomeDraft) -> some View {
        if d.flow == .followUp {
            section("Call back on") {
                DatePicker(
                    "Call back on",
                    selection: Binding(
                        get: { MyWorkFormat.dayDate(d.followUpDate) ?? Date() },
                        set: { pickDay(MyWorkFormat.dayKey(of: $0)) }
                    ),
                    in: todayStart()...,
                    displayedComponents: .date
                )
                .labelsHidden()
                .datePickerStyle(.compact)
                .environment(\.timeZone, MyWorkFormat.ist)
                .accessibilityValue(d.followUpDate.map(OutcomeRules.prettyDay) ?? "")
            }
            section("Time") {
                if let slotsStatus {
                    Text(slotsStatus)
                        .font(.system(size: 12, weight: .medium))
                        .foregroundStyle(Color.appSecondaryText)
                }
                let free = OutcomeRules.freeSlots(slots ?? [], day: d.followUpDate ?? "", nowMs: MyWorkFormat.nowMillis())
                if !free.isEmpty {
                    ScrollView(.horizontal, showsIndicators: false) {
                        HStack(spacing: 8) {
                            ForEach(free, id: \.time) { slot in
                                MyWorkChoicePill(title: slot.label, isActive: d.followUpTime == slot.time) {
                                    draft?.followUpTime = slot.time
                                    error = nil
                                }
                            }
                        }
                        .padding(.vertical, 1)
                    }
                }
            }
            section("Priority") {
                HStack(spacing: 8) {
                    ForEach(FollowUpPriority.allCases, id: \.self) { priority in
                        MyWorkChoicePill(title: priority.label, isActive: d.priority == priority) {
                            draft?.priority = priority
                        }
                    }
                }
            }
        }
        if d.flow == .notInterested {
            notInterestedBlock(d)
        }
        if OutcomeRules.isVisit(d.flow) {
            visitBlock(d)
        }
        if let hint = OutcomeRules.notesHint(d) {
            MyWorkTextField(prompt: hint, text: Binding(
                get: { draft?.notes ?? "" },
                set: { draft?.notes = $0; error = nil }
            ))
        }
    }

    /// MMS Not Interested (web NotInterested dialog): a different property,
    /// or another reason with notes (the notes box below).
    @ViewBuilder
    private func notInterestedBlock(_ d: OutcomeDraft) -> some View {
        section("Reason") {
            MyWorkFlowLayout(spacing: 8) {
                ForEach(NotInterestedMode.allCases, id: \.self) { mode in
                    MyWorkChoicePill(title: mode.label, isActive: d.niMode == mode) {
                        draft?.niMode = mode
                        error = nil
                    }
                }
            }
        }
        if d.niMode == .differentProperty {
            section("Preferred property type") {
                MyWorkFlowLayout(spacing: 8) {
                    ForEach(MmsNotInterested.propertyTypes, id: \.self) { type in
                        MyWorkChoicePill(title: type, isActive: d.niPropertyType == type) {
                            draft?.niPropertyType = type
                            error = nil
                        }
                    }
                }
            }
            section("Preferred locations (optional)") {
                MyWorkTextField(prompt: "Separate with commas", text: Binding(
                    get: { draft?.niLocations ?? "" },
                    set: { draft?.niLocations = $0; error = nil }
                ), multiline: false)
            }
            section("Payment type (optional)") {
                MyWorkFlowLayout(spacing: 8) {
                    ForEach(MmsNotInterested.paymentTypes, id: \.self) { type in
                        // Optional: tapping the chosen one clears it (web toggle).
                        MyWorkChoicePill(title: type, isActive: d.niPaymentType == type) {
                            draft?.niPaymentType = draft?.niPaymentType == type ? "" : type
                        }
                    }
                }
            }
            section("Budget") {
                MyWorkFlowLayout(spacing: 8) {
                    ForEach(MmsNotInterested.budgetRanges, id: \.self) { range in
                        MyWorkChoicePill(title: range, isActive: d.niBudget == range) {
                            draft?.niBudget = range
                            error = nil
                        }
                    }
                    MyWorkChoicePill(
                        title: MmsNotInterested.customBudgetLabel,
                        isActive: d.niBudget == MmsNotInterested.customBudget
                    ) {
                        draft?.niBudget = MmsNotInterested.customBudget
                        error = nil
                    }
                }
                if d.niBudget == MmsNotInterested.customBudget {
                    MyWorkTextField(prompt: "Customer's budget", text: Binding(
                        get: { draft?.niCustomBudget ?? "" },
                        set: { draft?.niCustomBudget = $0; error = nil }
                    ), multiline: false)
                }
            }
        }
    }

    // MARK: - SV / CP (the app's own create screens, unchanged)

    private func visitBlock(_ d: OutcomeDraft) -> some View {
        let noun = OutcomeRules.visitNoun(d.flow)
        return VStack(alignment: .leading, spacing: 10) {
            Text(d.visitSummary ?? OutcomeRules.visitPrompt(d.flow))
                .font(.system(size: 13, weight: .medium))
                .foregroundStyle(d.visitSummary == nil ? Color.appSecondaryText : MyWorkPalette.success)
                .fixedSize(horizontal: false, vertical: true)
            Button(d.visitSummary == nil ? "Create \(noun)" : "Created") {
                MyWorkKeyboard.dismiss()
                creating = d.flow
            }
            .buttonStyle(.mconnect(.primary, size: .medium))
            .disabled(d.visitSummary != nil || saving)
        }
    }

    @ViewBuilder
    private func createScreen(_ flow: OutcomeFlow) -> some View {
        if flow == .sv {
            MyWorkCreateSiteVisitScreen(
                onCreated: { creating = nil },
                onCreatedVisit: { response in svCreated(response) }
            )
            .appLibraryNativeSheet([.large])
        } else {
            MyWorkCreateCpVisitScreen(
                // "CP visit already exists" is not a new visit: close, keep the outcome open.
                onCreated: { creating = nil },
                onOpenExisting: { _ in creating = nil },
                onCreatedVisit: { visitId in cpCreated(visitId) }
            )
            .appFormActivity()
            .appLibraryNativeSheet([.height(720), .large])
            .presentationBackground(Color.appElevatedSurface)
        }
    }

    /// SV: the created site visit, else the out-of-station GM handoff (Android VisitBookingHost).
    private func svCreated(_ response: CreateSiteVisitResponse) {
        let siteVisitId = MyWorkFormat.nonBlank(response.siteVisitId)
        let handoffId = MyWorkFormat.nonBlank(response.handoffId)
        guard draft?.flow == .sv, siteVisitId != nil || handoffId != nil else { return }
        draft?.createdSiteVisitId = siteVisitId
        draft?.createdHandoffId = handoffId
        draft?.visitSummary = siteVisitId != nil ? "Site visit created." : "Out-of-station GM handoff requested."
        error = nil
        saveAfterCreate = true
    }

    private func cpCreated(_ visitId: String) {
        guard draft?.flow == .cpVisit, let id = MyWorkFormat.nonBlank(visitId) else { return }
        draft?.createdVisitId = id
        draft?.visitSummary = "CP visit created."
        error = nil
        saveAfterCreate = true
    }

    private func section<Content: View>(_ title: String, @ViewBuilder content: () -> Content) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            MyWorkSectionTitle(title: title)
            content()
        }
    }

    // MARK: - Logic

    /// Pre-picks the AI suggestion when it is an MMS card (once).
    private func prepick() {
        guard !didPrepick, draft == nil, !target.aiPending else { return }
        guard let suggested = OutcomeRules.suggestedFlow(target.aiSuggestedOutcome), flows.contains(suggested) else { return }
        didPrepick = true
        choose(suggested)
    }

    private func choose(_ flow: OutcomeFlow) {
        guard !target.aiPending, !saving, draft?.flow != flow else { return }
        let notes = draft?.notes ?? ""
        if flow == .followUp {
            draft = OutcomeDraft(flow: flow, followUpDate: OutcomeRules.tomorrow(nowMs: MyWorkFormat.nowMillis()), notes: notes)
            loadSlots()
        } else {
            draft = OutcomeDraft(flow: flow, notes: notes)
        }
        error = nil
    }

    private func pickDay(_ day: String) {
        guard draft?.followUpDate != day else { return }
        draft?.followUpDate = day
        draft?.followUpTime = nil
        loadSlots()
    }

    private func todayStart() -> Date {
        MyWorkFormat.dayDate(MyWorkFormat.dayKey(MyWorkFormat.nowMillis())) ?? Date()
    }

    private func loadSlots() {
        guard let day = draft?.followUpDate else { return }
        slotsTask?.cancel()
        slots = nil
        slotsStatus = "Loading free times…"
        let leadId = target.leadId
        slotsTask = Task {
            guard let staff = await source.staffId() else {
                slotsStatus = "No free time on this day. Pick another day."
                return
            }
            do {
                let loaded = try await source.availableSlots(FollowUpSlotsRequest(
                    assignedToStaffId: staff, dueDate: day, leadId: leadId
                ))
                guard !Task.isCancelled, draft?.followUpDate == day else { return }
                showSlots(loaded, day: day)
            } catch is CancellationError {
                return
            } catch {
                guard !Task.isCancelled, draft?.followUpDate == day else { return }
                let detail = (error as? LocalizedError)?.errorDescription ?? "network"
                slotsStatus = "Couldn't load free times (\(detail)). Pick another day to retry."
            }
        }
    }

    private func showSlots(_ loaded: [FollowUpSlot], day: String) {
        slots = loaded
        let free = OutcomeRules.freeSlots(loaded, day: day, nowMs: MyWorkFormat.nowMillis())
        guard let first = free.first else {
            slotsStatus = "No free time on this day. Pick another day."
            draft?.followUpTime = nil
            return
        }
        slotsStatus = "\(free.count) free times · scroll for more"
        if let selected = draft?.followUpTime, free.contains(where: { $0.time == selected }) { return }
        draft?.followUpTime = first.time
    }

    private func save() {
        guard let d = draft, !saving else { return }
        MyWorkKeyboard.dismiss()
        saving = true
        error = nil
        Task {
            let result = await OutcomeSaver(source: source).save(target, d)
            saving = false
            switch result {
            case .saved(let receipt):
                dismiss()
                onSaved(receipt)
            case .invalid(let message):
                error = message
            case .failed(let message, let kept):
                draft = kept
                error = message
            }
        }
    }
}

/// Reschedule the automatic retry from the not-connected card (core
/// followups/updateRow, IST date + time, future only).
struct MyWorkRescheduleSheet: View {
    @Environment(\.dismiss) private var dismiss

    let followupId: String
    let initialDueAt: Int64?
    let source: any OutcomeSource
    let onDone: () -> Void

    @State private var when = Date()
    @State private var error: String?
    @State private var saving = false

    var body: some View {
        NavigationStack {
            VStack(alignment: .leading, spacing: 16) {
                MyWorkSectionTitle(title: "Retry on")
                DatePicker("Retry on", selection: $when, in: Date()..., displayedComponents: [.date, .hourAndMinute])
                    .labelsHidden()
                    .datePickerStyle(.compact)
                    .environment(\.timeZone, MyWorkFormat.ist)
                if let error {
                    MyWorkInlineError(message: error)
                }
                Spacer(minLength: 0)
                Button {
                    save()
                } label: {
                    ButtonLoadingLabel("Reschedule", loading: saving, loadingTitle: "Saving…",
                                       font: .system(size: 16, weight: .semibold))
                }
                .buttonStyle(.mconnect(.cta))
                .disabled(saving)
            }
            .padding(16)
            .background(Color.appScreenBackground.ignoresSafeArea())
            .navigationTitle("Reschedule retry")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Cancel") { dismiss() }
                }
            }
        }
        .presentationDetents([.medium])
        .onAppear {
            let start = initialDueAt ?? (MyWorkFormat.nowMillis() + 60 * 60_000)
            when = Date(timeIntervalSince1970: TimeInterval(max(start, MyWorkFormat.nowMillis() + 60_000)) / 1000)
        }
    }

    private func save() {
        let ms = MyWorkFormat.nowMillis(when)
        let day = MyWorkFormat.dayKey(ms)
        let time = MyWorkFormat.timeOnly(ms)
        guard let at = OutcomeRules.istMillis(date: day, time: time), at > MyWorkFormat.nowMillis() else {
            error = "Choose a future retry date and time (India time)"
            return
        }
        saving = true
        error = nil
        Task {
            do {
                try await source.rescheduleFollowUp(FollowUpRescheduleRequest(id: followupId, dueDate: day, dueTime: time))
                saving = false
                Floater.shared.success("Automatic retry rescheduled")
                dismiss()
                onDone()
            } catch {
                saving = false
                self.error = MyWorkFormat.nonBlank((error as? LocalizedError)?.errorDescription)
                    ?? "Could not reschedule. Try again."
            }
        }
    }
}
