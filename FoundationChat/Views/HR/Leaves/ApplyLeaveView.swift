import SwiftUI

private struct LeaveCategoryOption: Identifiable, Equatable, Sendable {
    let id: String
    let label: String
    let backendCode: String
    let balanceTracked: Bool

    // Every category now submits its own backend code. Half-day used to be a
    // pseudo-category here, which forced the app to GUESS which balance to
    // book it against — the staff could not choose. It is now a toggle ON the
    // selected type (see ApplyLeaveView.isHalfDay), matching the web.
    var submitCode: String { backendCode }

    static let defaultOptions = options(from: ["unpaid", "compensatory"])

    static func options(from backendTypes: [String]) -> [LeaveCategoryOption] {
        let normalizedTypes = backendTypes
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() }
            .filter { !$0.isEmpty }
        var seenIds = Set<String>()
        var result: [LeaveCategoryOption] = []

        for type in normalizedTypes {
            let option = LeaveCategoryOption(
                id: type,
                label: prettyLabel(for: type),
                backendCode: type,
                balanceTracked: balanceTracked(for: type)
            )
            if seenIds.insert(type).inserted {
                result.append(option)
            }
        }

        return result.isEmpty ? defaultOptions : result
    }

    private static func balanceTracked(for value: String) -> Bool {
        switch value {
        case "unpaid":
            return false
        default:
            return true
        }
    }

    private static func prettyLabel(for value: String) -> String {
        switch value {
        case "casual": return "Casual Leave"
        case "sick": return "Sick Leave"
        case "earned": return "Earned Leave"
        case "unpaid": return "Unpaid Leave"
        case "compensatory": return "Compensatory Leave"
        default:
            let base = value
                .replacingOccurrences(of: "_", with: " ")
                .split(separator: " ")
                .map { part in
                    part.prefix(1).uppercased() + part.dropFirst().lowercased()
                }
                .joined(separator: " ")
            return base.localizedCaseInsensitiveContains("leave") ? base : "\(base) Leave"
        }
    }
}

struct ApplyLeaveView: View {
    @Environment(AuthStore.self) private var authStore
    @Environment(\.dismiss) private var dismiss

    @State private var leaveTypes = LeaveCategoryOption.defaultOptions
    @State private var selectedLeaveCategory = LeaveCategoryOption.defaultOptions[0]
    @State private var fromDate: Date?
    @State private var toDate: Date?
    @State private var reason = ""
    /// Web parity: a half day is an option ON the chosen leave type, so the
    /// staff decide which balance the 0.5 day comes out of.
    @State private var isHalfDay = false
    @State private var selectedHalfDaySession = "Morning"
    @State private var compOffCredits: [ConvexCompOffCredit] = []
    @State private var selectedCompOffCredit: ConvexCompOffCredit?
    @State private var compOffCreditsLoaded = false
    /// MMS-290: true only once the credit list actually came back; a failed
    /// fetch leaves it false so Comp Off stays pickable (unknown != empty).
    @State private var compOffCreditsFetched = false
    @State private var isLoadingCompOffCredits = false
    @State private var isSubmitting = false
    @State private var formToken: String?
    @State private var formStaffID: String?
    private var isCurrentForm: Bool {
        formToken != nil && formStaffID != nil && authStore.currentSession?.token == formToken &&
            authStore.currentSession?.user._id == formStaffID
    }
    @State private var errorMessage: String?
    @State private var showCategorySheet = false
    @State private var showCompOffCreditSheet = false
    @State private var showDurationSheet = false
    @State private var showSubmitConfirmation = false
    @FocusState private var isReasonFocused: Bool

    var unpaidUnavailable = false
    var balanceOwnerID: String? = nil
    var onApplied: (() -> Void)?

    private var unpaidIsUnavailable: Bool { unpaidUnavailable && balanceOwnerID == formStaffID && formStaffID != nil }

    private var canSubmit: Bool {
        if selectedLeaveCategory.backendCode == "unpaid" && unpaidIsUnavailable { return false }
        if selectedLeaveCategory.backendCode == "compensatory" {
            return selectedCompOffCredit != nil && fromDate != nil && !isSubmitting
        }
        return fromDate != nil && toDate != nil && !isSubmitting &&
            !reason.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }

    private var selectedLeaveTypeLabel: String {
        selectedLeaveCategory.label + (selectedLeaveCategory.backendCode == "unpaid" && unpaidIsUnavailable ? " · Unavailable" : "")
    }

    private var durationLabel: String {
        guard let fromDate, let toDate else { return "Select Duration" }
        if Calendar.current.isDate(fromDate, inSameDayAs: toDate) {
            return Self.labelDateFormatter.string(from: fromDate)
        }
        return "\(Self.labelDateFormatter.string(from: fromDate)) - \(Self.labelDateFormatter.string(from: toDate))"
    }

    private var isCompOff: Bool {
        selectedLeaveCategory.backendCode == "compensatory"
    }

    private var compOffCreditLabel: String {
        guard let selectedCompOffCredit else { return "Select Credit" }
        return Self.compOffCreditLabel(selectedCompOffCredit)
    }

    private var compOffCreditsCacheKey: String? {
        guard let user = authStore.currentSession?.user else { return nil }
        return "leaves.v2.compoff.credits.\(HRRequestAccess.cacheScope(actor: user._id, backend: AppConfig.baseURL))"
    }

