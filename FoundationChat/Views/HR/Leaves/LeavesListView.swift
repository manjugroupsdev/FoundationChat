import SwiftUI

struct LeavesListView: View {
    @State private var myPages = HRPagedFeed<ConvexLeave>(rowID: { $0._id })
    @State private var reviewPages = HRPagedFeed<ConvexLeave>(rowID: { $0._id })
    @State private var allPages = HRPagedFeed<ConvexLeave>(rowID: { $0._id })
    @State private var actionOwner = HRRequestAccess.Owner()
    @State private var activeActionReceipt: UUID?
    @State private var loadedToken: String?
    @State private var loadedViewer: String?
    @State private var loadedPeriod: String?
    @Environment(AuthStore.self) private var authStore
    @State private var leaves: [ConvexLeave] = []
    @State private var pendingLeaves: [ConvexLeave] = []
    @State private var allLeaves: [ConvexLeave] = []
    @State private var balance: ConvexLeaveBalance?
    @State private var isLoading = false
    @State private var teamLoading = false
    @State private var allLoading = false
    @State private var loadTask: Task<Void, Never>?
    @State private var loadKey: String?
    @State private var loadGeneration = 0
    @State private var errorMessage: String?
    @State private var showApplySheet = false
    @State private var historyFilter: LeaveHistoryFilter = .review
    @State private var activeScope: LeaveScope = .my
    @State private var rejectingLeave: ConvexLeave?
    @State private var cancelingLeave: ConvexLeave?
    @State private var rejectReason = ""
    @State private var actionInFlightId: String?
    @State private var isReportingManager = false
    @State private var showAdvancedFilter = false
    @State private var advancedFilter: AdvancedFilterState = {
        var state = AdvancedFilterState()
        state.setSelected(["review"], for: "status")
        return state
    }()

    private var canManageTeamLeaves: Bool {
        isReportingManager || authStore.hasPermission("leaves.approve") || !pendingLeaves.isEmpty
    }

    private var canViewAllLeaves: Bool {
        authStore.hasPermission("leaves.viewAll")
    }

    var body: some View {
        ZStack(alignment: .top) {
            // Blue base fills the top safe area (status-bar strip) so there is no
            // white gap above the header; the grey page background is kept OUT of
            // the top safe area so it can't repaint the status bar. Matches header.
            Color(hex: 0x0B61CA)
                .ignoresSafeArea(edges: .top)

            Color.appScreenBackground
                .ignoresSafeArea(edges: .bottom)
            leaveHeader
                .ignoresSafeArea(edges: .top)

            ScrollView {
                VStack(spacing: 0) {
                    Color.clear
                        .frame(height: 174)

                    VStack(spacing: 0) {
                        leaveBalanceCard
                        leaveFilterRow
                            .padding(.horizontal, 16)
                            .padding(.top, 14)
                        leaveHistorySection
                            .padding(.horizontal, 16)
                            .padding(.top, 14)
                    }
                    .background(Color.appScreenBackground)
                    .clipShape(
                        UnevenRoundedRectangle(
                            cornerRadii: .init(topLeading: 30, bottomLeading: 0, bottomTrailing: 0, topTrailing: 30),
                            style: .continuous
                        )
                    )
                    .padding(.bottom, 112)
                }
            }
            .refreshable { loadData() }
            .ignoresSafeArea(edges: .top)

            if let cancelingLeave {
                cancelLeaveDialog(for: cancelingLeave)
                    .zIndex(20)
            }
        }
        .safeAreaInset(edge: .bottom) {
            // MMS-290: grey "Unavailable" + reason when the unpaid-leave limit
            // set on web is used up (never when unlimited/unknown/loading).
            HRApplyBottomButton(
                title: "Apply Leave",
                height: 52,
                state: HRApplyAvailability.leaveEntry(
                    loaded: balance != nil,
                    unpaidLimit: balance?.unpaidLimit,
                    unpaidRemaining: balance?.unpaidRemaining
                )
            ) {
                showApplySheet = true
            }
            .blur(radius: cancelingLeave == nil ? 0 : 2)
            .disabled(cancelingLeave != nil)
            .padding(.horizontal, 16)
            .padding(.top, 8)
            .padding(.bottom, 14)
            .frame(maxWidth: .infinity)
            .background {
                ZStack {
                    Color.appScreenBackground.opacity(0.96)
                    if cancelingLeave != nil {
                        Rectangle()
                            .fill(.ultraThinMaterial)
                            .overlay(Color.black.opacity(0.34))
                            .ignoresSafeArea(edges: .bottom)
                    }
                }
            }
        }
        .sheet(isPresented: $showApplySheet) {
            ApplyLeaveView(unpaidUnavailable: loadedToken == authStore.currentSession?.token && loadedViewer == authStore.currentSession?.user._id && loadedPeriod == HRApplicationDayRules.period().key &&
                !HRApplyAvailability.leave(loaded: balance != nil, unpaidLimit: balance?.unpaidLimit, unpaidRemaining: balance?.unpaidRemaining).available,
                balanceOwnerID: authStore.currentSession?.user._id) {
                loadData(force: true)
            }
            .appLibraryNativeSheet([.height(620), .large])
        }
        .fullScreenCover(isPresented: $showAdvancedFilter) {
            AdvancedListFilterView(
                title: "Filter Leaves",
                categories: leaveFilterCategories,
                state: advancedFilter,
                resultCount: { state in scopedLeaves.filter { matchesLeave($0, state: state) }.count },
                onApply: { state in
                    advancedFilter = state
                    if let status = state.selected("status").first {
                        historyFilter = leaveHistoryFilter(status)
                    }
                    loadData()
                }
            )
        }
        .floaterAlert($errorMessage)
        .alert("Reject Leave", isPresented: .init(
            get: { rejectingLeave != nil },
            set: { if !$0 { rejectingLeave = nil } }
        )) {
            TextField("Reason", text: $rejectReason)
            Button("Reject", role: .destructive) {
                if let leave = rejectingLeave {
                    rejectLeave(leave, reason: rejectReason)
                }
            }
            Button("Cancel", role: .cancel) {}
        } message: {
            Text("Enter a reason for rejection")
        }
        .navigationBarBackButtonHidden(true)
        .toolbar(.hidden, for: .navigationBar)
        .task {
            loadData()
            let previouslyManaged = canManageTeamLeaves
            await resolveReportingScope()
            if canManageTeamLeaves != previouslyManaged { loadData() }
        }
        .onAppear { actionOwner.activate(actionViewer) }
        .onDisappear {
            actionOwner.retire()
            rejectingLeave = nil; cancelingLeave = nil; rejectReason = ""
            loadGeneration += 1; loadTask?.cancel(); loadTask = nil
        }
        .onChange(of: authStore.currentSession?.token) { _, _ in loadData(force: true) }
        .onChange(of: authStore.currentSession?.user._id) { _, _ in loadData(force: true) }
        .onChange(of: canViewAllLeaves) { _, _ in loadData(force: true) }
    }

