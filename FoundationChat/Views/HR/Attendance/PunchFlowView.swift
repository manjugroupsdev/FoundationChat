import CoreLocation
import MapKit
import SwiftUI
import UIKit

struct PunchFlowView: View {
    @Environment(AuthStore.self) private var authStore
    @Environment(\.dismiss) private var dismiss

    let mode: PunchMode
    let initialLocation: CLLocation?
    var onComplete: (() -> Void)?

    init(mode: PunchMode, initialLocation: CLLocation? = nil, onComplete: (() -> Void)? = nil) {
        self.mode = mode
        self.initialLocation = initialLocation
        self.onComplete = onComplete
    }

    enum PunchMode {
        case punchIn
        case punchOut
    }

    @State private var capturedImage: UIImage?
    @State private var captureTimestamp: Date?
    @State private var showCamera = false
    @State private var showConfirmation = false
    @State private var location: CLLocation?
    @State private var address: String?
    /// Short "Area, City" name for the selfie confirm screen (display only;
    /// the punch still sends `address` and the raw coordinates).
    @State private var placeName: String?
    @State private var mapPosition: MapCameraPosition = .automatic
    @State private var isSubmitting = false
    @State private var isStatusLoading = false
    @State private var errorMessage: String?
    @State private var statusText: String?
    @State private var currentAttendance: ConvexTodayAttendance?
    @State private var locationManager = PunchLocationManager()
    @State private var geocodedLocation: CLLocation?
    @State private var geocodeTask: Task<Void, Never>?
    @State private var geocodeGeneration = UUID()
    @State private var isResolvingAddress = false
    @State private var showSuccessSheet = false
    @State private var completedAt: Date?
    @State private var didQueueOffline = false
    /// The punch was already recorded elsewhere while this screen was open.
    @State private var alreadyRecorded: AttendanceAlreadyRecorded?
    /// Selfie upload started as soon as the selfie is taken, so Confirm only
    /// has to send the punch (it used to start only after Confirm).
    @State private var selfieUpload: Task<String, Error>?

    /// Thrown by the pre-check when today's attendance already has this punch.
    private struct PunchAlreadyRecorded: Error {
        let state: AttendanceAlreadyRecorded
    }

    private var title: String {
        mode == .punchIn ? "Clock In" : "Clock Out"
    }

    private var canCaptureSelfie: Bool {
        location != nil && !isSubmitting
    }

