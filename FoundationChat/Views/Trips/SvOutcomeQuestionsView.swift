import SwiftUI

/// Booking outcome questions (Android SvOutcomeQuestionsBottomSheet, MMS-278):
/// Income Range, Budget Preferred, Repayment Mode, Villa / Plot, Detailed
/// Remarks and Reason for Booking. Pre-filled from the AI suggestion when it is
/// ready; the staff checks and saves. Saved before the booking form opens.
struct SvOutcomeQuestionsView: View {
    let outcome: String
    @Binding var draft: SvOutcomeAnswersRules.Draft
    let aiNote: String?
    /// Saves the answers; returns an error message or nil.
    let onSave: (SvOutcomeAnswersRules.Draft) async -> String?

    @Environment(\.dismiss) private var dismiss
    @State private var isSaving = false
    @State private var errorMessage: String?

    private var isBooking: Bool { outcome == SvOutcomeAnswersRules.outcomeBooking }

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 16) {
                    if let aiNote {
                        Text(aiNote)
                            .font(.system(size: 12.5, weight: .medium))
                            .foregroundStyle(Color(hex: 0x5925DC))
                            .fixedSize(horizontal: false, vertical: true)
                    }
                    choicePicker("Income Range *", selection: $draft.incomeRange, options: SvOutcomeAnswersRules.incomeRanges)
                    choicePicker("Budget Preferred *", selection: $draft.budgetPreferred, options: SvOutcomeAnswersRules.budgets)
                    choicePicker("Repayment Mode *", selection: $draft.repaymentMode, options: SvOutcomeAnswersRules.repaymentModes)
                    choicePicker("Villa / Plot *", selection: $draft.propertyType, options: SvOutcomeAnswersRules.propertyTypes)

                    if isBooking {
                        VStack(alignment: .leading, spacing: 8) {
                            fieldLabel("Reason for Booking *")
                            ForEach(SvOutcomeAnswersRules.bookingReasons) { reason in
                                Button {
                                    toggle(reason.key)
                                } label: {
                                    HStack(spacing: 10) {
                                        Image(systemName: draft.bookingReasons.contains(reason.key) ? "checkmark.square.fill" : "square")
                                            .foregroundStyle(draft.bookingReasons.contains(reason.key) ? Color(hex: 0x16A34A) : Color.appTertiaryText)
                                        Text(reason.label)
                                            .font(.system(size: 14))
                                            .foregroundStyle(.primary)
                                        Spacer()
                                    }
                                    .contentShape(Rectangle())
                                }
                                .buttonStyle(.plain)
                            }
                            if draft.bookingReasons.contains("other") {
                                TextField("Type the other reason", text: limited(\.bookingReasonOther, SvOutcomeAnswersRules.otherReasonMax))
                                    .textFieldStyle(.roundedBorder)
                            }
                        }
                    }

                    VStack(alignment: .leading, spacing: 6) {
                        fieldLabel("Detailed Remarks *")
                        TextField("What did the client say?", text: limited(\.detailedRemarks, SvOutcomeAnswersRules.remarksMax), axis: .vertical)
                            .lineLimit(4...10)
                            .textFieldStyle(.roundedBorder)
                        Text("\(draft.detailedRemarks.count)/\(SvOutcomeAnswersRules.remarksMax)")
                            .font(.system(size: 11))
                            .foregroundStyle(Color.appTertiaryText)
                            .frame(maxWidth: .infinity, alignment: .trailing)
                    }

                    if let errorMessage {
                        Text(errorMessage)
                            .font(.system(size: 12, weight: .medium))
                            .foregroundStyle(Color(hex: 0xB42318))
                    }

                    Button {
                        Task { await save() }
                    } label: {
                        Group {
                            if isSaving { ProgressView() } else { Text(isBooking ? "Save & open booking form" : "Save") }
                        }
                        .font(.system(size: 15, weight: .semibold))
                        .frame(maxWidth: .infinity)
                    }
                    .buttonStyle(.borderedProminent)
                    .controlSize(.large)
                    .tint(Color(hex: 0x16A34A))
                    .disabled(isSaving)
                }
                .padding(20)
            }
            .navigationTitle(isBooking ? "Booking questions" : "Outcome questions")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Cancel") { dismiss() }.disabled(isSaving)
                }
            }
            .interactiveDismissDisabled(isSaving)
        }
    }

    private func save() async {
        if let problem = SvOutcomeAnswersRules.validate(outcome: outcome, draft: draft) {
            errorMessage = problem
            return
        }
        errorMessage = nil
        isSaving = true
        defer { isSaving = false }
        if let failure = await onSave(draft) {
            errorMessage = failure
        }
    }

    private func toggle(_ key: String) {
        if let index = draft.bookingReasons.firstIndex(of: key) {
            draft.bookingReasons.remove(at: index)
        } else {
            draft.bookingReasons.append(key)
        }
    }

    private func limited(_ keyPath: WritableKeyPath<SvOutcomeAnswersRules.Draft, String>, _ max: Int) -> Binding<String> {
        Binding(
            get: { draft[keyPath: keyPath] },
            set: { draft[keyPath: keyPath] = String($0.prefix(max)) }
        )
    }

    private func fieldLabel(_ text: String) -> some View {
        Text(text)
            .font(.system(size: 14, weight: .semibold))
            .foregroundStyle(Color.appSecondaryText)
    }

    private func choicePicker(
        _ title: String,
        selection: Binding<String>,
        options: [SvOutcomeAnswersRules.Option]
    ) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            fieldLabel(title)
            Menu {
                ForEach(options) { option in
                    Button(option.label) { selection.wrappedValue = option.key }
                }
            } label: {
                HStack {
                    Text(options.first { $0.key == selection.wrappedValue }?.label ?? "Choose")
                        .foregroundStyle(selection.wrappedValue.isEmpty ? Color.appTertiaryText : .primary)
                    Spacer()
                    Image(systemName: "chevron.down")
                        .foregroundStyle(Color.appTertiaryText)
                }
                .font(.system(size: 14))
                .padding(.horizontal, 12)
                .frame(height: 44)
                .background(Color.appFieldBackground, in: RoundedRectangle(cornerRadius: 12))
            }
        }
    }
}