    var body: some View {
        VStack(spacing: 0) {
            ScrollView {
                VStack(alignment: .leading, spacing: 0) {
                    Text("Fill Leave Information")
                        .font(.system(size: 18, weight: .bold))
                        .foregroundStyle(Color.appPrimaryText)

                    Text("Information about leave details")
                        .font(.system(size: 12, weight: .medium))
                        .foregroundStyle(Color.appSecondaryText)
                        .padding(.top, 2)

                    fieldLabel("Leave Category")
                        .padding(.top, 16)
                    applyField(icon: "doc.text", value: selectedLeaveTypeLabel, action: { showCategorySheet = true })

                    if isCompOff {
                        fieldLabel("Comp Off Credit")
                            .padding(.top, 16)
                        applyField(
                            icon: "checkmark.seal",
                            value: isLoadingCompOffCredits ? "Loading credits..." : compOffCreditLabel,
                            action: { showCompOffCreditPicker() }
                        )
                        .disabled(compOffCredits.isEmpty && compOffCreditsLoaded)
                        .opacity((compOffCredits.isEmpty && compOffCreditsLoaded) ? 0.55 : 1)

                        if compOffCreditsLoaded && compOffCredits.isEmpty {
                            Text("No comp-off balance available. You earn 1 comp-off credit by working a full day on your weekly-off or a holiday.")
                                .font(.system(size: 12, weight: .medium))
                                .foregroundStyle(Color.appSecondaryText)
                                .padding(.top, 8)
                        }
                    }

                    halfDayToggle
                        .padding(.top, 16)

                    fieldLabel(isCompOff ? "Comp Off Date" : (isHalfDay ? "Leave Date" : "Leave Duration"))
                        .padding(.top, 16)
                    applyField(icon: "calendar", value: durationLabel, action: { showDurationPicker() })

                    if isHalfDay {
                        halfDaySessionPicker
                            .padding(.top, 14)
                    }

                    if !isCompOff {
                        fieldLabel("Leave Description")
                            .padding(.top, 16)
                        TextField("Enter Leave Description", text: $reason, axis: .vertical)
                            .font(.system(size: 14))
                            .foregroundStyle(Color.appPrimaryText)
                            .lineLimit(4...6)
                            .focused($isReasonFocused)
                            .padding(.horizontal, 14)
                            .padding(.vertical, 10)
                            .frame(minHeight: 90, alignment: .topLeading)
                            .background(Color.appFieldBackground, in: RoundedRectangle(cornerRadius: 10, style: .continuous))
                            .overlay {
                                RoundedRectangle(cornerRadius: 10, style: .continuous)
                                    .stroke(Color.adaptiveTint(0xEAECF0), lineWidth: 1)
                            }
                    }

                    if let errorMessage {
                        Text(errorMessage)
                            .font(.system(size: 12, weight: .medium))
                            .foregroundStyle(Color(hex: 0xB42318))
                            .padding(.top, 10)
                    }
                }
                .padding(.horizontal, 20)
                .padding(.top, 16)
                .padding(.bottom, 18)
            }
            .scrollDismissesKeyboard(.interactively)

            submitButton
                .padding(.horizontal, 20)
                .padding(.top, 10)
                .padding(.bottom, 20)
                .background(Color.appSurface)
        }
        .background(Color.appSurface)
        .appCompactSheetCTAContainer()
        .task {
            if formToken == nil {
                formToken = authStore.currentSession?.token
                formStaffID = authStore.currentSession?.user._id
            }
            await loadLeaveTypes()
            // MMS-290: know up front whether Comp Off has any credits, so the
            // category sheet can mark it "· Unavailable".
            await loadCompOffCreditsIfNeeded()
        }
        .onDisappear {
            dismissKeyboard()
        }
        .onChange(of: authStore.currentSession?.token) { _, _ in dismiss() }
        .onChange(of: authStore.currentSession?.user._id) { _, _ in dismiss() }
        .sheet(isPresented: $showCategorySheet) {
            LeaveCategorySheet(
                leaveTypes: leaveTypes,
                selectedType: selectedLeaveCategory,
                unavailableCodes: Set((unpaidIsUnavailable ? ["unpaid"] : []) + (HRApplyAvailability.compOffAvailable(
                    creditsFetched: compOffCreditsFetched,
                    creditCount: compOffCredits.count
                ) ? [] : ["compensatory"])),
                onClose: { showCategorySheet = false },
                onSubmit: { category in
                    applySelectedCategory(category)
                    showCategorySheet = false
                }
            )
            .appLibraryNativeSheet([.height(categorySheetHeight)])
        }
        .sheet(isPresented: $showCompOffCreditSheet) {
            CompOffCreditSheet(
                credits: compOffCredits,
                selectedCredit: selectedCompOffCredit,
                onClose: { showCompOffCreditSheet = false },
                onSubmit: { credit in
                    let changed = credit.id != selectedCompOffCredit?.id
                    selectedCompOffCredit = credit
                    if changed {
                        fromDate = nil
                        toDate = nil
                    }
                    errorMessage = nil
                    showCompOffCreditSheet = false
                }
            )
            .appLibraryNativeSheet([.height(compOffSheetHeight)])
        }
        .sheet(isPresented: $showDurationSheet) {
            LeaveDurationSheet(
                title: isCompOff ? "Comp Off Date" : "Leave Duration",
                subtitle: isCompOff ? "Select the day to take" : "Select Leave Duration",
                initialFromDate: fromDate,
                initialToDate: toDate,
                singleSelection: isHalfDay || isCompOff,
                lockedMonthDate: isCompOff ? selectedCompOffCredit?.earnedDate.flatMap { Self.apiDateFormatter.date(from: $0) } : nil,
                disabledDate: isCompOff ? selectedCompOffCredit?.earnedDate.flatMap { Self.apiDateFormatter.date(from: $0) } : nil,
                onClose: { showDurationSheet = false },
                onSubmit: { pickedFrom, pickedTo in
                    fromDate = min(pickedFrom, pickedTo)
                    toDate = (isHalfDay || isCompOff) ? min(pickedFrom, pickedTo) : max(pickedFrom, pickedTo)
                    showDurationSheet = false
                }
            )
            .appLibraryNativeSheet([.height(430)])
        }
        .sheet(isPresented: $showSubmitConfirmation) {
            SubmitLeaveConfirmSheet(
                isSubmitting: isSubmitting,
                onCancel: { showSubmitConfirmation = false },
                onSubmit: { submit() }
            )
            .appLibraryNativeSheet([.height(248)])
        }
        .appFormActivity()
    }

