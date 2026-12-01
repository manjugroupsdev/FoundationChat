import SwiftUI

/// Android parity (Mconnect AssignFollowUpCpBottomSheet): after a Not Booking
/// SV, the Site Incharge assigns a Follow-up CP for this client to a field staff
/// with a date. Creates a CP linked to this site visit.
struct AssignFollowUpCpSheet: View {
    let siteVisitId: String
    /// Filled from the SV pickup address; empty uses the client's saved address.
    let pickupAddress: String?
    let onAssigned: () -> Void

    @Environment(AuthStore.self) private var authStore
    @Environment(\.dismiss) private var dismiss

    @State private var staff: [ConvexStaffListItem] = []
    @State private var staffLoadFailed = false
    @State private var staffSearch = ""
    @State private var selectedStaff: ConvexStaffListItem?
    @State private var date = Calendar.current.startOfDay(for: Date())
    @State private var setsTime = false
    @State private var time = Date()
    @State private var address = ""
    @State private var notes = ""
    @State private var isSaving = false
    @State private var errorMessage: String?

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    Text("Creates a Follow-up CP for this client, linked to this site visit.")
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                }

                Section("Field staff *") {
                    if let selectedStaff {
                        HStack {
                            Text(Self.label(selectedStaff))
                            Spacer()
                            Button("Change") { self.selectedStaff = nil }
                                .font(.footnote.weight(.semibold))
                        }
                    } else {
                        TextField(staffPlaceholder, text: $staffSearch)
                            .textInputAutocapitalization(.words)
                            .autocorrectionDisabled()
                        ForEach(matchingStaff) { member in
                            Button {
                                selectedStaff = member
                                staffSearch = ""
                            } label: {
                                Text(Self.label(member)).foregroundStyle(.primary)
                            }
                        }
                    }
                }

                Section("CP date *") {
                    DatePicker("Date", selection: $date, in: Calendar.current.startOfDay(for: Date())..., displayedComponents: .date)
                    Toggle("Set a time", isOn: $setsTime)
                    if setsTime {
                        DatePicker("Time", selection: $time, displayedComponents: .hourAndMinute)
                    }
                }

                Section {
                    TextField("Client's address with pincode", text: $address, axis: .vertical)
                        .lineLimit(2...4)
                } header: {
                    Text("Visit address")
                } footer: {
                    Text("Filled from the SV pickup address. Leave empty to use the client's saved address.")
                }

                Section("Notes") {
                    TextField("Optional", text: $notes, axis: .vertical)
                        .lineLimit(1...4)
                }

                if let errorMessage {
                    Section {
                        Label(errorMessage, systemImage: "exclamationmark.triangle.fill")
                            .font(.footnote)
                            .foregroundStyle(Color(hex: 0xB42318))
                    }
                }
            }
            .navigationTitle("Assign follow-up CP")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Cancel") { dismiss() }.disabled(isSaving)
                }
            }
            .safeAreaInset(edge: .bottom) {
                Button {
                    Task { await submit() }
                } label: {
                    if isSaving { ProgressView().frame(maxWidth: .infinity) }
                    else { Text("Assign CP").frame(maxWidth: .infinity) }
                }
                .buttonStyle(.borderedProminent)
                .controlSize(.large)
                .tint(Color(hex: 0x0B61CA))
                .disabled(isSaving)
                .padding(16)
                .background(.bar)
            }
            .interactiveDismissDisabled(isSaving)
            .task { await loadStaff() }
            .onAppear {
                if address.isEmpty, let pickupAddress = pickupAddress?.nilIfBlank, pickupAddress != "—" {
                    address = pickupAddress
                }
            }
        }
    }

    private var staffPlaceholder: String {
        if staffLoadFailed { return "Could not load staff" }
        return staff.isEmpty ? "Loading staff…" : "Type a name"
    }

    private var matchingStaff: [ConvexStaffListItem] {
        let query = staffSearch.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !query.isEmpty else { return [] }
        return Array(staff.filter { Self.label($0).localizedCaseInsensitiveContains(query) }.prefix(25))
    }

    private static func label(_ member: ConvexStaffListItem) -> String {
        let name = member.name?.nilIfBlank ?? "Staff"
        guard let employeeId = member.employeeId?.nilIfBlank else { return name }
        return "\(name) (\(employeeId))"
    }

    private func loadStaff() async {
        guard staff.isEmpty, let token = authStore.currentSession?.token else { return }
        do {
            staff = try await HRConvexAPIService.listAllStaff(token: token, status: "active")
                .filter { !$0._id.isEmpty }
            staffLoadFailed = false
        } catch {
            staffLoadFailed = true
        }
    }

    private func submit() async {
        // A typed name that exactly matches one staff row counts as picked (Android rule).
        if selectedStaff == nil {
            let typed = staffSearch.trimmingCharacters(in: .whitespacesAndNewlines)
            selectedStaff = staff.first { Self.label($0).caseInsensitiveCompare(typed) == .orderedSame }
        }
        guard let member = selectedStaff else {
            errorMessage = "Choose the field staff from the list"
            return
        }
        guard let token = authStore.currentSession?.token else {
            errorMessage = "Please sign in again."
            return
        }
        errorMessage = nil
        isSaving = true
        defer { isSaving = false }
        do {
            try await MarketingConvexAPIService.assignSiteVisitFollowUpCp(
                token: token,
                id: siteVisitId,
                assignedStaffId: member._id,
                scheduledDate: Self.isoDate(date),
                scheduledTime: setsTime ? Self.hourMinute(time) : nil,
                notes: notes.trimmingCharacters(in: .whitespacesAndNewlines).nilIfBlank,
                visitAddress: address.trimmingCharacters(in: .whitespacesAndNewlines).nilIfBlank
            )
            onAssigned()
            dismiss()
        } catch {
            errorMessage = error.localizedDescription.nilIfBlank ?? "Could not assign the CP. Try again."
        }
    }

    private static func isoDate(_ date: Date) -> String {
        let formatter = DateFormatter()
        formatter.calendar = Calendar(identifier: .gregorian)
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.dateFormat = "yyyy-MM-dd"
        return formatter.string(from: date)
    }

    private static func hourMinute(_ date: Date) -> String {
        let formatter = DateFormatter()
        formatter.calendar = Calendar(identifier: .gregorian)
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.dateFormat = "HH:mm"
        return formatter.string(from: date)
    }
}

fileprivate extension String {
    var nilIfBlank: String? {
        let trimmed = trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.isEmpty ? nil : trimmed
    }
}
