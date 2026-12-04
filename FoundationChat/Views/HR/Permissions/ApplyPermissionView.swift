import SwiftUI

struct ApplyPermissionView: View {
    @Environment(AuthStore.self) private var authStore
    @Environment(\.dismiss) private var dismiss

    @State private var selectedDate: Date?
    @State private var selectedFromTime: Date?
    @State private var selectedToTime: Date?
    @State private var draftDate = Date()
    @State private var draftFromTime = Date()
    @State private var draftToTime = Date().addingTimeInterval(3600)
    @State private var reason = ""
    @State private var isSubmitting = false
    @State private var formToken: String?
    @State private var formStaffID: String?
    private var isCurrentForm: Bool {
        formToken != nil && formStaffID != nil && authStore.currentSession?.token == formToken &&
            authStore.currentSession?.user._id == formStaffID
    }
    @State private var errorMessage: String?
    @State private var showDatePicker = false
    @State private var showDurationPicker = false
    @State private var shiftTiming: PermissionShiftTiming?
    @State private var shiftDateKey: String?
    @State private var isShiftLoading = false
    @State private var shiftError: String?
    @State private var shiftRefreshID = 0

    var onApplied: (() -> Void)?

    var body: some View {
        ZStack(alignment: .bottom) {
            Color.appSurface.ignoresSafeArea()

            ScrollView(showsIndicators: false) {
                VStack(alignment: .leading, spacing: 0) {
                    Text("Fill Permission Summary")
                        .font(.system(size: 18, weight: .bold))
                        .foregroundStyle(Color.appPrimaryText)

                    Text("Information about Permission details")
                        .font(.system(size: 12, weight: .medium))
                        .foregroundStyle(Color.appSecondaryText)
                        .padding(.top, 2)

                    pickerField(
                        title: "Permission Date",
                        value: selectedDate.map(dateLabel) ?? "Select Date",
                        placeholder: selectedDate == nil,
                        icon: "calendar",
                        topPadding: 22
                    ) {
                        let today = HRApplicationDayRules.startOfToday()
                        draftDate = max(selectedDate ?? today, today)
                        showDatePicker = true
                    }

                    pickerField(
                        title: "Permission Duration",
                        value: durationValue,
                        placeholder: selectedFromTime == nil || selectedToTime == nil,
                        icon: "clock",
                        topPadding: 16
                    ) {
                        guard let timing = currentShift, timing.error(from: nil, to: nil) == nil else { return }
                        draftFromTime = selectedFromTime ?? shiftTime(timing.startTime)
                        draftToTime = selectedToTime ?? shiftTime(timing.defaultEndTime ?? timing.endTime)
                        showDurationPicker = true
                    }

                    shiftStatus
                        .padding(.top, 8)

                    permissionDescriptionField
                        .padding(.top, 16)

                    if let errorMessage {
                        Text(errorMessage)
                            .font(.system(size: 12, weight: .medium))
                            .foregroundStyle(Color(hex: 0xB42318))
                            .padding(.top, 10)
                    }
                }
                .padding(.horizontal, 20)
                .padding(.top, 16)
                .padding(.bottom, 96)
            }

            Button {
                submit()
            } label: {
                // MMS-289: the shared CTA button (spinner keeps the width).
                MconnectButtonLabel("Submit Now", isLoading: isSubmitting)
            }
            .buttonStyle(.mconnect(.cta))
            .disabled(!submitEnabled || isSubmitting)
            .padding(.horizontal, 20)
            .padding(.bottom, 20)
            .background(Color.appSurface.opacity(0.98))

        }
        .appCompactSheetCTAContainer()
        .navigationBarBackButtonHidden(true)
        .toolbar(.hidden, for: .navigationBar)
        .sheet(isPresented: $showDatePicker) {
            PermissionDatePickerSheet(selection: $draftDate) {
                selectedDate = draftDate
            }
            .presentationDetents([.height(470)])
            .presentationDragIndicator(.visible)
        }
        .sheet(isPresented: $showDurationPicker) {
            if let timing = currentShift {
                PermissionDurationPickerSheet(
                    fromTime: $draftFromTime,
                    toTime: $draftToTime,
                    shiftTiming: timing
                ) {
                    selectedFromTime = draftFromTime
                    selectedToTime = draftToTime
                }
                .presentationDetents([.height(430)])
                .presentationDragIndicator(.visible)
            }
        }
        .task(id: "\(selectedDateKey ?? "")|\(shiftRefreshID)") {
            if formToken == nil {
                formToken = authStore.currentSession?.token
                formStaffID = authStore.currentSession?.user._id
            }
            await loadShift()
        }
        .onChange(of: authStore.currentSession?.token) { _, _ in dismiss() }
        .onChange(of: authStore.currentSession?.user._id) { _, _ in dismiss() }
        .appFormActivity()
    }

