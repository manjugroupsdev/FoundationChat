import SwiftUI
import UIKit

// Shared pieces for Lens self-enrollment / controlled re-enroll:
// banners and chips, the staff "Request re-enroll" sheet, and the managers'
// request queue (Approve / Reject).

enum LensTone {
    case info, warning, danger, success

    var foreground: Color {
        switch self {
        case .info: return MconnectButtonStyle.primaryColor
        case .warning: return Color(hex: 0xB45309)
        case .danger: return Color(hex: 0xDC2626)
        case .success: return Color(hex: 0x15803D)
        }
    }

    var background: Color {
        switch self {
        case .info: return Color.adaptiveTint(0xEAF4FF)
        case .warning: return Color.adaptiveTint(0xFEF3C7)
        case .danger: return Color.adaptiveTint(0xFEE2E2)
        case .success: return Color.adaptiveTint(0xDCFCE7)
        }
    }
}

enum LensTime {
    /// "5 min ago" from epoch milliseconds.
    static func relative(_ millis: Double) -> String {
        let date = Date(timeIntervalSince1970: millis / 1000)
        return date.formatted(.relative(presentation: .named))
    }
}

struct LensChip: View {
    let text: String
    let tone: LensTone

    var body: some View {
        Text(text)
            .font(.system(size: 11, weight: .semibold))
            .foregroundStyle(tone.foreground)
            .lineLimit(1)
            .padding(.horizontal, 8)
            .padding(.vertical, 3)
            .background(tone.background, in: Capsule())
    }
}

struct LensNoticeBanner<Actions: View>: View {
    let tone: LensTone
    let systemImage: String
    let title: String
    let lines: [String]
    let actions: Actions

    init(tone: LensTone, systemImage: String, title: String, lines: [String], @ViewBuilder actions: () -> Actions) {
        self.tone = tone
        self.systemImage = systemImage
        self.title = title
        self.lines = lines
        self.actions = actions()
    }

    var body: some View {
        HStack(alignment: .top, spacing: 10) {
            Image(systemName: systemImage)
                .font(.system(size: 16, weight: .semibold))
                .foregroundStyle(tone.foreground)
                .frame(width: 22)
            VStack(alignment: .leading, spacing: 4) {
                Text(title)
                    .font(.system(size: 14, weight: .semibold))
                    .foregroundStyle(Color.appPrimaryText)
                ForEach(Array(lines.enumerated()), id: \.offset) { _, line in
                    Text(line)
                        .font(.system(size: 12))
                        .foregroundStyle(Color.appSecondaryText)
                        .fixedSize(horizontal: false, vertical: true)
                }
                actions
                    .padding(.top, 2)
            }
            Spacer(minLength: 0)
        }
        .padding(12)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(tone.background, in: RoundedRectangle(cornerRadius: 14, style: .continuous))
    }
}

extension LensNoticeBanner where Actions == EmptyView {
    init(tone: LensTone, systemImage: String, title: String, lines: [String]) {
        self.init(tone: tone, systemImage: systemImage, title: title, lines: lines) { EmptyView() }
    }
}

// MARK: - Staff: Request re-enroll

/// Pick All photos or tick photos (poses), add an optional reason (≤300).
struct LensReenrollRequestSheet: View {
    let captures: [LensCapture]
    let onSent: () -> Void

    @Environment(AuthStore.self) private var authStore
    @Environment(\.dismiss) private var dismiss
    @State private var allPhotos = true
    @State private var picked: Set<String> = []
    @State private var reason = ""
    @State private var sending = false
    @State private var errorMessage: String?

    private var validation: LensRequestValidation {
        LensSelfEnrollRules.validateRequest(all: allPhotos, poses: Array(picked), reason: reason)
    }