    private var todayAttendanceCacheKey: String? {
        guard let user = authStore.currentSession?.user else { return nil }
        let staff = user.staffId?.nonBlank ?? user._id
        return "hr.attendance.today.\(staff)"
    }

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(spacing: 20) {
                    currentStatusSection
                    mapSection
                    locationInfoSection
                    selfiePromptSection

                    if let errorMessage {
                        Text(errorMessage)
                            .font(.subheadline)
                            .foregroundStyle(.red)
                            .padding(.horizontal)
                    }
                }
                .padding()
            }
            .navigationTitle(title)
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Cancel") { dismiss() }
                        .disabled(isSubmitting)
                }
            }
            .navigationDestination(isPresented: $showConfirmation) {
                if let capturedImage, let location, let captureTimestamp {
                    SelfieClockInDetailView(
                        mode: mode,
                        selfie: capturedImage,
                        location: location,
                        address: address,
                        placeName: placeName,
                        timestamp: captureTimestamp,
                        isSubmitting: isSubmitting,
                        statusText: statusText,
                        errorMessage: errorMessage,
                        onRetake: {
                            self.capturedImage = nil
                            self.captureTimestamp = nil
                            self.errorMessage = nil
                            self.showConfirmation = false
                            self.showCamera = true
                        },
                        onConfirm: { submit() },
                        onCancel: { dismiss() }
                    )
                }
            }
            .fullScreenCover(isPresented: $showCamera) {
                PunchCameraView(capturedImage: $capturedImage)
            }
            .sheet(isPresented: $showSuccessSheet, onDismiss: finishAfterSuccess) {
                PunchSuccessSheet(
                    mode: mode,
                    completedAt: completedAt ?? Date(),
                    address: address,
                    offline: didQueueOffline,
                    onDone: finishAfterSuccess
                )
                .appLibraryNativeSheet([.height(310)])
                .interactiveDismissDisabled(isSubmitting)
            }
            .task {
                // Location first and in parallel: it used to start only after
                // the attendance status call returned, so the map and the
                // Confirm step waited on two round trips back to back.
                locationManager.requestLocation(seed: initialLocation)
                await loadCurrentAttendanceStatus()
            }
            .onDisappear {
                locationManager.stop()
                geocodeGeneration = UUID()
                geocodeTask?.cancel()
                geocodeTask = nil
                isResolvingAddress = false
                if address == nil { geocodedLocation = nil }
            }
            .onChange(of: locationManager.currentLocation) { _, newLoc in
                guard let newLoc else {
                    geocodeGeneration = UUID()
                    geocodeTask?.cancel()
                    geocodeTask = nil
                    geocodedLocation = nil
                    isResolvingAddress = false
                    location = nil
                    address = nil
                    placeName = nil
                    return
                }
                location = newLoc
                mapPosition = .camera(MapCamera(
                    centerCoordinate: newLoc.coordinate,
                    distance: 500
                ))
                // One address lookup per place, not one per refined fix.
                if let geocoded = geocodedLocation,
                   newLoc.distance(from: geocoded) < 75 { return }
                geocodedLocation = newLoc
                geocodeTask?.cancel()
                address = nil
                placeName = nil
                let generation = UUID()
                geocodeGeneration = generation
                let token = authStore.currentSession?.token
                let owner = authStore.captureReadOwner()
                isResolvingAddress = true
                geocodeTask = Task {
                    let geocoder = CLGeocoder()
                    let placemarks = try? await withTaskCancellationHandler {
                        try await geocoder.reverseGeocodeLocation(newLoc)
                    } onCancel: {
                        geocoder.cancelGeocode()
                    }
                    guard !Task.isCancelled, generation == geocodeGeneration, authStore.readOwnerIsCurrent(owner),
                          authStore.currentSession?.token == token else { return }
                    isResolvingAddress = false
                    geocodeTask = nil
                    if let placemarks,
                       let place = placemarks.first {
                        let parts = [place.name, place.locality, place.administrativeArea].compactMap { $0 }
                        address = parts.joined(separator: ", ")
                        placeName = PunchPlaceLabel.shortName(
                            subLocality: place.subLocality,
                            locality: place.locality,
                            subAdminArea: place.subAdministrativeArea
                        )
                    }
                }
            }
            .onChange(of: capturedImage) { _, newImage in
                selfieUpload?.cancel()
                selfieUpload = nil
                guard let newImage else { return }
                captureTimestamp = Date()
                errorMessage = nil
                showConfirmation = true
                startSelfieUpload(newImage)
            }
        }
        .appFormActivity()
        // Clocked in (or out) elsewhere while this screen was open: nothing to
        // retry. Say so and close; the caller reloads and shows the real state.
        .alert(
            alreadyRecorded?.title ?? "",
            isPresented: Binding(
                get: { alreadyRecorded != nil },
                set: { if !$0 { finishAfterAlreadyRecorded() } }
            )
        ) {
            Button("OK") { finishAfterAlreadyRecorded() }
        } message: {
            Text(alreadyRecorded?.message ?? "")
        }
    }

    // MARK: - Current status

    private var currentStatusSection: some View {
        HStack(spacing: 12) {
            Image(systemName: currentStatusIcon)
                .font(.system(size: 18, weight: .semibold))
                .foregroundStyle(currentStatusColor)
                .frame(width: 42, height: 42)
                .background(currentStatusColor.opacity(0.12), in: Circle())

            VStack(alignment: .leading, spacing: 4) {
                Text("Current Attendance")
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(.primary)

                Text(isStatusLoading && currentAttendance == nil ? "Checking status..." : currentStatusText)
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .lineLimit(2)
            }

            Spacer(minLength: 8)

            // Spinner only when there is nothing to show yet; a cached status
            // stays on screen while it refreshes.
            if isStatusLoading && currentAttendance == nil {
                ProgressView()
            } else {
                Text(currentStatusBadge)
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(currentStatusColor)
                    .padding(.horizontal, 10)
                    .frame(height: 26)
                    .background(currentStatusColor.opacity(0.12), in: Capsule())
            }
        }
        .padding()
        .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 12))
    }

    // MARK: - Map

    private var mapSection: some View {
        Map(position: $mapPosition) {
            if let location {
                Annotation("You", coordinate: location.coordinate) {
                    ZStack {
                        Circle()
                            .fill(.blue)
                            .frame(width: 20, height: 20)
                        Circle()
                            .stroke(.white, lineWidth: 3)
                            .frame(width: 20, height: 20)
                        Circle()
                            .fill(.blue.opacity(0.2))
                            .frame(width: 50, height: 50)
                    }
                }
            }
        }
        .frame(height: 220)
        .clipShape(RoundedRectangle(cornerRadius: 16))
        .overlay {
            if location == nil {
                RoundedRectangle(cornerRadius: 16)
                    .fill(.ultraThinMaterial)
                    .overlay {
                        VStack(spacing: 8) {
                            if locationManager.errorMessage == nil {
                                ProgressView()
                            } else {
                                Image(systemName: "location.slash")
                                    .foregroundStyle(.secondary)
                            }
                            Text(locationPlaceholderText)
                                .font(.subheadline)
                                .foregroundStyle(.secondary)
                        }
                    }
            }
        }
    }

    // MARK: - Location Info

    private var locationInfoSection: some View {
        VStack(alignment: .leading, spacing: 8) {
            Label {
                if let address {
                    Text(address)
                        .font(.subheadline)
                } else if location != nil {
                    Text(isResolvingAddress ? "Resolving address..." : "Location ready")
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                } else {
                    Text(locationPlaceholderText)
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                }
            } icon: {
                Image(systemName: "location.fill")
                    .foregroundStyle(.blue)
            }

            if let location {
                HStack(spacing: 16) {
                    Label(String(format: "%.4f", location.coordinate.latitude), systemImage: "arrow.up.right")
                    Label(String(format: "%.4f", location.coordinate.longitude), systemImage: "arrow.down.left")
                    Label(String(format: "%.0fm", location.horizontalAccuracy), systemImage: "scope")
                }
                .font(.caption)
                .foregroundStyle(.secondary)
            } else if locationManager.errorMessage != nil {
                Button("Try Again") { locationManager.requestLocation() }
                    .buttonStyle(.mconnect(.secondary, size: .compact))
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding()
        .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 12))
    }

    // MARK: - Selfie prompt

    private var selfiePromptSection: some View {
        Button {
            showCamera = true
        } label: {
            VStack(spacing: 10) {
                Image(systemName: "camera.fill")
                    .font(.largeTitle)
                    .foregroundStyle(mode == .punchIn ? .green : .orange)
                Text("Take Selfie")
                    .font(.headline)
                Text(location == nil ? "Waiting for GPS..." : "Front camera required for attendance")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
            .frame(maxWidth: .infinity)
            .frame(height: 170)
            .background(
                (mode == .punchIn ? Color.green : Color.orange).opacity(canCaptureSelfie ? 0.08 : 0.04),
                in: RoundedRectangle(cornerRadius: 12)
            )
        }
        .buttonStyle(.plain)
        .disabled(!canCaptureSelfie)
    }

    // MARK: - Submit

    private func submit() {
        guard let token = authStore.currentSession?.token,
              let loc = location,
              let image = capturedImage else { return }

        isSubmitting = true
        errorMessage = nil

        // Capture the REAL tap time up front. Everything below (photo upload, the
        // punch call) can be slowed by a weak network; recording this device time
        // means the punch lands at the moment the staff acted, not when the server
        // finally receives it. We reuse the on-device selfie-capture time (also
        // network-independent) and fall back to now. Mirrors Android
        // HomeViewModel.punch()'s `punchIso = isoNow()`.
        let tapTime = captureTimestamp ?? Date()
        let clientPunchTime = PunchTimestamp.iso(from: tapTime)
        let deviceId = GeoTrackBootstrapCoordinator.shared.deviceId

        Task {
            let timing = AttendanceTiming(mode == .punchIn ? .punchIn : .punchOut, emit: IssueReporter.shared.attendanceTiming)
            var timingOutcome = AttendanceTimingRecord.Outcome.failed
            defer {
                timing.finish(timingOutcome)
                isSubmitting = false
                statusText = nil
            }
            // Encode the selfie once — reused for the online upload AND, on a network
            // failure, for the offline queue so the proof photo isn't lost either.
            timing.begin(.photoPreparation)
            let jpegData = image.attendanceUploadJPEGData(maxEdge: 1280, quality: 0.68)
            do {
                timing.begin(.attendanceCheck)
                statusText = "Checking attendance..."
                // Both reads at once (they used to run one after the other).
                let today = Self.dateKeyFormatter.string(from: Date())
                // Not `async let … = try?`: that pairing has crashed on devices when the
                // screen's task is cancelled mid-load (Swift async-let allocator trap).
                let sessionsRead = Task { try? await HRConvexAPIService.getDaySessions(token: token, date: today) }
                defer { sessionsRead.cancel() }
                let latestAttendance = try await HRConvexAPIService.getTodayAttendance(token: token)
                let daySessions = await sessionsRead.value
                let firstPunchIn = daySessions?.firstPunchIn ?? latestAttendance?.firstPunchIn ?? latestAttendance?.punchInTime
                let hasPunchedInToday = firstPunchIn?.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty == false
                let clockedOutOnMobile = AttendanceTrackingGate.isClockedOutOnMobile(
                    daySessions: daySessions?.sessions,
                    attendanceSessions: latestAttendance?.sessions
                )
                let sessionOpen = latestAttendance?.isOpen == true
                    || daySessions?.hasOpenSession == true
                switch mode {
                case .punchIn where hasPunchedInToday && sessionOpen:
                    throw PunchAlreadyRecorded(state: .clockedIn)
                case .punchIn where hasPunchedInToday:
                    // Clocked in and out already: one Clock In per day.
                    throw HRConvexAPIError.server("Today's attendance is already complete.")
                case .punchOut where !hasPunchedInToday || clockedOutOnMobile:
                    throw PunchAlreadyRecorded(state: .clockedOut)
                default:
                    break
                }

                timing.begin(.uploadWait)
                statusText = "Uploading photo..."
                guard let jpegData else {
                    throw HRConvexAPIError.server("Failed to encode selfie")
                }
                let photoStorageId: String
                if let prepared = selfieUpload {
                    // Usually finished while the confirm screen was open. A failure
                    // is handled like a direct upload failure (offline queues at
                    // once) and dropped, so a retry uploads fresh.
                    do {
                        photoStorageId = try await prepared.value
                    } catch {
                        selfieUpload = nil
                        throw error
                    }
                } else {
                    photoStorageId = try await HRConvexAPIService.uploadPhoto(
                        token: token,
                        imageData: jpegData,
                        fileName: "attendance-photo.jpg",
                        purpose: .attendancePhoto
                    )
                }

                timing.begin(.punchAPI)
                statusText = mode == .punchIn ? "Clocking in..." : "Clocking out..."

                let attendanceId: String?
                switch mode {
                case .punchIn:
                    attendanceId = try await HRConvexAPIService.punchIn(
                        token: token,
                        latitude: loc.coordinate.latitude,
                        longitude: loc.coordinate.longitude,
                        address: address,
                        source: "mobile",
                        photo: photoStorageId,
                        deviceId: deviceId,
                        clientPunchTime: clientPunchTime
                    )
                case .punchOut:
                    attendanceId = nil
                    try await HRConvexAPIService.punchOut(
                        token: token,
                        latitude: loc.coordinate.latitude,
                        longitude: loc.coordinate.longitude,
                        address: address,
                        photo: photoStorageId,
                        deviceId: deviceId,
                        clientPunchTime: clientPunchTime
                    )
                }

                timing.begin(.confirmation)
                LocalPunchState.record(isPunchIn: mode == .punchIn, token: token)
                didQueueOffline = false
                onComplete?()
                completedAt = tapTime
                showSuccessSheet = true
                timingOutcome = .success
                // The punch is confirmed: show it now. Starting/stopping tracking
                // and refreshing the status used to hold the success screen; they
                // run straight after and finish even if the screen is closed.
                let punchedIn = mode == .punchIn
                let occurredAt = Int64(tapTime.timeIntervalSince1970 * 1_000)
                Task {
                    let backgroundTiming = AttendanceTiming(.refresh, emit: IssueReporter.shared.attendanceTiming)
                    backgroundTiming.begin(.tracking)
                    defer { backgroundTiming.finish(.success) }
                    await GeoTrackBootstrapCoordinator.shared.sync(
                        reason: punchedIn ? "attendance-punch-in" : "attendance-punch-out",
                        force: true,
                        allowConsentPresentation: false,
                        contextId: attendanceId,
                        occurredAt: occurredAt,
                        lat: loc.coordinate.latitude,
                        lng: loc.coordinate.longitude,
                        attendanceOpen: punchedIn
                    )
                    backgroundTiming.begin(.refresh)
                    await loadCurrentAttendanceStatus()
                }
            } catch let already as PunchAlreadyRecorded {
                timingOutcome = .alreadyRecorded
                await showAlreadyRecorded(already.state)
            } catch let error where AttendanceAlreadyRecorded.from(error) != nil {
                timingOutcome = .alreadyRecorded
                // The server already has this punch (it answers HTTP 500
                // "Uncaught Error: Already punched in..."). Never queue it.
                await showAlreadyRecorded(AttendanceAlreadyRecorded.from(error) ?? .clockedIn)
            } catch let error as HRConvexAPIError where !error.isRetriableAttendanceFailure {
                // The server reached a permanent decision (validation or auth
                // failure). Surface it; it must not be queued.
                errorMessage = AttendanceFailureText.userFacing(error.localizedDescription)
            } catch {
                // Network / connectivity failure — DON'T lose the punch. Queue it with
                // the real tap time (and selfie) so it syncs when connectivity returns
                // and records the time the staff actually punched. Mirrors Android
                // HomeViewModel.enqueueOfflinePunch().
                let queued = await PendingPunchStore.shared.insert(
                    isPunchIn: mode == .punchIn,
                    clientPunchTime: clientPunchTime,
                    latitude: loc.coordinate.latitude,
                    longitude: loc.coordinate.longitude,
                    address: address,
                    photoData: jpegData,
                    deviceId: deviceId
                )
                if queued {
                    timingOutcome = .offline
                    LocalPunchState.record(isPunchIn: mode == .punchIn, token: token)
                    if mode == .punchOut {
                        // A clock-out saved on the phone ends tracking now, not
                        // when it syncs (possibly the next day): tracking would
                        // otherwise run on to the midnight cut-off.
                        await GeoTrackBootstrapCoordinator.shared.sync(
                            reason: "attendance-punch-out-saved",
                            force: true,
                            allowConsentPresentation: false,
                            occurredAt: Int64(tapTime.timeIntervalSince1970 * 1_000),
                            lat: loc.coordinate.latitude,
                            lng: loc.coordinate.longitude,
                            attendanceOpen: false
                        )
                    }
                    didQueueOffline = true
                    onComplete?()
                    completedAt = tapTime
                    showSuccessSheet = true
                } else {
                    errorMessage = AttendanceFailureText.userFacing(error.localizedDescription)
                }
            }
        }
    }

    /// Already clocked in/out elsewhere: refresh, let tracking follow the
    /// server's session, and tell the staff instead of showing an error.
    @MainActor
    private func showAlreadyRecorded(_ state: AttendanceAlreadyRecorded) async {
        errorMessage = nil
        statusText = nil
        await loadCurrentAttendanceStatus()
        await GeoTrackBootstrapCoordinator.shared.sync(
            reason: "attendance-already-recorded",
            force: true,
            allowConsentPresentation: false
        )
        alreadyRecorded = state
    }

    private func finishAfterAlreadyRecorded() {
        guard alreadyRecorded != nil else { return }
        alreadyRecorded = nil
        onComplete?()
        dismiss()
    }

    /// Uploads the selfie in the background while the confirm screen is open.
    private func startSelfieUpload(_ image: UIImage) {
        guard let token = authStore.currentSession?.token else { return }
        selfieUpload = Task {
            let timing = AttendanceTiming(.selfie, emit: IssueReporter.shared.attendanceTiming)
            var outcome = AttendanceTimingRecord.Outcome.failed
            defer { timing.finish(outcome) }
            timing.begin(.photoPreparation)
            guard let data = image.attendanceUploadJPEGData(maxEdge: 1280, quality: 0.68) else {
                throw HRConvexAPIError.server("Failed to encode selfie")
            }
            timing.begin(.photoUpload)
            let storageId = try await HRConvexAPIService.uploadPhoto(
                token: token,
                imageData: data,
                fileName: "attendance-photo.jpg",
                purpose: .attendancePhoto
            )
            outcome = .success
            return storageId
        }
    }

    private func finishAfterSuccess() {
        showSuccessSheet = false
        dismiss()
    }

    @MainActor
    private func loadCurrentAttendanceStatus() async {
        guard let token = authStore.currentSession?.token else {
            currentAttendance = nil
            return
        }
        if currentAttendance == nil,
           let cacheKey = todayAttendanceCacheKey,
           let cached = LocalCache.get(cacheKey, as: ConvexTodayAttendance.self) {
            currentAttendance = cached
        }
        isStatusLoading = true
        defer { isStatusLoading = false }
        guard let attendance = try? await HRConvexAPIService.getTodayAttendance(token: token) else { return }
        currentAttendance = attendance
        if let cacheKey = todayAttendanceCacheKey {
            LocalCache.put(cacheKey, attendance)
        }
    }

    private var currentStatusText: String {
        if currentAttendance?.isOpen == true {
            if let time = formatAttendanceTime(currentAttendance?.firstPunchIn ?? currentAttendance?.punchInTime) {
                return "Clocked in at \(time)"
            }
            return "Active attendance session"
        }
        if currentAttendance?.hasPunchedIn == true {
            if let time = formatAttendanceTime(currentAttendance?.lastPunchOut ?? currentAttendance?.punchOutTime) {
                return "Clocked out at \(time)"
            }
            return "Attendance completed for today"
        }
        return "Not clocked in yet"
    }

    private var currentStatusBadge: String {
        if currentAttendance?.isOpen == true { return "Active" }
        if currentAttendance?.hasPunchedIn == true { return "Done" }
        return "Pending"
    }

    private var currentStatusIcon: String {
        if currentAttendance?.isOpen == true { return "clock.badge.checkmark.fill" }
        if currentAttendance?.hasPunchedIn == true { return "checkmark.seal.fill" }
        return "clock.fill"
    }

    private var currentStatusColor: Color {
        if currentAttendance?.isOpen == true { return .green }
        if currentAttendance?.hasPunchedIn == true { return .blue }
        return .orange
    }

    private var locationPlaceholderText: String {
        if let message = locationManager.errorMessage { return message }
        switch locationManager.authorizationStatus {
        case .denied, .restricted:
            return "Location permission required"
        case .notDetermined:
            return "Checking location permission..."
        default:
            return "Getting location..."
        }
    }

    private func formatAttendanceTime(_ raw: String?) -> String? {
        guard let date = CachedDateFormatters.parseISO(raw) else { return nil }
        return CachedDateFormatters.formatter("h:mm a").string(from: date)
    }

    private static let dateKeyFormatter: DateFormatter = {
        let formatter = DateFormatter()
        formatter.dateFormat = "yyyy-MM-dd"
        formatter.locale = Locale(identifier: "en_US_POSIX")
        return formatter
    }()
}

