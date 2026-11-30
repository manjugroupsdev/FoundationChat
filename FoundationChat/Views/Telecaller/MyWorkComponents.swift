import SwiftUI
import UIKit

// MMS-328: small building blocks shared by My Work, its customer screen and
// the outcome sheet (ported from Airix MyWorkComponents + the Leads pieces it
// used). Colours come from MconnectButtonStyle and the Color.app* tokens.

/// Tone colours (Airix LeadsPalette); brand = Mconnect primary blue.
enum MyWorkPalette {
    static let brand = MconnectButtonStyle.primaryColor
    static let success = Color(hex: 0x079455)
    static let warning = Color(hex: 0xB54708)
    static let error = Color(hex: 0xD92D20)
    static let info = Color(hex: 0x3B82F6)

    static func color(_ tone: MyWorkTone) -> Color {
        switch tone {
        case .success: return success
        case .warning: return warning
        case .error: return error
        case .info: return info
        case .neutral: return Color.appSecondaryText
        }
    }
}

/// Closes the keyboard (search field) before a sheet or screen opens.
@MainActor
enum MyWorkKeyboard {
    static func dismiss() {
        UIApplication.shared.sendAction(#selector(UIResponder.resignFirstResponder), to: nil, from: nil, for: nil)
    }
}

/// A status pill: tinted text on a light tint.
struct MyWorkToneChip: View {
    let text: String
    let tone: MyWorkTone

    var body: some View {
        let tint = MyWorkPalette.color(tone)
        Text(text)
            .font(.system(size: 12, weight: .semibold))
            .lineLimit(1)
            .foregroundStyle(tint)
            .padding(.horizontal, 10)
            .frame(height: 24)
            .background(tint.opacity(0.12), in: Capsule())
    }
}

private struct MyWorkCardBackground: ViewModifier {
    func body(content: Content) -> some View {
        content
            .padding(14)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(Color.appSurface, in: RoundedRectangle(cornerRadius: 12, style: .continuous))
            .overlay {
                RoundedRectangle(cornerRadius: 12, style: .continuous)
                    .stroke(Color.appSeparator.opacity(0.6), lineWidth: 0.5)
            }
    }
}

extension View {
    /// The My Work card: surface, 12pt corners, hairline border.
    func myWorkCard() -> some View {
        modifier(MyWorkCardBackground())
    }
}

/// Section title inside sheets and the customer screen.
struct MyWorkSectionTitle: View {
    let title: String

    var body: some View {
        Text(title)
            .font(.system(size: 13, weight: .semibold))
            .foregroundStyle(Color.appSecondaryText)
            .textCase(.uppercase)
            .frame(maxWidth: .infinity, alignment: .leading)
    }
}

/// Inline error line (validation / load failures).
struct MyWorkInlineError: View {
    let message: String

    var body: some View {
        Label(message, systemImage: "exclamationmark.circle")
            .font(.system(size: 13, weight: .medium))
            .foregroundStyle(MyWorkPalette.error)
            .fixedSize(horizontal: false, vertical: true)
            .frame(maxWidth: .infinity, alignment: .leading)
    }
}

/// Skeleton placeholder of one work card (skeleton-loading convention).
struct MyWorkSkeletonCard: View {
    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack(spacing: 10) {
                VStack(alignment: .leading, spacing: 7) {
                    bar(width: 150, height: 14)
                    bar(width: 100, height: 11)
                }
                Spacer()
                Circle()
                    .fill(Color.appSeparator)
                    .frame(width: 44, height: 44)
            }
            bar(width: 190, height: 12)
            bar(width: 140, height: 11)
        }
        .myWorkCard()
        .redacted(reason: .placeholder)
        .accessibilityHidden(true)
    }

    private func bar(width: CGFloat, height: CGFloat) -> some View {
        RoundedRectangle(cornerRadius: height / 2, style: .continuous)
            .fill(Color.appSeparator)
            .frame(width: width, height: height)
    }
}

/// Initial avatar circle.
struct MyWorkAvatar: View {
    let initial: String
    var size: CGFloat = 44