    private var selectedDateKey: String? { selectedDate.map { HRApplicationSupport.apiDate($0) } }

    private var currentShift: PermissionShiftTiming? {
        shiftDateKey == selectedDateKey && !isShiftLoading ? shiftTiming : nil
    }

    @ViewBuilder private var shiftStatus: some View {
        if selectedDate != nil {
            if isShiftLoading {
                ProgressView("Loading your shift...")
                    .font(.footnote)
            } else if let shiftError {
                HStack {
                    Text(shiftError).font(.footnote).foregroundStyle(Color.appSecondaryText)
                    Spacer()
                    Button { shiftRefreshID += 1 } label: { Image(systemName: "arrow.clockwise") }
                        .accessibilityLabel("Retry shift lookup")
                }
            } else if let timing = currentShift {
                VStack(alignment: .leading, spacing: 4) {
                    Text("Shift: \(timing.startTime) - \(timing.endTime). Permission must start or end with your shift.")
                        .foregroundStyle(Color.appSecondaryText)
                    if let message = timing.error(
                        from: selectedFromTime.map { HRApplicationSupport.apiTime($0) },
                        to: selectedToTime.map { HRApplicationSupport.apiTime($0) }
                    ) {
                        Text(message).foregroundStyle(Color.red)
                    }
                }
                .font(.footnote)
            }
        }
    }

    private func shiftTime(_ time: String) -> Date {
        let parts = time.split(separator: ":").compactMap { Int($0) }
        guard parts.count == 2 else { return selectedDate ?? Date() }
        return Calendar(identifier: .gregorian).date(
            bySettingHour: parts[0], minute: parts[1], second: 0, of: selectedDate ?? Date()
        ) ?? Date()
    }

    private func loadShift() async {
        guard isCurrentForm else { return }
        shiftTiming = nil
        shiftDateKey = nil
        shiftError = nil
        selectedFromTime = nil
        selectedToTime = nil
        isShiftLoading = false
        guard let session = authStore.currentSession, let dateKey = selectedDateKey, let date = selectedDate else { return }
        isShiftLoading = true
        defer { if !Task.isCancelled && isCurrentForm { isShiftLoading = false } }
        do {
            let response = try await HRConvexAPIService.getTodayShift(
                token: session.token, staffId: session.user._id, date: dateKey
            )
            try Task.checkCancellation()
            guard response.success == true, response.date == nil || response.date == dateKey else {
                throw HRConvexAPIError.server("Could not load the selected day's shift.")
            }
            guard isCurrentForm, selectedDateKey == dateKey else { return }
            let weekday = Calendar(identifier: .gregorian).component(.weekday, from: date)
            let day = response.shift?.schedule?.day(for: weekday)
            // These are the existing server defaults, not a fallback for failed requests.
            shiftTiming = PermissionShiftTiming(
                startTime: day?.startTime ?? "09:30", endTime: day?.endTime ?? "18:30",
                isWorkDay: day?.isWorkDay ?? (weekday != 1)
            )
            shiftDateKey = dateKey
        } catch {
            if Task.isCancelled || !isCurrentForm { return }
            shiftError = HRApplicationSupport.submissionMessage(error)
        }
    }

    private var permissionDescriptionField: some View {
        VStack(alignment: .leading, spacing: 6) {
            Text("Permission Description")
                .font(.system(size: 15, weight: .medium))
                .foregroundStyle(Color.appPrimaryText)

            TextField("Enter Permission Description", text: $reason, axis: .vertical)
                .font(.system(size: 14))
                .lineLimit(4...6)
                .padding(.horizontal, 14)
                .padding(.vertical, 10)
                .frame(maxWidth: .infinity, minHeight: 90, alignment: .topLeading)
                .background(Color.appFieldBackground, in: RoundedRectangle(cornerRadius: 12, style: .continuous))
                .overlay {
                    RoundedRectangle(cornerRadius: 12, style: .continuous)
                        .stroke(Color.appSeparator, lineWidth: 1)
                }
        }
    }