private struct PunchSuccessSheet: View {
    let mode: PunchFlowView.PunchMode
    let completedAt: Date
    let address: String?
    var offline: Bool = false
    let onDone: () -> Void

    private static let timeFormatter: DateFormatter = {
        let formatter = CachedDateFormatters.formatter("h:mm a")
        return formatter
    }()

    private var title: String {
        if offline {
            return mode == .punchIn ? "Clock In Saved" : "Clock Out Saved"
        }
        return mode == .punchIn ? "Clock In Success" : "Clock Out Success"
    }

    private var message: String {
        if offline {
            return mode == .punchIn
                ? "Saved offline at this time — it will sync automatically when you're back online."
                : "Saved offline at this time — it will sync automatically when you're back online."
        }
        return mode == .punchIn
            ? "Your attendance is active and tracking is starting."
            : "Your attendance session is closed and tracking is stopping."
    }

    private var accent: Color {
        mode == .punchIn ? .green : .orange
    }

    var body: some View {
        VStack(spacing: 14) {
            ZStack {
                Circle()
                    .fill(accent.opacity(0.12))
                    .frame(width: 72, height: 72)
                Image(systemName: "checkmark.circle.fill")
                    .font(.system(size: 38, weight: .semibold))
                    .foregroundStyle(accent)
            }
            .padding(.top, 18)

            Text(title)
                .font(.system(size: 19, weight: .bold))
                .foregroundStyle(Color.appPrimaryText)

            Text(message)
                .font(.system(size: 12))
                .foregroundStyle(Color.appSecondaryText)
                .multilineTextAlignment(.center)
                .frame(maxWidth: 280)

            VStack(spacing: 8) {
                Label(Self.timeFormatter.string(from: completedAt), systemImage: "clock.fill")
                if let address, !address.isEmpty {
                    Label(address, systemImage: "location.fill")
                        .lineLimit(2)
                        .multilineTextAlignment(.center)
                }
            }
            .font(.system(size: 12, weight: .medium))
            .foregroundStyle(Color.appPrimaryText)
            .padding(.horizontal, 18)

            Button(action: onDone) {
                Text("Done")
                    .font(.system(size: 14, weight: .semibold))
                    .frame(maxWidth: .infinity)
            }
            .buttonStyle(.borderedProminent)
            .controlSize(.large)
            .tint(accent)
            .padding(.horizontal, 18)
            .padding(.top, 4)

            Spacer(minLength: 0)
        }
        .padding(.bottom, 14)
        .background(Color.appSurface)
    }
}