    var body: some View {
        Text(initial)
            .font(.system(size: size * 0.4, weight: .semibold))
            .foregroundStyle(MyWorkPalette.brand)
            .frame(width: size, height: size)
            .background(MyWorkPalette.brand.opacity(0.10), in: Circle())
            .accessibilityHidden(true)
    }
}

/// Wrapping row layout for chips and pills.
struct MyWorkFlowLayout: Layout {
    var spacing: CGFloat = 6

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        let maxWidth = proposal.width ?? .infinity
        var x: CGFloat = 0
        var y: CGFloat = 0
        var rowHeight: CGFloat = 0
        var widest: CGFloat = 0
        let fit = ProposedViewSize(width: proposal.width, height: nil)
        for subview in subviews {
            let size = subview.sizeThatFits(fit)
            if x > 0 && x + size.width > maxWidth {
                y += rowHeight + spacing
                x = 0
                rowHeight = 0
            }
            x += size.width + spacing
            rowHeight = max(rowHeight, size.height)
            widest = max(widest, x - spacing)
        }
        return CGSize(width: proposal.width ?? widest, height: y + rowHeight)
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        var x = bounds.minX
        var y = bounds.minY
        var rowHeight: CGFloat = 0
        let fit = ProposedViewSize(width: bounds.width, height: nil)
        for subview in subviews {
            let size = subview.sizeThatFits(fit)
            if x > bounds.minX && x + size.width > bounds.maxX {
                y += rowHeight + spacing
                x = bounds.minX
                rowHeight = 0
            }
            subview.place(at: CGPoint(x: x, y: y), proposal: ProposedViewSize(size))
            x += size.width + spacing
            rowHeight = max(rowHeight, size.height)
        }
    }
}

/// Wrapping row of tone chips.
struct MyWorkChipFlow: View {
    let chips: [MyWorkChip]

    var body: some View {
        if !chips.isEmpty {
            MyWorkFlowLayout(spacing: 6) {
                ForEach(Array(chips.enumerated()), id: \.offset) { _, chip in
                    MyWorkToneChip(text: chip.text, tone: chip.tone)
                }
            }
        }
    }
}

/// Single-choice pill (work types, filter and outcome choices).
struct MyWorkChoicePill: View {
    let title: String
    let isActive: Bool
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            Text(title)
                .font(.system(size: 13, weight: isActive ? .semibold : .medium))
                .foregroundStyle(isActive ? Color.white : Color.appSecondaryText)
                .lineLimit(1)
                .padding(.horizontal, 14)
                .frame(height: 34)
                .background(isActive ? MyWorkPalette.brand : Color.appSurface, in: Capsule())
                .overlay {
                    Capsule().stroke(isActive ? Color.clear : Color.appSeparator, lineWidth: 1)
                }
                .contentShape(Capsule())
        }
        .buttonStyle(.plain)
        .accessibilityAddTraits(isActive ? .isSelected : [])
    }
}

/// Round green icon-only call button (icon buttons are round by design).
struct MyWorkCallButton: View {
    var size: CGFloat = 44
    let accessibilityName: String
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            Image(systemName: "phone.fill")
                .font(.system(size: size * 0.4, weight: .semibold))
                .foregroundStyle(.white)
                .frame(width: size, height: size)
                .background(MconnectButtonStyle.successColor, in: Circle())
                .contentShape(Circle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel("Call \(accessibilityName)")
    }
}

/// Labeled native action on the customer screen (eb1ecc5); eligibility stays with its caller.
/// Secondary (outline) beside the primary Call, same height as it (MMS-329).
struct MyWorkOutcomeButton: View {
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            Label("Save outcome", systemImage: "square.and.pencil")
        }
        .buttonStyle(.mconnect(.secondary, size: .large))
    }
}

/// The small "f" mark on Facebook leads.
struct MyWorkFacebookMark: View {
    var body: some View {
        Text("f")
            .font(.system(size: 11, weight: .bold))
            .foregroundStyle(.white)
            .frame(width: 16, height: 16)
            .background(MyWorkPalette.info, in: Circle())
            .accessibilityLabel("Facebook lead")
    }
}

