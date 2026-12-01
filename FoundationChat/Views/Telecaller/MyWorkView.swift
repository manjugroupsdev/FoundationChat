import SwiftUI

/// My Work (MMS-328, iOS half of MMS-327/328) — App Library > My Work.
///
/// Port of the CURRENT Aivida Airix My Work UI (Aivida-Airix-Ios eb1ecc5,
/// AX-296 lead workspace), adapted for MMS like the Android port
/// (ui/telecaller/mywork/MyWorkFragment): work-type pills, active filter
/// chips, the queue with its progress card, the bottom stage bar (To call ·
/// AI · Outcome · Done with counts), a floating keypad button that opens the
/// embedded keypad + Recents, search across all dates, 30-row pages loaded as
/// you scroll, a 30 s refresh while visible and a refresh 0 / 5 / 15 s after
/// each call. Requests run as the signed-in session they started with; an
/// account change clears the screen.
///
/// Calling is MMS's: every Call (row, customer screen, keypad) opens the
/// app's EXISTING dialer with the number filled in (MyWorkCalls) and the
/// agent presses Call there. An answered call placed from a row opens the
/// outcome sheet; an unanswered one shows the not-connected card. No YBE,
/// App users, auto-dial or call-review list on MMS.
struct MyWorkView: View {
    @Environment(AuthStore.self) private var authStore
    @Environment(\.scenePhase) private var scenePhase
    @ObservedObject private var calls = MyWorkCallMonitor.shared

    @State private var store: MyWorkStore?
    @State private var workSession: MyWorkSessionIdentity?
    @State private var workSessionBound = false
    /// Telecallers for the filters sheet (loaded when it opens).
    @State private var filterCatalog: MyWorkFilterCatalog?
    @State private var searchText = ""
    @State private var showsFilters = false
    @State private var openedItem: MissionItem?
    @State private var dialRequest: MyWorkDialRequest?
    /// The keypad's call, opened once its sheet has closed.
    @State private var pendingDial: MyWorkDialRequest?
    @State private var outcomeRequest: OutcomeSheetRequest?
    @State private var reschedule: RescheduleRequest?
    /// The row whose Call was tapped last, and when (to match the call that ends).
    @State private var placedCall: PlacedCall?
    /// The last dialer call this screen handled (snapshot seq), so each call ends once.
    @State private var handledCallSeq: Int64?
    @State private var keypad = EmbeddedKeypadState()
    @State private var keypadDraft = ""

    private var state: MyWorkUiState {
        guard workSessionBound, let store, let live = MyWorkSessionIdentity.live(authStore),
              workSession?.owner == live.owner else {
            return MyWorkUiState(nowMs: MyWorkFormat.nowMillis())
        }
        return store.state
    }

    /// Same gate as the App Library entry; core stays authoritative.
    private var workAllowed: Bool {
        MyWorkReadContract.canOpen(effectiveAdmin: authStore.isAdmin, permissions: authStore.iamPermissions)
    }

    /// The dialer's own App Library gate (Dialer entry).
    private var keypadAllowed: Bool {
        authStore.isAdmin || ["telecaller.dashboard", "telecaller.calls"].contains { authStore.hasPermission($0) }
    }

    private var lookupAllowed: Bool {
        workAllowed && (authStore.isAdmin || authStore.hasPermission("telecaller.externalLeads.viewOwn"))
    }

    private var screenVisible: Bool { keypad.workVisible && scenePhase == .active }