    private var isValid: Bool {
        if case .valid = validation { return true }
        return false
    }

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 16) {
                    Text("A manager reviews your request. Once they enable it, a task appears on Home to retake your photos.")
                        .font(.system(size: 13))
                        .foregroundStyle(Color.appSecondaryText)

                    Picker("Photos", selection: $allPhotos) {
                        Text("All photos").tag(true)
                        Text("Selected photos").tag(false)
                    }
                    .pickerStyle(.segmented)

                    if !allPhotos {
                        VStack(spacing: 0) {
                            let poses = LensPose.displayed(savedPoses: captures.map(\.pose))
                            ForEach(poses) { pose in
                                poseRow(pose)
                                if pose != poses.last {
                                    Divider().padding(.leading, 64)
                                }
                            }
                        }
                        .background(Color.appSurface, in: RoundedRectangle(cornerRadius: 14, style: .continuous))
                        if picked.isEmpty {
                            Text("Tick the photos you want to retake.")
                                .font(.system(size: 12, weight: .medium))
                                .foregroundStyle(Color(hex: 0xB45309))
                        }
                    }

                    VStack(alignment: .leading, spacing: 6) {
                        Text("Reason (optional)")
                            .font(.system(size: 13, weight: .semibold))
                            .foregroundStyle(Color.appSecondaryText)
                        TextField("e.g. Photo is blurry, new glasses", text: $reason, axis: .vertical)
                            .lineLimit(3...6)
                            .padding(12)
                            .background(Color.appSurface, in: RoundedRectangle(cornerRadius: 12, style: .continuous))
                        let left = LensSelfEnrollRules.reasonCharactersLeft(reason)
                        Text(left >= 0 ? "\(left) characters left" : "\(-left) characters over the limit")
                            .font(.system(size: 11, weight: .medium))
                            .foregroundStyle(left >= 0 ? Color.appTertiaryText : Color(hex: 0xDC2626))
                            .frame(maxWidth: .infinity, alignment: .trailing)
                    }
                }
                .padding(16)
            }
            .scrollDismissesKeyboard(.interactively)
            .background(Color.appScreenBackground)
            .safeAreaInset(edge: .bottom) {
                Button {
                    Task { await send() }
                } label: {
                    MconnectButtonLabel(sending ? "Sending…" : "Send request", isLoading: sending)
                }
                .buttonStyle(.mconnect(.primary))
                .disabled(!isValid || sending)
                .padding(.horizontal, 16)
                .padding(.vertical, 12)
                .background(.bar)
            }
            .navigationTitle("Request re-enroll")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Cancel") { dismiss() }.disabled(sending)
                }
            }
            .floaterAlert($errorMessage)
        }
        .interactiveDismissDisabled(sending)
    }

    private func poseRow(_ pose: LensPose) -> some View {
        let on = picked.contains(pose.rawValue)
        let shot = captures.first { $0.pose == pose.rawValue }
        return Button {
            if on { picked.remove(pose.rawValue) } else { picked.insert(pose.rawValue) }
        } label: {
            HStack(spacing: 12) {
                ZStack {
                    RoundedRectangle(cornerRadius: 8, style: .continuous).fill(Color.appFieldBackground)
                    if let url = shot?.url.flatMap(URL.init(string:)) {
                        AsyncImage(url: url) { image in
                            image.resizable().scaledToFill()
                        } placeholder: {
                            Color.clear
                        }
                        .clipShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
                    } else {
                        Image(systemName: "person.crop.square")
                            .foregroundStyle(Color.appTertiaryText)
                    }
                }
                .frame(width: 40, height: 52)
                .clipped()
                VStack(alignment: .leading, spacing: 2) {
                    Text(pose.title)
                        .font(.system(size: 15, weight: .semibold))
                        .foregroundStyle(Color.appPrimaryText)
                    Text(shot == nil ? (pose.isRequired ? "No photo" : "Optional · no photo") : "Saved photo")
                        .font(.system(size: 12))
                        .foregroundStyle(Color.appSecondaryText)
                }
                Spacer()
                Image(systemName: on ? "checkmark.circle.fill" : "circle")
                    .font(.system(size: 22))
                    .foregroundStyle(on ? MconnectButtonStyle.primaryColor : Color.appTertiaryText)
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 8)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityAddTraits(on ? .isSelected : [])
    }

    private func send() async {
        guard case .valid(let all, let poses, let note) = validation,
              !sending, let token = authStore.currentSession?.token else { return }
        sending = true
        defer { sending = false }
        do {
            _ = try await LensEnrollmentAPIService.requestReenroll(token: token, all: all, poses: poses, reason: note)
            UINotificationFeedbackGenerator().notificationOccurred(.success)
            Floater.shared.success("Re-enroll requested. You'll be notified when a manager decides.")
            onSent()
            dismiss()
        } catch is CancellationError {
        } catch let error as LensEnrollError where error.code == "REENROLL_PENDING" || error.code == "REENROLL_OPEN" {
            // Already pending / already enabled: just show the current state.
            Floater.shared.info(error.localizedDescription)
            onSent()
            dismiss()
        } catch {
            errorMessage = error.localizedDescription
        }
    }
}