    private var leaveHeader: some View {
        ZStack(alignment: .topLeading) {
            LinearGradient(
                colors: [Color(hex: 0x0B61CA), Color(hex: 0x0353B8)],
                startPoint: .topLeading,
                endPoint: .bottomTrailing
            )

            HStack(alignment: .top) {
                VStack(alignment: .leading, spacing: 4) {
                    Text("Leave Summary")
                        .font(.system(size: 22, weight: .bold))
                        .foregroundStyle(.white)
                        .lineLimit(1)
                        .minimumScaleFactor(0.86)
                    Text("Apply Leave")
                        .font(.system(size: 14, weight: .regular))
                        .foregroundStyle(.white.opacity(0.78))
                }
                .padding(.top, 12)
                Spacer()
                leaveBannerArtwork
                    .frame(width: 166, height: 112)
                    .offset(x: 4, y: -2)
            }
            .padding(.leading, 28)
            .padding(.trailing, 14)
            .padding(.top, 58)
        }
        .frame(height: 232)
    }

    private var leaveBannerArtwork: some View {
        ZStack {
            Image(systemName: "airplane")
                .font(.system(size: 18, weight: .bold))
                .foregroundStyle(Color(hex: 0x7FB3FF))
                .rotationEffect(.degrees(-16))
                .offset(x: 48, y: -42)

            Image(systemName: "cloud.fill")
                .font(.system(size: 17, weight: .bold))
                .foregroundStyle(Color(hex: 0x9FCBFF))
                .offset(x: -62, y: -24)

            Image(systemName: "cloud.fill")
                .font(.system(size: 14, weight: .bold))
                .foregroundStyle(Color(hex: 0x9FCBFF))
                .offset(x: 69, y: -14)

            Path { path in
                path.move(to: CGPoint(x: 31, y: 72))
                path.addCurve(to: CGPoint(x: 84, y: 29), control1: CGPoint(x: 38, y: 28), control2: CGPoint(x: 59, y: 30))
                path.addCurve(to: CGPoint(x: 124, y: 18), control1: CGPoint(x: 96, y: 29), control2: CGPoint(x: 107, y: 22))
            }
            .stroke(Color(hex: 0x8EBEFF).opacity(0.85), style: StrokeStyle(lineWidth: 2, lineCap: .round, dash: [6, 7]))
            .frame(width: 150, height: 102)
            .offset(x: 2, y: 3)

            RoundedRectangle(cornerRadius: 8, style: .continuous)
                .fill(Color(hex: 0x1357B2).opacity(0.95))
                .frame(width: 30, height: 54)
                .overlay(alignment: .top) {
                    RoundedRectangle(cornerRadius: 3, style: .continuous)
                        .stroke(Color(hex: 0xD6E7FF), lineWidth: 3)
                        .frame(width: 16, height: 10)
                        .offset(y: -4)
                }
                .overlay {
                    VStack(spacing: 4) {
                        ForEach(0..<3, id: \.self) { _ in
                            RoundedRectangle(cornerRadius: 2)
                                .fill(Color(hex: 0x5A94DE))
                                .frame(width: 18, height: 4)
                        }
                    }
                    .offset(y: 6)
                }
                .offset(x: -42, y: 24)

            RoundedRectangle(cornerRadius: 8, style: .continuous)
                .fill(Color.appSurface.opacity(0.92))
                .frame(width: 64, height: 76)
                .overlay(alignment: .top) {
                    Text("LEAVE")
                        .font(.system(size: 8, weight: .black))
                        .foregroundStyle(Color(hex: 0x0B61CA))
                        .offset(y: 8)
                }
                .overlay {
                    VStack(alignment: .leading, spacing: 5) {
                        ForEach(0..<3, id: \.self) { _ in
                            HStack(spacing: 4) {
                                Image(systemName: "checkmark.square.fill")
                                    .font(.system(size: 8, weight: .bold))
                                    .foregroundStyle(Color(hex: 0x0B61CA))
                                RoundedRectangle(cornerRadius: 2, style: .continuous)
                                    .fill(Color(hex: 0xA7C8F7))
                                    .frame(width: 31, height: 4)
                            }
                        }
                    }
                    .padding(.top, 15)
                }
                .rotationEffect(.degrees(-7))
                .offset(x: 3, y: -1)

            Circle()
                .fill(Color(hex: 0xD9E7FF))
                .frame(width: 38, height: 38)
                .overlay {
                    Image(systemName: "checkmark.seal.fill")
                        .font(.system(size: 21, weight: .bold))
                        .foregroundStyle(Color(hex: 0x0B61CA))
                }
                .offset(x: 33, y: 30)

            VStack(spacing: 0) {
                Image(systemName: "leaf.fill")
                    .font(.system(size: 22, weight: .bold))
                    .foregroundStyle(Color(hex: 0x83A8E8))
                RoundedRectangle(cornerRadius: 3, style: .continuous)
                    .fill(Color(hex: 0x6A8FD5))
                    .frame(width: 14, height: 36)
            }
            .rotationEffect(.degrees(20))
            .offset(x: 68, y: 28)
        }
    }