    private var submitBackground: some ShapeStyle {
        canSubmit
            ? AnyShapeStyle(LinearGradient(colors: [Color(hex: 0x1BCB0B), Color(hex: 0x3DA302)], startPoint: .leading, endPoint: .trailing))
            : AnyShapeStyle(Color.appSeparator)
    }

    private var submitButton: some View {
        Button {
            promptSubmitConfirmation()
        } label: {
            // MMS-289: the shared CTA button (spinner keeps the width).
            MconnectButtonLabel("Submit Now", isLoading: isSubmitting)
        }
        .buttonStyle(.mconnect(.cta))
        .disabled(!canSubmit)
    }

    /// Half-day toggle, mirroring the web's "Half-day leave (0.5 day)" row.
    /// The whole row is the tap target, like the other fields on this screen.
    private var halfDayToggle: some View {
        Button {
            isHalfDay.toggle()
            // A half day covers a single day: collapse any range already
            // picked rather than silently submitting only its first day.
            if isHalfDay, let fromDate { toDate = fromDate }
        } label: {
            HStack(spacing: 10) {
                Image(systemName: isHalfDay ? "checkmark.square.fill" : "square")
                    .font(.system(size: 18))
                    .foregroundStyle(isHalfDay ? Color(hex: 0x1D4ED8) : Color.appTertiaryText)
                Text("Half-day leave (0.5 day)")
                    .font(.system(size: 14))
                    .foregroundStyle(Color.appPrimaryText)
                Spacer(minLength: 0)
            }
            .padding(.horizontal, 14)
            .frame(minHeight: 48)
            .background(Color.appFieldBackground, in: RoundedRectangle(cornerRadius: 10, style: .continuous))
            .overlay {
                RoundedRectangle(cornerRadius: 10, style: .continuous)
                    .stroke(Color(hex: 0xE4E7EC), lineWidth: 1)
            }
        }
        .buttonStyle(.plain)
    }

    private var halfDaySessionPicker: some View {
        VStack(alignment: .leading, spacing: 8) {
            fieldLabel("Half Day Session")
                .padding(.bottom, 0)
            HStack(spacing: 10) {
                halfDaySessionButton("Morning")
                halfDaySessionButton("Afternoon")
            }
        }
    }

    private func halfDaySessionButton(_ title: String) -> some View {
        Button {
            selectedHalfDaySession = title
        } label: {
            Text(title)
                .font(.system(size: 13, weight: .semibold))
                .foregroundStyle(selectedHalfDaySession == title ? Color(hex: 0x1D4ED8) : Color.appPrimaryText)
                .frame(maxWidth: .infinity)
                .frame(height: 42)
                .background(
                    selectedHalfDaySession == title ? Color.adaptiveTint(0xEAF2FF) : Color.appFieldBackground,
                    in: RoundedRectangle(cornerRadius: 10, style: .continuous)
                )
                .overlay {
                    RoundedRectangle(cornerRadius: 10, style: .continuous)
                        .stroke(selectedHalfDaySession == title ? Color(hex: 0x7DB2FF) : Color.adaptiveTint(0xEAECF0), lineWidth: 1)
                }
        }
        .buttonStyle(.plain)
    }

    private var categorySheetHeight: CGFloat {
        CGFloat(168 + max(leaveTypes.count, 1) * 54)
    }

    private var compOffSheetHeight: CGFloat {
        CGFloat(min(560, 168 + max(compOffCredits.count, 1) * 64))
    }

    private func fieldLabel(_ title: String) -> some View {
        Text(title)
            .font(.system(size: 13, weight: .medium))
            .foregroundStyle(Color.appPrimaryText)
            .padding(.bottom, 6)
    }