    private var workSurface: some View {
        ScrollView {
            LazyVStack(alignment: .leading, spacing: 12) {
                if calls.snapshot.isLive {
                    MyWorkActiveCallBar(title: MyWorkActiveCallBar.title(calls.snapshot)) {
                        MyWorkKeyboard.dismiss()
                        dialRequest = MyWorkCalls.showDialer()
                    }
                }
                if workAllowed && !state.isSearching {
                    queuePills
                }
                if workAllowed && !activeChips.isEmpty {
                    activeFilterChips
                }
                if workAllowed, let notice = state.notice {
                    Label(notice, systemImage: "exclamationmark.circle")
                        .font(.system(size: 12, weight: .medium))
                        .foregroundStyle(MyWorkPalette.warning)
                        .lineLimit(2)
                }
                if workAllowed { content }
                else {
                    ContentUnavailableView("My Work access is required", systemImage: "lock",
                        description: Text("Ask your admin for Telecaller lead access (view own leads)."))
                }
            }
            .padding(.horizontal, 16)
            .padding(.top, 8)
            .padding(.bottom, 96)
        }
        .overlay(alignment: .bottomTrailing) {
            if keypadAllowed {
                Button { openKeypad() } label: {
                    Image(systemName: "circle.grid.3x3.fill")
                        .font(.system(size: 24, weight: .semibold))
                        .foregroundStyle(.white)
                        .frame(width: 56, height: 56)
                        .background(MyWorkPalette.brand, in: Circle())
                        .shadow(radius: 4, y: 2)
                }
                .buttonStyle(.plain)
                .accessibilityLabel("Open keypad")
                .disabled(keypad.modal != .none || calls.snapshot.isLive)
                .padding(20)
            }
        }
        .safeAreaInset(edge: .bottom, spacing: 0) {
            if workAllowed { stageNavigation }
        }
    }

    private var navigationSurface: some View {
        workSurface
            .dismissKeyboardOnScroll()
            .refreshable {
                guard keypad.workVisible, workAllowed else { return }
                await store?.refreshAndWait()
            }
            .background(Color.appScreenBackground.ignoresSafeArea())
            .navigationTitle("My Work")
            .navigationBarTitleDisplayMode(.inline)
            .toolbarBackground(Color.appElevatedSurface, for: .navigationBar)
            .toolbarBackground(.visible, for: .navigationBar)
            .toolbar {
                ToolbarItem(placement: .principal) {
                    VStack(spacing: 1) {
                        Text("My Work")
                            .font(.system(size: 16, weight: .semibold))
                            .foregroundStyle(Color.appPrimaryText)
                        Text(subtitle)
                            .font(.system(size: 11, weight: .medium))
                            .foregroundStyle(Color.appSecondaryText)
                            .lineLimit(1)
                    }
                }
                ToolbarItem(placement: .topBarTrailing) {
                    if workAllowed { filterButton }
                }
            }
            .searchable(
                text: $searchText,
                placement: .navigationBarDrawer(displayMode: .always),
                prompt: "Search name, phone or lead code"
            )
            .onChange(of: searchText) { _, query in
                if keypad.workVisible && workAllowed { store?.setSearch(query) }
            }
    }

    private var presentedSurface: some View {
        navigationSurface
            .sheet(isPresented: $showsFilters, onDismiss: { keypad.dismiss(.filters) }) {
                if let filterCatalog {
                    MyWorkFiltersSheet(
                        initial: state.filters,
                        showsTelecaller: MyWorkStaffDirectory.showsPicker(state.counts),
                        fallbackStaff: state.counts?.staffOptions ?? [],
                        catalog: filterCatalog
                    ) { store?.setFilters($0) }
                }
            }
            .navigationDestination(item: $openedItem) { item in
                MyWorkLeadView(item: item)
            }
            .navigationDestination(item: $dialRequest) { request in
                DialerView(initialNumber: request.number)
            }
            .sheet(item: $outcomeRequest, onDismiss: { keypad.dismiss(.outcome) }) { request in
                CallOutcomeSheet(target: request.target, source: CoreOutcomeSource(auth: authStore)) { receipt in
                    Floater.shared.success(OutcomeRules.savedMessage(receipt))
                    store?.refresh()
                }
            }
            .sheet(item: $reschedule, onDismiss: { keypad.dismiss(.reschedule) }) { request in
                MyWorkRescheduleSheet(
                    followupId: request.followupId,
                    initialDueAt: request.dueAt,
                    source: CoreOutcomeSource(auth: authStore)
                ) {
                    store?.dismissNotConnected()
                    store?.refresh()
                }
            }
            .sheet(isPresented: Binding(get: { keypad.modal == .keypad }, set: { if !$0 { closeKeypad() } }),
                   onDismiss: openPendingDial) {
                MyWorkKeypadSheet(draft: $keypadDraft, presentation: $keypad, lookupAllowed: lookupAllowed,
                                  onCall: keypadCall, close: closeKeypad)
            }
    }

    // The observers are split into two short chains with explicitly typed
    // closures and named handlers: as one 8-modifier chain on `body`, Xcode's
    // type-checker gave up ("unable to type-check this expression in
    // reasonable time"). Behaviour is unchanged.
    private var sessionStaffId: String? { authStore.currentSession?.user.staffId }
    private var sessionToken: String? { authStore.currentSession?.token }