    private var leaveBalanceCard: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                VStack(alignment: .leading, spacing: 2) {
                    Text(activeScope.balanceTitle)
                        .font(.system(size: 18, weight: .bold))
                        .foregroundStyle(Color.appPrimaryText)
                    Text("Period 1 Jan \(Calendar.current.component(.year, from: Date())) - 30 Dec \(Calendar.current.component(.year, from: Date()))")
                        .font(.system(size: 14, weight: .regular))
                        .foregroundStyle(Color.appSecondaryText)
                        .fixedSize(horizontal: false, vertical: true)
                }
                Spacer()
                Menu {
                    ForEach(availableScopes) { scope in
                        Button {
                            withAnimation(.snappy(duration: 0.2)) {
                                activeScope = scope
                                historyFilter = .review
                                advancedFilter.setSelected([], for: "staff")
                                advancedFilter.setSelected(["review"], for: "status")
                            }
                        } label: {
                            if scope == .team, pendingLeaves.count > 0 {
                                Text("\(scope.title) (\(pendingLeaves.count))")
                            } else {
                                Text(scope.title)
                            }
                        }
                    }
                } label: {
                    HStack(spacing: 8) {
                        Text(activeScope.title)
                            .lineLimit(1)
                            .minimumScaleFactor(0.8)
                        Image(systemName: "chevron.down")
                            .font(.system(size: 11, weight: .bold))
                    }
                    .font(.system(size: 15, weight: .medium))
                    .foregroundStyle(Color.adaptiveInk(0x061D3D))
                    .frame(width: 122, height: 48)
                    .background(Color.appSurface, in: RoundedRectangle(cornerRadius: 12, style: .continuous))
                    .overlay {
                        RoundedRectangle(cornerRadius: 12, style: .continuous)
                            .stroke(Color.appSeparator, lineWidth: 2)
                    }
                    .shadow(color: Color.black.opacity(0.02), radius: 4, y: 1)
                }
                .disabled(availableScopes.count <= 1)
            }

            HStack(spacing: 12) {
                leaveMetric("Available", value: balance == nil ? nil : totalLeaveAvailable, dot: Color(hex: 0x22C55E))
                leaveMetric("Leave Used", value: balance == nil ? nil : totalLeaveUsed, dot: Color(hex: 0x0B61CA))
            }
        }
        .padding(.horizontal, 20)
        .padding(.top, 22)
        .padding(.bottom, 28)
        .background {
            UnevenRoundedRectangle(
                cornerRadii: .init(topLeading: 30, bottomLeading: 0, bottomTrailing: 0, topTrailing: 30),
                style: .continuous
            )
                .fill(Color.appSurface)
        }
    }

    private var leaveHistorySection: some View {
        VStack(alignment: .leading, spacing: 12) {
            if scopeLoading && scopedLeaves.isEmpty {
                VStack(spacing: 12) {
                    ForEach(0..<3, id: \.self) { _ in
                        RoundedRectangle(cornerRadius: 16)
                            .fill(Color.appSurface)
                            .frame(height: 142)
                            .redacted(reason: .placeholder)
                    }
                }
            } else if scopedLeaves.isEmpty || filteredLeaves.isEmpty {
                leaveEmptyState
                    .frame(maxWidth: .infinity)
                    .padding(.top, 44)
            } else {
                LazyVStack(spacing: 12) {
                    ForEach(filteredLeaves) { leave in
                        androidLeaveCard(leave, approvalMode: isApprovalScope)
                            .onAppear {
                                if leave._id == filteredLeaves.last?._id { Task { await loadNextLeavePage() } }
                            }
                    }
                }
            }
        }
    }

    private var leaveFilterRow: some View {
        HStack(spacing: 0) {
            ForEach(LeaveHistoryFilter.allCases) { filter in
                Button {
                    withAnimation(.snappy(duration: 0.18)) {
                        historyFilter = filter
                        advancedFilter.setSelected([leaveStatusID(filter)], for: "status")
                    }
                } label: {
                    Text(filter.title(with: scopedLeaves))
                        .font(.system(size: 12, weight: .semibold))
                        .lineLimit(1)
                        .minimumScaleFactor(0.72)
                        .foregroundStyle(historyFilter == filter ? .white : Color.appSecondaryText)
                        .frame(maxWidth: .infinity)
                        .frame(height: 32)
                        .background {
                            if historyFilter == filter {
                                Capsule()
                                    .fill(
                                        LinearGradient(
                                            colors: [Color(hex: 0x0B61CA), Color(hex: 0x0353B8)],
                                            startPoint: .top,
                                            endPoint: .bottom
                                        )
                                    )
                            }
                        }
                }
                .buttonStyle(.plain)
            }
            Button { showAdvancedFilter = true } label: {
                Image(systemName: "line.3.horizontal.decrease")
                    .font(.system(size: 15, weight: .semibold))
                    .foregroundStyle(Color(hex: 0x0B61CA))
                    .frame(width: 34, height: 32)
            }
            .buttonStyle(.plain)
            .accessibilityLabel("Filter leaves")
        }
        .padding(3)
        .background(Color.adaptiveTint(0xE9EDF5), in: Capsule())
    }

    private func cancelLeaveDialog(for leave: ConvexLeave) -> some View {
        ZStack {
            Rectangle()
                .fill(.ultraThinMaterial)
                .overlay(Color.black.opacity(0.34))
                .ignoresSafeArea()

            VStack(spacing: 0) {
                Circle()
                    .fill(Color(hex: 0xEF4444))
                    .frame(width: 56, height: 56)
                    .overlay {
                        Image(systemName: "trash")
                            .font(.system(size: 22, weight: .bold))
                            .foregroundStyle(.white)
                    }

                Text("Are you sure?")
                    .font(.system(size: 20, weight: .bold))
                    .foregroundStyle(Color.adaptiveInk(0x1D2939))
                    .padding(.top, 20)

                Text("This leave request will be cancelled and removed from your visible leave history.")
                    .font(.system(size: 14, weight: .regular))
                    .foregroundStyle(Color.appSecondaryText)
                    .multilineTextAlignment(.center)
                    .lineSpacing(3)
                    .padding(.top, 12)

                HStack(spacing: 12) {
                    // MMS-289: dialog pair on the shared button system.
                    Button {
                        cancelingLeave = nil
                    } label: {
                        Text("No, Go Back")
                    }
                    .buttonStyle(.mconnect(.secondary, size: .medium))
                    .disabled(actionInFlightId != nil)

                    Button {
                        cancelLeave(leave)
                    } label: {
                        Text(actionInFlightId == leave._id ? "Cancelling..." : "Confirm")
                    }
                    .buttonStyle(.mconnect(.danger, size: .medium))
                    .disabled(actionInFlightId != nil)
                }
                .padding(.top, 24)
            }
            .padding(24)
            .background(Color.appSurface, in: RoundedRectangle(cornerRadius: 20, style: .continuous))
            .padding(.horizontal, 24)
        }
    }

    private var availableScopes: [LeaveScope] {
        var scopes: [LeaveScope] = [.my]
        if canManageTeamLeaves { scopes.append(.team) }
        if canViewAllLeaves { scopes.append(.all) }
        return scopes
    }

    private var totalLeaveAvailable: Double {
        let casualRemaining = balance?.casualRemaining ?? 0
        let sickRemaining = balance?.sickRemaining ?? 0
        let earnedRemaining = balance?.earnedRemaining ?? 0
        return casualRemaining + sickRemaining + earnedRemaining
    }

    private var totalLeaveUsed: Double {
        let casualUsed = balance?.casualUsed ?? 0
        let sickUsed = balance?.sickUsed ?? 0
        let earnedUsed = balance?.earnedUsed ?? 0
        return casualUsed + sickUsed + earnedUsed
    }

    private var filteredLeaves: [ConvexLeave] {
        scopedLeaves.filter {
            historyFilter.contains(status: $0.status ?? "pending") && matchesLeave($0, state: advancedFilter)
        }
    }

    private var scopedLeaves: [ConvexLeave] {
        guard loadedToken == authStore.currentSession?.token, loadedViewer == authStore.currentSession?.user._id else { return [] }
        switch activeScope {
        case .my:
            return leaves.filter { $0.staffId == authStore.currentSession?.user._id && $0.staffId != nil }
        case .team:
            return pendingLeaves
        case .all:
            return allLeaves
        }
    }

    private var isApprovalScope: Bool {
        switch activeScope {
        case .my:
            return false
        case .team:
            return canManageTeamLeaves
        case .all:
            return canViewAllLeaves
        }
    }

    private var emptyTitle: String {
        isApprovalScope ? "No Leave Approvals" : "No Leave Submitted!"
    }

    private var emptyDescription: String {
        isApprovalScope ? "There are no pending leave requests in review right now." : "Ready to catch some fresh air? Click \"Apply Leave\" and take that well-deserved break!"
    }

    private func leaveMetric(_ title: String, value: Double?, dot: Color) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 8) {
                Circle().fill(dot).frame(width: 8, height: 8)
                Text(title)
                    .font(.system(size: 14, weight: .semibold))
                    .foregroundStyle(Color.appSecondaryText)
            }
            Text(value.map { String(format: $0.rounded() == $0 ? "%.0f" : "%.1f", $0) } ?? "--")
                .font(.system(size: 32, weight: .bold))
                .foregroundStyle(Color.appPrimaryText)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .frame(height: 104)
        .padding(.horizontal, 16)
        .background(Color.appSurface, in: RoundedRectangle(cornerRadius: 10, style: .continuous))
    }

    private var leaveEmptyState: some View {
        VStack(spacing: 14) {
            leaveEmptyArtwork
                .frame(width: 142, height: 142)

            Text(emptyTitle)
                .font(.system(size: 22, weight: .bold))
                .foregroundStyle(Color.appPrimaryText)

            Text(emptyDescription)
                .font(.system(size: 15, weight: .regular))
                .multilineTextAlignment(.center)
                .foregroundStyle(Color.appTertiaryText)
                .lineSpacing(2)
                .padding(.horizontal, 24)
        }
    }

    private var leaveEmptyArtwork: some View {
        ZStack {
            ForEach(0..<9, id: \.self) { index in
                Circle()
                    .fill(index.isMultiple(of: 2) ? Color(hex: 0xDCE8FF) : Color.white)
                    .frame(width: index.isMultiple(of: 2) ? 7 : 5, height: index.isMultiple(of: 2) ? 7 : 5)
                    .offset(x: CGFloat([-56, -38, -16, 22, 48, 58, -50, 36, 4][index]), y: CGFloat([-42, 36, -60, -48, 28, -8, 2, -65, 54][index]))
            }

            Image(systemName: "paperplane.fill")
                .font(.system(size: 18, weight: .bold))
                .foregroundStyle(Color(hex: 0xAEC8FF))
                .rotationEffect(.degrees(22))
                .offset(x: 52, y: -34)

            RoundedRectangle(cornerRadius: 16, style: .continuous)
                .fill(
                    LinearGradient(
                        colors: [Color(hex: 0xCFDCFF), Color(hex: 0xAFC3FA)],
                        startPoint: .top,
                        endPoint: .bottom
                    )
                )
                .frame(width: 72, height: 92)
                .overlay(alignment: .top) {
                    RoundedRectangle(cornerRadius: 7, style: .continuous)
                        .stroke(Color(hex: 0xBCD0FF), lineWidth: 7)
                        .frame(width: 34, height: 22)
                        .offset(y: -12)
                }
                .overlay {
                    HStack(spacing: 6) {
                        ForEach(0..<3, id: \.self) { _ in
                            RoundedRectangle(cornerRadius: 5, style: .continuous)
                                .fill(Color(hex: 0x9FB4EC).opacity(0.85))
                                .frame(width: 8, height: 64)
                        }
                    }
                    .offset(y: 6)
                }
                .shadow(color: Color(hex: 0x9FB4EC).opacity(0.35), radius: 16, y: 10)

            Circle()
                .fill(Color(hex: 0x8FA7E8))
                .frame(width: 12, height: 12)
                .offset(x: -22, y: 52)
            Circle()
                .fill(Color(hex: 0x8FA7E8))
                .frame(width: 12, height: 12)
                .offset(x: 22, y: 52)
        }
    }

    private func balanceTypeChip(_ title: String, remaining: Double, total: Double) -> some View {
        VStack(spacing: 2) {
            Text(title)
                .font(.system(size: 14, weight: .semibold))
                .foregroundStyle(Color.appSecondaryText)
            Text("\(Int(remaining))/\(Int(total))")
                .font(.system(size: 16, weight: .bold))
                .foregroundStyle(Color.appPrimaryText)
        }
        .frame(maxWidth: .infinity)
        .padding(.vertical, 10)
        .background(Color.appSurface, in: RoundedRectangle(cornerRadius: 14, style: .continuous))
    }

    private func androidLeaveCard(_ leave: ConvexLeave, approvalMode: Bool) -> some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack(spacing: 10) {
                Image(systemName: "calendar.badge.clock")
                    .font(.system(size: 17, weight: .semibold))
                    .foregroundStyle(Color(hex: 0x0B61CA))
                Text(dateHeading(for: leave))
                    .font(.system(size: 16, weight: .bold))
                    .foregroundStyle(Color.appPrimaryText)
                    .lineLimit(1)
                    .minimumScaleFactor(0.82)
                Spacer()
                if !approvalMode && activeScope == .my && canCancel(leave) {
                    Button {
                        cancelingLeave = leave
                    } label: {
                        Image(systemName: "trash")
                            .font(.system(size: 15, weight: .semibold))
                            .foregroundStyle(Color(hex: 0xEF4444))
                            .frame(width: 34, height: 34)
                            .background(Color.appSurface, in: RoundedRectangle(cornerRadius: 8, style: .continuous))
                            .overlay {
                                RoundedRectangle(cornerRadius: 8, style: .continuous)
                                    .stroke(Color(hex: 0xFCA5A5), lineWidth: 1)
                            }
                    }
                    .buttonStyle(.plain)
                }
            }

            HStack(alignment: .top, spacing: 12) {
                VStack(alignment: .leading, spacing: 6) {
                    Text(cleanReason(for: leave))
                        .font(.system(size: 14, weight: .bold))
                        .foregroundStyle(Color.appPrimaryText)
                        .lineLimit(1)
                        .minimumScaleFactor(0.8)
                    Text(shortRange(for: leave))
                        .font(.system(size: 12, weight: .regular))
                        .foregroundStyle(Color.appSecondaryText)
                }
                Spacer(minLength: 10)
                VStack(alignment: .trailing, spacing: 6) {
                    Text(leaveTypeLabel(for: leave))
                        .font(.system(size: 14, weight: .bold))
                        .foregroundStyle(Color.appPrimaryText)
                        .lineLimit(1)
                        .minimumScaleFactor(0.76)
                    Text(dayCountText(for: leave))
                        .font(.system(size: 12, weight: .regular))
                        .foregroundStyle(Color.appSecondaryText)
                }
            }
            .padding(12)
            .background(Color.appFieldBackground, in: RoundedRectangle(cornerRadius: 8, style: .continuous))
            .overlay {
                RoundedRectangle(cornerRadius: 8, style: .continuous)
                    .stroke(Color.appSeparator, lineWidth: 1)
            }

            HStack(spacing: 8) {
                statusInline(leave.status ?? "pending")
                Spacer(minLength: 8)
                Text("By")
                    .font(.system(size: 12, weight: .medium))
                    .foregroundStyle(Color.appSecondaryText)
                Circle()
                    .fill(Color.appFieldBackground)
                    .frame(width: 26, height: 26)
                    .overlay {
                        Text(authorName(for: leave, approvalMode: approvalMode).prefix(1).uppercased())
                            .font(.system(size: 12, weight: .bold))
                            .foregroundStyle(Color.appSecondaryText)
                    }
                Text(authorName(for: leave, approvalMode: approvalMode))
                    .font(.system(size: 13, weight: .semibold))
                    .foregroundStyle(Color.appPrimaryText)
                    .lineLimit(1)
                    .minimumScaleFactor(0.72)
            }

            if approvalMode && canAct(leave) {
                approvalActions(for: leave)
            }
        }
        .padding(14)
        .background(Color.appSurface, in: RoundedRectangle(cornerRadius: 12, style: .continuous))
    }

    @ViewBuilder
    private func approvalActions(for leave: ConvexLeave) -> some View {
        if historyFilter == .review {
            HStack(spacing: 10) {
                Button {
                    approveLeave(leave)
                } label: {
                    Text(actionInFlightId == leave._id ? "Working..." : "Approve")
                        .font(.system(size: 13, weight: .semibold))
                        .foregroundStyle(.white)
                        .frame(maxWidth: .infinity)
                        .frame(height: 40)
                        .background(MconnectButtonStyle.primaryColor, in: Capsule())
                }
                .buttonStyle(.plain)
                .disabled(actionInFlightId != nil)

                Button {
                    rejectingLeave = leave
                    rejectReason = ""
                } label: {
                    Text("Reject")
                        .font(.system(size: 13, weight: .semibold))
                        .foregroundStyle(.white)
                        .frame(maxWidth: .infinity)
                        .frame(height: 40)
                        .background(Color(hex: 0xEF4444), in: Capsule())
                }
                .buttonStyle(.plain)
                .disabled(actionInFlightId != nil)
            }
        }
    }

    private func infoTile(_ title: String, _ value: String) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(title)
                .font(.system(size: 11, weight: .medium))
                .foregroundStyle(Color.appTertiaryText)
            Text(value)
                .font(.system(size: 14, weight: .semibold))
                .foregroundStyle(Color.appPrimaryText)
                .lineLimit(1)
                .minimumScaleFactor(0.75)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(10)
        .background(Color.appSurface, in: RoundedRectangle(cornerRadius: 12))
    }

    private func balanceSection(_ balance: ConvexLeaveBalance) -> some View {
        Section("Leave Balance") {
            HStack(spacing: 16) {
                balanceChip("Casual", remaining: balance.casualRemaining, total: balance.casual ?? 0, color: .blue)
                balanceChip("Sick", remaining: balance.sickRemaining, total: balance.sick ?? 0, color: .orange)
                balanceChip("Earned", remaining: balance.earnedRemaining, total: balance.earned ?? 0, color: .green)
            }
            .listRowInsets(EdgeInsets(top: 12, leading: 16, bottom: 12, trailing: 16))
        }
    }

    private func balanceChip(_ label: String, remaining: Double, total: Double, color: Color) -> some View {
        VStack(spacing: 4) {
            Text("\(Int(remaining))")
                .font(.title2.weight(.bold))
                .foregroundStyle(color)
            Text("/ \(Int(total))")
                .font(.caption2)
                .foregroundStyle(.secondary)
            Text(label)
                .font(.caption.weight(.medium))
                .foregroundStyle(.secondary)
        }
        .frame(maxWidth: .infinity)
        .padding(.vertical, 10)
        .background(color.opacity(0.1), in: RoundedRectangle(cornerRadius: 10))
    }

    private func leaveRow(_ leave: ConvexLeave) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack {
                Text(leave.leaveTypeLabel)
                    .font(.headline)
                Spacer()
                statusBadge(leave.status ?? "pending")
            }
            HStack {
                Label(leave.fromDate ?? "--", systemImage: "calendar")
                if let to = leave.toDate, to != leave.fromDate {
                    Text("→ \(to)")
                }
                Spacer()
                if let days = leave.days {
                    Text("\(Int(days)) day\(days > 1 ? "s" : "")")
                        .font(.subheadline.weight(.medium))
                        .foregroundStyle(.secondary)
                }
            }
            .font(.subheadline)
            .foregroundStyle(.secondary)

            if let reason = leave.reason, !reason.isEmpty {
                Text(reason)
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
                    .lineLimit(2)
            }
        }
        .padding(.vertical, 4)
    }

    private func statusBadge(_ status: String) -> some View {
        Text(status.capitalized)
            .font(.caption.weight(.semibold))
            .padding(.horizontal, 8)
            .padding(.vertical, 3)
            .background(statusColor(status).opacity(0.15), in: Capsule())
            .foregroundStyle(statusColor(status))
    }

    private func statusInline(_ status: String) -> some View {
        HStack(spacing: 5) {
            if LeaveHistoryFilter.review.contains(status: status) {
                ProgressView()
                    .controlSize(.mini)
                    .tint(statusColor(status))
            } else {
                Circle()
                    .fill(statusColor(status))
                    .frame(width: 7, height: 7)
            }
            Text(statusText(status))
                .font(.system(size: 12, weight: .bold))
                .foregroundStyle(statusColor(status))
                .lineLimit(1)
        }
    }

    private func statusColor(_ status: String) -> Color {
        switch status.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() {
        case "approved": return .green
        case "rejected": return .red
        case "cancelled": return .gray
        default: return .orange
        }
    }

    private func statusText(_ status: String) -> String {
        switch status.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() {
        case "approved":
            return "Approved"
        case "rejected":
            return "Rejected"
        case "cancelled", "canceled":
            return "Cancelled"
        default:
            return "In Review"
        }
    }

    private func cleanReason(for leave: ConvexLeave) -> String {
        let reason = leave.reason?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        return reason.isEmpty ? leave.leaveTypeLabel : reason
    }

    private func dayCountText(for leave: ConvexLeave) -> String {
        // A half-day always counts as 0.5, matching Android's leave card.
        if leave.isHalfDayLeave { return "0.5 Day" }
        let days = Int(leave.days ?? 0)
        return "\(days) Day\(days == 1 ? "" : "s")"
    }

    /// Leave type label with the "Half-day (Session)" suffix for half-day
    /// leaves, mirroring Android's `leaveTypeDisplay` in LeavesFragment.
    private func leaveTypeLabel(for leave: ConvexLeave) -> String {
        guard leave.isHalfDayLeave else { return leave.leaveTypeLabel }
        let rawType = (leave.leaveType ?? "")
            .replacingOccurrences(of: "_", with: " ")
            .split(separator: " ")
            .map { $0.prefix(1).uppercased() + $0.dropFirst().lowercased() }
            .joined(separator: " ")
        let base = rawType.isEmpty ? "Leave" : rawType
        let rawSession = leave.halfDaySession?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        if !rawSession.isEmpty {
            let session = rawSession.prefix(1).uppercased() + rawSession.dropFirst().lowercased()
            return "\(base) Half-day (\(session)) Leave"
        }
        return "\(base) Half-day Leave"
    }

    private func authorName(for leave: ConvexLeave, approvalMode: Bool) -> String {
        if let staffName = leave.staffName, !staffName.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            return staffName
        }
        if approvalMode {
            return "Team Member"
        }
        return "Self"
    }

    private func dateHeading(for leave: ConvexLeave) -> String {
        fullDate(leave.fromDate) ?? shortDate(leave.fromDate) ?? leave.fromDate ?? "--"
    }

    private func shortRange(for leave: ConvexLeave) -> String {
        let from = shortDateWithoutYear(leave.fromDate) ?? shortDate(leave.fromDate) ?? leave.fromDate ?? "--"
        let to = shortDateWithoutYear(leave.toDate) ?? shortDate(leave.toDate) ?? leave.toDate ?? "--"
        return leave.toDate == nil || leave.toDate == leave.fromDate ? from : "\(from) - \(to)"
    }

    private func dateRange(for leave: ConvexLeave) -> String {
        let from = shortDate(leave.fromDate) ?? leave.fromDate ?? "--"
        let to = shortDate(leave.toDate) ?? leave.toDate ?? "--"
        return leave.toDate == nil || leave.toDate == leave.fromDate ? from : "\(from) - \(to)"
    }

    private func shortDate(_ raw: String?) -> String? {
        guard let raw, !raw.isEmpty else { return nil }
        let iso = ISO8601DateFormatter()
        if let date = iso.date(from: raw) {
            return Self.dayFormatter.string(from: date)
        }
        if let date = Self.ymdFormatter.date(from: raw) {
            return Self.dayFormatter.string(from: date)
        }
        return raw
    }

    private func shortDateWithoutYear(_ raw: String?) -> String? {
        parseDate(raw).map { Self.dayMonthFormatter.string(from: $0) }
    }

    private func fullDate(_ raw: String?) -> String? {
        parseDate(raw).map { Self.fullDayFormatter.string(from: $0) }
    }

    private func parseDate(_ raw: String?) -> Date? {
        guard let raw, !raw.isEmpty else { return nil }
        let iso = ISO8601DateFormatter()
        if let date = iso.date(from: raw) {
            return date
        }
        return Self.ymdFormatter.date(from: raw)
    }

    private static let ymdFormatter: DateFormatter = {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.dateFormat = "yyyy-MM-dd"
        return formatter
    }()

    private static let dayFormatter: DateFormatter = {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.dateFormat = "d MMM yyyy"
        return formatter
    }()

    private static let fullDayFormatter: DateFormatter = {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.dateFormat = "d MMMM yyyy"
        return formatter
    }()

    private static let dayMonthFormatter: DateFormatter = {
        let formatter = CachedDateFormatters.formatter("d MMM", posix: true)
        return formatter
    }()

    private var leavesCacheKey: String {
        let owner = HRRequestAccess.cacheScope(actor: authStore.currentSession?.user._id, backend: AppConfig.baseURL)
        return "leaves.v2.my.\(owner).\(HRApplicationDayRules.period().key).\(leaveFacetCacheKey)"
    }

    private var leaveFacetCacheKey: String {
        let ids = ["status", "leaveType", "staff"]
            .map { advancedFilter.selected($0).sorted().joined(separator: ",") }
            .joined(separator: "|")
        return "\(advancedFilter.fromDate?.timeIntervalSince1970 ?? 0)-\(advancedFilter.toDate?.timeIntervalSince1970 ?? 0)-\(ids)"
    }

    private var teamLeavesCacheKey: String {
        let owner = HRRequestAccess.cacheScope(actor: authStore.currentSession?.user._id, backend: AppConfig.baseURL)
        return "leaves.v2.team.\(owner).\(leaveFacetCacheKey)"
    }

    private var allLeavesCacheKey: String {
        let owner = HRRequestAccess.cacheScope(actor: authStore.currentSession?.user._id, backend: AppConfig.baseURL)
        return "leaves.v2.all.\(owner).\(leaveFacetCacheKey)"
    }

    private func loadData(force: Bool = false) {
        actionOwner.update(actionViewer)
        guard let token = authStore.currentSession?.token else {
            loadGeneration += 1; loadTask?.cancel()
            leaves = []; pendingLeaves = []; allLeaves = []; balance = nil
            actionInFlightId = nil; activeActionReceipt = nil; rejectingLeave = nil; cancelingLeave = nil
            return
        }
        if loadedToken != token || loadedViewer != authStore.currentSession?.user._id {
            leaves = []; pendingLeaves = []; allLeaves = []; balance = nil
            actionInFlightId = nil; activeActionReceipt = nil; rejectingLeave = nil; cancelingLeave = nil
            loadedToken = token
            loadedViewer = authStore.currentSession?.user._id
        }
        let period = HRApplicationDayRules.period()
        if loadedPeriod != period.key { balance = nil; loadedPeriod = period.key }
        let key = "\(token)|\(leavesCacheKey)|\(canManageTeamLeaves)|\(canViewAllLeaves)"
        if !force && key == loadKey && loadTask != nil && isLoading { return }
        loadGeneration += 1
        let generation = loadGeneration
        loadTask?.cancel()
        loadKey = key

        // Cache-first: paint the last-known "My Leaves" snapshot (list + balance)
        // INSTANTLY on a cold open so the skeleton only shows on a true first
        // load with nothing cached (Android LocalCache parity).
        if leaves.isEmpty,
           let cached = LocalCache.get(leavesCacheKey, as: LeavesCacheSnapshot.self) {
            leaves = cached.leaves
            if let cachedBalance = cached.balance { balance = cachedBalance }
        }
        if pendingLeaves.isEmpty,
           let cached = LocalCache.get(teamLeavesCacheKey, as: [ConvexLeave].self) {
            pendingLeaves = cached
        }
        if canViewAllLeaves && allLeaves.isEmpty,
           let cached = LocalCache.get(allLeavesCacheKey, as: [ConvexLeave].self) {
            allLeaves = cached
        }
        if !canViewAllLeaves { allLeaves = [] }

        let year = period.year
        let fromDate = advancedFilter.fromDate.map { AppModuleFormatters.ymd.string(from: $0) }
        let toDate = (advancedFilter.toDate ?? advancedFilter.fromDate).map { AppModuleFormatters.ymd.string(from: $0) }
        let leaveType = advancedFilter.selected("leaveType").first
        let staffId = advancedFilter.selected("staff").first
        let status = advancedFilter.selected("status").first
        let apiStatus = status == "review" ? "pending" : status
        let mineKey = leavesCacheKey
        let teamKey = teamLeavesCacheKey
        let allKey = allLeavesCacheKey
        let viewer = authStore.currentSession?.user._id
        let loadTeam = true
        let loadAll = canViewAllLeaves
        isLoading = true
        teamLoading = loadTeam
        allLoading = loadAll
        errorMessage = nil
        loadTask = Task {
            async let mine: Void = refreshMyLeaves(token: token, generation: generation, staffId: viewer,
                fromDate: fromDate, toDate: toDate, status: apiStatus, leaveType: leaveType, cacheKey: mineKey)
            async let totals: Void = refreshLeaveBalance(token: token, generation: generation, year: year, cacheKey: mineKey)
            async let team: Void = refreshLeaveApprovals(token: token, generation: generation, enabled: loadTeam,
                all: false, viewer: viewer, staffId: staffId, fromDate: fromDate, toDate: toDate,
                status: apiStatus, leaveType: leaveType, cacheKey: teamKey)
            async let all: Void = refreshLeaveApprovals(token: token, generation: generation, enabled: loadAll,
                all: true, viewer: viewer, staffId: staffId, fromDate: fromDate, toDate: toDate,
                status: apiStatus, leaveType: leaveType, cacheKey: allKey)
            _ = await (mine, totals, team, all)
            if isCurrentLoad(generation, token: token) { loadTask = nil }
        }
    }

    private var scopeLoading: Bool {
        switch activeScope { case .my: return isLoading; case .team: return teamLoading; case .all: return allLoading }
    }

    private func isCurrentLoad(_ generation: Int, token: String) -> Bool {
        !Task.isCancelled && generation == loadGeneration && authStore.currentSession?.token == token &&
            loadedViewer == authStore.currentSession?.user._id
    }

    @MainActor private func refreshMyLeaves(token: String, generation: Int, staffId: String?, fromDate: String?, toDate: String?, status: String?, leaveType: String?, cacheKey: String) async {
        defer { if isCurrentLoad(generation, token: token) { isLoading = false } }
        do {
            guard isCurrentLoad(generation, token: token) else { return }
            myPages.configure { cursor in
                try await HRConvexAPIService.getMyLeavesPage(token: token, fromDate: fromDate, toDate: toDate,
                    status: status, leaveType: leaveType, cursor: cursor)
            }
            guard let rows = try await myPages.loadNext() else { return }
            guard isCurrentLoad(generation, token: token) else { return }
            leaves = rows
            LocalCache.put(cacheKey, LeavesCacheSnapshot(leaves: rows, balance: balance))
        } catch {
            if isCurrentLoad(generation, token: token) && leaves.isEmpty { errorMessage = error.localizedDescription }
        }
    }

    @MainActor private func refreshLeaveBalance(token: String, generation: Int, year: Int, cacheKey: String) async {
        let requestPeriod = loadedPeriod
        guard let fresh = try? await HRConvexAPIService.getLeaveBalance(token: token, year: year),
              isCurrentLoad(generation, token: token), requestPeriod == HRApplicationDayRules.period().key else { return }
        balance = fresh
        LocalCache.put(cacheKey, LeavesCacheSnapshot(leaves: leaves, balance: fresh))
    }

    @MainActor private func refreshLeaveApprovals(token: String, generation: Int, enabled: Bool, all: Bool, viewer: String?, staffId: String?, fromDate: String?, toDate: String?, status: String?, leaveType: String?, cacheKey: String) async {
        guard enabled, isCurrentLoad(generation, token: token) else { return }
        defer {
            if isCurrentLoad(generation, token: token) {
                if all { allLoading = false } else { teamLoading = false }
            }
        }
        let feed = all ? allPages : reviewPages
        feed.configure { cursor in
            try await HRConvexAPIService.getLeaveApprovalsPage(token: token, all: all, staffId: staffId,
                fromDate: fromDate, toDate: toDate, status: status, leaveType: leaveType, cursor: cursor)
        }
        do {
            guard let rows = try await feed.loadNext(), isCurrentLoad(generation, token: token) else { return }
            if all { allLeaves = rows } else { pendingLeaves = rows }
            LocalCache.put(cacheKey, rows)
        } catch {
            if isCurrentLoad(generation, token: token) { errorMessage = error.localizedDescription }
        }
    }

    @MainActor private func loadNextLeavePage() async {
        guard let token = authStore.currentSession?.token else { return }
        let generation = loadGeneration
        let scope = activeScope
        if scope == .all && !canViewAllLeaves { return }
        let feed = scope == .my ? myPages : (scope == .all ? allPages : reviewPages)
        do {
            guard let rows = try await feed.loadNext(), isCurrentLoad(generation, token: token) else { return }
            switch scope {
            case .my: leaves = rows
            case .team: pendingLeaves = rows
            case .all: allLeaves = rows
            }
        } catch {
            if isCurrentLoad(generation, token: token) { errorMessage = error.localizedDescription }
        }
    }

    @MainActor
    private func resolveReportingScope() async {
        guard let token = authStore.currentSession?.token else { return }
        let hasTeam = (try? await HRConvexAPIService.hasReportingTeam(token: token)) ?? false
        guard authStore.currentSession?.token == token else { return }
        isReportingManager = hasTeam
    }

    private func canCancel(_ leave: ConvexLeave) -> Bool {
        guard loadedToken == authStore.currentSession?.token, loadedViewer == authStore.currentSession?.user._id else { return false }
        let today = HRApplicationSupport.apiDate(Date(), timeZone: TimeZone(identifier: "Asia/Kolkata")!)
        return HRRequestAccess.canCancelLeave(leave.accessRow, actor: authStore.currentSession?.user._id, todayIST: today)
    }

    private func canAct(_ leave: ConvexLeave) -> Bool {
        loadedToken == authStore.currentSession?.token && loadedViewer == authStore.currentSession?.user._id &&
        HRRequestAccess.canAct(leave.accessRow, actor: authStore.currentSession?.user._id,
            admin: authStore.isAdmin, kind: .leave, approveGrant: authStore.hasPermission("leaves.approve"))
    }

    private var actionViewer: HRRequestAccess.Viewer? {
        HRRequestAccess.Viewer(actor: authStore.currentSession?.user._id,
            token: authStore.currentSession?.token, backend: AppConfig.baseURL)
    }

    // Release only this operation's local guard, including after a view retires.
    private func finishAction(_ receipt: UUID) {
        guard activeActionReceipt == receipt else { return }
        activeActionReceipt = nil
        actionInFlightId = nil
    }

    private func operationIsCurrent(token: String) -> (() -> Bool)? {
        guard token == authStore.currentSession?.token, let ticket = actionOwner.capture(),
              actionOwner.isCurrent(ticket, viewer: actionViewer) else { return nil }
        return { actionOwner.isCurrent(ticket, viewer: actionViewer) }
    }

    private func cancelLeave(_ leave: ConvexLeave) {
        guard actionInFlightId == nil, canCancel(leave), let token = authStore.currentSession?.token else { return }
        guard let isCurrent = operationIsCurrent(token: token) else { return }
        let actionReceipt = UUID()
        activeActionReceipt = actionReceipt
        actionInFlightId = leave._id
        Task {
            defer { finishAction(actionReceipt) }
            do {
                guard isCurrent() else { return }
                try await HRRequestAccess.perform(isCurrent: isCurrent) {
                    try await HRConvexAPIService.cancelLeave(token: token, id: leave._id)
                }
                guard isCurrent() else { return }
                cancelingLeave = nil
                loadData(force: true)
            } catch {
                if Self.isCancellation(error) { return }
                if isCurrent() { errorMessage = error.localizedDescription }
            }
        }
    }

    private func approveLeave(_ leave: ConvexLeave) {
        guard actionInFlightId == nil, canAct(leave), let token = authStore.currentSession?.token else { return }
        guard let isCurrent = operationIsCurrent(token: token) else { return }
        let actionReceipt = UUID()
        activeActionReceipt = actionReceipt
        actionInFlightId = leave._id
        Task {
            defer { finishAction(actionReceipt) }
            do {
                guard isCurrent() else { return }
                try await HRRequestAccess.perform(isCurrent: isCurrent) {
                    try await HRConvexAPIService.approveLeave(token: token, id: leave._id)
                }
                guard isCurrent() else { return }
                loadData(force: true)
            } catch {
                if Self.isCancellation(error) { return }
                if isCurrent() { errorMessage = error.localizedDescription }
            }
        }
    }

    private func rejectLeave(_ leave: ConvexLeave, reason: String) {
        guard actionInFlightId == nil, canAct(leave), let token = authStore.currentSession?.token else { return }
        guard let isCurrent = operationIsCurrent(token: token) else { return }
        let actionReceipt = UUID()
        activeActionReceipt = actionReceipt
        actionInFlightId = leave._id
        Task {
            defer {
                finishAction(actionReceipt)
                if isCurrent() {
                    rejectingLeave = nil
                    rejectReason = ""
                }
            }
            do {
                guard isCurrent() else { return }
                try await HRRequestAccess.perform(isCurrent: isCurrent) {
                    try await HRConvexAPIService.rejectLeave(token: token, id: leave._id, reason: reason)
                }
                guard isCurrent() else { return }
                loadData(force: true)
            } catch {
                if Self.isCancellation(error) { return }
                if isCurrent() { errorMessage = error.localizedDescription }
            }
        }
    }

    private var leaveFilterCategories: [AdvancedFilterCategory] {
        var categories = [
            AdvancedFilterCategory(id: "date", title: "Date", showsDateRange: true),
            AdvancedFilterCategory(
                id: "status",
                title: "Status",
                options: [
                    AdvancedFilterOption(id: "review", label: "Review"),
                    AdvancedFilterOption(id: "approved", label: "Approved"),
                    AdvancedFilterOption(id: "rejected", label: "Rejected")
                ],
                selectionMode: .single
            ),
            AdvancedFilterCategory(id: "leaveType", title: "Leave Type", options: uniqueLeaveOptions { leave in
                guard let id = leave.leaveType?.nonBlank else { return nil }
                return AdvancedFilterOption(id: id.lowercased(), label: leave.leaveTypeLabel)
            })
        ]
        if activeScope != .my {
            categories.append(AdvancedFilterCategory(id: "staff", title: "Staff", options: uniqueLeaveOptions { leave in
                guard let id = leave.staffId?.nonBlank, let name = leave.staffName?.nonBlank else { return nil }
                return AdvancedFilterOption(id: id, label: name)
            }))
        }
        return categories
    }

    private func uniqueLeaveOptions(_ transform: (ConvexLeave) -> AdvancedFilterOption?) -> [AdvancedFilterOption] {
        var seen = Set<String>()
        return scopedLeaves.compactMap(transform).filter { seen.insert($0.id).inserted }.sorted { $0.label < $1.label }
    }

    private func matchesLeave(_ leave: ConvexLeave, state: AdvancedFilterState) -> Bool {
        if let from = state.fromDate, (leave.toDate ?? leave.fromDate ?? "") < AppModuleFormatters.ymd.string(from: from) { return false }
        if let to = state.toDate, (leave.fromDate ?? "") > AppModuleFormatters.ymd.string(from: to) { return false }
        let selectedStatus = state.selected("status").first
        let statusFilter = selectedStatus.map(leaveHistoryFilter) ?? historyFilter
        if !statusFilter.contains(status: leave.status ?? "pending") { return false }
        let types = state.selected("leaveType")
        if !types.isEmpty && !types.contains(leave.leaveType?.lowercased() ?? "") { return false }
        let staff = state.selected("staff")
        if !staff.isEmpty && !staff.contains(leave.staffId ?? "") { return false }
        return true
    }

    private func leaveStatusID(_ filter: LeaveHistoryFilter) -> String {
        switch filter {
        case .review: return "review"
        case .approved: return "approved"
        case .rejected: return "rejected"
        }
    }

    private func leaveHistoryFilter(_ id: String) -> LeaveHistoryFilter {
        switch id {
        case "approved": return .approved
        case "rejected": return .rejected
        default: return .review
        }
    }

    private static func isCancellation(_ error: Error) -> Bool {
        if error is CancellationError { return true }
        return (error as NSError).code == NSURLErrorCancelled
    }
}