    private func applyField(icon: String, value: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            HStack(spacing: 10) {
                Image(systemName: icon)
                    .font(.system(size: 18, weight: .medium))
                    .foregroundStyle(Color.appSecondaryText)
                    .frame(width: 20)
                Text(value)
                    .font(.system(size: 14))
                    .foregroundStyle(value.hasPrefix("Select") ? Color.appTertiaryText : Color.appPrimaryText)
                    .frame(maxWidth: .infinity, alignment: .leading)
                Image(systemName: "chevron.down")
                    .font(.system(size: 13, weight: .semibold))
                    .foregroundStyle(Color.appSecondaryText)
            }
            .padding(.horizontal, 14)
            .frame(maxWidth: .infinity)
            .frame(height: 48)
            .background(Color.appFieldBackground, in: RoundedRectangle(cornerRadius: 10, style: .continuous))
            .overlay {
                RoundedRectangle(cornerRadius: 10, style: .continuous)
                    .stroke(Color.adaptiveTint(0xEAECF0), lineWidth: 1)
            }
        }
        .buttonStyle(.plain)
    }

    private func promptSubmitConfirmation() {
        guard !isSubmitting else { return }
        dismissKeyboard()
        if isCompOff {
            guard selectedCompOffCredit != nil else {
                errorMessage = "Select a comp-off credit"
                return
            }
            guard let fromDate else {
                errorMessage = "Select the day to take"
                return
            }
            guard !HRApplicationSupport.isPastDay(fromDate) else {
                errorMessage = HRApplicationSupport.leavePastDateMessage
                return
            }
            errorMessage = nil
            showSubmitConfirmation = true
            return
        }
        guard let fromDate, let toDate else {
            errorMessage = "Select leave duration"
            return
        }
        guard toDate >= fromDate else {
            errorMessage = "To date must be on or after from date"
            return
        }
        guard !HRApplicationSupport.isPastDay(min(fromDate, toDate)) else {
            errorMessage = HRApplicationSupport.leavePastDateMessage
            return
        }
        guard !reason.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            errorMessage = "Enter a reason for the leave."
            return
        }
        errorMessage = nil
        showSubmitConfirmation = true
    }

    private func submit() {
        guard !isSubmitting, isCurrentForm else { return }
        guard selectedLeaveCategory.backendCode != "unpaid" || !unpaidIsUnavailable else {
            errorMessage = "Unpaid leave limit used up. Choose Comp Off if you have credits."
            return
        }
        dismissKeyboard()
        guard let token = formToken else { return }
        guard let fromDate, let toDate else { return }
        guard !HRApplicationSupport.isPastDay(min(fromDate, toDate)) else {
            errorMessage = HRApplicationSupport.leavePastDateMessage
            return
        }
        guard isCompOff || !reason.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            errorMessage = "Enter a reason for the leave."
            return
        }

        isSubmitting = true
        errorMessage = nil

        Task {
            defer { isSubmitting = false }
            do {
                guard isCurrentForm else { return }
                if isCompOff {
                    guard let selectedCompOffCredit else { return }
                    _ = try await HRConvexAPIService.applyCompOff(
                        token: token,
                        creditId: selectedCompOffCredit.id,
                        date: Self.apiDateFormatter.string(from: fromDate),
                        isHalfDay: isHalfDay ? true : nil,
                        halfDaySession: isHalfDay ? selectedHalfDaySession.lowercased() : nil
                    )
                } else {
                    _ = try await HRConvexAPIService.applyLeave(
                        token: token,
                        leaveType: selectedLeaveCategory.submitCode,
                        fromDate: Self.apiDateFormatter.string(from: min(fromDate, toDate)),
                        toDate: Self.apiDateFormatter.string(from: isHalfDay ? min(fromDate, toDate) : max(fromDate, toDate)),
                        reason: submitReason,
                        isHalfDay: isHalfDay ? true : nil,
                        halfDaySession: isHalfDay ? selectedHalfDaySession.lowercased() : nil,
                        halfDayType: isHalfDay ? selectedHalfDaySession.lowercased() : nil
                    )
                }
                guard isCurrentForm else { return }
                onApplied?()
                dismiss()
            } catch {
                guard isCurrentForm else { return }
                if error is CancellationError || (error as NSError).code == NSURLErrorCancelled {
                    return
                }
                showSubmitConfirmation = false
                errorMessage = HRApplicationSupport.submissionMessage(error, application: "Leave")
            }
        }
    }

    private func loadLeaveTypes() async {
        leaveTypes = LeaveCategoryOption.defaultOptions
        guard leaveTypes.contains(selectedLeaveCategory) else {
            selectedLeaveCategory = leaveTypes[0]
            return
        }
    }

    private func applySelectedCategory(_ category: LeaveCategoryOption) {
        let previousCode = selectedLeaveCategory.backendCode
        selectedLeaveCategory = category
        errorMessage = nil

        if category.backendCode == "compensatory" {
            if previousCode != "compensatory" {
                fromDate = nil
                toDate = nil
                reason = ""
            }
            Task { await loadCompOffCreditsIfNeeded() }
        }
    }

    private func showCompOffCreditPicker() {
        guard compOffCreditsLoaded else {
            Task { await loadCompOffCreditsIfNeeded(openWhenLoaded: true) }
            return
        }
        guard !compOffCredits.isEmpty else {
            errorMessage = "No comp-off credits available"
            return
        }
        showCompOffCreditSheet = true
    }

    private func showDurationPicker() {
        if isCompOff && selectedCompOffCredit == nil {
            errorMessage = "Select a comp-off credit first"
            return
        }
        errorMessage = nil
        showDurationSheet = true
    }

    @MainActor
    private func loadCompOffCreditsIfNeeded(openWhenLoaded: Bool = false) async {
        guard isCurrentForm, !isLoadingCompOffCredits else { return }
        guard !compOffCreditsLoaded else {
            if openWhenLoaded, !compOffCredits.isEmpty { showCompOffCreditSheet = true }
            return
        }
        guard let token = formToken else { return }
        let requestCacheKey = compOffCreditsCacheKey
        if let cacheKey = compOffCreditsCacheKey,
           let cached = LocalCache.get(cacheKey, as: [ConvexCompOffCredit].self) {
            compOffCredits = cached
        }
        isLoadingCompOffCredits = true
        defer {
            isLoadingCompOffCredits = false
        }
        do {
            let credits = try await HRConvexAPIService.getCompOffCredits(token: token)
            guard isCurrentForm else { return }
            compOffCredits = credits
            compOffCreditsLoaded = true
            compOffCreditsFetched = true
            if let cacheKey = requestCacheKey {
                LocalCache.put(cacheKey, compOffCredits)
            }
            if openWhenLoaded, !compOffCredits.isEmpty {
                showCompOffCreditSheet = true
            } else if openWhenLoaded {
                errorMessage = "No comp-off credits available"
            }
        } catch {
            guard isCurrentForm else { return }
            if openWhenLoaded {
                errorMessage = compOffCredits.isEmpty ? error.localizedDescription : nil
            }
        }
    }

    private func dismissKeyboard() {
        isReasonFocused = false
        UIApplication.shared.sendAction(#selector(UIResponder.resignFirstResponder), to: nil, from: nil, for: nil)
    }

    private var submitReason: String {
        let trimmed = reason.trimmingCharacters(in: .whitespacesAndNewlines)
        guard isHalfDay else { return trimmed }
        return "[\(selectedHalfDaySession)] \(trimmed)".trimmingCharacters(in: .whitespacesAndNewlines)
    }

    fileprivate static let apiDateFormatter: DateFormatter = {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.calendar = Calendar(identifier: .gregorian)
        formatter.dateFormat = "yyyy-MM-dd"
        return formatter
    }()

    fileprivate static let labelDateFormatter: DateFormatter = {
        let formatter = CachedDateFormatters.formatter("dd MMM yyyy", posix: true)
        return formatter
    }()

    fileprivate static func compOffCreditLabel(_ credit: ConvexCompOffCredit) -> String {
        let earned = credit.earnedDate
            .flatMap(apiDateFormatter.date(from:))
            .map(labelDateFormatter.string(from:)) ?? "Credit"
        let expires = credit.expiresAt
            .flatMap(apiDateFormatter.date(from:))
            .map(labelDateFormatter.string(from:))
        if let expires {
            return "Earned \(earned) · valid till \(expires)"
        }
        return "Earned \(earned)"
    }
}