private extension UIImage {
    func attendanceUploadJPEGData(maxEdge: CGFloat, quality: CGFloat) -> Data? {
        let largestEdge = max(size.width, size.height)
        guard largestEdge > 0 else {
            return jpegData(compressionQuality: quality)
        }

        let scaleFactor = min(1, maxEdge / largestEdge)
        guard scaleFactor < 1 else {
            return jpegData(compressionQuality: quality)
        }

        let targetSize = CGSize(width: size.width * scaleFactor, height: size.height * scaleFactor)
        let format = UIGraphicsImageRendererFormat()
        format.scale = 1
        format.opaque = true
        let renderer = UIGraphicsImageRenderer(size: targetSize, format: format)
        let resized = renderer.image { _ in
            UIColor.white.setFill()
            UIBezierPath(rect: CGRect(origin: .zero, size: targetSize)).fill()
            draw(in: CGRect(origin: .zero, size: targetSize))
        }
        return resized.jpegData(compressionQuality: quality)
    }
}

// MARK: - Location Manager

@MainActor
@Observable
final class PunchLocationManager: NSObject, CLLocationManagerDelegate {
    var currentLocation: CLLocation?
    var authorizationStatus: CLAuthorizationStatus = .notDetermined
    var errorMessage: String?

    private let manager = CLLocationManager()
    private var stopTask: Task<Void, Never>?
    private var isRequesting = false
    private var isStreaming = false
    /// How long the screen waited for a location. Timing only; never read by the UI.
    @ObservationIgnored private var locationTiming: AttendanceTiming?