    private var observedSurface: some View {
        presentedSurface
            .onChange(of: keypad.modal) { (old: EmbeddedKeypadState.Modal, new: EmbeddedKeypadState.Modal) in
                presentationChanged(refresh: old == .keypad && new == .none)
            }
            .onChange(of: workAllowed) { (_: Bool, _: Bool) in presentationChanged() }
            .onChange(of: sessionStaffId) { (_: String?, _: String?) in sessionOwnerChanged() }
    }

    var body: some View {
        observedSurface
            .onChange(of: sessionToken) { (_: String?, actor: String?) in sessionTokenChanged(actor) }
            .onChange(of: calls.snapshot) { (_: MyWorkCallSnapshot, _: MyWorkCallSnapshot) in handleCallIfVisible() }
            .onAppear(perform: attachCallMonitor)
            .onDisappear(perform: hostDisappeared)
            .task(id: scenePhase) { await hostSceneTask() }
    }

    private func sessionOwnerChanged() {
        bindWorkSession()
        presentationChanged()
    }

    private func sessionTokenChanged(_ actor: String?) {
        let change = bindWorkSession()
        if keypad.bindActor(actor) {
            keypadDraft = ""; placedCall = nil; pendingDial = nil
            outcomeRequest = nil; reschedule = nil; showsFilters = false
            presentationChanged()
        }
        if change == .renewed { presentationChanged(refresh: true) }
    }

    private func attachCallMonitor() { MyWorkCallMonitor.shared.attach() }

    private func hostDisappeared() {
        keypad.hostVisible = false
        store?.afterCallTask?.cancel()
    }

    private func hostSceneTask() async {
        guard scenePhase == .active else {
            keypad.hostVisible = false
            store?.afterCallTask?.cancel()
            return
        }
        _ = keypad.bindActor(authStore.currentSession?.token)
        bindWorkSession()
        keypad.workAllowed = workAllowed
        keypad.hostVisible = true
        presentationChanged(refresh: true)
        // Coming back to the screen: refresh once, then every 30 s while
        // visible. The task ends when a detail screen covers this one, so My
        // Work does not poll while hidden (web pauses hidden tabs).
        while !Task.isCancelled {
            try? await Task.sleep(nanoseconds: UInt64(MyWorkStore.pollMs) * 1_000_000)
            if Task.isCancelled { break }
            if workAllowed && screenVisible { store?.refresh() }
        }
    }

    private func openKeypad() {
        guard keypad.request(.keypad, callBusy: calls.snapshot.isLive) else { return }
        MyWorkKeyboard.dismiss()
    }

    private func closeKeypad() { keypad.dismiss(.keypad) }

    /// The keypad's Call: label the call and open the existing dialer once the
    /// keypad sheet has closed.
    private func keypadCall(_ request: MyWorkCallRequest) {
        guard let dial = MyWorkCalls.dial(request) else { return }
        pendingDial = dial
        keypadDraft = ""
        closeKeypad()
    }

    private func openPendingDial() {
        guard let dial = pendingDial else { return }
        pendingDial = nil
        dialRequest = dial
    }

    private func presentationChanged(refresh: Bool = false) {
        bindWorkSession()
        keypad.workAllowed = workAllowed
        guard screenVisible, workAllowed, let store else { store?.afterCallTask?.cancel(); return }
        if keypad.activateWorkOnce() {
            store.notify = { Floater.shared.info($0) }
            store.start()
        } else if refresh && store.state.loadedPages > 0 {
            store.refresh()
        }
        handleCallIfVisible()
    }

    /// eb1ecc5: My Work reads belong to the signed-in session; another account
    /// gets a fresh store, catalogue and screen state.
    @discardableResult private func bindWorkSession() -> MyWorkSessionChange {
        let identity = MyWorkSessionIdentity.live(authStore)
        let change: MyWorkSessionChange
        if !workSessionBound || store == nil { change = .ownerChanged }
        else if workSession == identity { change = .unchanged }
        else if let identity, identity.owner == workSession?.owner { change = .renewed }
        else { change = .ownerChanged }
        if store == nil {
            store = MyWorkStore.live(authStore)
            filterCatalog = MyWorkFilterCatalog.live(authStore)
        }
        _ = store?.bindSession(identity)
        guard change != .unchanged else { return change }
        let wasBound = workSessionBound
        workSessionBound = true
        workSession = identity
        if change == .ownerChanged {
            keypad.resetWorkActivation()
            if wasBound {
                filterCatalog = MyWorkFilterCatalog.live(authStore)
                searchText = ""; placedCall = nil; pendingDial = nil
                outcomeRequest = nil; reschedule = nil; showsFilters = false
                keypadDraft = ""
            }
        }
        return change
    }