/// Codable snapshot of the "My Leaves" scope (list + balance) cached for
/// instant cold-open paint and offline resilience.
private struct LeavesCacheSnapshot: Codable {
    let leaves: [ConvexLeave]
    let balance: ConvexLeaveBalance?
}

private enum LeaveScope: CaseIterable, Identifiable {
    case my
    case team
    case all

    var id: Self { self }

    var title: String {
        switch self {
        case .my: return "My Leaves"
        case .team: return "Team Leaves"
        case .all: return "All Leaves"
        }
    }

    var balanceTitle: String {
        switch self {
        case .my, .all: return "Total Leave"
        case .team: return "Team Leaves"
        }
    }
}

private enum LeaveHistoryFilter: CaseIterable, Identifiable {
    case review
    case approved
    case rejected

    var id: Self { self }

    func title(with leaves: [ConvexLeave]) -> String {
        let count = leaves.filter { contains(status: $0.status ?? "pending") }.count
        switch self {
        case .review:
            return "Review (\(count))"
        case .approved:
            return "Approved (\(count))"
        case .rejected:
            return "Rejected (\(count))"
        }
    }

    func contains(status: String) -> Bool {
        let normalized = status.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        if normalized == "cancelled" || normalized == "canceled" {
            return false
        }
        switch bucket(for: status) {
        case .review:
            return self == .review
        case .approved:
            return self == .approved
        case .rejected:
            return self == .rejected
        }
    }

    private func bucket(for status: String) -> Self {
        switch status.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() {
        case "approved":
            return .approved
        case "rejected":
            return .rejected
        default:
            return .review
        }
    }
}