    private func pickerField(
        title: String,
        value: String,
        placeholder: Bool,
        icon: String,
        topPadding: CGFloat,
        action: @escaping () -> Void
    ) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            Text(title)
                .font(.system(size: 15, weight: .medium))
                .foregroundStyle(Color.appPrimaryText)

            Button(action: action) {
                HStack(spacing: 10) {
                    Image(systemName: icon)
                        .font(.system(size: 18, weight: .semibold))
                        .foregroundStyle(Color.appSecondaryText)
                        .frame(width: 22)
                    Text(value)
                        .font(.system(size: 14))
                        .foregroundStyle(placeholder ? Color.appTertiaryText : Color.appPrimaryText)
                    Spacer()
                    Image(systemName: "chevron.down")
                        .font(.system(size: 13, weight: .bold))
                        .foregroundStyle(Color.appSecondaryText)
                }
                .padding(.horizontal, 14)
                .frame(maxWidth: .infinity)
                .frame(height: 48)
                .background(Color.appFieldBackground, in: RoundedRectangle(cornerRadius: 12, style: .continuous))
                .overlay {
                    RoundedRectangle(cornerRadius: 12, style: .continuous)
                        .stroke(Color.appSeparator, lineWidth: 1)
                }
            }
            .buttonStyle(.plain)
        }
        .padding(.top, topPadding)
    }

    private var submitEnabled: Bool {
        currentShift != nil && selectedDate != nil && selectedFromTime != nil && selectedToTime != nil && isValidTimeRange &&
            currentShift?.error(from: selectedFromTime.map { HRApplicationSupport.apiTime($0) }, to: selectedToTime.map { HRApplicationSupport.apiTime($0) }) == nil &&
            !reason.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }

    private var isValidTimeRange: Bool {
        guard let selectedFromTime, let selectedToTime else { return false }
        return minutesBetween(from: selectedFromTime, to: selectedToTime) > 0
    }

    private var durationValue: String {
        guard let selectedFromTime, let selectedToTime else { return "Select Duration" }
        return "\(timeLabel(selectedFromTime)) - \(timeLabel(selectedToTime))"
    }

    private func submit() {
        guard !isSubmitting, submitEnabled, isCurrentForm else { return }
        guard let token = formToken,
              let selectedDate,
              let selectedFromTime,
              let selectedToTime
        else { return }
        guard isValidTimeRange else {
            errorMessage = "To time must be after from time."
            return
        }
        guard !HRApplicationSupport.isPastDay(selectedDate) else {
            errorMessage = HRApplicationSupport.permissionPastDateMessage
            return
        }
        guard !reason.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            errorMessage = "Enter a reason for the permission."
            return
        }

        isSubmitting = true
        errorMessage = nil

        let date = HRApplicationSupport.apiDate(selectedDate)
        let fromTime = HRApplicationSupport.apiTime(selectedFromTime)
        let toTime = HRApplicationSupport.apiTime(selectedToTime)
        let submitReason = reason.trimmingCharacters(in: .whitespacesAndNewlines)
        Task {
            defer { isSubmitting = false }
            do {
                guard isCurrentForm else { return }
                _ = try await HRConvexAPIService.applyPermission(
                    token: token,
                    date: date,
                    fromTime: fromTime,
                    toTime: toTime,
                    reason: submitReason
                )
                guard isCurrentForm else { return }
                onApplied?()
                dismiss()
            } catch {
                guard isCurrentForm else { return }
                if error is CancellationError || (error as NSError).code == NSURLErrorCancelled { return }
                // A timeout or a reasonless 5xx may still have saved the
                // request: check the history before calling it a failure.
                if HRApplicationSupport.isAmbiguous(error),
                   await permissionWasSaved(token: token, date: date, fromTime: fromTime, toTime: toTime) {
                    onApplied?()
                    dismiss()
                    return
                }
                errorMessage = HRApplicationSupport.submissionMessage(error, application: "Permission")
            }
        }
    }

    /// True when the server already holds this exact request (same date and times, still live).
    private func permissionWasSaved(token: String, date: String, fromTime: String, toTime: String) async -> Bool {
        guard isCurrentForm, let actor = formStaffID,
              let list = try? await HRConvexAPIService.listPermissions(token: token, staffId: actor, fromDate: date, toDate: date),
              isCurrentForm else {
            return false
        }
        return list.contains {
            $0.staffId == actor && $0.date == date && $0.fromTime == fromTime && $0.toTime == toTime &&
                !["rejected", "cancelled", "canceled"].contains(($0.status ?? "").lowercased())
        }
    }

    private func minutesBetween(from: Date, to: Date) -> Int {
        let calendar = Calendar.current
        let fromComponents = calendar.dateComponents([.hour, .minute], from: from)
        let toComponents = calendar.dateComponents([.hour, .minute], from: to)
        let fromMinutes = (fromComponents.hour ?? 0) * 60 + (fromComponents.minute ?? 0)
        let toMinutes = (toComponents.hour ?? 0) * 60 + (toComponents.minute ?? 0)
        return toMinutes - fromMinutes
    }

    private func dateLabel(_ date: Date) -> String {
        let formatter = DateFormatter()
        formatter.dateFormat = "dd MMM yyyy"
        return formatter.string(from: date)
    }

    private func timeLabel(_ date: Date) -> String {
        let formatter = CachedDateFormatters.formatter("HH:mm")
        return formatter.string(from: date)
    }

    private var enabledButtonFill: LinearGradient {
        LinearGradient(
            colors: [Color(hex: 0x1BCB0B), Color(hex: 0x3DA302)],
            startPoint: .leading,
            endPoint: .trailing
        )
    }

    private var disabledButtonFill: LinearGradient {
        LinearGradient(
            colors: [Color.appSeparator, Color(hex: 0xD1D5DB)],
            startPoint: .leading,
            endPoint: .trailing
        )
    }

}