    // MARK: - Header

    private var subtitle: String {
        MyWorkFormat.headerSubtitle(
            state.filters,
            total: state.counts?.queueCount(state.filters.queue),
            nowMs: MyWorkFormat.nowMillis()
        )
    }

    private var filterButton: some View {
        let active = state.filters.activeSheetFilters
        return Button {
            guard keypad.request(.filters) else { return }
            MyWorkKeyboard.dismiss()
            showsFilters = true
        } label: {
            Image(systemName: "line.3.horizontal.decrease.circle")
                .font(.system(size: 18, weight: .semibold))
                .foregroundStyle(MyWorkPalette.brand)
                .overlay(alignment: .topTrailing) {
                    if active > 0 {
                        Text("\(active)")
                            .font(.system(size: 10, weight: .bold))
                            .monospacedDigit()
                            .foregroundStyle(.white)
                            .frame(minWidth: 16, minHeight: 16)
                            .background(MyWorkPalette.brand, in: Circle())
                            .offset(x: 8, y: -6)
                    }
                }
        }
        .disabled(store == nil)
        .accessibilityLabel(active > 0 ? "Filters, \(active) active" : "Filters")
    }

    /// One removable chip per active sheet filter (none by default). While
    /// searching only the filter search uses (telecaller) shows.
    private var activeChips: [MyWorkActiveFilter] {
        MyWorkActiveFilters.chips(state.filters, nowMs: MyWorkFormat.nowMillis())
            .filter { !state.isSearching || $0.kind == .staff || $0.kind == .orgType }
    }