private struct LeaveCategorySheet: View {
    let leaveTypes: [LeaveCategoryOption]
    let selectedType: LeaveCategoryOption
    /// MMS-290: backend codes that have nothing to spend ("<Type> · Unavailable").
    let unavailableCodes: Set<String>
    let onClose: () -> Void
    let onSubmit: (LeaveCategoryOption) -> Void

    @State private var draftType: LeaveCategoryOption

    init(leaveTypes: [LeaveCategoryOption], selectedType: LeaveCategoryOption, unavailableCodes: Set<String> = [], onClose: @escaping () -> Void, onSubmit: @escaping (LeaveCategoryOption) -> Void) {
        self.leaveTypes = leaveTypes
        self.selectedType = selectedType
        self.unavailableCodes = unavailableCodes
        self.onClose = onClose
        self.onSubmit = onSubmit
        _draftType = State(initialValue: selectedType)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            sheetHandle

            Text("Leave Category")
                .font(.system(size: 18, weight: .bold))
                .foregroundStyle(Color.appPrimaryText)
            Text("Select Leave category")
                .font(.system(size: 12, weight: .medium))
                .foregroundStyle(Color.appSecondaryText)
                .padding(.top, 2)

            VStack(spacing: 8) {
                ForEach(leaveTypes) { type in
                    let isUnavailable = unavailableCodes.contains(type.backendCode)
                    Button {
                        draftType = type
                    } label: {
                        HStack {
                            Text(isUnavailable ? "\(type.label) · \(HRApplyAvailability.unavailableLabel)" : type.label)
                                .font(.system(size: 14, weight: .medium))
                                .foregroundStyle(Color.appPrimaryText)
                                .lineLimit(2)
                                .minimumScaleFactor(0.82)
                            Spacer()
                            Image(systemName: draftType == type ? "largecircle.fill.circle" : "circle")
                                .font(.system(size: 18, weight: .semibold))
                                .foregroundStyle(draftType == type ? Color(hex: 0x1BCA0B) : Color.appTertiaryText)
                        }
                        .padding(.horizontal, 14)
                        .frame(height: 46)
                        .background(draftType == type ? Color.adaptiveTint(0xEAF8E8) : Color.appFieldBackground, in: RoundedRectangle(cornerRadius: 10, style: .continuous))
                        .overlay {
                            RoundedRectangle(cornerRadius: 10, style: .continuous)
                                .stroke(draftType == type ? Color(hex: 0x1BCA0B).opacity(0.35) : Color.adaptiveTint(0xEAECF0), lineWidth: 1)
                        }
                    }
                    .buttonStyle(.plain)
                    .disabled(isUnavailable)
                    .opacity(isUnavailable ? 0.5 : 1)
                }
            }
            .padding(.top, 16)

            HStack(spacing: 12) {
                outlineButton("Close Message", action: onClose)
                filledButton("Submit") { onSubmit(draftType) }
            }
            .padding(.top, 20)
        }
        .padding(.horizontal, 20)
        .padding(.top, 20)
        .padding(.bottom, 20)
        .background(Color.appSurface)
        .appCompactSheetCTAContainer()
    }

    private var sheetHandle: some View {
        EmptyView()
    }
}

