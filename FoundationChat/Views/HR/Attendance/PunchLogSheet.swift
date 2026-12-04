import SwiftUI

struct AttendancePunchLogSelection: Identifiable {
    let id = UUID()
    let record: ConvexAttendanceRecord
    let viewer: AttendancePunchLogRead.Viewer?
    let isMyAttendance: Bool
}

struct PunchLogSheet: View {
    @Environment(AuthStore.self) private var authStore
    @Environment(\.dismiss) private var dismiss

    let record: ConvexAttendanceRecord
    let viewer: AttendancePunchLogRead.Viewer?
    let isMyAttendance: Bool

    @State private var entries: [PunchLogEntry] = []
    @State private var isLoading = true
    @State private var loadedMinutes: Int?
    @State private var errorMessage: String?
    @State private var hasLoaded = false

    private var isCurrentViewer: Bool {
        viewer?.matches(staffID: authStore.currentSession?.user._id,
            token: authStore.currentSession?.token, backend: AppConfig.baseURL) == true
    }

    private var displayEntries: [PunchLogEntry] {
        guard isCurrentViewer else { return [] }
        if hasLoaded { return entries }
        return isMyAttendance && errorMessage == nil ? fallbackEntries : []
    }

    private var fallbackEntries: [PunchLogEntry] {
        (record.sessions ?? []).enumerated().map { index, session in
            PunchLogEntry(session: session, index: index, date: record.date)
        }
    }

    /// The midnight job closed a session left open (no real punch-out).
    private var hasAutoClosedSession: Bool {
        displayEntries.contains { $0.autoClosed }
    }

    var body: some View {
        NavigationStack {
            List {
                Section {
                    summaryRow
                }

                if let penaltyReason = record.resolvedPenaltyReason {
                    Section("Attendance Penalty") {
                        HStack(alignment: .top, spacing: 10) {
                            Image(systemName: "lock.fill")
                                .font(.system(size: 13, weight: .semibold))
                                .foregroundStyle(Color(hex: 0xB42318))
                                .frame(width: 24, height: 24)
                                .background(Color.adaptiveTint(0xFEE4E2), in: Circle())

                            VStack(alignment: .leading, spacing: 4) {
                                Text("Absent · Penalty")
                                    .font(.subheadline.weight(.semibold))
                                    .foregroundStyle(Color(hex: 0xB42318))
                                Text("Reason: \(penaltyReason)")
                                    .font(.caption)
                                    .foregroundStyle(Color.adaptiveInk(0x7A271A))
                                    .fixedSize(horizontal: false, vertical: true)
                            }
                        }
                        .padding(.vertical, 2)
                    }
                }

                if let errorMessage {
                    Section {
                        Label(errorMessage, systemImage: "exclamationmark.triangle.fill")
                            .font(.footnote)
                            .foregroundStyle(.red)
                    }
                }

                if displayEntries.isEmpty && !isLoading && errorMessage == nil {
                    ContentUnavailableView(
                        "No Punch Logs",
                        systemImage: "clock.badge.questionmark",
                        description: Text("Punch details are not available for this attendance record.")
                    )
                    .listRowBackground(Color.clear)
                }

                Section("Punch Logs") {
                    ForEach(Array(displayEntries.enumerated()), id: \.element.id) { index, entry in
                        punchLogRow(entry, index: index)
                    }
                }
            }
            .navigationTitle("Punch Log")
            .navigationBarTitleDisplayMode(.inline)
            .overlay {
                if isLoading && entries.isEmpty {
                    ProgressView()
                }
            }
            .task(id: record.id) {
                await loadPunchLogs()
            }
            .onChange(of: authStore.currentSession?.token) { _, _ in dismiss() }
            .onChange(of: authStore.currentSession?.user._id) { _, _ in dismiss() }
        }
    }

    private var summaryRow: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                VStack(alignment: .leading, spacing: 4) {
                    Text(record.date ?? "--")
                        .font(.headline)
                    if let status = record.approvedAttendance ?? record.status {
                        Text(record.hasAbsentPenalty ? "Absent · Penalty" : status.capitalized)
                            .font(.caption.weight(.medium))
                            .foregroundStyle(attendanceStatusColor(status))
                    }
                }
                Spacer()
                VStack(alignment: .trailing, spacing: 4) {
                    Text(loadedMinutes.map { "\($0 / 60)h \($0 % 60)m" } ?? record.totalHoursFormatted)
                        .font(.headline)
                    Text("\(displayEntries.count) session\(displayEntries.count == 1 ? "" : "s")")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
            }
            if hasAutoClosedSession {
                Text(AttendanceSessionRules.autoClosedNote)
                    .font(.caption.weight(.medium))
                    .foregroundStyle(Color(hex: 0xB54708))
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        .padding(.vertical, 4)
    }