    private var activeFilterChips: some View {
        let chips = activeChips
        return ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 8) {
                ForEach(chips) { chip in
                    MyWorkActiveFilterChip(text: chip.text) {
                        guard let store else { return }
                        store.setFilters(MyWorkActiveFilters.clearing(chip.kind, in: store.state.filters))
                    }
                }
                if chips.count > 1 {
                    Button("Clear all") { store?.resetFilters() }
                        .font(.system(size: 13, weight: .semibold))
                        .foregroundStyle(MyWorkPalette.brand)
                        .buttonStyle(.plain)
                        .padding(.horizontal, 4)
                }
            }
            .padding(.vertical, 1)
        }
    }

    /// eb1ecc5 bottom stage bar: icon, label and count ("—" while unknown).
    private var stageNavigation: some View {
        let items = MyWorkStageNavigation.items(counts: state.counts?.stageCounts,
            selectedWire: state.filters.stage.wire)
        return HStack(alignment: .top, spacing: 0) {
            ForEach(items, id: \.wire) { item in
                Button {
                    guard keypad.workVisible, screenVisible, !state.isSearching,
                          let stage = WorkStage.allCases.first(where: { $0.wire == item.wire }),
                          stage != state.filters.stage else { return }
                    store?.setStage(stage)
                } label: {
                    VStack(spacing: 4) {
                        Image(systemName: stageSymbol(item.icon))
                            .font(.system(size: 20, weight: .semibold))
                            .frame(height: 24)
                        Text(item.label).font(AppModuleFont.rowMetaSemibold)
                        Text(item.count.map { String($0) } ?? "—")
                            .font(.caption2.monospacedDigit())
                    }
                    .foregroundStyle(item.selected ? MyWorkPalette.brand : Color.appSecondaryText)
                    .frame(maxWidth: .infinity, minHeight: 64)
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityElement(children: .ignore)
                .accessibilityLabel(item.label)
                .accessibilityValue(item.count.map { "\($0) items" } ?? "Count unavailable")
                .accessibilityAddTraits(item.selected ? .isSelected : [])
                .disabled(!keypad.workVisible || !screenVisible || state.isSearching)
            }
        }
        .padding(.vertical, 6)
        .background(Color.appElevatedSurface)
        .overlay(alignment: .top) { Divider() }
    }

    private func stageSymbol(_ icon: MyWorkStageIcon) -> String {
        switch icon {
        case .call: return "phone.fill"
        case .ai: return "sparkles"
        case .outcome: return "square.and.pencil"
        case .done: return "checkmark.circle.fill"
        }
    }

    private var queuePills: some View {
        ScrollViewReader { proxy in
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 8) {
                    ForEach(WorkQueue.allCases, id: \.self) { queue in
                        let n = state.counts?.queueCount(queue)
                        MyWorkChoicePill(
                            title: n.map { "\(queue.label) \($0)" } ?? queue.label,
                            isActive: state.filters.queue == queue
                        ) {
                            store?.setQueue(queue)
                            withAnimation(.easeInOut(duration: 0.2)) { proxy.scrollTo(queue, anchor: .center) }
                        }
                        .id(queue)
                    }
                }
                .padding(.vertical, 1)
            }
        }
    }

    // MARK: - List

    @ViewBuilder
    private var content: some View {
        if state.showsSkeleton || store == nil {
            ForEach(0..<5, id: \.self) { _ in MyWorkSkeletonCard() }
        } else {
            let blocked = state.noAccess || (state.error != nil && state.items.isEmpty && state.searchResults == nil)
            if !state.visibleItems.isEmpty || (!blocked && state.searchResults == nil && headerRowsVisible) {
                listRows
            } else {
                emptyState
            }
        }
    }

    /// Not-connected card / progress card shown above the rows (non-search).
    private var headerRowsVisible: Bool {
        state.notConnected != nil || progressVisible || state.hasMore || state.loadingMore
    }

    private var progressVisible: Bool {
        guard let counts = state.counts else { return false }
        return counts.goal > 0 || !state.items.isEmpty || todayStats != nil
    }

    /// "Your day" numbers, only on the Today view.
    private var todayStats: DayStats? {
        state.filters.datePreset == .today ? state.day : nil
    }

    @ViewBuilder
    private var listRows: some View {
        let showAgent = state.counts?.canViewTeam == true
        if let results = state.searchResults {
            sectionLabel("\(results.count) result\(results.count == 1 ? "" : "s") across all dates")
            ForEach(results) { item in
                workRow(item, showAgent: showAgent)
            }
        } else {
            if let quick = state.notConnected {
                MyWorkNotConnectedCard(quick: quick) {
                    if let id = quick.retryFollowupId, keypad.request(.reschedule) {
                        reschedule = RescheduleRequest(followupId: id, dueAt: quick.retryDueAt)
                    }
                } onDone: {
                    store?.dismissNotConnected()
                }
            }
            if progressVisible, let counts = state.counts {
                MyWorkProgressCard(
                    counts: counts,
                    title: MyWorkFormat.progressTitle(state.filters, nowMs: MyWorkFormat.nowMillis()),
                    day: todayStats
                )
            }
            let items = state.items
            ForEach(Array(items.enumerated()), id: \.element.id) { index, item in
                workRow(item, showAgent: showAgent)
                    .onAppear {
                        if index >= items.count - 5 { store?.loadMore() }
                    }
            }
            if items.isEmpty {
                sectionLabel(MyWorkFormat.emptyTitle(state.filters.stage))
            }
            if state.hasMore || state.loadingMore {
                ProgressView()
                    .frame(maxWidth: .infinity)
                    .frame(height: 56)
                    .onAppear { store?.loadMore() }
            }
        }
    }

    private func sectionLabel(_ text: String) -> some View {
        Text(text)
            .font(.system(size: 12, weight: .semibold))
            .foregroundStyle(Color.appSecondaryText)
            .padding(.top, 4)
    }

    private func workRow(_ item: MissionItem, showAgent: Bool) -> some View {
        MyWorkRow(
            item: item,
            nowMs: state.nowMs,
            showAgent: showAgent,
            onCall: { call(item) },
            onOutcome: { MyWorkKeyboard.dismiss(); openOutcome(item) }
        )
        .contentShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
        .onTapGesture { open(item) }
    }

    @ViewBuilder
    private var emptyState: some View {
        Group {
            if state.noAccess {
                ContentUnavailableView(
                    "No access to My Work",
                    systemImage: "lock",
                    description: Text("Ask your admin for Telecaller lead access (view own leads).")
                )
            } else if let error = state.error {
                ContentUnavailableView {
                    Label("Couldn't load My Work", systemImage: "exclamationmark.triangle")
                } description: {
                    Text(error)
                } actions: {
                    Button("Try again") { store?.refresh(userInitiated: true) }
                        .buttonStyle(.mconnect(.primary, compact: true))
                }
            } else if state.searchResults != nil {
                ContentUnavailableView(
                    "No results for \u{201C}\(state.searchQuery.trimmingCharacters(in: .whitespacesAndNewlines))\u{201D}",
                    systemImage: "magnifyingglass",
                    description: Text("Nothing in your work matches. Try a name, phone or lead code.")
                )
            } else {
                ContentUnavailableView(
                    MyWorkFormat.emptyTitle(state.filters.stage),
                    systemImage: "checkmark.circle",
                    description: Text("Pull down to refresh. New calls, follow-ups and reviews show up here.")
                )
            }
        }
        .padding(.top, 40)
    }

    // MARK: - Actions

    private func open(_ item: MissionItem) {
        MyWorkKeyboard.dismiss()
        guard MyWorkFormat.leadId(item) != nil else {
            Floater.shared.show("This callback is not linked to a customer yet")
            return
        }
        openedItem = item
    }

    /// Opens the MMS dialer with the customer's number filled in; the agent
    /// presses Call there (Android MmsCallLauncher).
    private func call(_ item: MissionItem) {
        MyWorkKeyboard.dismiss()
        guard workAllowed, screenVisible else { return }
        let request = MyWorkCallRequest(
            leadId: MyWorkFormat.leadId(item),
            knownPhone: item.phone,
            displayName: item.clientName != nil ? MyWorkFormat.displayName(item) : nil,
            isFollowUp: MyWorkFormat.isFollowUp(item)
        )
        guard let dial = MyWorkCalls.dial(request) else { return }
        placedCall = PlacedCall(item: item, at: MyWorkFormat.nowMillis())
        dialRequest = dial
    }

    private func openOutcome(_ item: MissionItem) {
        guard let target = OutcomeTarget.from(item) else {
            Floater.shared.show("This callback is not linked to a customer yet")
            return
        }
        guard keypad.request(.outcome) else { return }
        outcomeRequest = OutcomeSheetRequest(target: target)
    }

    /// A dialer call ended (handled once per call, when this screen shows; an
    /// ended call keeps its seq, so one that ended while the dialer covered
    /// this screen is still seen). If it was placed from a row here: answered
    /// → the outcome sheet (web: outcome right after the call); not answered
    /// → the not-connected card. Either way refresh at 0 / 5 / 15 s.
    private func handleCallIfVisible() {
        guard screenVisible, workAllowed, let store else { return }
        let snapshot = calls.snapshot
        guard snapshot.phase == .ended, snapshot.seq != handledCallSeq else { return }
        handledCallSeq = snapshot.seq
        let placed = placedCall.flatMap { call in
            MyWorkCallTracker.isPlaced(snapshot, placedAt: call.at, leadId: MyWorkFormat.leadId(call.item)) ? call.item : nil
        }
        placedCall = nil
        guard let item = placed else {
            store.onCallEnded()
            return
        }
        if snapshot.answeredAt != nil {
            store.onCallEnded()
            if item.kind != "call_review" { openOutcome(item) }
        } else {
            store.onCallEnded(
                notConnectedLeadId: MyWorkFormat.leadId(item),
                notConnectedPhone: item.phone,
                startedAt: snapshot.startedAt
            )
        }
    }
}