// MARK: - Managers: request queue

struct LensReenrollRequestsView: View {
    let onChanged: () -> Void

    @Environment(AuthStore.self) private var authStore
    @Environment(\.dismiss) private var dismiss
    @State private var items: [LensRequestQueueItem] = []
    @State private var nextCursor: String?
    @State private var pendingCount: Int?
    @State private var showAll = false
    @State private var isLoading = false
    @State private var isLoadingMore = false
    @State private var hasLoaded = false
    @State private var errorMessage: String?
    @State private var busyId: String?
    @State private var rejectTarget: LensRequestQueueItem?
    /// Saved Lens photos per staff id, loaded lazily once per staff (approver preview).
    @State private var photosByStaff: [String: [LensCapture]] = [:]
    @State private var photosRequested: Set<String> = []
    @State private var zoomPhoto: LensZoomPhoto?

    var body: some View {
        List {
            Section {
                Picker("Show", selection: $showAll) {
                    Text(pendingCount.map { "Pending (\($0))" } ?? "Pending").tag(false)
                    Text("Last 30 days").tag(true)
                }
                .pickerStyle(.segmented)
                .listRowBackground(Color.clear)
                .listRowInsets(EdgeInsets())
            }
            Section {
                if !hasLoaded && isLoading {
                    ForEach(0..<5, id: \.self) { _ in skeletonRow }
                        .listRowBackground(Color.appSurface)
                } else if items.isEmpty {
                    VStack(spacing: 10) {
                        Image(systemName: "tray")
                            .font(.system(size: 32))
                            .foregroundStyle(Color.appTertiaryText)
                        Text(showAll ? "No requests in the last 30 days" : "No pending re-enroll requests")
                            .font(.system(size: 15, weight: .semibold))
                            .foregroundStyle(Color.appSecondaryText)
                    }
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 40)
                    .listRowBackground(Color.clear)
                    .listRowSeparator(.hidden)
                } else {
                    ForEach(items) { item in
                        row(item)
                            .listRowBackground(Color.appSurface)
                            .onAppear {
                                if item.id == items.last?.id { Task { await loadMore() } }
                            }
                    }
                    if isLoadingMore {
                        HStack { Spacer(); ProgressView(); Spacer() }
                            .listRowBackground(Color.clear)
                            .listRowSeparator(.hidden)
                    }
                }
            }
        }
        .listStyle(.insetGrouped)
        .scrollContentBackground(.hidden)
        .background(Color.appScreenBackground)
        .navigationTitle("Re-enroll requests")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: .cancellationAction) {
                Button("Close") { dismiss() }.disabled(busyId != nil)
            }
        }
        .refreshable { await reload() }
        .task(id: showAll) { await reload() }
        .floaterAlert($errorMessage)
        .fullScreenCover(item: $zoomPhoto) { photo in
            LensPhotoZoomView(photo: photo)
        }
        .sheet(item: $rejectTarget) { item in
            LensRejectRequestSheet(item: item) { note in
                await decide(item, approve: false, note: note)
            }
        }
    }

    private func row(_ item: LensRequestQueueItem) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 12) {
                ConversationAvatarView(initials: item.initials, source: item.photoUrl, size: 40)
                VStack(alignment: .leading, spacing: 2) {
                    Text(item.displayName)
                        .font(.system(size: 15, weight: .semibold))
                        .foregroundStyle(Color.appPrimaryText)
                        .lineLimit(1)
                    Text([item.employeeCode, item.department].compactMap { ($0?.isEmpty ?? true) ? nil : $0 }.joined(separator: " · "))
                        .font(.system(size: 12))
                        .foregroundStyle(Color.appSecondaryText)
                        .lineLimit(1)
                }
                Spacer(minLength: 6)
                if !item.isPending {
                    LensChip(text: statusTitle(item.status), tone: statusTone(item.status))
                }
            }
            VStack(alignment: .leading, spacing: 3) {
                Text("Photos: \(item.summary)")
                    .font(.system(size: 13, weight: .medium))
                    .foregroundStyle(Color.appPrimaryText)
                if let reason = item.reason, !reason.isEmpty {
                    Text("Reason: \(reason)")
                        .font(.system(size: 12))
                        .foregroundStyle(Color.appSecondaryText)
                }
                photoStrip(item)
                    .padding(.vertical, 2)
                if let at = item.requestedAt {
                    Text("Requested \(LensTime.relative(at))")
                        .font(.system(size: 11))
                        .foregroundStyle(Color.appTertiaryText)
                }
            }
            if item.isPending, item.requestId != nil {
                HStack(spacing: 10) {
                    Button {
                        Task { await decide(item, approve: true, note: nil) }
                    } label: {
                        MconnectButtonLabel(busyId == item.id ? "Approving…" : "Approve", isLoading: busyId == item.id)
                    }
                    .buttonStyle(.mconnect(.primary, compact: true))
                    Button("Reject") { rejectTarget = item }
                        .buttonStyle(.mconnect(.dangerOutline, compact: true))
                }
                .disabled(busyId != nil)
            }
        }
        .padding(.vertical, 6)
    }

    /// The person's saved Lens photos, guided pose order. Asked-for photos get
    /// a warning-colour border; the others are dimmed on a selected-poses request.
    @ViewBuilder
    private func photoStrip(_ item: LensRequestQueueItem) -> some View {
        if let staffId = item.staffId, !staffId.isEmpty {
            Group {
                if let captures = photosByStaff[staffId] {
                    let strip = LensSelfEnrollRules.requestStrip(
                        capturePoses: captures.map(\.pose), requestAll: item.all ?? false, requestPoses: item.poses ?? []
                    )
                    if strip.isEmpty {
                        Text("No saved photos")
                            .font(.system(size: 12))
                            .foregroundStyle(Color.appTertiaryText)
                    } else {
                        ScrollView(.horizontal, showsIndicators: false) {
                            HStack(spacing: 8) {
                                ForEach(strip, id: \.pose) { entry in
                                    thumbnail(entry, capture: captures[entry.captureIndex], name: item.displayName)
                                }
                            }
                            .padding(.vertical, 2)
                        }
                    }
                } else if photosRequested.contains(staffId) {
                    // Loading (or failed quietly): a light placeholder row.
                    HStack(spacing: 8) {
                        ForEach(0..<3, id: \.self) { _ in
                            RoundedRectangle(cornerRadius: 8, style: .continuous)
                                .fill(Color.adaptiveTint(0xEEF2F8))
                                .frame(width: 52, height: 66)
                        }
                    }
                    .accessibilityHidden(true)
                }
            }
            .task(id: staffId) { await loadPhotos(staffId) }
        }
    }

    private func thumbnail(_ entry: LensRequestStripItem, capture: LensCapture, name: String) -> some View {
        let title = LensSelfEnrollRules.poseTitle(entry.pose)
        let url = capture.url.flatMap(URL.init(string:))
        return Button {
            if let url { zoomPhoto = LensZoomPhoto(url: url, title: "\(name) · \(title)") }
        } label: {
            VStack(spacing: 3) {
                ZStack {
                    RoundedRectangle(cornerRadius: 8, style: .continuous).fill(Color.appFieldBackground)
                    if let url {
                        AsyncImage(url: url) { image in
                            image.resizable().scaledToFill()
                        } placeholder: {
                            ProgressView().controlSize(.mini)
                        }
                    } else {
                        Image(systemName: "person.crop.square").foregroundStyle(Color.appTertiaryText)
                    }
                }
                .frame(width: 52, height: 66)
                .clipShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
                .overlay(
                    RoundedRectangle(cornerRadius: 8, style: .continuous)
                        .stroke(LensTone.warning.foreground, lineWidth: entry.highlighted ? 2.5 : 0)
                )
                Text(title)
                    .font(.system(size: 10, weight: entry.highlighted ? .semibold : .regular))
                    .foregroundStyle(entry.highlighted ? LensTone.warning.foreground : Color.appSecondaryText)
                    .lineLimit(1)
                    .frame(width: 60)
            }
            .opacity(entry.dimmed ? LensSelfEnrollRules.stripDimOpacity : 1)
        }
        .buttonStyle(.plain)
        .disabled(url == nil)
        .accessibilityLabel("\(title) photo" + (entry.highlighted ? ", asked to redo" : ""))
    }

    /// Once per staff id; failures stay quiet (the row just shows no photos).
    private func loadPhotos(_ staffId: String) async {
        guard !photosRequested.contains(staffId), let token = authStore.currentSession?.token else { return }
        photosRequested.insert(staffId)
        do {
            let page = try await LensEnrollmentAPIService.captures(token: token, staffId: staffId)
            photosByStaff[staffId] = page.captures ?? []
        } catch {
            // Silent. Allow another try when the row reappears after a cancel.
            if error is CancellationError || (error as? URLError)?.code == .cancelled {
                photosRequested.remove(staffId)
            }
        }
    }

    private var skeletonRow: some View {
        HStack(spacing: 12) {
            Circle().fill(Color.adaptiveTint(0xE9EEF8)).frame(width: 40, height: 40)
            VStack(alignment: .leading, spacing: 6) {
                RoundedRectangle(cornerRadius: 4).fill(Color.adaptiveTint(0xE9EEF8)).frame(width: 150, height: 14)
                RoundedRectangle(cornerRadius: 4).fill(Color.adaptiveTint(0xEEF2F8)).frame(width: 200, height: 11)
            }
            Spacer()
        }
        .padding(.vertical, 6)
        .accessibilityHidden(true)
    }

    private func statusTitle(_ status: String?) -> String {
        switch LensSelfEnrollRules.normalized(status) {
        case "approved": return "Approved"
        case "rejected": return "Rejected"
        case "cancelled": return "Cancelled"
        default: return status ?? "—"
        }
    }

    private func statusTone(_ status: String?) -> LensTone {
        switch LensSelfEnrollRules.normalized(status) {
        case "approved": return .success
        case "rejected": return .danger
        default: return .warning
        }
    }

    private func reload() async {
        guard let token = authStore.currentSession?.token else { return }
        isLoading = true
        defer { isLoading = false; hasLoaded = true }
        do {
            let page = try await LensEnrollmentAPIService.requests(token: token, status: showAll ? "all" : "pending", cursor: nil)
            items = page.items ?? []
            nextCursor = page.nextCursor
            pendingCount = page.pendingCount
        } catch is CancellationError {
        } catch let error as URLError where error.code == .cancelled {
        } catch {
            errorMessage = error.localizedDescription
        }
    }

    private func loadMore() async {
        guard !isLoadingMore, !isLoading, let cursor = nextCursor,
              let token = authStore.currentSession?.token else { return }
        isLoadingMore = true
        defer { isLoadingMore = false }
        do {
            let page = try await LensEnrollmentAPIService.requests(token: token, status: showAll ? "all" : "pending", cursor: cursor)
            let known = Set(items.map(\.id))
            items.append(contentsOf: (page.items ?? []).filter { !known.contains($0.id) })
            nextCursor = page.nextCursor
        } catch {
            errorMessage = error.localizedDescription
        }
    }

    private func decide(_ item: LensRequestQueueItem, approve: Bool, note: String?) async {
        guard busyId == nil, let requestId = item.requestId, let token = authStore.currentSession?.token else { return }
        busyId = item.id
        defer { busyId = nil }
        do {
            try await LensEnrollmentAPIService.decide(token: token, requestId: requestId, approve: approve, note: note)
            UINotificationFeedbackGenerator().notificationOccurred(.success)
            Floater.shared.success(approve
                ? "Re-enroll enabled for \(item.displayName)."
                : "Request from \(item.displayName) rejected.")
            onChanged()
        } catch is CancellationError {
            return
        } catch {
            Floater.shared.warning(error.localizedDescription)
        }
        await reload()
    }
}