private struct CompOffCreditSheet: View {
    let credits: [ConvexCompOffCredit]
    let selectedCredit: ConvexCompOffCredit?
    let onClose: () -> Void
    let onSubmit: (ConvexCompOffCredit) -> Void

    @State private var draftCredit: ConvexCompOffCredit?

    init(
        credits: [ConvexCompOffCredit],
        selectedCredit: ConvexCompOffCredit?,
        onClose: @escaping () -> Void,
        onSubmit: @escaping (ConvexCompOffCredit) -> Void
    ) {
        self.credits = credits
        self.selectedCredit = selectedCredit
        self.onClose = onClose
        self.onSubmit = onSubmit
        _draftCredit = State(initialValue: selectedCredit ?? credits.first)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            sheetHandle

            Text("Comp Off Credit")
                .font(.system(size: 18, weight: .bold))
                .foregroundStyle(Color.appPrimaryText)
            Text("Select a credit to spend")
                .font(.system(size: 12, weight: .medium))
                .foregroundStyle(Color.appSecondaryText)
                .padding(.top, 2)

            ScrollView(showsIndicators: false) {
                VStack(spacing: 8) {
                    ForEach(credits) { credit in
                        Button {
                            draftCredit = credit
                        } label: {
                            HStack(spacing: 12) {
                                ZStack {
                                    Circle()
                                        .fill(draftCredit?.id == credit.id ? Color.adaptiveTint(0xEAF8E8) : Color.appFieldBackground)
                                        .frame(width: 36, height: 36)
                                    Image(systemName: "checkmark.seal")
                                        .font(.system(size: 16, weight: .semibold))
                                        .foregroundStyle(draftCredit?.id == credit.id ? Color(hex: 0x1BCA0B) : Color.appSecondaryText)
                                }

                                VStack(alignment: .leading, spacing: 3) {
                                    Text(Self.creditTitle(credit))
                                        .font(.system(size: 14, weight: .semibold))
                                        .foregroundStyle(Color.appPrimaryText)
                                        .lineLimit(1)

                                    Text(Self.creditSubtitle(credit))
                                        .font(.system(size: 11, weight: .medium))
                                        .foregroundStyle(Color.appSecondaryText)
                                        .lineLimit(1)
                                }

                                Spacer()

                                Image(systemName: draftCredit?.id == credit.id ? "largecircle.fill.circle" : "circle")
                                    .font(.system(size: 18, weight: .semibold))
                                    .foregroundStyle(draftCredit?.id == credit.id ? Color(hex: 0x1BCA0B) : Color.appTertiaryText)
                            }
                            .padding(.horizontal, 12)
                            .frame(height: 58)
                            .background(draftCredit?.id == credit.id ? Color.adaptiveTint(0xEAF8E8) : Color.appFieldBackground, in: RoundedRectangle(cornerRadius: 10, style: .continuous))
                            .overlay {
                                RoundedRectangle(cornerRadius: 10, style: .continuous)
                                    .stroke(draftCredit?.id == credit.id ? Color(hex: 0x1BCA0B).opacity(0.35) : Color.adaptiveTint(0xEAECF0), lineWidth: 1)
                            }
                        }
                        .buttonStyle(.plain)
                    }
                }
                .padding(.top, 16)
            }

            HStack(spacing: 12) {
                outlineButton("Close Message", action: onClose)
                filledButton("Submit") {
                    if let draftCredit {
                        onSubmit(draftCredit)
                    }
                }
                .disabled(draftCredit == nil)
            }
            .padding(.top, 20)
        }
        .padding(.horizontal, 20)
        .padding(.top, 20)
        .padding(.bottom, 20)
        .background(Color.appSurface)
        .appCompactSheetCTAContainer()
    }

    private var sheetHandle: some View {
        EmptyView()
    }

    private static func creditTitle(_ credit: ConvexCompOffCredit) -> String {
        guard let earnedDate = credit.earnedDate,
              let date = ApplyLeaveView.apiDateFormatter.date(from: earnedDate)
        else { return "Comp-off credit" }
        return "Earned \(ApplyLeaveView.labelDateFormatter.string(from: date))"
    }

    private static func creditSubtitle(_ credit: ConvexCompOffCredit) -> String {
        let source = credit.source?.trimmingCharacters(in: .whitespacesAndNewlines)
        let expiry = credit.expiresAt
            .flatMap { ApplyLeaveView.apiDateFormatter.date(from: $0) }
            .map { "Valid till \(ApplyLeaveView.labelDateFormatter.string(from: $0))" }
        let subtitle = [source, expiry]
            .compactMap { value -> String? in
                guard let value, !value.isEmpty else { return nil }
                return value
            }
            .joined(separator: " · ")
        return subtitle.isEmpty ? "Available credit" : subtitle
    }
}