/// The row whose Call was tapped, and when.
private struct PlacedCall {
    let item: MissionItem
    let at: Int64
}

private struct RescheduleRequest: Identifiable {
    let followupId: String
    let dueAt: Int64?
    var id: String { followupId }
}

/// An active filter; tapping it clears that filter.
private struct MyWorkActiveFilterChip: View {
    let text: String
    let onClear: () -> Void

    var body: some View {
        Button(action: onClear) {
            HStack(spacing: 6) {
                Text(text)
                    .font(.system(size: 12, weight: .semibold))
                    .lineLimit(1)
                Image(systemName: "xmark")
                    .font(.system(size: 9, weight: .bold))
            }
            .foregroundStyle(MyWorkPalette.brand)
            .padding(.horizontal, 12)
            .frame(height: 28)
            .background(MyWorkPalette.brand.opacity(0.12), in: Capsule())
            .contentShape(Capsule())
        }
        .buttonStyle(.plain)
        .accessibilityLabel("\(text), remove filter")
    }
}

// MARK: - Rows

/// Today's progress: X of Y done, bar, urgent chip and three counters.
private struct MyWorkProgressCard: View {
    let counts: MissionPage
    let title: String
    var day: DayStats? = nil

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 8) {
                Text(title)
                    .font(.system(size: 15, weight: .semibold))
                    .foregroundStyle(Color.appPrimaryText)
                Spacer(minLength: 8)
                if counts.urgentCount > 0 {
                    MyWorkToneChip(text: "\(counts.urgentCount) urgent", tone: .error)
                }
            }
            Text("\(counts.completed) of \(counts.goal) done")
                .font(.system(size: 13, weight: .medium))
                .foregroundStyle(Color.appSecondaryText)
            ProgressView(value: Double(min(max(counts.progressPercent, 0), 100)), total: 100)
                .tint(MyWorkPalette.brand)
            HStack(alignment: .top, spacing: 8) {
                stat(counts.summaryCounts["pendingWork"] ?? counts.stageCounts["yet_to_call"] ?? 0, "To call")
                stat(counts.summaryCounts["followup"] ?? 0, "Follow-ups due")
                stat(counts.summaryCounts["reviewPending"] ?? 0, "Review pending")
            }
            // "Your day" (dashboard/overview, own scope, today IST).
            if let day {
                Divider()
                Text("Your day")
                    .font(.system(size: 12, weight: .semibold))
                    .foregroundStyle(Color.appSecondaryText)
                HStack(alignment: .top, spacing: 8) {
                    stat(day.calls, "Calls today")
                    stat(day.answered, day.answeredLabel)
                    stat(day.followupsOverdue, "Overdue follow-ups")
                }
            }
        }
        .myWorkCard()
    }

    private func stat(_ n: Int, _ label: String) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            Text("\(n)")
                .font(.system(size: 20, weight: .bold))
                .monospacedDigit()
                .foregroundStyle(Color.appPrimaryText)
            Text(label)
                .font(.system(size: 12, weight: .medium))
                .foregroundStyle(Color.appSecondaryText)
                .lineLimit(1)
                .minimumScaleFactor(0.85)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .accessibilityElement(children: .combine)
    }
}