private struct PermissionDatePickerSheet: View {
    @Environment(\.dismiss) private var dismiss
    @Binding var selection: Date

    let onSelect: () -> Void

    var body: some View {
        NavigationStack {
            // Permission can't be applied for a past day.
            DatePicker(
                "Permission Date",
                selection: $selection,
                in: HRApplicationDayRules.startOfToday()...,
                displayedComponents: .date
            )
            .datePickerStyle(.graphical)
            .labelsHidden()
            .padding(.horizontal, 12)
            .frame(maxHeight: .infinity, alignment: .top)
            .navigationTitle("Permission Date")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Cancel") {
                        dismiss()
                    }
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Done") {
                        onSelect()
                        dismiss()
                    }
                }
            }
        }
    }
}

private struct PermissionDurationPickerSheet: View {
    @Environment(\.dismiss) private var dismiss
    @Binding var fromTime: Date
    @Binding var toTime: Date
    let shiftTiming: PermissionShiftTiming

    let onSelect: () -> Void

    var body: some View {
        NavigationStack {
            VStack(spacing: 12) {
                timePickerRow(title: "From Time", selection: $fromTime)
                timePickerRow(title: "To Time", selection: $toTime)

                Text(durationSummary)
                    .font(.footnote.weight(.medium))
                    .foregroundStyle(isValidDuration ? .secondary : Color(hex: 0xB42318))
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(.horizontal, 20)

                Spacer(minLength: 0)
            }
            .padding(.top, 8)
            .navigationTitle("Permission Duration")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Cancel") {
                        dismiss()
                    }
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Done") {
                        onSelect()
                        dismiss()
                    }
                    .disabled(!isValidDuration)
                }
            }
        }
    }

    private func timePickerRow(title: String, selection: Binding<Date>) -> some View {
        HStack {
            Text(title)
            Spacer()
            DatePicker(title, selection: selection, displayedComponents: .hourAndMinute)
                .labelsHidden()
        }
        .padding(.horizontal, 20)
        .frame(height: 56)
    }

    private var isValidDuration: Bool {
        durationMinutes > 0 && timingError == nil
    }

    private var timingError: String? {
        shiftTiming.error(from: HRApplicationSupport.apiTime(fromTime), to: HRApplicationSupport.apiTime(toTime))
    }

    private var durationSummary: String {
        if let timingError { return timingError }
        guard durationMinutes > 0 else { return "To time must be after from time." }
        let hours = durationMinutes / 60
        let minutes = durationMinutes % 60
        if hours == 0 { return "Total \(minutes) min" }
        if minutes == 0 { return "Total \(hours)h" }
        return "Total \(hours)h \(minutes)m"
    }

    private var durationMinutes: Int {
        let calendar = Calendar.current
        let fromComponents = calendar.dateComponents([.hour, .minute], from: fromTime)
        let toComponents = calendar.dateComponents([.hour, .minute], from: toTime)
        let fromMinutes = (fromComponents.hour ?? 0) * 60 + (fromComponents.minute ?? 0)
        let toMinutes = (toComponents.hour ?? 0) * 60 + (toComponents.minute ?? 0)
        return toMinutes - fromMinutes
    }
}