struct LensZoomPhoto: Identifiable {
    let url: URL
    let title: String
    var id: String { url.absoluteString }
}

/// One saved photo, large. Tap anywhere or Close to dismiss.
private struct LensPhotoZoomView: View {
    let photo: LensZoomPhoto
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        ZStack(alignment: .topTrailing) {
            Color.black.ignoresSafeArea()
            AsyncImage(url: photo.url) { image in
                image.resizable().scaledToFit()
            } placeholder: {
                ProgressView().tint(.white)
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .padding(.vertical, 56)
            VStack {
                HStack {
                    Text(photo.title)
                        .font(.system(size: 15, weight: .semibold))
                        .foregroundStyle(.white)
                        .lineLimit(1)
                    Spacer()
                    Button { dismiss() } label: {
                        Image(systemName: "xmark")
                            .font(.system(size: 16, weight: .semibold))
                            .foregroundStyle(.white)
                            .frame(width: 40, height: 40)
                            .background(.ultraThinMaterial.opacity(0.6), in: Circle())
                    }
                    .accessibilityLabel("Close")
                }
                .padding(.horizontal, 16)
                .padding(.top, 8)
                Spacer()
            }
        }
        .contentShape(Rectangle())
        .onTapGesture { dismiss() }
    }
}

/// Reject with an optional note for the staff member.
private struct LensRejectRequestSheet: View {
    let item: LensRequestQueueItem
    let onReject: (String?) async -> Void