/// One work row: name, Facebook mark, status chip, detail, time, chips and
/// the round call button (none for call reviews).
private struct MyWorkRow: View {
    let item: MissionItem
    let nowMs: Int64
    let showAgent: Bool
    let onCall: () -> Void
    let onOutcome: () -> Void

    var body: some View {
        let name = MyWorkFormat.displayName(item)
        HStack(alignment: .center, spacing: 12) {
            VStack(alignment: .leading, spacing: 5) {
                HStack(spacing: 6) {
                    Text(name)
                        .font(.system(size: 15, weight: .semibold))
                        .foregroundStyle(Color.appPrimaryText)
                        .lineLimit(1)
                    if MyWorkFormat.isFacebook(item.leadSource) {
                        MyWorkFacebookMark()
                    }
                    if let status = MyWorkFormat.statusChip(item) {
                        MyWorkToneChip(text: status.text, tone: status.tone)
                    }
                }
                Text(MyWorkFormat.detailLine(item))
                    .font(.system(size: 13, weight: .regular))
                    .foregroundStyle(Color.appSecondaryText)
                    .lineLimit(1)
                if let time = MyWorkFormat.timeLine(item, showAgent: showAgent) {
                    Text(time)
                        .font(.system(size: 12, weight: .medium))
                        .foregroundStyle(Color.appTertiaryText)
                        .lineLimit(1)
                }
                MyWorkChipFlow(chips: MyWorkFormat.rowChips(item, nowMs: nowMs))
                    .padding(.top, 2)
                // Outcome-pending rows get a direct Save outcome.
                if item.workState == "outcome_pending", MyWorkFormat.leadId(item) != nil {
                    Button(action: onOutcome) {
                        Label("Save outcome", systemImage: "square.and.pencil")
                    }
                    .buttonStyle(.mconnect(.primary, size: .medium))
                    .padding(.top, 4)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            if MyWorkFormat.canCall(item) {
                MyWorkCallButton(accessibilityName: name, action: onCall)
            }
        }
        .myWorkCard()
        .accessibilityElement(children: .contain)
    }
}