    private func punchLogRow(_ entry: PunchLogEntry, index: Int) -> some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                Text("Session \(index + 1)")
                    .font(.subheadline.weight(.semibold))
                Spacer()
                Text(entry.durationLabel)
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(.secondary)
            }

            punchLine(
                title: "Punch In",
                time: entry.punchInTime,
                address: entry.punchInAddress,
                latitude: entry.punchInLatitude,
                longitude: entry.punchInLongitude,
                photo: entry.punchInPhoto,
                color: .green,
                icon: "arrow.right.circle.fill"
            )

            punchLine(
                title: "Punch Out",
                time: entry.punchOutTime,
                emptyText: entry.autoClosed ? "Not punched out" : "--",
                address: entry.punchOutAddress,
                latitude: entry.punchOutLatitude,
                longitude: entry.punchOutLongitude,
                photo: entry.punchOutPhoto,
                color: .orange,
                icon: "arrow.left.circle.fill"
            )

            if let source = entry.source?.nilIfBlank {
                Label(source, systemImage: "tray.full")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
        }
        .padding(.vertical, 4)
    }

    private func punchLine(
        title: String,
        time: String?,
        emptyText: String = "--",
        address: String?,
        latitude: Double?,
        longitude: Double?,
        photo: String?,
        color: Color,
        icon: String
    ) -> some View {
        HStack(alignment: .top, spacing: 10) {
            Image(systemName: icon)
                .foregroundStyle(color)
                .padding(.top, 1)

            VStack(alignment: .leading, spacing: 4) {
                HStack {
                    Text(title)
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(.secondary)
                    Spacer()
                    Text(time?.nilIfBlank == nil ? emptyText : formatTime(time))
                        .font(.subheadline.weight(.medium))
                }

                if let address = address?.nilIfBlank {
                    Text(address)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                } else if let latitude, let longitude {
                    Text(String(format: "%.5f, %.5f", latitude, longitude))
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }

                if photo?.nilIfBlank != nil {
                    Label("Photo captured", systemImage: "camera.fill")
                        .font(.caption2)
                        .foregroundStyle(.secondary)
                }
            }
        }
    }

    @MainActor
    private func loadPunchLogs() async {
        // My rows may omit staffId on older servers. Only that explicit My
        // context may use the authenticated owner; Team/All must keep row ID.
        let staffID = isMyAttendance ? (record.staffId?.nilIfBlank ?? authStore.currentSession?.user._id) : record.staffId
        guard isCurrentViewer, let token = authStore.currentSession?.token,
              let target = AttendancePunchLogRead.Target(staffID: staffID, date: record.date) else {
            isLoading = false
            errorMessage = "Punch logs are unavailable for this selection. Please reopen Attendance."
            return
        }

        isLoading = true
        errorMessage = nil
        defer { isLoading = false }

        do {
            let response = try await AttendancePunchLogRead.read(isCurrent: { isCurrentViewer }) {
                try await HRConvexAPIService.getDaySessions(token: token, date: target.date, staffId: target.staffID)
            }
            entries = (response.sessions ?? []).enumerated().map { index, session in
                PunchLogEntry(session: session, index: index, date: target.date)
            }
            loadedMinutes = response.cumulativeMinutes
            hasLoaded = true
        } catch is CancellationError {
            if !isCurrentViewer { dismiss() }
        } catch {
            if isCurrentViewer { errorMessage = error.localizedDescription }
            else { dismiss() }
        }
    }

    private func formatTime(_ value: String?) -> String {
        guard let value = value?.nilIfBlank else { return "--" }

        let fractional = ISO8601DateFormatter()
        fractional.formatOptions = [.withInternetDateTime, .withFractionalSeconds]

        let standard = ISO8601DateFormatter()
        standard.formatOptions = [.withInternetDateTime]

        let date = fractional.date(from: value) ?? standard.date(from: value)
        guard let date else { return value }

        let formatter = CachedDateFormatters.formatter("hh:mm a")
        return formatter.string(from: date)
    }

    private func attendanceStatusColor(_ status: String) -> Color {
        switch status.lowercased() {
        case "present", "approved", "auto-approved": return .green
        case "half-day": return .orange
        case "absent": return .red
        default: return .secondary
        }
    }
}