    override init() {
        super.init()
        manager.delegate = self
        manager.desiredAccuracy = kCLLocationAccuracyNearestTenMeters
    }

    /// Shows the phone's recent fix at once, then streams better ones and
    /// stops when one is good (or after 8 s, with an explicit retry). `requestLocation()` at "best"
    /// accuracy waited for a single top-quality fix, often 10 s or more.
    func requestLocation(seed: CLLocation? = nil) {
        if locationTiming == nil { locationTiming = AttendanceTiming(.location, emit: IssueReporter.shared.attendanceTiming) }
        errorMessage = nil
        isRequesting = true
        if let current = currentLocation,
           !PunchLocationFix.isUsable(latitude: current.coordinate.latitude,
               longitude: current.coordinate.longitude, accuracy: current.horizontalAccuracy,
               timestamp: current.timestamp) {
            currentLocation = nil
        }
        let status = manager.authorizationStatus
        authorizationStatus = status
        if status == .notDetermined {
            locationTiming?.begin(.permission)
            manager.requestWhenInUseAuthorization()
        } else if status == .authorizedWhenInUse || status == .authorizedAlways {
            locationTiming?.begin(.gps)
            // The HR home-fence check may already have obtained this exact
            // foreground fix. Reuse it rather than gating the camera twice.
            if currentLocation == nil, let seed,
               PunchLocationFix.isUsable(latitude: seed.coordinate.latitude,
                   longitude: seed.coordinate.longitude, accuracy: seed.horizontalAccuracy,
                   timestamp: seed.timestamp) {
                currentLocation = seed
            }
            if currentLocation == nil, let recent = manager.location,
               PunchLocationFix.isUsable(latitude: recent.coordinate.latitude,
                   longitude: recent.coordinate.longitude, accuracy: recent.horizontalAccuracy,
                   timestamp: recent.timestamp),
               recent.horizontalAccuracy <= 100 {
                currentLocation = recent
            }
            // A usable location is already showing: the wait is over.
            if currentLocation != nil { finishLocationTiming(.success) }
            if let current = currentLocation, current.horizontalAccuracy <= 25 {
                stop()
                return
            }
            startStreaming()
        } else {
            errorMessage = "Location permission required"
            finishLocationTiming(.denied)
            stop()
        }
    }