private struct LeaveDurationSheet: View {
    let title: String
    let subtitle: String
    let initialFromDate: Date?
    let initialToDate: Date?
    let singleSelection: Bool
    let lockedMonthDate: Date?
    let disabledDate: Date?
    let onClose: () -> Void
    let onSubmit: (Date, Date) -> Void

    @State private var displayedMonth: Date
    @State private var draftFromDate: Date?
    @State private var draftToDate: Date?

    init(
        title: String,
        subtitle: String,
        initialFromDate: Date?,
        initialToDate: Date?,
        singleSelection: Bool = false,
        lockedMonthDate: Date? = nil,
        disabledDate: Date? = nil,
        onClose: @escaping () -> Void,
        onSubmit: @escaping (Date, Date) -> Void
    ) {
        self.title = title
        self.subtitle = subtitle
        self.initialFromDate = initialFromDate
        self.initialToDate = initialToDate
        self.singleSelection = singleSelection
        self.lockedMonthDate = lockedMonthDate
        self.disabledDate = disabledDate
        self.onClose = onClose
        self.onSubmit = onSubmit
        let keptFrom = initialFromDate.flatMap { HRApplicationSupport.isPastDay($0) ? nil : $0 }
        let today = HRApplicationDayRules.startOfToday()
        let baseDate = max(lockedMonthDate ?? keptFrom ?? today, today)
        _displayedMonth = State(initialValue: Calendar.current.date(from: Calendar.current.dateComponents([.year, .month], from: baseDate)) ?? baseDate)
        _draftFromDate = State(initialValue: keptFrom)
        _draftToDate = State(initialValue: keptFrom == nil ? nil : initialToDate)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            sheetHandle

            Text(title)
                .font(.system(size: 18, weight: .bold))
                .foregroundStyle(Color.appPrimaryText)
            Text(subtitle)
                .font(.system(size: 12, weight: .medium))
                .foregroundStyle(Color.appSecondaryText)
                .padding(.top, 2)

            HStack {
                if lockedMonthDate == nil {
                    Button { changeMonth(-1) } label: {
                        Image(systemName: "chevron.left")
                            .font(.system(size: 17, weight: .bold))
                            .foregroundStyle(Color.appPrimaryText)
                            .frame(width: 28, height: 28)
                    }
                    .buttonStyle(.plain)
                    // No paging back before the current month: past days can't be taken.
                    .disabled(!canShowPreviousMonth)
                    .opacity(canShowPreviousMonth ? 1 : 0)
                } else {
                    Color.clear.frame(width: 28, height: 28)
                }
                Spacer()
                Text(Self.monthFormatter.string(from: displayedMonth))
                    .font(.system(size: 16, weight: .semibold))
                    .foregroundStyle(Color.appPrimaryText)
                Spacer()
                if lockedMonthDate == nil {
                    Button { changeMonth(1) } label: {
                        Image(systemName: "chevron.right")
                            .font(.system(size: 17, weight: .bold))
                            .foregroundStyle(Color.appPrimaryText)
                            .frame(width: 28, height: 28)
                    }
                    .buttonStyle(.plain)
                } else {
                    Color.clear.frame(width: 28, height: 28)
                }
            }
            .padding(.top, 12)

            HStack(spacing: 0) {
                ForEach(Self.weekdays, id: \.self) { day in
                    Text(day)
                        .font(.system(size: 10, weight: .medium))
                        .foregroundStyle(Color.appSecondaryText)
                        .frame(maxWidth: .infinity)
                }
            }
            .frame(height: 24)
            .background(Color.adaptiveTint(0xEEF0F5))
            .padding(.top, 8)

            LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 2), count: 7), spacing: 2) {
                ForEach(monthGridDays, id: \.self) { date in
                    dayCell(date)
                }
            }
            .padding(.top, 6)

            filledButton("Submit Date") {
                guard let draftFromDate else { return }
                onSubmit(draftFromDate, draftToDate ?? draftFromDate)
            }
            .padding(.top, 16)
            .disabled(draftFromDate == nil)

            outlineButton("Close Message", action: onClose)
                .padding(.top, 8)
        }
        .padding(.horizontal, 20)
        .padding(.top, 20)
        .padding(.bottom, 20)
        .background(Color.appSurface)
        .appCompactSheetCTAContainer()
    }

    private var sheetHandle: some View {
        EmptyView()
    }

    private var monthGridDays: [Date] {
        let calendar = Calendar.current
        let monthStart = calendar.date(from: calendar.dateComponents([.year, .month], from: displayedMonth)) ?? displayedMonth
        let weekdayOffset = calendar.component(.weekday, from: monthStart) - 1
        let firstVisible = calendar.date(byAdding: .day, value: -weekdayOffset, to: monthStart) ?? monthStart
        return (0..<42).compactMap { calendar.date(byAdding: .day, value: $0, to: firstVisible) }
    }

    private func dayCell(_ date: Date) -> some View {
        let calendar = Calendar.current
        let inCurrentMonth = calendar.component(.month, from: date) == calendar.component(.month, from: displayedMonth)
            && calendar.component(.year, from: date) == calendar.component(.year, from: displayedMonth)
        let selectedStart = draftFromDate.map { calendar.isDate(date, inSameDayAs: $0) } ?? false
        let selectedEnd = draftToDate.map { calendar.isDate(date, inSameDayAs: $0) } ?? false
        let inRange = isInRange(date)
        let isDisabledDate = disabledDate.map { calendar.isDate(date, inSameDayAs: $0) } ?? false
        // Leave can't be applied for a past day.
        let selectable = inCurrentMonth && !isDisabledDate && !HRApplicationSupport.isPastDay(date)

        return Button {
            guard selectable else { return }
            select(date)
        } label: {
            Text("\(calendar.component(.day, from: date))")
                .font(.system(size: 12, weight: selectedStart || selectedEnd ? .bold : .regular))
                .foregroundStyle(dayTextColor(inCurrentMonth: selectable, selected: selectedStart || selectedEnd))
                .frame(maxWidth: .infinity)
                .frame(height: 30)
                .background {
                    if selectedStart || selectedEnd {
                        Circle().fill(Color(hex: 0x1BCA0B))
                    } else if inRange {
                        RoundedRectangle(cornerRadius: 8, style: .continuous)
                            .fill(Color.adaptiveTint(0xEAF8E8))
                    }
                }
        }
        .buttonStyle(.plain)
        .disabled(!selectable)
    }

    private func dayTextColor(inCurrentMonth: Bool, selected: Bool) -> Color {
        if selected { return .white }
        return inCurrentMonth ? Color.appPrimaryText : Color.appTertiaryText
    }

    private func isInRange(_ date: Date) -> Bool {
        guard let draftFromDate, let draftToDate else { return false }
        let start = min(draftFromDate, draftToDate)
        let end = max(draftFromDate, draftToDate)
        return date >= Calendar.current.startOfDay(for: start) && date <= Calendar.current.startOfDay(for: end)
    }

    private func select(_ date: Date) {
        let normalized = Calendar.current.startOfDay(for: date)
        if singleSelection {
            draftFromDate = normalized
            draftToDate = normalized
            return
        }
        if draftFromDate == nil || draftToDate != nil {
            draftFromDate = normalized
            draftToDate = nil
        } else if let from = draftFromDate, normalized < from {
            draftToDate = from
            draftFromDate = normalized
        } else {
            draftToDate = normalized
        }
    }

    private var canShowPreviousMonth: Bool {
        let calendar = Calendar.current
        let today = HRApplicationDayRules.startOfToday()
        let currentMonth = calendar.date(from: calendar.dateComponents([.year, .month], from: today)) ?? today
        return displayedMonth > currentMonth
    }

    private func changeMonth(_ value: Int) {
        guard value > 0 || canShowPreviousMonth else { return }
        displayedMonth = Calendar.current.date(byAdding: .month, value: value, to: displayedMonth) ?? displayedMonth
    }

    private static let weekdays = ["Sun", "Mon", "Tue", "Wed", "Thu", "Fri", "Sat"]

    private static let monthFormatter: DateFormatter = {
        let formatter = CachedDateFormatters.formatter("MMMM yyyy", posix: true)
        return formatter
    }()
}