private struct PunchLogEntry: Identifiable {
    let id: String
    let punchInTime: String?
    let punchOutTime: String?
    let durationMinutes: Int?
    let punchInLatitude: Double?
    let punchInLongitude: Double?
    let punchInAddress: String?
    let punchInPhoto: String?
    let punchOutLatitude: Double?
    let punchOutLongitude: Double?
    let punchOutAddress: String?
    let punchOutPhoto: String?
    let source: String?
    /// The midnight job closed this session; its punch-out is not shown.
    let autoClosed: Bool

    var durationLabel: String {
        guard let durationMinutes, durationMinutes > 0 else { return "--" }
        let h = durationMinutes / 60
        let m = durationMinutes % 60
        return String(format: "%dh %02dm", h, m)
    }

    init(session: ConvexDaySession, index: Int, date: String?) {
        self.id = session.id + "_\(index)"
        self.punchInTime = session.punchInTime
        self.autoClosed = AttendanceSessionRules.isSyntheticClose(
            punchOutTime: session.punchOutTime, autoClosed: session.autoClosedAtDayEnd, date: date)
        self.punchOutTime = autoClosed ? nil : session.punchOutTime
        self.durationMinutes = session.durationMinutes
        self.punchInLatitude = session.punchInLatitude
        self.punchInLongitude = session.punchInLongitude
        self.punchInAddress = session.punchInAddress
        self.punchInPhoto = session.punchInPhoto
        self.punchOutLatitude = session.punchOutLatitude
        self.punchOutLongitude = session.punchOutLongitude
        self.punchOutAddress = session.punchOutAddress
        self.punchOutPhoto = session.punchOutPhoto
        self.source = session.source
    }

    init(session: ConvexAttendanceSession, index: Int, date: String?) {
        self.id = "\(session.punchInTime ?? "in")_\(session.punchOutTime ?? "out")_\(index)"
        self.punchInTime = session.punchInTime
        self.autoClosed = AttendanceSessionRules.isSyntheticClose(
            punchOutTime: session.punchOutTime, autoClosed: session.autoClosedAtDayEnd, date: date)
        self.punchOutTime = autoClosed ? nil : session.punchOutTime
        self.durationMinutes = nil
        self.punchInLatitude = session.punchInLatitude
        self.punchInLongitude = session.punchInLongitude
        self.punchInAddress = nil
        self.punchInPhoto = session.punchInPhoto
        self.punchOutLatitude = session.punchOutLatitude
        self.punchOutLongitude = session.punchOutLongitude
        self.punchOutAddress = nil
        self.punchOutPhoto = session.punchOutPhoto
        self.source = session.source
    }
}

private extension String {
    var nilIfBlank: String? {
        let trimmed = trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.isEmpty ? nil : trimmed
    }
}

#Preview {
    PunchLogSheet(
        record: ConvexAttendanceRecord(
            _id: "1",
            _creationTime: nil,
            attendanceId: "ATT-1",
            date: "2026-06-08",
            firstPunchIn: "2026-06-08T03:30:00.000Z",
            lastPunchOut: "2026-06-08T12:30:00.000Z",
            punchInTime: nil,
            punchOutTime: nil,
            hasOpenSession: false,
            sessionCount: 1,
            sessions: [],
            totalMinutes: 540,
            cumulativeMinutes: nil,
            attendanceValue: nil,
            staffId: nil,
            staffName: nil,
            designation: nil,
            employeeId: nil,
            staffPhotoUrl: nil,
            requestType: nil,
            requestedPunchIn: nil,
            requestedPunchOut: nil,
            requestReason: nil,
            requestStage: nil,
            source: "mobile",
            status: "present",
            approvedAttendance: nil,
            approvedBy: nil,
            approvedByName: nil,
            approvedOn: nil,
            penaltyKind: nil,
            penaltyReason: nil,
            penaltyTaskId: nil,
            penaltyTaskUrl: nil,
            lateMinutes: nil,
            fineAmount: nil,
            lateFineDeduction: nil,
            otherFines: nil
        ),
        viewer: nil,
        isMyAttendance: true
    )
}