/// "On a call with … · Open dialer" bar while a dialer call is live; opens the
/// dialer screen, where the ongoing call's panel shows (Android myWorkActiveCall).
struct MyWorkActiveCallBar: View {
    let title: String
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            HStack(spacing: 10) {
                Image(systemName: "phone.fill")
                    .font(.system(size: 14, weight: .semibold))
                Text("On a call with \(title)")
                    .font(.system(size: 14, weight: .semibold))
                    .lineLimit(1)
                Spacer(minLength: 8)
                Text("Open dialer")
                    .font(.system(size: 13, weight: .semibold))
                    .padding(.horizontal, 10)
                    .padding(.vertical, 4)
                    .background(Color.white.opacity(0.22), in: Capsule())
            }
            .foregroundStyle(.white)
            .padding(.horizontal, 14)
            .frame(height: 44)
            .background(MconnectButtonStyle.successColor, in: RoundedRectangle(cornerRadius: 12, style: .continuous))
        }
        .buttonStyle(.plain)
        .accessibilityLabel("Open the dialer for the ongoing call")
    }

    /// The call peer: the name, else the masked number.
    static func title(_ snapshot: MyWorkCallSnapshot) -> String {
        if let name = MyWorkFormat.nonBlank(snapshot.title), name.contains(where: \.isLetter) { return name }
        if let number = MyWorkFormat.nonBlank(snapshot.number) { return MyWorkFormat.maskPhone(number) }
        return "a customer"
    }
}

/// "Call not connected" card (web not-connected-result-card.tsx): what
/// happened, when the automatic retry is, Reschedule / Done.
struct MyWorkNotConnectedCard: View {
    let quick: NotConnectedQuickResult
    let onReschedule: () -> Void
    let onDone: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            VStack(alignment: .leading, spacing: 4) {
                Text(NotConnected.title(quick))
                    .font(.system(size: 15, weight: .semibold))
                    .foregroundStyle(Color.appPrimaryText)
                    .lineLimit(2)
                Text(NotConnected.line(quick, nowMs: MyWorkFormat.nowMillis()))
                    .font(.system(size: 13, weight: .medium))
                    .foregroundStyle(Color.appSecondaryText)
            }
            HStack(spacing: 12) {
                Button("Done", action: onDone)
                    .buttonStyle(.mconnect(.secondary, size: .medium))
                if quick.retryFollowupId != nil {
                    Button("Reschedule", action: onReschedule)
                        .buttonStyle(.mconnect(.primary, size: .medium))
                }
            }
        }
        .myWorkCard()
    }
}

/// A text field in the app's field box (ActionReasonSheet look).
struct MyWorkTextField: View {
    let prompt: String
    @Binding var text: String
    var multiline = true

    var body: some View {
        Group {
            if multiline {
                TextField(prompt, text: $text, axis: .vertical)
                    .lineLimit(2...6)
            } else {
                TextField(prompt, text: $text)
            }
        }
        .font(.system(size: 15))
        .foregroundStyle(Color.appPrimaryText)
        .padding(14)
        .background(Color.appFieldBackground, in: RoundedRectangle(cornerRadius: 12, style: .continuous))
    }
}

/// A tappable select box (value + chevron) that opens a picker.
struct MyWorkSelectField: View {
    let value: String
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            HStack(spacing: 8) {
                Text(value)
                    .font(.system(size: 15))
                    .foregroundStyle(Color.appPrimaryText)
                    .lineLimit(1)
                Spacer(minLength: 8)
                Image(systemName: "chevron.up.chevron.down")
                    .font(.system(size: 12, weight: .semibold))
                    .foregroundStyle(Color.appTertiaryText)
            }
            .padding(14)
            .background(Color.appFieldBackground, in: RoundedRectangle(cornerRadius: 12, style: .continuous))
            .contentShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
        }
        .buttonStyle(.plain)
    }
}