private struct SubmitLeaveConfirmSheet: View {
    let isSubmitting: Bool
    let onCancel: () -> Void
    let onSubmit: () -> Void

    var body: some View {
        VStack(spacing: 0) {
            ZStack {
                Circle()
                    .fill(Color.adaptiveTint(0xEAF8E8))
                    .frame(width: 58, height: 58)
                Image(systemName: "square.stack.3d.up.fill")
                    .font(.system(size: 26, weight: .semibold))
                    .foregroundStyle(Color(hex: 0x1BCA0B))
            }
            .padding(.top, 20)

            Text("Apply Leave")
                .font(.system(size: 18, weight: .bold))
                .foregroundStyle(Color.appPrimaryText)
                .padding(.top, 10)

            Text("Double-check your leave details to ensure everything is correct. Do you want to proceed?")
                .font(.system(size: 12, weight: .medium))
                .foregroundStyle(Color.appSecondaryText)
                .multilineTextAlignment(.center)
                .padding(.horizontal, 24)
                .padding(.top, 8)

            HStack(spacing: 12) {
                outlineButton("Close Message", action: onCancel)
                filledButton(isSubmitting ? "Submitting..." : "Submit") {
                    onSubmit()
                }
                .disabled(isSubmitting)
            }
            .padding(.horizontal, 20)
            .padding(.top, 18)
            .padding(.bottom, 20)
        }
        .background(Color.appSurface)
        .appCompactSheetCTAContainer()
    }
}

private func filledButton(_ title: String, action: @escaping () -> Void) -> some View {
    Button(action: action) {
        Text(title)
            .font(.system(size: 13, weight: .semibold))
            .foregroundStyle(.white)
            .frame(maxWidth: .infinity)
            .frame(height: 40)
            .background(
                LinearGradient(
                    colors: [Color(hex: 0x1BCB0B), Color(hex: 0x3DA302)],
                    startPoint: .leading,
                    endPoint: .trailing
                ),
                in: Capsule()
            )
    }
    .buttonStyle(.plain)
}

private func outlineButton(_ title: String, action: @escaping () -> Void) -> some View {
    Button(action: action) {
        Text(title)
            .font(.system(size: 13, weight: .semibold))
            .foregroundStyle(Color(hex: 0x1BCA0B))
            .frame(maxWidth: .infinity)
            .frame(height: 40)
            .background(Color.appSurface, in: Capsule())
            .overlay {
                Capsule()
                    .stroke(Color(hex: 0x1BCA0B), lineWidth: 1)
            }
    }
    .buttonStyle(.plain)
}