    @Environment(\.dismiss) private var dismiss
    @State private var note = ""
    @State private var sending = false

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text("Reject \(item.displayName)'s request?")
                .font(.system(size: 17, weight: .bold))
                .foregroundStyle(Color.appPrimaryText)
            Text("Photos: \(item.summary). They'll see your note.")
                .font(.system(size: 13))
                .foregroundStyle(Color.appSecondaryText)
            TextField("Note (optional)", text: $note, axis: .vertical)
                .lineLimit(2...4)
                .padding(12)
                .background(Color.appFieldBackground, in: RoundedRectangle(cornerRadius: 12, style: .continuous))
            VStack(spacing: 8) {
                Button {
                    Task {
                        sending = true
                        let trimmed = note.trimmingCharacters(in: .whitespacesAndNewlines)
                        await onReject(trimmed.isEmpty ? nil : String(trimmed.prefix(LensSelfEnrollRules.maxReasonLength)))
                        sending = false
                        dismiss()
                    }
                } label: {
                    MconnectButtonLabel(sending ? "Rejecting…" : "Reject", isLoading: sending)
                }
                .buttonStyle(.mconnect(.danger))
                .disabled(sending)
                Button("Cancel") { dismiss() }
                    .buttonStyle(.mconnect(.secondary))
                    .disabled(sending)
            }
        }
        .padding(.horizontal, 20)
        .padding(.top, 22)
        .padding(.bottom, 16)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
        .background(Color.appSurface.ignoresSafeArea())
        .presentationDetents([.height(380)])
        .presentationDragIndicator(.visible)
        .presentationCornerRadius(22)
        .interactiveDismissDisabled(sending)
    }
}