    func stop() {
        finishLocationTiming(.cancelled)
        isRequesting = false
        isStreaming = false
        stopTask?.cancel()
        stopTask = nil
        manager.stopUpdatingLocation()
    }

    /// Reports the location wait once; later calls do nothing until the next request.
    private func finishLocationTiming(_ outcome: AttendanceTimingRecord.Outcome) {
        locationTiming?.finish(outcome)
        locationTiming = nil
    }

    private func startStreaming() {
        guard isRequesting, !isStreaming else { return }
        isStreaming = true
        manager.startUpdatingLocation()
        stopTask?.cancel()
        stopTask = Task { [weak self] in
            try? await Task.sleep(for: .seconds(8))
            guard !Task.isCancelled else { return }
            guard let self else { return }
            if currentLocation == nil { errorMessage = "Couldn't get your location. Tap Try Again." }
            finishLocationTiming(.failed)
            stop()
        }
    }

    nonisolated func locationManager(_ manager: CLLocationManager, didUpdateLocations locations: [CLLocation]) {
        guard let loc = locations.last else { return }
        Task { @MainActor in
            guard isRequesting,
                  PunchLocationFix.isUsable(latitude: loc.coordinate.latitude,
                      longitude: loc.coordinate.longitude, accuracy: loc.horizontalAccuracy,
                      timestamp: loc.timestamp) else { return }
            // Keep the better fix; a worse later one must not replace it.
            if let current = currentLocation, current.horizontalAccuracy >= 0,
               loc.horizontalAccuracy > current.horizontalAccuracy,
               loc.timestamp.timeIntervalSince(current.timestamp) < 30 {
                return
            }
            currentLocation = loc
            finishLocationTiming(.success)
            if loc.horizontalAccuracy >= 0, loc.horizontalAccuracy <= 25 { stop() }
        }
    }

    nonisolated func locationManager(_ manager: CLLocationManager, didFailWithError error: Error) {
        Task { @MainActor in
            guard isRequesting else { return }
            // Temporary locationUnknown can still recover within this attempt.
            guard (error as? CLError)?.code != .locationUnknown else { return }
            if currentLocation == nil { errorMessage = "Location unavailable. Check location access and try again." }
            finishLocationTiming(.failed)
            stop()
        }
    }

    nonisolated func locationManagerDidChangeAuthorization(_ manager: CLLocationManager) {
        let status = manager.authorizationStatus
        Task { @MainActor in
            authorizationStatus = status
            if status == .authorizedWhenInUse || status == .authorizedAlways {
                locationTiming?.begin(.gps)
                startStreaming()
            } else if status == .denied || status == .restricted {
                errorMessage = "Location permission required"
                finishLocationTiming(.denied)
                stop()
            }
        }
    }
}
