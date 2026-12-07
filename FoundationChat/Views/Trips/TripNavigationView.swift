import CoreLocation
import MapKit
import SwiftUI
import UIKit
import UniformTypeIdentifiers

/// In-app navigation page for an active site visit.
///
/// Two entry modes (mirrors Android `TripNavigationFragment`):
/// - Existing scheduled visit: pass `visitId`.
/// - Ad-hoc trip from a place: pass `placeId` (creates the visit then starts it).
///
/// Once started: map renders origin + destination + a straight-line polyline.
/// "Mark Arrived" → request arrival OTP → camera → photo upload → OTP sheet
/// → verify → completeVisit → dismiss.
struct TripNavigationView: View {
    @Environment(AuthStore.self) private var authStore
    @Environment(\.dismiss) private var dismiss
    @Environment(\.openURL) private var openURL

    let visitIdArg: String?
    let placeIdArg: String?
    let placeName: String
    let placeAddress: String?
    let mapsLink: String?
    let destination: CLLocationCoordinate2D?
    let initialStatus: String?
    let tripType: String?
    let travelMode: String?
    let vehiclePreference: String?
    let clientPlaceVisitId: String?
    let cpClientMet: Bool?
    let cpOutcome: String?
    let cpVisitCategory: String?
    let cpType: String?
    let clientMobile: String?
    let jointSummary: JointCpSummary?
    let lmoName: String?
    /// Who the visit is ASSIGNED to. A manager opening someone else's trip
    /// had no way to tell whose it was — the card showed the client and the
    /// LMO but never the field staff. Optional so existing call sites that
    /// don't have it keep compiling; the row simply hides.
    let fieldStaffName: String?
    let deadline: String?
    let fleetOnSiteAt: Int64?
    let usesAgencyFleetDriverAPI: Bool
    let requiresOpenAttendance: Bool
    let onTripChanged: (() -> Void)?
    /// Staff ON this CP (assigned / both Joint CP participants) when the
    /// caller knows them, so the map can tell at once whether the viewer is
    /// one of them. The CP detail confirms it later.
    let involvedStaffIdsArg: [String]?

    // CP map overlay: the CP staff's latest fix, travelled path and distance
    // (both on a Joint CP). Read-only display state — mirrors Android.
    // `cpInvolvedStaffIds == nil` means "not known yet": the map keeps its
    // original viewer-centred behaviour until it is.
    @State private var cpInvolvedStaffIds: Set<String>?
    @State private var cpInvolvedStaff: [CpInvolvedStaff] = []
    @State private var cpStaffTracks: [CpStaffTrack] = []
    @State private var cpStaffTracksLoaded = false
    @State private var cpStaffTracksLoading = false
    @State private var cpStaffTracksHidden = false
    /// The trip's real start (CP detail), for the Trip Progress caption.
    @State private var cpTripStartedAt: Double?

    @State private var resolvedVisitId: String?
    @State private var visitStarted = false
    @State private var statusLine: String = "Starting…"
    @State private var reconciledStatus: String?
    @State private var reconciledCpClientMet: Bool?
    @State private var reconciledCpOutcome: String?
    @State private var hasConfirmedCpDecision = false
    @State private var verifiedArrivalCoordinate: CLLocationCoordinate2D?
    @State private var serverOutcomePendingFinalClose = false
    @State private var isLoadingStart = false
    @State private var startError: String?

    @State private var mapPosition: MapCameraPosition = .automatic
    @State private var locationManager = TripLocationManager()
    @State private var resolvedDestination: CLLocationCoordinate2D?
    @State private var resolvedAddress: String?
    @State private var routeInfo: GeoTrackDirectionsClient.DirectionsResult?
    @State private var isRouteLoading = false
    @State private var hasAttemptedRouteFetch = false
    @State private var lastRouteKey: String?
    @State private var routeWarning: String?

    @State private var arrivalInProgress = false
    @State private var arrivalSwipeResetToken = 0
    @State private var showCamera = false
    @State private var capturedImage: UIImage?
    @State private var pendingStorageId: String?
    @State private var arrivalStatusText: String?
    @State private var showDriverStartTripSheet = false
    @State private var showDriverEndTripSheet = false
    @State private var pendingCompletionVisitId: String?
    @State private var driverStartKm: Double?
    @State private var fleetDriverPhase = "scheduled"
    @State private var fleetPickupSecondsRemaining = 0
    @State private var isDriverEndSubmitting = false

    @State private var showOtpSheet = false
    /// Set when Yes/No was tapped on the client-seen sheet, so its onDismiss
    /// can tell a choice from a swipe-down close.
    @State private var cpClientSeenAnswered = false
    @State private var showSiteVisitOutcomeSheet = false
    @State private var showCpCompletionSheet = false
    @State private var activeSpecialCpCompletion: CpSpecialCompletionKind?
    @State private var showCollectionDecision = false
    @State private var collectionNotCollectedChoice = false
    @State private var showCpClientSeenSheet = false
    @State private var showGeofenceReasonAlert = false
    @State private var geofenceReason = ""
    @State private var geofenceDistanceText = ""
    /// Where the phone was, and how far from the client, when the reason was
    /// asked for — sent with the remark so the web CP flow can show them.
    @State private var geofencePosition: (lat: Double, lng: Double, distance: Double)?
    @State private var showCpTripCompletedSheet = false
    @State private var pendingCpRevisit: CpRevisitInfo?
    @State private var pendingCpTripCompletion: CpTripCompletionPayload?
    @State private var showCpPendingApproval = false
    @State private var showCpRevisitConfirmation = false
    @State private var cpNoPathPhotoCapture = false
    @State private var repairVerifiedArrivalProof = false
    /// Set when COMPLETION (not arrival) was rejected for a missing photo
    /// proof: after the repair capture uploads, finish the visit with the
    /// proof attached instead of replaying the arrival/outcome steps.
    @State private var resumeCompletionAfterProofRepair = false
    @State private var completeWithClientNotSeenSheet = false
    // MMS-279: the CP meeting records in the background after "Yes, I met
    // the client"; "Complete Trip" stops it, then photo → OTP → outcome.
    @State private var meetingRecording = false
    @State private var meetingRecordedForVisit: String?
    @State private var showMeetingMicBusy = false
    @State private var cpAiHintShown = false
    @State private var cpAiHintTask: Task<Void, Never>?
    /// The server has the SV & CP update flow (else no meeting recording, as before).
    @State private var svFlowSupported = SvFlowSupport.isKnownSupported
    /// MMS-279: "Outcome Completed" / "Outcome Saved" / "Sent to GM" after the outcome.
    @State private var cpCompletionNotice: CpCompletionNotice?
    @State private var otpPhoneMasked: String?
    @State private var otpLat: Double = 0
    @State private var otpLng: Double = 0

    @State private var errorMessage: String?
    /// A CP proof photo whose upload failed, kept so the staffer retries only
    /// the upload instead of re-swiping and re-taking the photo.
    @State private var photoUploadRetry: PhotoUploadRetry?
    @State private var jointWorkflow: JointCpWorkflow?
    @State private var resolvedJointSummary: JointCpSummary?
    @State private var isJointMutationInProgress = false
    @State private var autoOpenedJointReview = false
    @State private var showJointReviewerRemarks = false

    private let geoAPI = GeoTrackAPIService.shared
    private let directionsClient = GeoTrackDirectionsClient()

    init(
        visitId: String? = nil,
        placeId: String? = nil,
        placeName: String,
        placeAddress: String? = nil,
        mapsLink: String? = nil,
        destination: CLLocationCoordinate2D? = nil,
        initialStatus: String? = nil,
        tripType: String? = nil,
        travelMode: String? = nil,
        vehiclePreference: String? = nil,
        clientPlaceVisitId: String? = nil,
        cpClientMet: Bool? = nil,
        cpOutcome: String? = nil,
        cpVisitCategory: String? = nil,
        cpType: String? = nil,
        clientMobile: String? = nil,
        jointSummary: JointCpSummary? = nil,
        lmoName: String? = nil,
        fieldStaffName: String? = nil,
        deadline: String? = nil,
        fleetOnSiteAt: Int64? = nil,
        usesAgencyFleetDriverAPI: Bool = false,
        requiresOpenAttendance: Bool = false,
        onTripChanged: (() -> Void)? = nil,
        involvedStaffIds: [String]? = nil
    ) {
        self.involvedStaffIdsArg = involvedStaffIds
        let knownInvolved = Set((involvedStaffIds ?? []).filter { !$0.isEmpty })
        _cpInvolvedStaffIds = State(initialValue: knownInvolved.isEmpty ? nil : knownInvolved)
        self.visitIdArg = visitId
        self.placeIdArg = placeId
        self.placeName = placeName
        self.placeAddress = placeAddress
        self.mapsLink = mapsLink
        self.destination = destination
        self.initialStatus = initialStatus
        self.tripType = tripType
        self.travelMode = travelMode
        self.vehiclePreference = vehiclePreference
        self.clientPlaceVisitId = clientPlaceVisitId
        self.cpClientMet = cpClientMet
        self.cpOutcome = cpOutcome
        self.cpVisitCategory = cpVisitCategory
        self.cpType = cpType
        self.clientMobile = clientMobile
        self.jointSummary = jointSummary
        self.lmoName = lmoName
        self.fieldStaffName = fieldStaffName
        self.deadline = deadline
        self.fleetOnSiteAt = fleetOnSiteAt
        self.usesAgencyFleetDriverAPI = usesAgencyFleetDriverAPI
        self.requiresOpenAttendance = requiresOpenAttendance
        self.onTripChanged = onTripChanged
        _resolvedJointSummary = State(initialValue: jointSummary)
        _reconciledStatus = State(initialValue: initialStatus)
        _reconciledCpClientMet = State(initialValue: cpClientMet)
        _reconciledCpOutcome = State(initialValue: nil)
    }

    private var currentLocation: CLLocationCoordinate2D? {
        locationManager.currentLocation?.coordinate
    }

    private var effectiveDestination: CLLocationCoordinate2D? {
        destination ?? resolvedDestination
    }

    private var hasActiveVisit: Bool {
        resolvedVisitId != nil && visitStarted
    }

    private var currentDistanceMeters: Double? {
        guard let dest = effectiveDestination, let me = currentLocation else { return nil }
        return CLLocation(latitude: me.latitude, longitude: me.longitude)
            .distance(from: CLLocation(latitude: dest.latitude, longitude: dest.longitude))
    }

    private var canShowLiveRoute: Bool {
        guard let distance = currentDistanceMeters else { return false }
        return distance <= 300_000
    }

    // MARK: - CP staff tracks (display only)

    private var viewerStaffId: String? {
        authStore.currentSession?.user.staffId?.nilIfBlank
            ?? authStore.currentSession?.user._id.nilIfBlank
    }

    /// True only when we KNOW the viewer is not one of the staff on this CP
    /// (a manager opening it from the CP list). Unknown keeps the original map.
    private var isViewerObserver: Bool {
        guard let ids = cpInvolvedStaffIds else { return false }
        return !CpStaffTrackRules.viewerIsInvolved(viewerStaffId: viewerStaffId, involved: ids)
    }

    /// Observer view: distance / ETA are measured from the CP staff member
    /// still on the way (primary first), never from the viewer's phone.
    private var observerStaffOrigin: CLLocationCoordinate2D? {
        cpStaffTracks
            .first { $0.tripInProgress && $0.live?.trackingActive == true }?
            .live?
            .coordinate
    }

    private var observerDistanceMeters: Double? {
        guard let origin = observerStaffOrigin, let dest = effectiveDestination else { return nil }
        return CLLocation(latitude: origin.latitude, longitude: origin.longitude)
            .distance(from: CLLocation(latitude: dest.latitude, longitude: dest.longitude))
    }

    private func cpStaffTrackColor(_ track: CpStaffTrack, index: Int) -> Color {
        if let hex = track.routeColor?.trimmingCharacters(in: .whitespaces),
           hex.count == 7, hex.hasPrefix("#"),
           let value = UInt(hex.dropFirst(), radix: 16) {
            return Color(hex: value)
        }
        let palette: [Color] = [.green, .orange, .purple]
        return palette[index % palette.count]
    }

    private var isJointCpWorkflow: Bool {
        cpType?
            .trimmingCharacters(in: .whitespacesAndNewlines)
            .lowercased()
            .replacingOccurrences(of: "-", with: "_")
            .replacingOccurrences(of: " ", with: "_") == "joint_cp"
            || jointWorkflow != nil
    }

    var body: some View {
        VStack(spacing: 0) {
            ScrollView {
                VStack(spacing: 12) {
                    tripInfoCard
                    mapSection
                    cpStaffTracksCard
                    tripProgressCard
                    if let arrivalStatusText {
                        HStack(spacing: 8) {
                            ProgressView().controlSize(.small)
                            Text(arrivalStatusText).font(.subheadline).foregroundStyle(.secondary)
                        }
                    }
                    if let errorMessage {
                        VStack(spacing: 8) {
                            Text(errorMessage)
                                .font(.subheadline)
                                .foregroundStyle(.red)
                                .multilineTextAlignment(.center)
                            if locationManager.needsSettings {
                                Button("Open Location Settings") {
                                    locationManager.openSettings()
                                }
                                .font(.subheadline.weight(.semibold))
                            }
                        }
                        .padding(.horizontal)
                    }
                    actionButtons
                }
                .padding(.horizontal, 12)
                .padding(.top, 10)
                .padding(.bottom, 28)
            }
            .scrollIndicators(.hidden)
        }
        .background(Color.appScreenBackground.ignoresSafeArea())
        .overlay {
            if isSavingSiteVisitOutcome {
                savingOutcomeOverlay
            }
        }
        .navigationTitle("Trip Details")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar(.hidden, for: .tabBar)
        .fullScreenCover(isPresented: $showCamera) {
            PunchCameraView(capturedImage: $capturedImage)
                .ignoresSafeArea()
        }
        .sheet(isPresented: $showCpClientSeenSheet, onDismiss: {
            // Closed without Yes/No: release the arrival lock, or the swipe
            // stays disabled until the screen is reopened.
            if !cpClientSeenAnswered && !visitCompletedSuccessfully {
                arrivalInProgress = false
            }
            cpClientSeenAnswered = false
            if !arrivalInProgress && !visitCompletedSuccessfully {
                arrivalStatusText = nil
                resetArrivalSwipe()
            }
        }) {
            CpClientSeenSheet(
                onYes: {
                    cpClientSeenAnswered = true
                    showCpClientSeenSheet = false
                    startCpYesPath()
                },
                onNo: {
                    cpClientSeenAnswered = true
                    showCpClientSeenSheet = false
                    startCpNoPath()
                }
            )
            .appLibraryNativeSheet([.height(270)])
        }
        .alert("You're away from the client", isPresented: $showGeofenceReasonAlert) {
            TextField("Reason for completing here", text: $geofenceReason)
            Button("Cancel", role: .cancel) {
                arrivalInProgress = false
                arrivalStatusText = nil
                resetArrivalSwipe()
            }
            Button("Complete anyway") {
                proceedAfterGeofenceReason()
            }
        } message: {
            Text("You are \(geofenceDistanceText) from the client's saved location. Completing from here is allowed but is held for GM approval. Add a reason to continue.")
        }
        .sheet(isPresented: $showOtpSheet, onDismiss: {
            if !visitCompletedSuccessfully {
                arrivalInProgress = false
                arrivalStatusText = nil
                resetArrivalSwipe()
            }
        }) {
            if let id = resolvedVisitId {
                ArrivalOtpSheet(
                    visitId: id,
                    phoneMasked: otpPhoneMasked,
                    lat: otpLat,
                    lng: otpLng,
                    clientPlaceVisitId: clientPlaceVisitId,
                    // Arrival photo was uploaded in uploadPhotoThenShowOtp before this
                    // sheet opened; forward its storage id so the OTP verify links the
                    // photo immediately (Android parity). Still re-sent at completeVisit
                    // below as an idempotent belt-and-braces.
                    arrivalPhotoStorageId: pendingStorageId,
                    onVerified: { otp in
                        showOtpSheet = false
                        Task { await completeVisitAfterOtp(otp: otp) }
                    }
                )
            }
        }
        .sheet(isPresented: $showCpCompletionSheet, onDismiss: {
            if !visitCompletedSuccessfully {
                arrivalInProgress = false
                arrivalStatusText = nil
                resetArrivalSwipe()
            }
        }) {
            if let cpVisitId = clientPlaceVisitId {
                CompleteCpVisitSheet(
                    cpVisitId: cpVisitId,
                    initialOutcome: jointWorkflow?.outcome ?? pendingCpTripCompletion?.outcome ?? reconciledCpOutcome,
                    cpType: cpType,
                    cpClientPhone: clientMobile,
                    jointCtaMode: verifiedJointCtaMode,
                    jointOutcomeSummary: jointWorkflow?.outcomeSummary?.value,
                    onTerminalClosed: {
                        finishAfterAtomicCpTerminalOutcome()
                    },
                    onTripCompletion: { payload in
                        pendingCpTripCompletion = payload
                    },
                    onCompleted: { revisit in
                        pendingCpRevisit = revisit
                        Task { await handleCpOutcomeSaved() }
                    }
                )
                .environment(authStore)
            }
        }
        .sheet(isPresented: $showJointReviewerRemarks) {
            JointCpReviewerRemarksSheet(
                outcomeSummary: jointWorkflow?.outcomeSummary?.value,
                isSubmitting: isJointMutationInProgress
            ) { remarks in
                showJointReviewerRemarks = false
                Task { await completeJointCpReview(reviewerRemarks: remarks) }
            }
            .appLibraryNativeSheet([.medium])
        }
        .sheet(item: $activeSpecialCpCompletion, onDismiss: {
            collectionNotCollectedChoice = false
            if !visitCompletedSuccessfully {
                arrivalInProgress = false
                arrivalStatusText = nil
                resetArrivalSwipe()
            }
        }) { kind in
            if let cpVisitId = clientPlaceVisitId {
                SpecialCpCompletionSheet(
                    kind: kind,
                    cpVisitId: cpVisitId,
                    arrivalProofStorageId: pendingStorageId,
                    initialCollectionNotCollected: collectionNotCollectedChoice,
                    onTripCompletion: { payload in
                        pendingCpTripCompletion = payload
                    },
                    onCompleted: { replacementProofId, revisit in
                        if let replacementProofId {
                            pendingStorageId = replacementProofId
                        }
                        pendingCpRevisit = revisit
                        Task { await completeVisitAfterCpOutcome() }
                    }
                )
                .environment(authStore)
            }
        }
        .confirmationDialog(
            "Collection done?",
            isPresented: $showCollectionDecision,
            titleVisibility: .visible
        ) {
            Button("Yes, open Payment Entry") {
                collectionNotCollectedChoice = false
                activeSpecialCpCompletion = .collection
            }
            Button("No, nothing collected") {
                collectionNotCollectedChoice = true
                activeSpecialCpCompletion = .collection
            }
            Button("Cancel", role: .cancel) {
                arrivalInProgress = false
                arrivalStatusText = nil
                resetArrivalSwipe()
            }
        } message: {
            Text("Choose Yes only when an amount was collected from the client.")
        }
        .sheet(isPresented: $showSiteVisitOutcomeSheet, onDismiss: {
            if !visitCompletedSuccessfully {
                arrivalInProgress = false
                arrivalStatusText = nil
                resetArrivalSwipe()
            }
        }) {
            if let id = resolvedVisitId {
                SiteVisitOutcomeSheet(
                    siteVisitId: id,
                    onCompleted: {
                        Task { await completeVisitAfterSiteVisitOutcome() }
                    }
                )
                .environment(authStore)
            }
        }
        .sheet(isPresented: $showCpTripCompletedSheet) {
            CpTripCompletedSheet {
                showCpTripCompletedSheet = false
                dismiss()
            }
            .appLibraryNativeSheet([.height(260)])
        }
        .sheet(item: $cpCompletionNotice) { notice in
            CpTripCompletedSheet(
                title: notice.title,
                message: notice.message,
                detail: notice.detail,
                icon: notice.icon,
                tint: notice.tint
            ) {
                cpCompletionNotice = nil
                dismiss()
            }
            .appLibraryNativeSheet([.height(300)])
            .interactiveDismissDisabled()
        }
        .alert("Microphone busy", isPresented: $showMeetingMicBusy) {
            Button("Try again") {
                if let id = resolvedVisitId { Task { await startMeetingRecording(id) } }
            }
            Button("Continue without recording") {
                if let id = resolvedVisitId { continueWithoutMeetingRecording(id) }
            }
        } message: {
            Text("The meeting can't be recorded right now. Close other recordings or calls and try again.")
        }
        .alert(cpRevisitDialogTitle, isPresented: $showCpRevisitConfirmation) {
            Button("Done") {
                pendingCpRevisit = nil
                dismiss()
            }
        } message: {
            Text(cpRevisitDialogMessage)
        }
        .alert("Waiting for GM approval", isPresented: $showCpPendingApproval) {
            Button("Done") {
                pendingCpRevisit = nil
                dismiss()
            }
        } message: {
            Text("The visit outcome was saved. It will be completed after GM approval."
                 + (pendingCpRevisit == nil ? "" : "\n\n" + cpRevisitDialogMessage))
        }
        .alert(
            "Photo didn't upload",
            isPresented: Binding(
                get: { photoUploadRetry != nil },
                set: { if !$0 { photoUploadRetry = nil } }
            ),
            presenting: photoUploadRetry
        ) { retry in
            Button("Retry upload") {
                photoUploadRetry = nil
                Task { await retryPhotoUpload(retry) }
            }
            Button("Cancel", role: .cancel) {
                photoUploadRetry = nil
                abandonPhotoUpload(retry)
            }
        } message: { retry in
            Text(retry.message)
        }
        .sheet(isPresented: $showDriverStartTripSheet) {
            DriverOdometerSheet(
                phase: .start,
                minimumKm: nil,
                isSubmitting: isLoadingStart
            ) { proof in
                showDriverStartTripSheet = false
                Task { await ensureVisitStarted(startProof: proof) }
            }
            .appLibraryNativeSheet([.large])
        }
        .sheet(isPresented: $showDriverEndTripSheet, onDismiss: {
            if pendingCompletionVisitId != nil && !visitCompletedSuccessfully && !isDriverEndSubmitting {
                pendingCompletionVisitId = nil
                arrivalInProgress = false
                arrivalStatusText = nil
                resetArrivalSwipe()
            }
        }) {
            DriverOdometerSheet(
                phase: .end,
                minimumKm: driverStartKm,
                isSubmitting: isDriverEndSubmitting
            ) { proof in
                if let pendingCompletionVisitId {
                    Task { await completeGeoTrackVisit(visitId: pendingCompletionVisitId, endProof: proof) }
                }
            }
            .appLibraryNativeSheet([.large])
        }
        .onDisappear { cpAiHintTask?.cancel() }
        .task {
            locationManager.requestLocation()
            initializeTripState()
            if let id = resolvedVisitId, VisitAudioRecorder.shared.isRecording(VisitAudioRecorder.cpKey(id)) {
                meetingRecording = true
            }
            updateMapForKnownDestination()
            svFlowSupported = await SvFlowSupport.isSupported(token: authStore.currentSession?.token)
            await refreshRouteIfPossible(force: true)
        }
        .task(id: clientPlaceVisitId) {
            await reconcileCpVisitState()
        }
        .task(id: clientPlaceVisitId) {
            // CP staff tracks refresh: once a minute while the screen is up,
            // only while someone on the CP is still moving.
            while !Task.isCancelled {
                try? await Task.sleep(for: .seconds(60))
                guard !Task.isCancelled, cpStaffTracksLoaded else { continue }
                guard cpStaffTracks.contains(where: { $0.tripInProgress || $0.live?.trackingActive == true }) else { continue }
                await loadCpStaffTracks()
            }
        }
        .task(id: clientPlaceVisitId) {
            guard isJointCpWorkflow else { return }
            while !Task.isCancelled {
                await refreshJointWorkflow()
                try? await Task.sleep(for: .seconds(5))
            }
        }
        .onChange(of: capturedImage) { _, image in
            guard let image else { return }
            Task {
                if repairVerifiedArrivalProof {
                    await uploadAndRepairVerifiedArrival(image: image)
                } else if cpNoPathPhotoCapture {
                    await uploadPhotoThenCompleteWithoutClient(image: image)
                } else {
                    await uploadPhotoThenShowOtp(image: image)
                }
            }
        }
        .onChange(of: locationManager.currentLocation) { _, newLoc in
            guard let newLoc else { return }
            if mapPosition.followsUserLocation == false {
                updateMapBounds(currentCoord: newLoc.coordinate)
            }
            Task { await refreshRouteIfPossible() }
        }
    }

    @State private var visitCompletedSuccessfully = false
    /// True while the visit completes right after an SV outcome was saved.
    @State private var isSavingSiteVisitOutcome = false

    /// Full-screen "Saving outcome…" while an SV outcome's visit completes, so
    /// the screen never looks stuck between the sheet closing and going back.
    /// Blocks taps meanwhile.
    private var savingOutcomeOverlay: some View {
        ZStack {
            Color.appScreenBackground.opacity(0.7)
                .ignoresSafeArea()
            VStack(spacing: 10) {
                ProgressView()
                    .controlSize(.large)
                    .tint(Color(hex: 0x0B61CA))
                Text("Saving outcome…")
                    .font(.system(size: 15, weight: .semibold))
                    .foregroundStyle(.primary)
                Text("Please wait")
                    .font(.system(size: 13))
                    .foregroundStyle(.secondary)
            }
            .padding(.horizontal, 32)
            .padding(.vertical, 24)
            .background(
                RoundedRectangle(cornerRadius: 24, style: .continuous)
                    .fill(Color.appElevatedSurface)
                    .shadow(color: .black.opacity(0.12), radius: 12, x: 0, y: 4)
            )
        }
        .contentShape(Rectangle())
        .accessibilityElement(children: .combine)
        .accessibilityLabel("Saving outcome, please wait")
    }

    // MARK: - Map

    private var tripTopBar: some View {
        ZStack {
            Text("Trip Details")
                .font(.system(size: 18, weight: .semibold))
                .foregroundStyle(.primary)

            HStack {
                Button {
                    dismiss()
                } label: {
                    Image(systemName: "chevron.left")
                        .font(.system(size: 18, weight: .semibold))
                        .foregroundStyle(Color(hex: 0x0B61CA))
                        .frame(width: 32, height: 32)
                        .background(Color.appSurface, in: Circle())
                }
                .buttonStyle(.plain)
                .disabled(arrivalInProgress || isLoadingStart)

                Spacer()
                Color.clear.frame(width: 32, height: 32)
            }
            .padding(.horizontal, 16)
        }
        .frame(height: 60)
        .background(Color.appSurface)
    }

    private var mapSection: some View {
        Map(position: $mapPosition) {
            if let dest = effectiveDestination {
                Annotation(placeName, coordinate: dest) {
                    ZStack {
                        Circle().fill(.red).frame(width: 26, height: 26)
                        Image(systemName: "mappin.circle.fill")
                            .foregroundStyle(.white)
                            .font(.title3)
                    }
                }
            }
            if let me = currentLocation {
                if isViewerObserver {
                    // Not on this CP: the viewer's own position is only a
                    // muted reference, not the point of this map.
                    Annotation("You", coordinate: me) {
                        Circle().fill(Color.appTertiaryText).frame(width: 10, height: 10)
                            .overlay(Circle().stroke(Color.appSurface, lineWidth: 2))
                            .opacity(0.6)
                    }
                } else {
                    Annotation("You", coordinate: me) {
                        ZStack {
                            Circle().fill(.blue.opacity(0.25)).frame(width: 36, height: 36)
                            Circle().fill(.blue).frame(width: 14, height: 14)
                                .overlay(Circle().stroke(.white, lineWidth: 2))
                        }
                    }
                }
            }
            // The CP staff's travelled paths + latest fixes (both on a Joint CP).
            // One polyline per segment: a gap (overnight, no signal, a jump)
            // stays open instead of being bridged by a straight line.
            ForEach(cpStaffSegmentItems, id: \.id) { item in
                MapPolyline(coordinates: item.coordinates)
                    .stroke(
                        item.color.opacity(0.85),
                        style: StrokeStyle(lineWidth: 5, lineCap: .round, lineJoin: .round, dash: item.dashed ? [8, 6] : [])
                    )
            }
            ForEach(cpStaffMarkerItems, id: \.id) { item in
                Annotation(item.title, coordinate: item.coordinate) {
                    if item.stale {
                        // Not live now: hollow, faded, at their OWN last fix.
                        Circle().fill(Color.appSurface).frame(width: 14, height: 14)
                            .overlay(Circle().stroke(item.color, lineWidth: 3))
                            .opacity(0.6)
                    } else {
                        Circle().fill(item.color).frame(width: 16, height: 16)
                            .overlay(Circle().stroke(Color.appSurface, lineWidth: 3))
                            .shadow(radius: 1)
                    }
                }
            }
            if !isViewerObserver {
                if routeInfo?.polyline.isEmpty == false {
                    MapPolyline(coordinates: routeInfo?.polyline ?? [])
                        .stroke(Color(hex: 0x0B56A8), style: StrokeStyle(lineWidth: 6, lineCap: .round, lineJoin: .round))
                } else if hasAttemptedRouteFetch, !isRouteLoading, canShowLiveRoute, let dest = effectiveDestination, let me = currentLocation {
                    MapPolyline(coordinates: [me, dest])
                        .stroke(Color(hex: 0x0B56A8).opacity(0.72), style: StrokeStyle(lineWidth: 5, lineCap: .round, lineJoin: .round, dash: [8, 8]))
                }
            } else if let origin = observerStaffOrigin, let dest = effectiveDestination {
                // Observer: a straight guide from the staff member still on the
                // way to the client (distance / ETA below use the same origin).
                MapPolyline(coordinates: [origin, dest])
                    .stroke(Color(hex: 0x0B56A8).opacity(0.6), style: StrokeStyle(lineWidth: 4, lineCap: .round, lineJoin: .round, dash: [6, 6]))
            }
        }
        .frame(height: 180)
        .clipShape(RoundedRectangle(cornerRadius: 18))
        .overlay {
            if effectiveDestination == nil {
                RoundedRectangle(cornerRadius: 18)
                    .fill(.ultraThinMaterial)
                    .overlay {
                        Text(isRouteLoading ? "Resolving destination…" : "Destination unavailable")
                            .font(.subheadline)
                            .foregroundStyle(.secondary)
                    }
            }
        }
        .overlay(alignment: .topTrailing) {
            if mapsLink?.nilIfBlank != nil || effectiveDestination != nil {
                Button {
                    openDestinationInMaps()
                } label: {
                    Label("Open Maps", systemImage: "arrow.triangle.turn.up.right.diamond.fill")
                        .font(.caption.weight(.semibold))
                        .padding(.horizontal, 11)
                        .frame(height: 36)
                        .background(.regularMaterial, in: Capsule())
                }
                .buttonStyle(.plain)
                .foregroundStyle(Color(hex: 0x0B61CA))
                .padding(10)
                .accessibilityHint("Opens the saved destination in Maps")
            }
        }
        .background(Color.appSurface, in: RoundedRectangle(cornerRadius: 18))
        .overlay(
            RoundedRectangle(cornerRadius: 18)
                .stroke(Color.adaptiveTint(0xEEF0F5), lineWidth: 1)
        )
    }

    private var tripInfoCard: some View {
        VStack(spacing: 18) {
            HStack(spacing: 8) {
                Text(String(clientDisplayName.prefix(1)).uppercased())
                    .font(.system(size: 17, weight: .semibold))
                    .foregroundStyle(.secondary)
                    .frame(width: 42, height: 42)
                    .background(Color.appFieldBackground, in: Circle())

                VStack(alignment: .leading, spacing: 3) {
                    Text(clientDisplayName)
                        .font(.system(size: 13, weight: .semibold))
                        .foregroundStyle(.primary)
                        .lineLimit(1)
                    Text("Client")
                        .font(.system(size: 11))
                        .foregroundStyle(.secondary)
                }

                Spacer()

                statusPill
            }

            HStack(spacing: 10) {
                VStack(spacing: 14) {
                    tripMetric(icon: "building.2.fill", label: "Type", value: cpTypeDisplayLabel)
                    tripMetric(icon: "road.lanes", label: "Distance", value: distanceText)
                    if let fieldStaffName = fieldStaffName?.nilIfBlank {
                        tripMetric(
                            icon: "person.fill",
                            label: "Field Staff",
                            value: fieldStaffName
                        )
                    }
                    if let lmoName = lmoName?.nilIfBlank {
                        tripMetric(icon: "person.badge.key.fill", label: "LMO", value: lmoName)
                    }
                }
                .frame(maxWidth: .infinity)

                Rectangle()
                    .fill(Color.appSeparator)
                    .frame(
                        width: 1,
                        // Grows with the taller column so the divider doesn't
                        // stop short once Field Staff is present.
                        height: {
                            let left = 2
                                + (fieldStaffName?.nilIfBlank != nil ? 1 : 0)
                                + (lmoName?.nilIfBlank != nil ? 1 : 0)
                            let right = 2 + (deadline?.nilIfBlank != nil ? 1 : 0)
                            return CGFloat(max(left, right) - 2) * 54 + 86
                        }()
                    )

                VStack(spacing: 14) {
                    tripMetric(icon: "location.fill", label: "Location", value: destinationSummary)
                    tripMetric(icon: "timer", label: "ETA", value: etaText)
                    if let deadline = deadline?.nilIfBlank {
                        tripMetric(icon: "calendar.badge.clock", label: "Deadline", value: deadline)
                    }
                }
                .frame(maxWidth: .infinity)
            }

            if let routeWarning {
                Text(routeWarning)
                    .font(.system(size: 10))
                    .foregroundStyle(Color(hex: 0xB54708))
                    .frame(maxWidth: .infinity, alignment: .leading)
            }
        }
        .padding(.horizontal, 14)
        .padding(.top, 14)
        .padding(.bottom, 16)
        .background(Color.appSurface, in: RoundedRectangle(cornerRadius: 12))
        .overlay(
            RoundedRectangle(cornerRadius: 12)
                .stroke(Color.appSeparator, lineWidth: 1)
        )
    }

    private var statusPill: some View {
        HStack(spacing: 5) {
            Circle()
                .fill(Color(hex: 0x19B900))
                .frame(width: 5, height: 5)
            Text(statusBadge)
                .font(.system(size: 10, weight: .medium))
                .foregroundStyle(statusTextColor)
        }
        .padding(.horizontal, 12)
        .frame(height: 26)
        .background(statusBackgroundColor, in: Capsule())
    }

    private func tripMetric(icon: String, label: String, value: String) -> some View {
        HStack(spacing: 12) {
            Image(systemName: icon)
                .font(.system(size: 15, weight: .semibold))
                .foregroundStyle(.secondary)
                .frame(width: 40, height: 40)
                .background(Color.appFieldBackground, in: Circle())

            VStack(alignment: .leading, spacing: 5) {
                Text(label)
                    .font(.system(size: 10))
                    .foregroundStyle(.secondary)
                Text(value)
                    .font(.system(size: 11, weight: .medium))
                    .foregroundStyle(.primary)
                    .lineLimit(1)
                    .minimumScaleFactor(0.75)
            }
            Spacer(minLength: 0)
        }
    }

    private var tripProgressCard: some View {
        VStack(alignment: .leading, spacing: 13) {
            HStack {
                Text("Trip Progress")
                    .font(.system(size: 13, weight: .medium))
                    .foregroundStyle(.primary)
                Spacer()
                Text(tripProgressStage.stateLabel)
                    .font(.system(size: 13, weight: .medium))
                    .foregroundStyle(tripProgressStage.stateColor)
            }
            // The real start time from the visit (never the time the screen opened).
            if visitStarted, let startedAt = cpTripStartedAt {
                Text("Started \(CpStaffTrackRules.clockLabel(startedAt, now: Date().timeIntervalSince1970 * 1000))")
                    .font(.caption)
                    .foregroundStyle(Color.appSecondaryText)
            }

            HStack(spacing: 8) {
                TripProgressStep(
                    title: "Start",
                    systemImage: "play.fill",
                    state: tripProgressStage.stepState(for: 0)
                )
                TripProgressLine(isActive: tripProgressStage.rawValue >= 1)
                TripProgressStep(
                    title: "Enroute",
                    systemImage: "location.fill",
                    state: tripProgressStage.stepState(for: 1)
                )
                TripProgressLine(isActive: tripProgressStage.rawValue >= 2)
                TripProgressStep(
                    title: "Reaching",
                    systemImage: "mappin.and.ellipse",
                    state: tripProgressStage.stepState(for: 2)
                )
                TripProgressLine(isActive: tripProgressStage.rawValue >= 3)
                TripProgressStep(
                    title: "Complete",
                    systemImage: "flag.fill",
                    state: tripProgressStage.stepState(for: 3)
                )
            }
        }
        .padding(16)
        .background(Color.green.opacity(0.09), in: RoundedRectangle(cornerRadius: 8))
    }

    // MARK: - Action Buttons

    private var actionButtons: some View {
        VStack(spacing: 10) {
            if isCpVisit && meetingRecording {
                // MMS-279: the meeting records in the background; this stops it.
                // First, so no other trip state can hide the way to stop it.
                Button {
                    onCompleteMeetingTripTapped()
                } label: {
                    MconnectButtonLabel("Complete Trip", systemImage: "checkmark.circle.fill")
                }
                .buttonStyle(.mconnect(.cta, size: .medium))
            } else if isCpVisit && isHeldForApproval {
                // Android hides Start, Swipe and Complete for a held visit.
                HStack {
                    Image(systemName: "hourglass")
                    Text("Waiting for approval")
                        .font(.system(size: 14, weight: .semibold))
                }
                .frame(maxWidth: .infinity)
                .frame(height: 48)
                .foregroundStyle(.secondary)
                .background(Color.appFieldBackground, in: Capsule())
            } else if hasActiveVisit {
                if tripProgressStage == .complete && (!isJointCpWorkflow || jointWorkflow?.state == "completed") {
                    HStack {
                        Image(systemName: "checkmark.circle.fill")
                        Text("Trip Completed")
                            .font(.system(size: 14, weight: .semibold))
                    }
                    .frame(maxWidth: .infinity)
                    .frame(height: 48)
                    .foregroundStyle(.secondary)
                    .background(Color.appFieldBackground, in: Capsule())
                } else if isCpVisit && serverOutcomePendingFinalClose {
                    Button {
                        if let id = resolvedVisitId {
                            Task { await completeVisitUsingCorrectFlow(visitId: id) }
                        }
                    } label: {
                        MconnectButtonLabel("Finish saved visit", systemImage: "checkmark.circle.fill")
                    }
                    // MMS-289: trip actions = Medium CTA with a leading icon.
                    .buttonStyle(.mconnect(.cta, size: .medium))
                    .disabled(arrivalInProgress)
                } else if let workflow = jointWorkflow {
                    jointWorkflowAction(workflow)
                } else if isFleetDriverMode && !isCpVisit && fleetDriverPhase == "on_site" {
                    Button {
                        Task { await markFleetDriverPickedFromSite() }
                    } label: {
                        MconnectButtonLabel(
                            fleetPickupSecondsRemaining > 0
                                ? "Picked from Site in \(fleetPickupSecondsRemaining)s"
                                : "Picked from Site",
                            systemImage: "person.2.fill"
                        )
                    }
                    .buttonStyle(.mconnect(.cta, size: .medium))
                    .disabled(arrivalInProgress || fleetPickupSecondsRemaining > 0)
                } else if isFleetDriverMode && !isCpVisit && fleetDriverPhase == "picked_from_site" {
                    Button {
                        if let id = resolvedVisitId { requestDriverEndProofThenComplete(visitId: id) }
                    } label: {
                        MconnectButtonLabel("End Trip", systemImage: "flag.checkered")
                    }
                    .buttonStyle(.mconnect(.cta, size: .medium))
                } else if isCpVisit && tripProgressStage == .reached && shouldCollectCpOutcome {
                    Button {
                        Task { await completeVisitAfterOtp(otp: "") }
                    } label: {
                        MconnectButtonLabel(primaryActionTitle, systemImage: "checkmark.circle.fill", isLoading: arrivalInProgress)
                    }
                    .buttonStyle(.mconnect(.cta, size: .medium))
                    .disabled(arrivalInProgress)
                } else {
                    SwipeToConfirmTripButton(
                        title: primaryActionTitle,
                        busyTitle: arrivalStatusText ?? "Working...",
                        isBusy: arrivalInProgress,
                        resetToken: arrivalSwipeResetToken
                    ) {
                        onArrivalSwipeConfirmed()
                    }
                    .disabled(arrivalInProgress)
                }
            } else {
                Button {
                    if isCpVisit {
                        Task { await ensureCpVisitStarted() }
                    } else {
                        showDriverStartTripSheet = true
                    }
                } label: {
                    HStack {
                        if isLoadingStart {
                            ProgressView().tint(.white)
                        } else {
                            Image(systemName: "play.fill")
                        }
                        Text(primaryActionTitle)
                            .font(.system(size: 14, weight: .semibold))
                    }
                    .frame(maxWidth: .infinity)
                    .frame(height: 48)
                }
                .buttonStyle(.plain)
                .foregroundStyle(.white)
                .background(
                    LinearGradient(
                        colors: [Color(hex: 0x1BCA0B), Color(hex: 0x3D9D02)],
                        startPoint: .top,
                        endPoint: .bottom
                    ),
                    in: Capsule()
                )
                .disabled(isLoadingStart)
            }
        }
        .padding(.horizontal, 16)
        .padding(.top, 2)
    }

    @ViewBuilder
    private func jointWorkflowAction(_ workflow: JointCpWorkflow) -> some View {
        let actorRole = verifiedJointActorRole(workflow)
        let ownerArrived = jointOwnerArrivalVerified(workflow)
        // The owner gets the outcome only AFTER arrival is verified. Offering it
        // before hid the swipe, so OTP and photo were never done and
        // submit-review failed the proof check.
        let canEnterOutcome = ownerArrived
            && jointOutcomeOwnerCanEnterOutcome(workflow, actorRole: actorRole)
        let canReview = jointReviewerCanReview(workflow, actorRole: actorRole)
        let jointState = workflow.state?
            .trimmingCharacters(in: .whitespacesAndNewlines)
            .lowercased()
            .replacingOccurrences(of: "-", with: "_")
        if canReview {
            // Review the submitted outcome. Reopening the outcome form here
            // re-saved it (flipping a client-not-met outcome to met) and bumped
            // the revision, so completion failed with a conflict.
            VStack(spacing: 8) {
                Button {
                    showJointReviewerRemarks = true
                } label: {
                    HStack {
                        if isJointMutationInProgress { ProgressView().tint(.white) }
                        Image(systemName: "doc.text.magnifyingglass")
                        Text("Review outcome")
                            .font(.system(size: 14, weight: .semibold))
                    }
                    .frame(maxWidth: .infinity)
                    .frame(height: 48)
                }
                .buttonStyle(.borderedProminent)
                .buttonBorderShape(.capsule)
                .tint(Color(hex: 0x1BCA0B))
                .disabled(isJointMutationInProgress)

                Button("Edit outcome") {
                    showCpCompletionSheet = true
                }
                .font(.system(size: 13, weight: .semibold))
                .disabled(isJointMutationInProgress)
            }
        } else if canEnterOutcome {
            Button {
                showCpCompletionSheet = true
            } label: {
                HStack {
                    if isJointMutationInProgress { ProgressView().tint(.white) }
                    Image(systemName: canReview ? "doc.text.magnifyingglass" : "square.and.arrow.up")
                    Text(canReview ? "Review outcome" : "Enter outcome")
                        .font(.system(size: 14, weight: .semibold))
                }
                .frame(maxWidth: .infinity)
                .frame(height: 48)
            }
            .buttonStyle(.borderedProminent)
            .buttonBorderShape(.capsule)
            .tint(Color(hex: 0x1BCA0B))
            .disabled(isJointMutationInProgress)
        } else if actorRole == "outcome_owner"
                    && !ownerArrived
                    && jointState != "pending_review"
                    && jointState != "reviewing"
                    && jointState != "completed" {
            SwipeToConfirmTripButton(
                title: primaryActionTitle,
                busyTitle: arrivalStatusText ?? "Preparing arrival...",
                isBusy: arrivalInProgress,
                resetToken: arrivalSwipeResetToken
            ) {
                onArrivalSwipeConfirmed()
            }
            .disabled(arrivalInProgress)
        } else {
            VStack(spacing: 5) {
                Text("Outcome & OTP: \(workflow.outcomeOwnerName?.nilIfBlank ?? "Lower-level staff")")
                Text("Remarks, review & complete: \(workflow.reviewerName?.nilIfBlank ?? "Higher-level staff")")
                HStack(spacing: 9) {
                    ProgressView().controlSize(.small)
                    Text(jointWaitingMessage(workflow))
                }
            }
            .font(.system(size: 13, weight: .semibold))
            .multilineTextAlignment(.center)
            .foregroundStyle(.secondary)
            .frame(maxWidth: .infinity)
            .frame(minHeight: 50)
            .padding(.horizontal, 12)
            .background(Color.appFieldBackground, in: RoundedRectangle(cornerRadius: 8))
        }
    }

    private func jointWaitingMessage(_ workflow: JointCpWorkflow) -> String {
        if workflow.state == "completed" {
            return "Outcome reviewed by \(workflow.reviewedByTemplateName ?? workflow.reviewedByName ?? "reviewer")"
        }
        let actorRole = verifiedJointActorRole(workflow)
        let state = workflow.state?
            .trimmingCharacters(in: .whitespacesAndNewlines)
            .lowercased()
            .replacingOccurrences(of: "-", with: "_")
        if actorRole == "reviewer" {
            let owner = workflow.outcomeOwnerName?.trimmingCharacters(in: .whitespacesAndNewlines)
            let canReview = jointReviewerCanReview(workflow, actorRole: actorRole)
            if let owner, !owner.isEmpty {
                return canReview
                    ? "Review \(owner)'s outcome"
                    : "Waiting for \(owner) to submit the outcome"
            }
            return canReview
                ? "Review the outcome owner's submission"
                : "Waiting for the outcome owner to submit"
        }
        if actorRole == "outcome_owner" {
            let reviewer = workflow.reviewerName?.nilIfBlank ?? "the higher-level partner"
            if state == "pending_review" || state == "reviewing" {
                return "Waiting for \(reviewer) to add remarks and complete"
            }
            if state == "awaiting_both_trips" {
                return "Waiting for \(reviewer) to start their trip"
            }
            if !jointOwnerArrivalVerified(workflow) {
                return "Swipe on arrival, then complete OTP and photo"
            }
            return "OTP verified. Complete the outcome and send it for review"
        }
        if workflow.outcomeOwnerStaffId != nil || workflow.reviewerStaffId != nil {
            return "Joint CP role assignment is out of sync. Refresh this visit or ask admin to repair it"
        }
        return "Waiting for Joint CP workflow update"
    }

    private func jointReviewerCanReview(
        _ workflow: JointCpWorkflow,
        actorRole: String?
    ) -> Bool {
        let state = workflow.state?
            .trimmingCharacters(in: .whitespacesAndNewlines)
            .lowercased()
            .replacingOccurrences(of: "-", with: "_")
        return actorRole == "reviewer"
            && workflow.outcomeRevision != nil
            && (state == "pending_review" || state == "reviewing")
    }

    private func jointOutcomeOwnerCanEnterOutcome(
        _ workflow: JointCpWorkflow,
        actorRole: String?
    ) -> Bool {
        guard actorRole == "outcome_owner" else { return false }
        let state = workflow.state?
            .trimmingCharacters(in: .whitespacesAndNewlines)
            .lowercased()
            .replacingOccurrences(of: "-", with: "_")
        // awaiting_both_trips: the reviewer has not started; the server rejects
        // submit-review until both trips are started.
        return !["awaiting_both_trips", "pending_review", "reviewing", "completed", "cancelled", "canceled"]
            .contains(state ?? "")
    }

    /// The owner's arrival OTP is verified: their own trip reached arrived (or
    /// later) on the server, or this screen verified it.
    private func jointOwnerArrivalVerified(_ workflow: JointCpWorkflow) -> Bool {
        let trip = workflow.ownerTripStatus?
            .trimmingCharacters(in: .whitespacesAndNewlines)
            .lowercased()
            .replacingOccurrences(of: "-", with: "_") ?? ""
        if ["arrived", "arrival_verified", "on_site", "completed"].contains(trip) { return true }
        return verifiedArrivalCoordinate != nil
    }

    private var verifiedJointCtaMode: String? {
        guard let workflow = jointWorkflow else { return nil }
        switch verifiedJointActorRole(workflow) {
        case "outcome_owner": return "send_review"
        case "reviewer": return "complete_review"
        default: return nil
        }
    }

    private func verifiedJointActorRole(_ workflow: JointCpWorkflow) -> String? {
        let user = authStore.currentSession?.user
        // Match Android's SessionManager contract: staffId is authoritative;
        // _id is only a compatibility fallback when staffId is unavailable.
        let actorId = user?.staffId?.nilIfBlank ?? user?._id.nilIfBlank
        let participantIDs = resolvedJointParticipantIDs(workflow)
        guard let actorId,
              let ownerId = participantIDs.owner,
              let reviewerId = participantIDs.reviewer,
              ownerId != reviewerId else { return nil }

        let expectedRole: String?
        if actorId == ownerId {
            expectedRole = "outcome_owner"
        } else if actorId == reviewerId {
            expectedRole = "reviewer"
        } else {
            expectedRole = nil
        }
        guard let expectedRole else { return nil }

        let declaredRole = workflow.actorRole?.nilIfBlank?.lowercased()
        guard declaredRole == nil || declaredRole == expectedRole else { return nil }
        return expectedRole
    }

    private func resolvedJointParticipantIDs(
        _ workflow: JointCpWorkflow
    ) -> (owner: String?, reviewer: String?) {
        let participants = resolvedJointSummary?.participants ?? []
        let owner = workflow.outcomeOwnerStaffId?.nilIfBlank
            ?? participants.first(where: { $0.workflowRole?.nilIfBlank?.lowercased() == "outcome_owner" })?
                .staffId?.nilIfBlank
            ?? resolvedJointSummary?.leadStaffId?.nilIfBlank
            ?? participants.first(where: { $0.isPrimary == true })?.staffId?.nilIfBlank
        let reviewer = workflow.reviewerStaffId?.nilIfBlank
            ?? participants.first(where: { $0.workflowRole?.nilIfBlank?.lowercased() == "reviewer" })?
                .staffId?.nilIfBlank
            ?? participants.first(where: { $0.staffId?.nilIfBlank != owner })?.staffId?.nilIfBlank
        return (owner, reviewer)
    }

    // MARK: - Visit lifecycle

    private func initializeTripState() {
        let normalizedStatus = normalizedInitialStatus
        fleetDriverPhase = normalizedStatus.replacingOccurrences(of: "-", with: "_")
        if fleetDriverPhase == "on_site", let fleetOnSiteAt {
            let timestampSeconds = fleetOnSiteAt > 10_000_000_000
                ? TimeInterval(fleetOnSiteAt) / 1_000
                : TimeInterval(fleetOnSiteAt)
            let elapsed = max(0, Date().timeIntervalSince1970 - timestampSeconds)
            fleetPickupSecondsRemaining = max(0, 60 - Int(elapsed))
            if fleetPickupSecondsRemaining > 0 { beginFleetPickupCountdown() }
        }
        resolvedVisitId = visitIdArg
        visitStarted = [
            "in-progress",
            "in_progress",
            "ongoing",
            "started",
            "active",
            "arrived",
            "arrival_verified",
            "arrival-verified",
            "on_site",
            "on-site",
            "picked_from_site",
            "picked-from-site",
            "completed",
            "complete",
            "done",
            "closed"
        ].contains(normalizedStatus)
        statusLine = visitStarted ? "In progress" : "Start"
        if isHeldForApproval {
            // Held for the GM from the first frame, not only after the detail
            // fetch: otherwise a live "Start Trip" shows until it lands.
            visitStarted = true
            visitCompletedSuccessfully = true
            statusLine = "Pending Approval"
        }
        isLoadingStart = false
    }

    @MainActor
    private func reconcileCpVisitState() async {
        guard let cpId = clientPlaceVisitId,
              let token = authStore.currentSession?.token,
              let detail = try? await MarketingConvexAPIService.getCpVisitDetail(token: token, id: cpId)
        else { return }

        resolvedJointSummary = detail.joint ?? resolvedJointSummary
        if let workflow = detail.joint?.workflow {
            jointWorkflow = workflow
        }
        // Read-only CP map overlay: who is on this CP, then their tracks.
        // Runs detached so it never delays the trip-state reconcile below.
        cpTripStartedAt = CpStaffTrackPolicy.tripStartedAt(detail, viewerStaffId: viewerStaffId)
        let involved = CpStaffTrackPolicy.involvedStaff(detail)
        if !involved.isEmpty, cpVisitCategory?.lowercased() != "site_visit", !usesAgencyFleetDriverAPI {
            cpInvolvedStaff = involved
            cpInvolvedStaffIds = Set(involved.map(\.staffId))
            if !cpStaffTracksLoaded {
                Task { await loadCpStaffTracks() }
            }
        }
        let actorStaffId = authStore.currentSession?.user.staffId?.nilIfBlank
            ?? authStore.currentSession?.user._id.nilIfBlank
        let actorParticipant = detail.joint?.participants?
            .first(where: { $0.staffId?.nilIfBlank == actorStaffId })
        if let actorParticipant {
            // Never the parent field visit for a participant: that is the
            // owner's trip. The CP id resolves server-side to the actor's leg.
            resolvedVisitId = actorParticipant.fieldVisitId?.nilIfBlank ?? cpId
        } else if let fieldVisitId = detail.fieldVisitId?.nilIfBlank
            ?? detail.fieldVisit?.id?.nilIfBlank {
            resolvedVisitId = fieldVisitId
        }
        let parentIsOwnTrip = jointParentIsOwnTrip(detail, actorStaffId: actorStaffId)

        reconciledCpClientMet = detail.clientMet ?? reconciledCpClientMet
        let persistedOutcome = confirmedCpOutcome(
            status: detail.status, outcome: detail.outcome,
            convertedSiteVisitId: detail.convertedSiteVisitId, convertedBookingId: detail.convertedBookingId
        )
        reconciledCpOutcome = persistedOutcome
        hasConfirmedCpDecision = isCpDecisionCommitted(detail.status)

        if parentIsOwnTrip, let proof = detail.arrivalProof, proof.otpVerifiedAt != nil {
            pendingStorageId = proof.photoStorageId?.nilIfBlank ?? pendingStorageId
            if let lat = proof.gpsLat, let lng = proof.gpsLng {
                verifiedArrivalCoordinate = CLLocationCoordinate2D(latitude: lat, longitude: lng)
                otpLat = lat
                otpLng = lng
            }
        }

        let status = cpOutcomeCaptureStatus(parentStatus: detail.status,
                                           effectiveStatus: resolvedCpStatus(detail, actorStaffId: actorStaffId))
        reconciledStatus = status
        let normalized = status.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        let terminal = [
            "completed", "complete", "done", "closed", "cancelled", "canceled",
            "postponed", "pending_gm_approval"
        ].contains(normalized)
        if !terminal { visitCompletedSuccessfully = false }
        serverOutcomePendingFinalClose = persistedOutcome != nil && !terminal
        if normalized == CpVisitStatusPolicy.jointPendingReview {
            // Outcome sent, reviewer not done. Not complete, and not Start Trip.
            visitStarted = true
            serverOutcomePendingFinalClose = false
            statusLine = "Pending Review"
        } else if normalized == "pending_gm_approval" || normalized == "pending-gm-approval" {
            // Outcome recorded outside the geofence, waiting for the approver.
            // OTP, proof and outcome are done: this had no branch, so the
            // screen counted the trip as not started and offered Start Trip.
            visitStarted = true
            visitCompletedSuccessfully = true
            serverOutcomePendingFinalClose = false
            statusLine = "Pending Approval"
        } else if ["completed", "complete", "done", "closed"].contains(normalized) {
            visitStarted = true
            visitCompletedSuccessfully = true
            serverOutcomePendingFinalClose = false
            statusLine = "Complete"
        } else if ["arrived", "arrival_verified", "arrival-verified", "on_site", "on-site"].contains(normalized) {
            visitStarted = true
            statusLine = "On Site"
        } else if ["in-progress", "in_progress", "ongoing", "started", "active"].contains(normalized) {
            visitStarted = true
            statusLine = "In progress"
        }
    }

    private func resolvedCpStatus(_ detail: CpVisitDetail, actorStaffId: String?) -> String {
        let terminalStatuses: Set<String> = [
            "completed", "complete", "done", "closed", "cancelled", "canceled",
            "postponed", "pending_gm_approval"
        ]
        let cp = detail.status?.nilIfBlank ?? ""
        let server = detail.effectiveStatus?.nilIfBlank ?? ""
        if terminalStatuses.contains(cp.lowercased()) { return cp }
        if terminalStatuses.contains(server.lowercased()) { return server }

        let workflowState = detail.joint?.workflow?.state?
            .trimmingCharacters(in: .whitespacesAndNewlines)
            .lowercased()
            .replacingOccurrences(of: "-", with: "_") ?? ""
        // Checked before any completedAt: submitting completes the owner's field
        // visit, which used to show Complete for both staff mid-review.
        if ["pending_review", "reviewing"].contains(workflowState) {
            return CpVisitStatusPolicy.jointPendingReview
        }

        let actorParticipant = detail.joint?.participants?
            .first(where: { $0.staffId?.nilIfBlank == actorStaffId })
        guard let actorParticipant else {
            if detail.completedAt != nil || detail.fieldVisit?.completedAt != nil { return "completed" }
            let candidates = [detail.fieldVisit?.status?.nilIfBlank ?? "", server, cp]
            let best = candidates.filter { !$0.isEmpty }
                .max { cpStatusRank($0) < cpStatusRank($1) }
                ?? "scheduled"
            if detail.arrivalProof?.otpVerifiedAt != nil && cpStatusRank(best) < 3 { return "arrived" }
            return best
        }

        // Joint participant: their OWN trip only. The CP row's effectiveStatus,
        // fieldVisit and arrivalProof are the owner's, which made the reviewer
        // read in-progress/arrived as soon as the junior started, so they
        // never got Start Trip and submit-review was then rejected.
        if detail.completedAt != nil { return "completed" }
        let parentIsOwnTrip = jointParentIsOwnTrip(detail, actorStaffId: actorStaffId)
        if parentIsOwnTrip && detail.fieldVisit?.completedAt != nil { return "completed" }
        let workflow = detail.joint?.workflow
        let ownTrip: String? = {
            guard let actorStaffId, let workflow else { return nil }
            if workflow.outcomeOwnerStaffId?.nilIfBlank == actorStaffId { return workflow.ownerTripStatus }
            if workflow.reviewerStaffId?.nilIfBlank == actorStaffId { return workflow.reviewerTripStatus }
            return nil
        }()
        var candidates = [actorParticipant.status?.nilIfBlank ?? "", ownTrip?.nilIfBlank ?? ""]
        if parentIsOwnTrip {
            candidates += [detail.fieldVisit?.status?.nilIfBlank ?? "", server, cp]
        }
        let best = candidates.filter { !$0.isEmpty }
            .max { cpStatusRank($0) < cpStatusRank($1) }
            ?? "scheduled"
        if parentIsOwnTrip && detail.arrivalProof?.otpVerifiedAt != nil && cpStatusRank(best) < 3 {
            return "arrived"
        }
        return best
    }

    /// True when the CP row's parent field visit is this participant's own trip.
    private func jointParentIsOwnTrip(_ detail: CpVisitDetail, actorStaffId: String?) -> Bool {
        guard let actorParticipant = detail.joint?.participants?
            .first(where: { $0.staffId?.nilIfBlank == actorStaffId })
        else { return true }
        let legId = actorParticipant.fieldVisitId?.nilIfBlank
        let parentId = detail.fieldVisitId?.nilIfBlank ?? detail.fieldVisit?.id?.nilIfBlank
        if let legId, let parentId { return legId == parentId }
        let ownerId = detail.joint?.workflow?.outcomeOwnerStaffId?.nilIfBlank
        if let ownerId, let actorStaffId { return ownerId == actorStaffId }
        return actorParticipant.workflowRole == "outcome_owner"
    }

    private func cpStatusRank(_ value: String) -> Int {
        switch value.lowercased().replacingOccurrences(of: "-", with: "_") {
        case "completed", "complete", "done", "closed": return 4
        case "arrived", "arrival_verified", "on_site": return 3
        case "in_progress", "ongoing", "started", "active", "enroute", "en_route": return 2
        case "scheduled", "assigned", "pending", "in_progress_cp": return 1
        default: return 0
        }
    }

    private func ensureVisitStarted(startProof: DriverOdometerProof) async {
        isLoadingStart = true
        statusLine = "Starting…"

        let normalizedStatus = normalizedInitialStatus
        let alreadyInFlight = [
            "in-progress",
            "in_progress",
            "ongoing",
            "started",
            "active",
            "arrived",
            "arrival_verified",
            "arrival-verified"
        ].contains(normalizedStatus)
        let alreadyCompleted = ["completed", "complete", "done", "closed"].contains(normalizedStatus)

        do {
            guard !alreadyCompleted else {
                resolvedVisitId = visitIdArg
                visitStarted = true
                isLoadingStart = false
                return
            }
            let token = try requireToken()
            if requiresOpenAttendance && !alreadyInFlight {
                let canStart = await hasOpenAttendanceSession(token: token)
                guard canStart else {
                    throw TripError.message(await AttendanceTrackingGate.tripStartBlockedMessage(token: token))
                }
            }

            // Resolve visit id (create one for ad-hoc trips).
            let effectiveVisitId: String
            if let existing = visitIdArg {
                effectiveVisitId = existing
            } else if let placeId = placeIdArg {
                let df = CachedDateFormatters.formatter("yyyy-MM-dd")
                let today = df.string(from: Date())
                geoAPI.tokenProvider = { token }
                effectiveVisitId = try await geoAPI.createVisit(
                    clientPlaceId: placeId,
                    scheduledDate: today,
                    notes: "Ad-hoc trip started from mobile"
                )
            } else {
                throw TripError.message("Missing visit or place identifier")
            }
            resolvedVisitId = effectiveVisitId

            if !alreadyInFlight {
                geoAPI.tokenProvider = { token }
                let loc = locationManager.currentLocation
                let photoId = try await uploadOdometerPhoto(startProof.image)
                if usesAgencyFleetDriverAPI {
                    _ = try await FleetConvexAPIService.markArrived(
                        token: token,
                        scope: .agency,
                        siteVisitId: effectiveVisitId
                    )
                    _ = try await FleetConvexAPIService.startTrip(
                        token: token,
                        scope: .agency,
                        siteVisitId: effectiveVisitId,
                        startKm: startProof.km,
                        photoIds: [photoId]
                    )
                } else {
                    try await geoAPI.markMmsFleetDriverArrived(siteVisitId: effectiveVisitId)
                    try await geoAPI.startMmsFleetDriverTrip(
                        siteVisitId: effectiveVisitId,
                        photoIds: [photoId],
                        startKm: startProof.km
                    )
                    try await geoAPI.startVisit(
                        visitId: effectiveVisitId,
                        lat: loc?.coordinate.latitude,
                        lng: loc?.coordinate.longitude
                    )
                    await syncMarketingSiteVisitStarted(token: token, siteVisitId: effectiveVisitId)
                }
            }

            driverStartKm = startProof.km
            fleetDriverPhase = "in_progress"
            // Tag the GeoTrack stream with this trip so its points — and so its
            // distance — are attributed to the trip rather than to plain shift
            // time.
            TrackingContextStore.begin(.fleet, refId: effectiveVisitId)
            visitStarted = true
            statusLine = alreadyInFlight ? "In progress" : "On the way"
            isLoadingStart = false
            onTripChanged?()
            await GeoTrackBootstrapCoordinator.shared.sync(reason: "visit-started", force: true)
        } catch {
            startError = error.localizedDescription
            errorMessage = "Failed to start trip: \(error.localizedDescription)"
            isLoadingStart = false
        }
    }

    /// Android parity for field-staff CP visits: validate attendance, start
    /// the CP visit directly, and begin tracking. Odometer/photo capture is
    /// reserved for actual fleet-driver trips.
    private func ensureCpVisitStarted() async {
        guard !isLoadingStart else { return }
        guard !isHeldForApproval else {
            errorMessage = "This visit is waiting for approval"
            return
        }
        isLoadingStart = true
        statusLine = "Starting…"

        let normalizedStatus = normalizedInitialStatus
        let alreadyInFlight = [
            "in-progress", "in_progress", "ongoing", "started", "active",
            "arrived", "arrival_verified", "arrival-verified", "on_site",
            "on-site", "reaching"
        ].contains(normalizedStatus)
        let alreadyCompleted = ["completed", "complete", "done", "closed"].contains(normalizedStatus)

        do {
            guard !alreadyCompleted else {
                resolvedVisitId = visitIdArg
                visitStarted = true
                isLoadingStart = false
                return
            }

            let token = try requireToken()
            if !alreadyInFlight {
                let hasClockedInToday = await AttendanceTrackingGate.isClockedInForToday(token: token)
                guard hasClockedInToday else {
                    throw TripError.message("Please clock in before starting a trip.")
                }
            }

            let effectiveVisitId: String
            if let visitIdArg, !visitIdArg.isEmpty {
                effectiveVisitId = visitIdArg
            } else if let placeIdArg, !placeIdArg.isEmpty {
                let formatter = CachedDateFormatters.formatter("yyyy-MM-dd")
                geoAPI.tokenProvider = { token }
                effectiveVisitId = try await geoAPI.createVisit(
                    clientPlaceId: placeIdArg,
                    scheduledDate: formatter.string(from: Date()),
                    notes: "Ad-hoc trip started from mobile"
                )
            } else {
                throw TripError.message("Missing visit or place identifier")
            }

            resolvedVisitId = effectiveVisitId
            if !alreadyInFlight {
                geoAPI.tokenProvider = { token }
                let location = try await locationManager.freshPreciseLocation()
                try await geoAPI.startVisit(
                    visitId: effectiveVisitId,
                    lat: location.coordinate.latitude,
                    lng: location.coordinate.longitude
                )
            }

            TrackingContextStore.begin(.cp, refId: effectiveVisitId)
            visitStarted = true
            statusLine = "On the way"
            isLoadingStart = false
            onTripChanged?()
            await GeoTrackBootstrapCoordinator.shared.sync(reason: "cp-visit-started", force: true)
            await refreshRouteIfPossible(force: true)
        } catch {
            startError = error.localizedDescription
            errorMessage = "Failed to start trip: \(error.localizedDescription)"
            statusLine = "Start"
            isLoadingStart = false
        }
    }

    private func syncMarketingSiteVisitStarted(token: String, siteVisitId: String) async {
        guard shouldSyncMarketingSiteVisitLifecycle else { return }
        do {
            if isOwnVehicleSiteVisit {
                try await MarketingConvexAPIService.markSiteVisitClientStarted(token: token, id: siteVisitId)
            } else {
                try await MarketingConvexAPIService.markSiteVisitPickedUp(token: token, id: siteVisitId)
            }
        } catch {
            // Keep the existing trip flow working if marketing status was
            // already advanced by another client or backend sync.
        }
    }

    private func syncMarketingSiteVisitArrived(siteVisitId: String) async {
        guard shouldSyncMarketingSiteVisitLifecycle else { return }
        do {
            let token = try requireToken()
            try await MarketingConvexAPIService.markSiteVisitArrivedSite(token: token, id: siteVisitId)
        } catch {
            // Outcome capture should still open if the backend already moved
            // this Site Visit to on-site through another path.
        }
    }

    // MARK: - Arrival flow

    private func onArrivalSwipeConfirmed() {
        guard let _ = resolvedVisitId, visitStarted else {
            errorMessage = "Trip is still starting"
            resetArrivalSwipe()
            return
        }
        guard !arrivalInProgress else { return }
        arrivalInProgress = true
        errorMessage = nil
        capturedImage = nil
        if isFleetDriverMode && !isCpVisit {
            Task { await markFleetDriverOnSite() }
            return
        }
        if isJointCpWorkflow {
            guard let workflow = jointWorkflow else {
                arrivalInProgress = false
                errorMessage = "Joint CP role assignment is unavailable. Refresh the visit."
                resetArrivalSwipe()
                return
            }
            if verifiedJointActorRole(workflow) == "outcome_owner" {
                checkReachingAndAskClientSeen()
            } else {
                arrivalInProgress = false
                errorMessage = jointWaitingMessage(workflow)
                resetArrivalSwipe()
            }
            return
        }
        if isCpVisit {
            checkReachingAndAskClientSeen()
            return
        }
        Task { await requestArrivalOtpThenOpenCamera() }
    }

    @MainActor
    private func markFleetDriverOnSite() async {
        guard let id = resolvedVisitId else {
            arrivalInProgress = false
            resetArrivalSwipe()
            return
        }
        arrivalStatusText = "Updating on-site…"
        do {
            let token = try requireToken()
            geoAPI.tokenProvider = { token }
            if usesAgencyFleetDriverAPI {
                _ = try await FleetConvexAPIService.markOnSite(token: token, scope: .agency, siteVisitId: id)
            } else {
                try await geoAPI.markMmsFleetDriverOnSite(siteVisitId: id)
            }
            fleetDriverPhase = "on_site"
            fleetPickupSecondsRemaining = 60
            beginFleetPickupCountdown()
            statusLine = "On Site"
            arrivalStatusText = nil
            arrivalInProgress = false
            onTripChanged?()
        } catch {
            arrivalStatusText = nil
            arrivalInProgress = false
            errorMessage = "Failed to mark on-site: \(error.localizedDescription)"
            resetArrivalSwipe()
        }
    }

    @MainActor
    private func markFleetDriverPickedFromSite() async {
        guard let id = resolvedVisitId, !arrivalInProgress else { return }
        arrivalInProgress = true
        arrivalStatusText = "Updating return pickup…"
        do {
            let token = try requireToken()
            geoAPI.tokenProvider = { token }
            if usesAgencyFleetDriverAPI {
                _ = try await FleetConvexAPIService.markPickedFromSite(token: token, scope: .agency, siteVisitId: id)
            } else {
                try await geoAPI.markMmsFleetDriverPickedFromSite(siteVisitId: id)
            }
            fleetDriverPhase = "picked_from_site"
            statusLine = "Picked from Site"
            arrivalStatusText = nil
            arrivalInProgress = false
            onTripChanged?()
        } catch {
            arrivalStatusText = nil
            arrivalInProgress = false
            errorMessage = "Failed to mark picked from site: \(error.localizedDescription)"
        }
    }

    private func beginFleetPickupCountdown() {
        Task { @MainActor in
            while fleetPickupSecondsRemaining > 0 && fleetDriverPhase == "on_site" {
                try? await Task.sleep(for: .seconds(1))
                guard !Task.isCancelled else { return }
                fleetPickupSecondsRemaining = max(0, fleetPickupSecondsRemaining - 1)
            }
        }
    }

    private func checkReachingAndAskClientSeen() {
        Task {
            do {
                guard let dest = effectiveDestination else {
                    throw TripLocationError.destinationUnavailable
                }
                let loc = try await locationManager.freshPreciseLocation()
                let directDistance = CLLocation(
                    latitude: loc.coordinate.latitude,
                    longitude: loc.coordinate.longitude
                )
                .distance(from: CLLocation(latitude: dest.latitude, longitude: dest.longitude))
                await refreshRouteIfPossible(force: true)
                let distance = distanceMeters ?? directDistance
                if distance > 300 {
                    arrivalStatusText = nil
                    geofenceDistanceText = formatDistance(distance)
                    geofencePosition = (loc.coordinate.latitude, loc.coordinate.longitude, distance)
                    geofenceReason = ""
                    resetArrivalSwipe()
                    showGeofenceReasonAlert = true
                    return
                }
                arrivalStatusText = nil
                showCpClientSeenSheet = true
            } catch {
                arrivalInProgress = false
                errorMessage = error.localizedDescription
                resetArrivalSwipe()
            }
        }
    }

    /// Persist the approval reason before starting photo/OTP. Letting these writes
    /// race can leave the visit at `arrived` when completion reaches the backend
    /// before its required out-of-geofence reason.
    private func proceedAfterGeofenceReason() {
        let reason = geofenceReason.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !reason.isEmpty else {
            arrivalInProgress = false
            errorMessage = "Add a reason before completing away from the client"
            resetArrivalSwipe()
            return
        }
        guard let token = authStore.currentSession?.token,
              let cpId = clientPlaceVisitId ?? resolvedVisitId else {
            arrivalInProgress = false
            errorMessage = "Visit information is missing. Refresh and retry."
            resetArrivalSwipe()
            return
        }
        arrivalStatusText = "Saving completion reason..."
        Task {
            do {
                try await MarketingConvexAPIService.setCpGeofenceRemark(
                    token: token,
                    id: cpId,
                    remark: reason,
                    lat: geofencePosition?.lat,
                    lng: geofencePosition?.lng,
                    distanceMeters: geofencePosition?.distance
                )
                arrivalStatusText = nil
                showCpClientSeenSheet = true
            } catch {
                arrivalInProgress = false
                arrivalStatusText = nil
                errorMessage = error.localizedDescription
                resetArrivalSwipe()
            }
        }
    }

    private func startCpYesPath() {
        cpNoPathPhotoCapture = false
        capturedImage = nil
        recordClientMetEarly()
        // MMS-279: met the client → the meeting records in the background
        // first; "Complete Trip" stops it, then the arrival photo and OTP.
        if let id = resolvedVisitId, recordsMeetingOnTrip, meetingRecordedForVisit != id,
           !Self.meetingAlreadyRecorded(tripId: id) {
            Task { await startMeetingRecording(id) }
            return
        }
        Task { await requestArrivalOtpThenOpenCamera() }
    }

    @MainActor
    private func startMeetingRecording(_ id: String) async {
        let key = VisitAudioRecorder.cpKey(id)
        guard await VisitAudioRecorder.requestMicPermission() else {
            // Microphone not allowed: carry on without the recording (Android).
            Floater.shared.warning("Microphone is off, so this meeting is not recorded.")
            continueWithoutMeetingRecording(id)
            return
        }
        guard VisitAudioRecorder.shared.start(key: key) else {
            arrivalStatusText = nil
            showMeetingMicBusy = true
            return
        }
        meetingRecording = true
        arrivalInProgress = false
        arrivalStatusText = nil
    }

    private func continueWithoutMeetingRecording(_ id: String) {
        meetingRecordedForVisit = id
        meetingRecording = false
        arrivalInProgress = true
        Task { await requestArrivalOtpThenOpenCamera() }
    }

    /// Complete Trip: stops the recording (it uploads in the background),
    /// then the arrival photo → OTP → outcome.
    private func onCompleteMeetingTripTapped() {
        guard let id = resolvedVisitId else { return }
        if let recording = VisitAudioRecorder.shared.stop(key: VisitAudioRecorder.cpKey(id)) {
            VisitAudioUploads.shared.enqueue(recording, token: authStore.currentSession?.token)
        } else {
            Floater.shared.warning("The meeting recording could not be saved.")
        }
        meetingRecordedForVisit = id
        Self.markMeetingRecorded(tripId: id)
        meetingRecording = false
        arrivalInProgress = true
        Task { await requestArrivalOtpThenOpenCamera() }
    }

    /// A trip whose meeting was already recorded (screen reopened after
    /// Complete Trip): "Yes" goes straight to the photo, never records again.
    private static let recordedTripsKey = "cpMeetingRecordedTrips"

    private static func meetingAlreadyRecorded(tripId: String) -> Bool {
        (UserDefaults.standard.stringArray(forKey: recordedTripsKey) ?? []).contains(tripId)
    }

    private static func markMeetingRecorded(tripId: String) {
        var trips = UserDefaults.standard.stringArray(forKey: recordedTripsKey) ?? []
        guard !trips.contains(tripId) else { return }
        trips.append(tripId)
        UserDefaults.standard.set(Array(trips.suffix(50)), forKey: recordedTripsKey)
    }

    /// After the OTP: "AI suggests …" from the meeting recording, for the
    /// client-meeting CP types (checks every 5 s for up to 2 min).
    private func showCpAiSuggestionWhenReady() {
        guard !cpAiHintShown, CpOutcomeLabels.cpTypeGetsAiOutcomeHint(cpType),
              let cpId = clientPlaceVisitId?.nilIfBlank,
              let token = authStore.currentSession?.token else { return }
        cpAiHintShown = true
        cpAiHintTask = Task {
            for _ in 0..<24 {
                guard !Task.isCancelled else { return }
                var response: CpAiSuggestionResponse?
                do {
                    response = try await MarketingConvexAPIService.getCpAiSuggestion(token: token, id: cpId)
                } catch where MarketingConvexAPIService.isRouteMissing(error) {
                    return
                } catch {
                    response = nil
                }
                if let response, response.success == true {
                    switch response.status {
                    case "disabled", "failed":
                        return
                    case "completed":
                        guard let suggestion = response.suggestion,
                              let label = suggestion.outcomeLabel ?? suggestion.suggestedOutcome else { return }
                        let level = suggestion.confidence.map { " (\($0) confidence)" } ?? ""
                        Floater.shared.info("✨ AI suggests: \(label)\(level). You decide the outcome.")
                        return
                    default:
                        break
                    }
                }
                try? await Task.sleep(for: .seconds(5))
            }
        }
    }

    /// Tells the server the moment the staff says they met the client, so the
    /// web CP flow shows "Did you see the client?: YES" before the OTP. Best
    /// effort and non-blocking: the outcome save records it again, and a
    /// failure here never stops the photo + OTP flow.
    ///
    /// Single-staff CPs only. For a Joint CP the same call also starts that
    /// person's leg and saves an outcome draft, which must stay with the
    /// existing Joint CP workflow.
    private func recordClientMetEarly() {
        guard !isJointCpWorkflow,
              let cpVisitId = clientPlaceVisitId?.nilIfBlank,
              let token = authStore.currentSession?.token
        else { return }
        Task {
            try? await MarketingConvexAPIService.markClientMet(
                token: token,
                request: MarkClientMetRequest(id: cpVisitId, clientMet: true)
            )
        }
    }

    private func startCpNoPath() {
        repairVerifiedArrivalProof = false
        resumeCompletionAfterProofRepair = false
        showOtpSheet = false
        cpNoPathPhotoCapture = true
        capturedImage = nil
        showCamera = true
    }

    @MainActor
    private func refreshJointWorkflow() async {
        guard isJointCpWorkflow,
              let token = authStore.currentSession?.token,
              let cpId = clientPlaceVisitId
        else { return }
        do {
            let snapshot = try await MarketingConvexAPIService.getJointCpWorkflowSnapshot(token: token, id: cpId)
            guard let workflow = snapshot.workflow else { return }
            if let joint = snapshot.visit?.joint {
                resolvedJointSummary = joint
            }
            if (workflow.outcomeOwnerStaffId?.nilIfBlank == nil
                    || workflow.reviewerStaffId?.nilIfBlank == nil),
               let detail = try? await MarketingConvexAPIService.getCpVisitDetail(token: token, id: cpId) {
                resolvedJointSummary = detail.joint
            }
            jointWorkflow = workflow
            if workflow.state == "completed" {
                statusLine = "Complete"
            } else if jointReviewerCanReview(
                        workflow,
                        actorRole: verifiedJointActorRole(workflow)
                      ),
                      !autoOpenedJointReview,
                      !showCpCompletionSheet {
                // Once per screen. Keying on the revision reopened the form on
                // every poll after the reviewer's own edits bumped it.
                autoOpenedJointReview = true
                showJointReviewerRemarks = true
            }
        } catch {
            // Additive endpoint: preserve the live trip on mixed deployments.
        }
    }

    private func requestArrivalOtpThenOpenCamera() async {
        guard let id = resolvedVisitId else {
            arrivalInProgress = false
            resetArrivalSwipe()
            return
        }
        arrivalStatusText = "Checking location..."
        var requestedLocation: CLLocation?
        do {
            let token = try requireToken()
            let loc = try await locationManager.freshPreciseLocation()
            requestedLocation = loc

            geoAPI.tokenProvider = { token }
            let resp = try await geoAPI.requestArrivalOtp(
                visitId: id,
                lat: loc.coordinate.latitude,
                lng: loc.coordinate.longitude
            )
            otpPhoneMasked = resp.contactPhoneMasked
            otpLat = loc.coordinate.latitude
            otpLng = loc.coordinate.longitude
            if specialCpCompletionKind == .giftDistribution {
                // Android captures the gift handover after OTP. Avoid making
                // staff take and upload an extra arrival selfie first.
                pendingStorageId = nil
                arrivalStatusText = nil
                showOtpSheet = true
                return
            }
            arrivalStatusText = "Opening camera..."
            capturedImage = nil
            showCamera = true
        } catch {
            if isAmbiguousNetworkTimeout(error), let loc = requestedLocation {
                // The SMS may already be committed even though its response
                // missed the client deadline. Continue to the entry flow.
                otpPhoneMasked = nil
                otpLat = loc.coordinate.latitude
                otpLng = loc.coordinate.longitude
                if specialCpCompletionKind == .giftDistribution {
                    pendingStorageId = nil
                    arrivalStatusText = nil
                    showOtpSheet = true
                } else {
                    arrivalStatusText = "Opening camera..."
                    capturedImage = nil
                    showCamera = true
                }
                return
            }
            let serverMessage = error.localizedDescription.lowercased()
            if serverMessage.contains("already verified") || serverMessage.contains("finish the outcome") {
                // Android resumes an interrupted CP at the outcome step rather
                // than forcing another location/photo/OTP loop.
                arrivalStatusText = nil
                if isCpVisit,
                   specialCpCompletionKind != .giftDistribution {
                    if let pendingStorageId {
                        await attachLegacyArrivalProofAndResume(storageId: pendingStorageId)
                    } else {
                        repairVerifiedArrivalProof = true
                        capturedImage = nil
                        showCamera = true
                    }
                    return
                }
                await completeVisitAfterOtp(otp: "")
                return
            }
            arrivalInProgress = false
            arrivalStatusText = nil
            errorMessage = error.localizedDescription
            resetArrivalSwipe()
        }
    }

    private func isAmbiguousNetworkTimeout(_ error: Error) -> Bool {
        let value = error as NSError
        return (error as? URLError)?.code == .timedOut
            || (value.domain == NSURLErrorDomain && value.code == URLError.timedOut.rawValue)
    }

    private func uploadPhotoThenShowOtp(image: UIImage) async {
        arrivalStatusText = "Uploading photo…"
        guard let storageId = await uploadProofPhoto(image, next: .showOtp) else { return }
        pendingStorageId = storageId
        arrivalStatusText = nil
        showOtpSheet = true
    }

    /// Uploads a CP proof photo. On failure the photo is KEPT and the staffer
    /// is offered "Retry upload"; every failure used to throw the photo away
    /// and reset the swipe, so on a weak signal staff redid the whole arrival.
    /// Returns nil when the retry prompt has been shown.
    private func uploadProofPhoto(_ image: UIImage, next: PhotoUploadRetry.Next) async -> String? {
        do {
            let token = try requireToken()
            guard let jpeg = await optimizedArrivalImageData(image) else {
                throw TripError.message("Could not encode photo")
            }
            return try await HRConvexAPIService.uploadPhoto(token: token, imageData: jpeg)
        } catch {
            arrivalStatusText = "Photo not uploaded yet"
            photoUploadRetry = PhotoUploadRetry(
                image: image,
                next: next,
                message: "\(error.localizedDescription) Your photo is saved on this phone, so you don't need to take it again."
            )
            return nil
        }
    }

    private func retryPhotoUpload(_ retry: PhotoUploadRetry) async {
        switch retry.next {
        case .showOtp: await uploadPhotoThenShowOtp(image: retry.image)
        case .completeWithoutClient: await uploadPhotoThenCompleteWithoutClient(image: retry.image)
        }
    }

    /// Cancel on the retry prompt: the old failure behaviour.
    private func abandonPhotoUpload(_ retry: PhotoUploadRetry) {
        arrivalInProgress = false
        if retry.next == .completeWithoutClient { cpNoPathPhotoCapture = false }
        arrivalStatusText = nil
        capturedImage = nil
        resetArrivalSwipe()
    }

    private func uploadPhotoThenCompleteWithoutClient(image: UIImage) async {
        guard let id = resolvedVisitId, let cpVisitId = clientPlaceVisitId else {
            arrivalInProgress = false
            cpNoPathPhotoCapture = false
            resetArrivalSwipe()
            return
        }
        arrivalStatusText = "Uploading photo…"
        guard let storageId = await uploadProofPhoto(image, next: .completeWithoutClient) else { return }
        do {
            let token = try requireToken()
            pendingStorageId = storageId

            arrivalStatusText = "Completing visit…"
            try await MarketingConvexAPIService.markClientMet(
                token: token,
                request: MarkClientMetRequest(
                    id: cpVisitId,
                    clientMet: false,
                    clientNoShowReason: "Client not seen"
                )
            )
            pendingCpRevisit = try await MarketingConvexAPIService.setCpVisitOutcome(
                token: token,
                request: SetCpVisitOutcomeRequest(
                    id: cpVisitId,
                    outcome: specialCpCompletionKind?.clientNotSeenOutcome ?? "other",
                    postponeReasons: nil,
                    notes: specialCpCompletionKind?.clientNotSeenNotes ?? "Client not seen",
                    arrivalPhotoStorageId: storageId
                )
            )
            pendingCpTripCompletion = CpTripCompletionPayload(
                clientMet: false,
                outcome: specialCpCompletionKind?.clientNotSeenOutcome ?? "other",
                notes: specialCpCompletionKind?.clientNotSeenNotes ?? "Client not seen",
                postponeReasons: nil,
                followUpDate: nil,
                followUpTime: nil
            )
            cpNoPathPhotoCapture = false
            if isJointCpWorkflow {
                arrivalInProgress = false
                await submitJointCpForReview()
                return
            }
            completeWithClientNotSeenSheet = true
            await completeVisitUsingCorrectFlow(visitId: id)
        } catch {
            arrivalInProgress = false
            cpNoPathPhotoCapture = false
            arrivalStatusText = nil
            errorMessage = error.localizedDescription
            capturedImage = nil
            resetArrivalSwipe()
        }
    }

    private func optimizedArrivalImageData(_ image: UIImage) async -> Data? {
        await Task.detached(priority: .userInitiated) {
            let longest = max(image.size.width, image.size.height)
            // Proof photos are viewed on a phone or web card, not printed.
            // 1024 px / 0.7 keeps faces and text readable at roughly a third
            // of the old 1600 px / 0.8 size — what was timing out on weak uplinks.
            let scale = longest > 0 ? min(1, 1_024 / longest) : 1
            let target = CGSize(width: image.size.width * scale, height: image.size.height * scale)
            let renderer = UIGraphicsImageRenderer(size: target)
            let resized = renderer.image { _ in
                image.draw(in: CGRect(origin: .zero, size: target))
            }
            return resized.jpegData(compressionQuality: 0.7)
        }.value
    }

    private func uploadAndRepairVerifiedArrival(image: UIImage) async {
        arrivalStatusText = "Repairing arrival proof…"
        do {
            let token = try requireToken()
            guard let jpeg = await optimizedArrivalImageData(image) else {
                throw TripError.message("Could not encode photo")
            }
            let storageId = try await HRConvexAPIService.uploadPhoto(token: token, imageData: jpeg)
            pendingStorageId = storageId
            if resumeCompletionAfterProofRepair, let id = resolvedVisitId {
                // Completion-time repair: the outcome is already recorded, so
                // complete directly with the proof attached (the complete
                // endpoint persists arrivalPhotoStorageId) — no replay of the
                // arrival / outcome steps.
                resumeCompletionAfterProofRepair = false
                repairVerifiedArrivalProof = false
                capturedImage = nil
                await completeFieldVisit(visitId: id)
                return
            }
            await attachLegacyArrivalProofAndResume(storageId: storageId)
        } catch {
            resumeCompletionAfterProofRepair = false
            repairVerifiedArrivalProof = false
            arrivalInProgress = false
            arrivalStatusText = nil
            capturedImage = nil
            errorMessage = error.localizedDescription
            resetArrivalSwipe()
        }
    }

    private func attachLegacyArrivalProofAndResume(storageId: String) async {
        guard let id = resolvedVisitId else { return }
        do {
            let token = try requireToken()
            geoAPI.tokenProvider = { token }
            let coordinate = locationManager.currentLocation?.coordinate
            try await geoAPI.completeVisit(
                visitId: id,
                lat: coordinate?.latitude ?? otpLat,
                lng: coordinate?.longitude ?? otpLng,
                remarks: "Arrival verified",
                arrivalPhotoStorageId: storageId
            )
            // Trip over -> drop the trip attribution so later points fall back
            // to plain shift time. AFTER the call, matching Android: a
            // completion that throws leaves the trip open, and its points
            // must keep the trip's tag.
            TrackingContextStore.endTripContext()
            repairVerifiedArrivalProof = false
            arrivalStatusText = nil
            await completeVisitAfterOtp(otp: "")
        } catch {
            repairVerifiedArrivalProof = false
            arrivalInProgress = false
            arrivalStatusText = nil
            errorMessage = "Could not attach arrival selfie: \(error.localizedDescription)"
            resetArrivalSwipe()
        }
    }

    private func completeVisitAfterOtp(otp _: String) async {
        guard let id = resolvedVisitId else { return }
        guard !isHeldForApproval else { return }
        if shouldCollectCpOutcome {
            showCpAiSuggestionWhenReady()
            arrivalStatusText = nil
            if let workflow = jointWorkflow {
                let role = verifiedJointActorRole(workflow)
                if jointReviewerCanReview(workflow, actorRole: role) {
                    showJointReviewerRemarks = true
                } else if jointOutcomeOwnerCanEnterOutcome(workflow, actorRole: role) {
                    showCpCompletionSheet = true
                } else {
                    arrivalInProgress = false
                    errorMessage = jointWaitingMessage(workflow)
                }
                return
            }
            if let specialCpCompletionKind {
                if specialCpCompletionKind == .collection {
                    showCollectionDecision = true
                } else {
                    activeSpecialCpCompletion = specialCpCompletionKind
                }
                return
            }
            showCpCompletionSheet = true
            return
        }
        if !isCpVisit {
            arrivalStatusText = nil
            await syncMarketingSiteVisitArrived(siteVisitId: id)
            showSiteVisitOutcomeSheet = true
            return
        }
        await completeVisitUsingCorrectFlow(visitId: id)
    }

    private func completeVisitAfterCpOutcome() async {
        guard let id = resolvedVisitId else { return }
        await completeVisitUsingCorrectFlow(visitId: id)
    }

    @MainActor
    private func completeVisitAfterSiteVisitOutcome() async {
        guard let id = resolvedVisitId else { return }
        let wasCompleted = visitCompletedSuccessfully
        isSavingSiteVisitOutcome = true
        await completeVisitUsingCorrectFlow(visitId: id)
        guard !wasCompleted, visitCompletedSuccessfully else {
            // Failed, or waiting on the staff (photo proof, driver end proof):
            // hand the screen back exactly as before.
            isSavingSiteVisitOutcome = false
            return
        }
        // Saved. The screen is closing; Home / the Site Visits list show a
        // skeleton on this visit until their reload lands.
        SiteVisitRefreshSignal.post([id, visitIdArg])
    }

    @MainActor
    private func handleCpOutcomeSaved() async {
        guard isJointCpWorkflow, let workflow = jointWorkflow else {
            await completeVisitAfterCpOutcome()
            return
        }
        let actorRole = verifiedJointActorRole(workflow)
        if actorRole == "outcome_owner" {
            await submitJointCpForReview()
        } else if actorRole == "reviewer" {
            try? await Task.sleep(for: .milliseconds(250))
            showJointReviewerRemarks = true
        } else {
            errorMessage = "The backend did not assign your Joint CP workflow role"
        }
    }

    @MainActor
    private func submitJointCpForReview() async {
        guard let workflow = jointWorkflow,
              jointOutcomeOwnerCanEnterOutcome(
                workflow,
                actorRole: verifiedJointActorRole(workflow)
              ) else {
            errorMessage = "Joint CP outcome access is out of sync. Refresh the visit before retrying"
            return
        }
        guard !isJointMutationInProgress,
              let token = authStore.currentSession?.token,
              let cpId = clientPlaceVisitId
        else { return }
        // resolvedVisitId falls back to the CP id when this staff's leg id is
        // unknown. The server validates fieldVisitId as a strict fieldVisits id
        // (ArgumentValidationError otherwise), and it is optional, so omit it.
        let fieldVisitId = resolvedVisitId
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .flatMap { $0.isEmpty || $0 == cpId ? nil : $0 }
        isJointMutationInProgress = true
        arrivalStatusText = "Sending outcome for review..."
        defer {
            isJointMutationInProgress = false
            arrivalStatusText = nil
        }
        // Saving the outcome writes a new draft revision on the server, so the
        // revision cached before the sheet opened is stale and submit-review
        // rejects it ("outcome changed"). Use the revision the save produced.
        let latestWorkflow = try? await MarketingConvexAPIService.getJointCpWorkflow(token: token, id: cpId)
        let expectedRevision = latestWorkflow?.outcomeRevision ?? workflow.outcomeRevision
        do {
            let updated = try await MarketingConvexAPIService.submitJointCpReview(
                token: token,
                request: JointCpSubmitReviewRequest(
                    id: cpId,
                    fieldVisitId: fieldVisitId,
                    lat: verifiedArrivalCoordinate?.latitude,
                    lng: verifiedArrivalCoordinate?.longitude,
                    accuracyMeters: nil,
                    capturedAt: Int64(Date().timeIntervalSince1970 * 1_000),
                    arrivalPhotoStorageId: pendingStorageId,
                    expectedOutcomeRevision: expectedRevision
                ),
                idempotencyKey: UUID().uuidString
            )
            jointWorkflow = updated
            statusLine = "Waiting for review"
            onTripChanged?()
        } catch {
            if let confirmed = try? await MarketingConvexAPIService.getJointCpWorkflow(token: token, id: cpId),
               jointSubmissionWasConfirmed(confirmed, expectedRevision: expectedRevision) {
                jointWorkflow = confirmed
                statusLine = confirmed.state == "completed" ? "Complete" : "Waiting for review"
                onTripChanged?()
            } else {
                errorMessage = error.localizedDescription
            }
        }
    }

    @MainActor
    private func completeJointCpReview(reviewerRemarks: String) async {
        let trimmedRemarks = reviewerRemarks.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmedRemarks.isEmpty else {
            errorMessage = "Review remarks are required"
            return
        }
        guard !isJointMutationInProgress,
              let token = authStore.currentSession?.token,
              let cpId = clientPlaceVisitId
        else {
            errorMessage = "Refresh the submitted outcome before completing"
            return
        }
        isJointMutationInProgress = true
        arrivalStatusText = "Completing Joint CP..."
        defer {
            isJointMutationInProgress = false
            arrivalStatusText = nil
        }
        do {
            if let latest = try? await MarketingConvexAPIService.getJointCpWorkflow(token: token, id: cpId) {
                jointWorkflow = latest
            }
            guard let workflow = jointWorkflow,
                  jointReviewerCanReview(workflow, actorRole: verifiedJointActorRole(workflow)),
                  let revision = workflow.outcomeRevision else {
                throw MarketingAPIError.server("The submitted outcome is not ready for review completion")
            }
            let updated = try await MarketingConvexAPIService.completeJointCpReview(
                token: token,
                request: JointCpCompleteReviewRequest(
                    id: cpId,
                    expectedOutcomeRevision: revision,
                    reviewerRemark: trimmedRemarks
                ),
                idempotencyKey: UUID().uuidString
            )
            guard updated.state == "completed" else {
                throw MarketingAPIError.server("The server did not confirm completion for both Joint CP staff")
            }
            jointWorkflow = updated
            visitCompletedSuccessfully = true
            statusLine = "Complete"
            onTripChanged?()
            dismiss()
        } catch {
            let expectedCreditIDs: [String] = jointWorkflow.map { workflow in
                    let ids = resolvedJointParticipantIDs(workflow)
                    return [ids.owner, ids.reviewer].compactMap { $0 }
                } ?? []
            let expectedCredits = Set(expectedCreditIDs)
            if let confirmed = try? await MarketingConvexAPIService.getJointCpWorkflow(token: token, id: cpId),
               jointCompletionWasConfirmed(confirmed, expectedCredits: expectedCredits) {
                jointWorkflow = confirmed
                visitCompletedSuccessfully = true
                statusLine = "Complete"
                onTripChanged?()
                dismiss()
            } else {
                errorMessage = error.localizedDescription
            }
        }
    }

    private func jointSubmissionWasConfirmed(
        _ workflow: JointCpWorkflow,
        expectedRevision: Int64?
    ) -> Bool {
        let state = workflow.state?.nilIfBlank?.lowercased().replacingOccurrences(of: "-", with: "_")
        guard ["pending_review", "reviewing", "completed"].contains(state ?? "") else { return false }
        // A Joint CP converted to a Site Visit is closed directly, with no
        // submission or review; that is not a confirmed send-for-review.
        if state == "completed",
           workflow.submittedAt == nil,
           workflow.reviewedAt == nil,
           workflow.reviewedByName?.nilIfBlank == nil {
            return false
        }
        guard let expectedRevision else { return true }
        return workflow.outcomeRevision.map { $0 >= expectedRevision } == true
    }

    private func jointCompletionWasConfirmed(
        _ workflow: JointCpWorkflow,
        expectedCredits: Set<String>
    ) -> Bool {
        guard workflow.state?.nilIfBlank?.lowercased() == "completed" else { return false }
        guard let credits = workflow.creditedStaffIds else { return true }
        return Set(credits.compactMap { $0.nilIfBlank }).isSuperset(of: expectedCredits)
    }

    private func finishAfterAtomicCpTerminalOutcome() {
        visitCompletedSuccessfully = true
        arrivalInProgress = false
        arrivalStatusText = nil
        onTripChanged?()
        Task {
            await GeoTrackBootstrapCoordinator.shared.sync(reason: "cp-terminal-outcome", force: true)
        }
        dismiss()
    }

    private var cpRevisitDialogTitle: String {
        pendingCpRevisit?.dialogTitle ?? "Revisit scheduled"
    }

    private var cpRevisitDialogMessage: String {
        pendingCpRevisit?.dialogMessage ?? ""
    }

    /// Android only asks for end-KM/odometer proof in `session.isDriverMode`.
    /// CP and normal field-staff visits finish directly after their outcome.
    private func completeVisitUsingCorrectFlow(visitId id: String) async {
        if isFleetDriverMode && !isCpVisit {
            requestDriverEndProofThenComplete(visitId: id)
        } else {
            await completeFieldVisit(visitId: id)
        }
    }

    private func requestDriverEndProofThenComplete(visitId id: String) {
        pendingCompletionVisitId = id
        arrivalStatusText = nil
        showDriverEndTripSheet = true
    }

    /// Field-staff completion parity with Android `finalizeCompleteVisit()`.
    /// Arrival photo and OTP are already recorded in their dedicated fields;
    /// there is no vehicle odometer step for CP staff.
    private func completeFieldVisit(visitId id: String) async {
        guard !isHeldForApproval else { return }
        if shouldCollectCpOutcome {
            await completeVisitAfterOtp(otp: "")
            return
        }
        let hasPersistedCpOutcome = isCpVisit && (
            pendingCpTripCompletion != nil || reconciledCpOutcome?.nilIfBlank != nil
        )
        if hasPersistedCpOutcome { serverOutcomePendingFinalClose = true }
        arrivalStatusText = "Completing visit…"
        do {
            let token = try requireToken()
            geoAPI.tokenProvider = { token }
            // Arrival location was already freshly verified before OTP. Reuse
            // it here instead of making completion wait for another GPS fix.
            let location = verifiedArrivalCoordinate ?? locationManager.currentLocation?.coordinate
            let completion = try await geoAPI.completeVisit(
                visitId: id,
                lat: location?.latitude ?? otpLat,
                lng: location?.longitude ?? otpLng,
                remarks: "Arrival verified",
                arrivalPhotoStorageId: pendingStorageId,
                clientMet: pendingCpTripCompletion?.clientMet,
                outcome: pendingCpTripCompletion?.outcome,
                outcomeNotes: pendingCpTripCompletion?.notes,
                postponeReasons: pendingCpTripCompletion?.postponeReasons,
                followUpDate: pendingCpTripCompletion?.followUpDate,
                followUpTime: pendingCpTripCompletion?.followUpTime
            )
            // Trip over -> drop the trip attribution so later points fall back
            // to plain shift time. AFTER the call, matching Android: a
            // completion that throws leaves the trip open, and its points
            // must keep the trip's tag.
            TrackingContextStore.endTripContext()
            if pendingCpTripCompletion != nil {
                let confirmed = completion.resolvedCpStatus?.normalizedTripCpMarker
                // Current/legacy handlers confirm the field-visit write with
                // success + fieldVisitId and omit status. That is a valid
                // committed response, matching Android's compatibility rule.
                guard confirmed == nil || ["completed", "pending_gm_approval", "postponed", "cancelled", "canceled"].contains(confirmed ?? "") else {
                    throw TripError.message("The trip was saved, but the CP outcome state was not confirmed. Refresh before retrying.")
                }
            }

            visitCompletedSuccessfully = true
            serverOutcomePendingFinalClose = false
            arrivalStatusText = nil
            arrivalInProgress = false
            onTripChanged?()
            Task {
                await GeoTrackBootstrapCoordinator.shared.sync(reason: "field-visit-completed", force: true)
            }

            let isPendingApproval = completion.resolvedCpStatus?.normalizedTripCpMarker == "pending_gm_approval"
            // MMS-279: the outcome as staff saw it in the picker.
            let outcomeLabel = isCpVisit
                ? CpOutcomeLabels.completedLabel(
                    pendingCpTripCompletion?.outcome ?? reconciledCpOutcome,
                    svFixed: cpVisitCategory?.normalizedTripCpMarker == "sv_cum_cp"
                        || cpType?.normalizedTripCpMarker == "sv_cum_cp"
                )
                : nil
            if isPendingApproval && completeWithClientNotSeenSheet && pendingCpRevisit == nil {
                // Client not met on a Same Area SV's CP: the SV isn't cancelled;
                // the GM confirms it or sends the CP back.
                completeWithClientNotSeenSheet = false
                cpCompletionNotice = .sentToGm
            } else if isPendingApproval, pendingCpRevisit == nil, let outcomeLabel {
                completeWithClientNotSeenSheet = false
                cpCompletionNotice = .outcomeSaved(outcomeLabel)
            } else if isPendingApproval {
                completeWithClientNotSeenSheet = false
                showCpPendingApproval = true
            } else if pendingCpRevisit != nil {
                completeWithClientNotSeenSheet = false
                showCpRevisitConfirmation = true
            } else if completeWithClientNotSeenSheet {
                completeWithClientNotSeenSheet = false
                showCpTripCompletedSheet = true
            } else if let outcomeLabel, completion.resolvedCpStatus != nil, completion.alreadyCompleted != true {
                cpCompletionNotice = .outcomeCompleted(outcomeLabel)
            } else {
                dismiss()
            }
        } catch {
            arrivalStatusText = nil
            if hasPersistedCpOutcome { serverOutcomePendingFinalClose = true }
            let message = Self.cleanServerMessage(error.localizedDescription)
            // The server requires an arrival photo proof and this session has
            // none to attach: `pendingStorageId` is in-memory only, so it is
            // nil whenever the OTP was verified in an earlier session / on
            // another device, or the trip screen was reopened to complete —
            // and some CP kinds skip the arrival selfie entirely. Don't
            // dead-end on the raw error (the reported "CP not able to close"):
            // capture the proof now and complete with it attached, the same
            // repair the arrival step already performs.
            if message.lowercased().contains("photo proof") {
                resumeCompletionAfterProofRepair = true
                repairVerifiedArrivalProof = true
                capturedImage = nil
                arrivalStatusText = "Photo proof required — opening camera…"
                showCamera = true
                return
            }
            arrivalInProgress = false
            errorMessage = "Failed to complete: \(message)"
            resetArrivalSwipe()
        }
    }

    /// The backend wraps thrown errors as "Uncaught Error: <message> at …";
    /// show the sentence, not the wrapper and stack tail.
    private static func cleanServerMessage(_ raw: String) -> String {
        var text = raw
        for prefix in ["Uncaught ConvexError: ", "Uncaught Error: "] where text.hasPrefix(prefix) {
            text = String(text.dropFirst(prefix.count))
        }
        let newline: Character = "\u{0A}"
        return text.split(separator: newline, maxSplits: 1).first.map(String.init)?
            .trimmingCharacters(in: .whitespacesAndNewlines) ?? raw
    }

    private func completeGeoTrackVisit(visitId id: String, endProof: DriverOdometerProof) async {
        arrivalStatusText = "Completing visit…"
        isDriverEndSubmitting = true
        do {
            let token = try requireToken()
            geoAPI.tokenProvider = { token }
            let loc = locationManager.currentLocation
            let odometerPhotoId = try await uploadOdometerPhoto(endProof.image)
            if usesAgencyFleetDriverAPI {
                _ = try await FleetConvexAPIService.endTrip(
                    token: token,
                    scope: .agency,
                    siteVisitId: id,
                    endKm: endProof.km,
                    photoIds: [odometerPhotoId]
                )
            } else {
                try await geoAPI.endMmsFleetDriverTrip(
                    siteVisitId: id,
                    photoIds: [odometerPhotoId],
                    endKm: endProof.km
                )
            }
            // Keep parity with Android by sending the photo id as a dedicated field.
            // The OTP itself is verified before completion, so remarks stay user-readable.
            let remarks = "Arrival verified"
            if !usesAgencyFleetDriverAPI {
                try await geoAPI.completeVisit(
                    visitId: id,
                    lat: loc?.coordinate.latitude,
                    lng: loc?.coordinate.longitude,
                    remarks: remarks,
                    arrivalPhotoStorageId: pendingStorageId
                )
            }
            TrackingContextStore.endTripContext()
            visitCompletedSuccessfully = true
            fleetDriverPhase = "completed"
            arrivalStatusText = nil
            pendingCompletionVisitId = nil
            isDriverEndSubmitting = false
            showDriverEndTripSheet = false
            onTripChanged?()
            if pendingCpRevisit != nil {
                completeWithClientNotSeenSheet = false
                showCpRevisitConfirmation = true
            } else if completeWithClientNotSeenSheet {
                completeWithClientNotSeenSheet = false
                showCpTripCompletedSheet = true
            } else {
                dismiss()
            }
        } catch {
            arrivalStatusText = nil
            arrivalInProgress = false
            isDriverEndSubmitting = false
            errorMessage = "Failed to complete: \(error.localizedDescription)"
            resetArrivalSwipe()
        }
    }

    private func uploadOdometerPhoto(_ image: UIImage) async throws -> String {
        let token = try requireToken()
        guard let jpeg = image.jpegData(compressionQuality: 0.7) else {
            throw TripError.message("Could not encode odometer photo")
        }
        if usesAgencyFleetDriverAPI {
            return try await FleetDispatchAPIService.uploadAgencyPhoto(token: token, data: jpeg)
        }
        return try await HRConvexAPIService.uploadPhoto(token: token, imageData: jpeg)
    }

    private func resetArrivalSwipe() {
        arrivalSwipeResetToken += 1
    }

    // MARK: - Maps + helpers

    private func openDestinationInMaps() {
        if let mapsLink = mapsLink?.nilIfBlank, let url = URL(string: mapsLink) {
            openURL(url)
            return
        }
        guard let dest = effectiveDestination else { return }
        let placemark = MKPlacemark(coordinate: dest)
        let item = MKMapItem(placemark: placemark)
        item.name = placeName
        item.openInMaps(launchOptions: [
            MKLaunchOptionsDirectionsModeKey: MKLaunchOptionsDirectionsModeDriving
        ])
    }

    @MainActor
    private func loadCpStaffTracks() async {
        guard let cpId = clientPlaceVisitId?.nilIfBlank,
              let token = authStore.currentSession?.token,
              !cpInvolvedStaff.isEmpty,
              !cpStaffTracksLoading
        else { return }
        cpStaffTracksLoading = true
        defer { cpStaffTracksLoading = false }
        geoAPI.tokenProvider = { token }
        let previousOrigin = observerStaffOrigin
        let result = await CpStaffTracksLoader.load(
            token: token,
            cpId: cpId,
            involved: cpInvolvedStaff,
            viewerStaffId: viewerStaffId,
            viewerCanViewAllTracking: authStore.hasPermission("attendance.liveTracking"),
            geoAPI: geoAPI
        )
        switch result {
        case .loaded(let tracks):
            let firstLoad = !cpStaffTracksLoaded
            cpStaffTracks = tracks
            cpStaffTracksLoaded = true
            cpStaffTracksHidden = tracks.isEmpty
            if isViewerObserver && (firstLoad || previousOrigin?.latitude != observerStaffOrigin?.latitude
                || previousOrigin?.longitude != observerStaffOrigin?.longitude) {
                frameCpStaffTracks()
            }
        case .forbidden:
            cpStaffTracks = []
            cpStaffTracksLoaded = true
            cpStaffTracksHidden = true
        case .unavailable:
            if !cpStaffTracksLoaded { cpStaffTracksHidden = true }
        }
    }

    /// Legend under the map: each CP staff member with their latest location
    /// and distance travelled, plus a muted "You" row for an observer.
    @ViewBuilder
    private var cpStaffTracksCard: some View {
        if !cpInvolvedStaff.isEmpty, !cpStaffTracksHidden {
            VStack(alignment: .leading, spacing: 10) {
                Text("Staff on this CP")
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(Color.appPrimaryText)
                if !cpStaffTracksLoaded {
                    // Skeleton while the first load runs.
                    ForEach(0..<min(max(cpInvolvedStaff.count, 1), 2), id: \.self) { _ in
                        HStack(spacing: 10) {
                            Circle().fill(Color.appFieldBackground).frame(width: 10, height: 10)
                            VStack(alignment: .leading, spacing: 6) {
                                RoundedRectangle(cornerRadius: 4).fill(Color.appFieldBackground).frame(width: 120, height: 10)
                                RoundedRectangle(cornerRadius: 4).fill(Color.appFieldBackground).frame(width: 190, height: 8)
                            }
                        }
                        .redacted(reason: .placeholder)
                    }
                } else {
                    let now = Date().timeIntervalSince1970 * 1000
                    ForEach(Array(cpStaffTracks.enumerated()), id: \.element.staffId) { index, track in
                        cpStaffLegendRow(
                            color: cpStaffTrackColor(track, index: index),
                            title: track.staffId == viewerStaffId ? "\(track.name) (you)" : track.name,
                            detail: CpStaffTrackRules.locationLabel(
                                lastSeenMs: track.live?.lastSeenMs,
                                trackingActive: track.live?.trackingActive == true,
                                now: now
                            ) + (track.travelLabel.map { " · " + $0 } ?? ""),
                            muted: false,
                            motion: track.motionToShow(now: now)
                        )
                    }
                    if isViewerObserver {
                        cpStaffLegendRow(
                            color: Color.appTertiaryText,
                            title: "You",
                            detail: currentLocation != nil ? "Your location, shown faded for reference" : "Your location is not shown",
                            muted: true
                        )
                    }
                }
            }
            .padding(16)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(Color.appSurface, in: RoundedRectangle(cornerRadius: 18))
            .overlay(
                RoundedRectangle(cornerRadius: 18)
                    .stroke(Color.adaptiveTint(0xEEF0F5), lineWidth: 1)
            )
        }
    }

    private struct CpStaffSegmentItem {
        let id: String
        let coordinates: [CLLocationCoordinate2D]
        let color: Color
        let dashed: Bool
    }

    private var cpStaffSegmentItems: [CpStaffSegmentItem] {
        var items: [CpStaffSegmentItem] = []
        for (index, track) in cpStaffTracks.enumerated() {
            for (segmentIndex, segment) in track.segments.enumerated() where segment.points.count >= 2 {
                items.append(CpStaffSegmentItem(
                    id: "\(track.staffId)-\(segmentIndex)",
                    coordinates: segment.coordinates,
                    color: cpStaffTrackColor(track, index: index),
                    dashed: segment.dashed
                ))
            }
        }
        return items
    }

    private struct CpStaffMarkerItem {
        let id: String
        let title: String
        let coordinate: CLLocationCoordinate2D
        let color: Color
        let stale: Bool
    }

    /// One marker per staff member, at their OWN latest fix. The involved
    /// viewer's own fix is skipped: the blue "You" dot already shows them.
    private var cpStaffMarkerItems: [CpStaffMarkerItem] {
        let now = Date().timeIntervalSince1970 * 1000
        var items: [CpStaffMarkerItem] = []
        for (index, track) in cpStaffTracks.enumerated() {
            guard let live = track.live, isViewerObserver || track.staffId != viewerStaffId else { continue }
            items.append(CpStaffMarkerItem(
                id: track.staffId,
                title: track.name,
                coordinate: live.coordinate,
                color: cpStaffTrackColor(track, index: index),
                stale: track.isStale(now: now)
            ))
        }
        return items
    }

    private func cpStaffMotionColor(_ motion: CpTrackMotion) -> Color {
        switch motion {
        case .moving: return .green
        case .walking: return .blue
        case .idle: return Color.appTertiaryText
        }
    }

    private func cpStaffLegendRow(
        color: Color, title: String, detail: String, muted: Bool, motion: CpTrackMotion? = nil
    ) -> some View {
        HStack(alignment: .center, spacing: 10) {
            Circle().fill(color).frame(width: 10, height: 10)
            VStack(alignment: .leading, spacing: 3) {
                Text(title)
                    .font(.subheadline.weight(.medium))
                    .foregroundStyle(muted ? Color.appTertiaryText : Color.appPrimaryText)
                Text(detail)
                    .font(.caption)
                    .foregroundStyle(muted ? Color.appTertiaryText : Color.appSecondaryText)
            }
            Spacer(minLength: 0)
            // Moving / Walking / Idle, only while this staff member's trip runs.
            if let motion {
                Text(motion.rawValue)
                    .font(.caption2.weight(.semibold))
                    .foregroundStyle(cpStaffMotionColor(motion))
                    .padding(.horizontal, 8)
                    .padding(.vertical, 3)
                    .background(cpStaffMotionColor(motion).opacity(0.14), in: Capsule())
            }
        }
        .opacity(muted ? 0.75 : 1)
    }

    /// Observer view: frame the CP staff (paths + fixes) and the client, not
    /// the viewer's own position.
    private func frameCpStaffTracks() {
        var points: [CLLocationCoordinate2D] = cpStaffTracks.flatMap { track in
            track.segments.flatMap(\.coordinates) + (track.live.map { [$0.coordinate] } ?? [])
        }
        if let dest = effectiveDestination { points.append(dest) }
        guard let first = points.first else { return }
        var minLat = first.latitude, maxLat = first.latitude
        var minLng = first.longitude, maxLng = first.longitude
        for point in points {
            minLat = min(minLat, point.latitude); maxLat = max(maxLat, point.latitude)
            minLng = min(minLng, point.longitude); maxLng = max(maxLng, point.longitude)
        }
        mapPosition = .region(MKCoordinateRegion(
            center: CLLocationCoordinate2D(latitude: (minLat + maxLat) / 2, longitude: (minLng + maxLng) / 2),
            span: MKCoordinateSpan(
                latitudeDelta: (maxLat - minLat) * 1.6 + 0.005,
                longitudeDelta: (maxLng - minLng) * 1.6 + 0.005
            )
        ))
    }

    private func updateMapBounds(currentCoord: CLLocationCoordinate2D) {
        if isViewerObserver {
            frameCpStaffTracks()
            return
        }
        guard let dest = effectiveDestination else {
            mapPosition = .camera(MapCamera(centerCoordinate: currentCoord, distance: 1500))
            return
        }
        guard canShowLiveRoute else {
            mapPosition = .camera(MapCamera(centerCoordinate: dest, distance: 1800))
            routeWarning = "Current GPS is far from destination. Set simulator/device location near the visit to show live route."
            return
        }
        routeWarning = nil
        let midLat = (currentCoord.latitude + dest.latitude) / 2.0
        let midLng = (currentCoord.longitude + dest.longitude) / 2.0
        let latDelta = abs(currentCoord.latitude - dest.latitude) * 1.6 + 0.005
        let lngDelta = abs(currentCoord.longitude - dest.longitude) * 1.6 + 0.005
        mapPosition = .region(MKCoordinateRegion(
            center: CLLocationCoordinate2D(latitude: midLat, longitude: midLng),
            span: MKCoordinateSpan(latitudeDelta: latDelta, longitudeDelta: lngDelta)
        ))
    }

    private var distanceMeters: Double? {
        if let routeInfo { return Double(routeInfo.distanceMeters) }
        return currentDistanceMeters
    }

    private var distanceText: String {
        if isViewerObserver {
            guard let m = observerDistanceMeters else { return "—" }
            return formatDistance(m)
        }
        if let routeInfo { return routeInfo.distanceText }
        guard let m = distanceMeters else { return "—" }
        if m >= 1000 { return String(format: "%.1f km", m / 1000) }
        return "\(Int(m.rounded())) m"
    }

    private var etaText: String {
        if isViewerObserver {
            guard let m = observerDistanceMeters else { return "—" }
            let minutes = Int((m / 500.0).rounded())
            return minutes < 1 ? "<1 min" : "\(minutes) min"
        }
        if let routeInfo { return routeInfo.durationText }
        guard let m = distanceMeters else { return "—" }
        // Rough urban-driving ETA: 30 km/h average (matches Android fallback).
        let minutes = Int((m / 500.0).rounded())
        if minutes < 1 { return "<1 min" }
        return "\(minutes) min"
    }

    private var displayAddress: String {
        if let resolvedAddress, !resolvedAddress.isEmpty { return resolvedAddress }
        if let placeAddress, !placeAddress.isEmpty { return placeAddress }
        return "Address not available"
    }

    private var destinationSummary: String {
        placeAddress?.nilIfBlank ?? placeName.nilIfBlank ?? "Location not set"
    }

    private var cpTypeDisplayLabel: String {
        switch cpType?.normalizedTripCpMarker {
        case "sv_cum_cp": return "SV cum CP"
        case "follow_up": return "Follow-up"
        case "booking_cp": return "Booking CP"
        case "collection_cp": return "Collection CP"
        case "old_client": return "Old Client"
        case "gift_distribution": return "Gift Distribution"
        default:
            return cpVisitCategory?.normalizedTripCpMarker == "sv_cum_cp"
                ? "SV confirmation CP"
                : isCpVisit ? "Direct CP" : "Site Visit"
        }
    }

    private var shouldCollectCpOutcome: Bool {
        isCpVisit && pendingCpTripCompletion == nil && !hasConfirmedCpDecision
    }

    private var specialCpCompletionKind: CpSpecialCompletionKind? {
        CpSpecialCompletionKind(cpType: cpType)
    }

    private var isCpVisit: Bool {
        guard clientPlaceVisitId?.isEmpty == false else { return false }
        return true
    }

    private var isFleetDriverMode: Bool {
        authStore.currentSession?.user.isFleetDriverMode == true
    }

    private var shouldSyncMarketingSiteVisitLifecycle: Bool {
        visitIdArg?.isEmpty == false && !isCpVisit
    }

    private var isOwnVehicleSiteVisit: Bool {
        let markers = [travelMode, vehiclePreference, tripType]
            .compactMap { $0?.normalizedTripCpMarker }
        let ownVehicleMarkers: Set<String> = ["own_vehicle", "own", "self", "self_vehicle"]
        return markers.contains { ownVehicleMarkers.contains($0) }
    }

    private func formatDistance(_ meters: Double) -> String {
        if meters >= 1000 { return String(format: "%.1f km", meters / 1000) }
        return "\(Int(meters.rounded())) m"
    }

    private func refreshRouteIfPossible(force: Bool = false) async {
        guard let current = currentLocation else { return }
        guard let token = try? requireToken() else { return }
        geoAPI.tokenProvider = { token }

        let dest: CLLocationCoordinate2D?
        if let effectiveDestination {
            dest = effectiveDestination
        } else if let address = placeAddress, !address.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            isRouteLoading = true
            let geocode = await directionsClient.geocodeAddress(address)
            resolvedDestination = geocode?.coordinate
            resolvedAddress = geocode?.formattedAddress
            dest = geocode?.coordinate
            updateMapForKnownDestination()
        } else {
            dest = nil
        }

        guard let dest else {
            isRouteLoading = false
            hasAttemptedRouteFetch = false
            return
        }

        guard canShowLiveRoute else {
            routeInfo = nil
            isRouteLoading = false
            hasAttemptedRouteFetch = false
            updateMapForKnownDestination()
            routeWarning = "Current GPS is far from destination. Set simulator/device location near the visit to show live route."
            return
        }
        routeWarning = nil

        let routeKey = "\(Int(current.latitude * 10_000)):\(Int(current.longitude * 10_000)):\(Int(dest.latitude * 10_000)):\(Int(dest.longitude * 10_000))"
        guard force || routeKey != lastRouteKey else {
            isRouteLoading = false
            return
        }
        lastRouteKey = routeKey
        hasAttemptedRouteFetch = true
        isRouteLoading = true
        defer { isRouteLoading = false }

        let fetched = await directionsClient.fetchDriving(origin: current, destination: dest)
        // A cancelled fetch (the screen went away, or a newer fetch replaced
        // this one) is not a route failure. Without this the staff saw "Road
        // route is temporarily unavailable" for a request nobody was waiting on,
        // and the key stayed set so the route was never retried. Mirrors
        // Android's TripNavigationFragment.
        guard !Task.isCancelled else {
            lastRouteKey = nil
            return
        }
        routeInfo = fetched
        updateMapBounds(currentCoord: current)
        routeWarning = routeInfo == nil
            ? "Road route is temporarily unavailable. Try again shortly."
            : nil
    }

    private var statusBadge: String {
        if arrivalInProgress { return "Arriving" }
        if isHeldForApproval {
            return "Pending Approval"
        }
        switch tripProgressStage {
        case .complete: return "Complete"
        case .reached, .reaching: return "Reaching"
        case .started: return "Enroute"
        case .notStarted: return "Start"
        }
    }

    private var tripProgressStage: TripProgressStage {
        let normalizedStatus = normalizedInitialStatus
        if visitCompletedSuccessfully || ["completed", "complete", "done", "closed"].contains(normalizedStatus) {
            return .complete
        }
        if arrivalInProgress {
            return .reached
        }
        if ["arrived", "arrival_verified", "arrival-verified"].contains(normalizedStatus) {
            return .reached
        }
        if visitStarted {
            if let meters = distanceMeters, meters <= 500 {
                return .reaching
            }
            return .started
        }
        return .notStarted
    }

    private var isHeldForApproval: Bool {
        ["pending_gm_approval", "pending-gm-approval"].contains(normalizedInitialStatus)
    }

    private var normalizedInitialStatus: String {
        (reconciledStatus ?? initialStatus ?? "")
            .trimmingCharacters(in: .whitespacesAndNewlines)
            .lowercased()
    }

    private var clientDisplayName: String {
        let formatted = placeName
            .trimmingCharacters(in: .whitespacesAndNewlines)
            .split(separator: " ")
            .map { $0.prefix(1).uppercased() + $0.dropFirst().lowercased() }
            .joined(separator: " ")
        return formatted.isEmpty ? "Client" : formatted
    }

    private var originText: String {
        if isRouteLoading { return "Routing..." }
        if currentLocation != nil { return "Current Location" }
        return "Locating..."
    }

    private var primaryActionTitle: String {
        if isLoadingStart { return "Starting..." }
        if arrivalInProgress { return "Working..." }
        if !hasActiveVisit { return "Start Trip" }
        if isFleetDriverMode && !isCpVisit {
            return fleetDriverPhase == "in_progress" ? "Swipe if Onsite Reached" : "Continue Trip"
        }
        if isCpVisit && tripProgressStage == .reached && shouldCollectCpOutcome {
            return cpOutcomeActionTitle
        }
        // MMS-279: the CP meeting is recorded after this swipe; Complete Trip comes after it.
        return recordsMeetingOnTrip ? "Swipe to Client Place Reached" : "Swipe to Complete Trip"
    }

    /// Every CP type records the meeting once the staff confirms they met the
    /// client. The Joint CP reviewer doesn't meet the client.
    private var recordsMeetingOnTrip: Bool {
        guard isCpVisit, svFlowSupported else { return false }
        if isJointCpWorkflow, let workflow = jointWorkflow, verifiedJointActorRole(workflow) == "reviewer" {
            return false
        }
        return true
    }

    private var cpOutcomeActionTitle: String {
        switch cpType?.normalizedTripCpMarker {
        case "collection_cp": return "Submit Payment Entry"
        case "old_client": return "Add Visit Remarks"
        case "gift_distribution": return "Confirm Gift Distribution"
        default:
            return cpVisitCategory?.normalizedTripCpMarker == "sv_cum_cp" ? "Complete SV details" : "Complete CP details"
        }
    }

    private var statusTextColor: Color {
        switch tripProgressStage {
        case .notStarted: return Color(hex: 0x169B2F)
        case .started, .reaching, .reached: return Color(hex: 0xB54708)
        case .complete: return Color.appSecondaryText
        }
    }

    private var statusBackgroundColor: Color {
        switch tripProgressStage {
        case .notStarted: return Color.adaptiveTint(0xE8F7EC)
        case .started, .reaching, .reached: return Color.adaptiveTint(0xFFF4E5)
        case .complete: return Color.appFieldBackground
        }
    }

    private var statusColor: Color {
        if arrivalInProgress { return .orange }
        switch tripProgressStage {
        case .complete: return .secondary
        case .started, .reaching, .reached: return .green
        case .notStarted: return .gray
        }
    }

    private func requireToken() throws -> String {
        if let token = authStore.currentSession?.token { return token }
        if let token = try KeychainTokenStore().load()?.token { return token }
        throw TripError.message("Not signed in")
    }

    private func hasOpenAttendanceSession(token: String) async -> Bool {
        await AttendanceTrackingGate.hasOpenSessionForToday(token: token)
    }

    private func updateMapForKnownDestination() {
        if let dest = effectiveDestination {
            mapPosition = .camera(MapCamera(centerCoordinate: dest, distance: 1800))
        }
    }
}

private enum TripProgressStage: Int {
    case notStarted = 0
    case started = 1
    case reaching = 2
    case reached = 3
    case complete = 4

    var stateLabel: String {
        switch self {
        case .notStarted: return "Not Started"
        case .started: return "Started"
        case .reaching: return "En Route"
        case .reached: return "Reached"
        case .complete: return "Completed"
        }
    }

    var stateColor: Color {
        self == .notStarted ? Color(hex: 0x8E8E93) : Color(hex: 0x19B900)
    }

    func stepState(for index: Int) -> TripProgressStepState {
        if self == .complete { return .done }
        if index < rawValue { return .done }
        if index == rawValue, rawValue >= 1, rawValue <= 3 { return .active }
        return .inactive
    }
}

private enum TripProgressStepState {
    case done
    case active
    case inactive

    var tint: Color {
        switch self {
        case .done: return Color(hex: 0x19B900)
        case .active: return Color(hex: 0x19B900)
        case .inactive: return Color(hex: 0x8E8E93)
        }
    }

    var iconForeground: Color {
        switch self {
        case .done: return .white
        case .active: return Color(hex: 0x19B900)
        case .inactive: return Color(hex: 0x8E8E93)
        }
    }

    var iconBackground: Color {
        switch self {
        case .done: return Color(hex: 0x19B900)
        case .active: return .white
        case .inactive: return Color.appFieldBackground
        }
    }

    var borderColor: Color {
        switch self {
        case .active: return Color(hex: 0x19B900)
        case .done: return Color(hex: 0x19B900)
        case .inactive: return Color.appSeparator
        }
    }
}

private struct TripProgressStep: View {
    let title: String
    let systemImage: String
    let state: TripProgressStepState

    var body: some View {
        VStack(spacing: 6) {
            ZStack {
                Circle()
                    .fill(state.iconBackground)
                    .frame(width: 32, height: 32)
                    .overlay(Circle().stroke(state.borderColor, lineWidth: state == .active ? 1.4 : 0))
                Image(systemName: systemImage)
                    .font(.system(size: 13, weight: .semibold))
                    .foregroundStyle(state.iconForeground)
            }
            Text(title)
                .font(.system(size: 10, weight: state == .inactive ? .regular : .medium))
                .foregroundStyle(state.tint)
                .lineLimit(1)
                .minimumScaleFactor(0.72)
        }
        .frame(width: 58)
    }
}

private struct TripProgressLine: View {
    let isActive: Bool

    var body: some View {
        Capsule()
            .fill(isActive ? Color(hex: 0x19B900) : Color.appSeparator)
            .frame(height: 2)
            .frame(maxWidth: .infinity)
            .padding(.bottom, 18)
    }
}

private struct SwipeToConfirmTripButton: View {
    let title: String
    let busyTitle: String
    let isBusy: Bool
    let resetToken: Int
    let onConfirm: () -> Void

    @State private var offset: CGFloat = 0
    @State private var isLocked = false

    private let height: CGFloat = 48
    private let inset: CGFloat = 4
    private let thumbSize: CGFloat = 40
    private let confirmThreshold: CGFloat = 0.85

    var body: some View {
        GeometryReader { proxy in
            let travel = max(0, proxy.size.width - thumbSize - inset * 2)
            ZStack(alignment: .leading) {
                Capsule()
                    .fill(Color.appSurface)
                    .overlay(Capsule().stroke(Color.appSeparator, lineWidth: 1))

                Text(isBusy ? busyTitle : title)
                    .frame(maxWidth: .infinity)
                    .font(.system(size: 14, weight: .semibold))
                    .foregroundStyle(Color(hex: 0x19B900))
                    .opacity(isLocked && !isBusy ? 0 : 1.0 - min(offset / max(travel, 1.0), 1.0))

                Image(systemName: "chevron.right.2")
                    .font(.system(size: 13, weight: .bold))
                    .foregroundStyle(Color(hex: 0x19B900))
                    .frame(width: 24, height: 24)
                    .frame(maxWidth: .infinity, alignment: .trailing)
                    .padding(.trailing, 12)
                    .opacity(isBusy ? 0 : 1.0 - min(offset / max(travel, 1.0), 1.0))

                Circle()
                    .fill(Color.appSurface)
                    .frame(width: thumbSize, height: thumbSize)
                    .shadow(color: .black.opacity(0.12), radius: 4, x: 0, y: 2)
                    .overlay(
                        Image(systemName: isBusy ? "hourglass" : "chevron.right.2")
                            .font(.system(size: 13, weight: .bold))
                            .foregroundStyle(Color(hex: 0x19B900))
                    )
                    .padding(.leading, inset)
                    .offset(x: offset)
                    .gesture(
                        DragGesture(minimumDistance: 0)
                            .onChanged { value in
                                guard !isBusy && !isLocked else { return }
                                offset = min(max(value.translation.width, 0), travel)
                            }
                            .onEnded { _ in
                                guard !isBusy && !isLocked else { return }
                                if offset >= travel * confirmThreshold {
                                    isLocked = true
                                    withAnimation(.easeOut(duration: 0.12)) {
                                        offset = travel
                                    }
                                    onConfirm()
                                } else {
                                    withAnimation(.easeOut(duration: 0.18)) {
                                        offset = 0
                                    }
                                }
                            }
                    )
            }
            .onChange(of: resetToken) { _, _ in
                isLocked = false
                withAnimation(.easeOut(duration: 0.16)) {
                    offset = 0
                }
            }
        }
        .frame(height: height)
        .accessibilityLabel(title)
        .accessibilityHint("Swipe right to confirm")
    }
}

// MARK: - Errors

private enum TripError: LocalizedError {
    case message(String)
    var errorDescription: String? {
        switch self { case .message(let m): return m }
    }
}

private enum TripLocationError: LocalizedError {
    case servicesDisabled
    case permissionDenied
    case preciseLocationDisabled
    case fixTimedOut
    case destinationUnavailable
    case outsideArrivalRadius(CLLocationDistance)
    case unavailable(String)

    var errorDescription: String? {
        switch self {
        case .servicesDisabled:
            return "Location Services are off. Turn them on in Settings to continue."
        case .permissionDenied:
            return "Location access is required. Open Settings and allow location while using the app."
        case .preciseLocationDisabled:
            return "Precise Location is required to verify that you are within 500 m of the client."
        case .fixTimedOut:
            return "Could not get a fresh GPS location. Move to open sky and try again."
        case .destinationUnavailable:
            return "The client location is missing. Add an exact map location before completing this visit."
        case .outsideArrivalRadius(let distance):
            if distance >= 1_000 {
                let value = (distance / 1_000).formatted(.number.precision(.fractionLength(1)))
                return "You are \(value) km away. Move within 500 m to complete."
            }
            let value = distance.formatted(.number.precision(.fractionLength(0)))
            return "You are \(value) m away. Move within 500 m to complete."
        case .unavailable(let message):
            return message
        }
    }
}

private struct DriverOdometerProof {
    let km: Double
    let image: UIImage
}

private enum DriverOdometerPhase {
    case start
    case end

    var title: String {
        switch self {
        case .start: return "Todays Start Update"
        case .end: return "Todays End Update"
        }
    }

    var kmTitle: String {
        switch self {
        case .start: return "Start Km *"
        case .end: return "End Trip Km *"
        }
    }

    var helperText: String {
        switch self {
        case .start: return "Enter odometer start details for the trip."
        case .end: return "Enter odometer end details for the trip."
        }
    }

    var photoHelp: String {
        switch self {
        case .start: return "To start request, document dashboard photo from direct vehicle odometer."
        case .end: return "To complete request, document dashboard photo from direct vehicle odometer."
        }
    }

    var photoTitle: String {
        switch self {
        case .start: return "Start Photo *"
        case .end: return "End Photo *"
        }
    }

    var ctaTitle: String {
        "Submit"
    }
}

private struct DriverOdometerSheet: View {
    let phase: DriverOdometerPhase
    let minimumKm: Double?
    let isSubmitting: Bool
    let onSubmit: (DriverOdometerProof) -> Void

    @Environment(\.dismiss) private var dismiss
    @State private var kmText = ""
    @State private var capturedImage: UIImage?
    @State private var showCamera = false
    @State private var errorMessage: String?

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 18) {
                    header
                    kmField
                    photoSection

                    if let errorMessage {
                        Text(errorMessage)
                            .font(.system(size: 12, weight: .medium))
                            .foregroundStyle(Color(hex: 0xB42318))
                    }

                    Button {
                        submit()
                    } label: {
                        HStack {
                            if isSubmitting {
                                ProgressView()
                            }
                            Text(isSubmitting ? "Saving..." : phase.ctaTitle)
                                .font(.system(size: 14, weight: .semibold))
                        }
                        .frame(maxWidth: .infinity, minHeight: 50)
                    }
                    .buttonStyle(.borderedProminent)
                    .controlSize(.large)
                    .disabled(isSubmitting)
                }
                .padding(20)
            }
            .navigationTitle(phase.title)
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Cancel") { dismiss() }
                        .disabled(isSubmitting)
                }
            }
            .interactiveDismissDisabled(isSubmitting)
            .fullScreenCover(isPresented: $showCamera) {
                PunchCameraView(capturedImage: $capturedImage)
                    .ignoresSafeArea()
            }
        }
    }

    private var header: some View {
        HStack(spacing: 12) {
            Image(systemName: "gauge.with.dots.needle.bottom.50percent")
                .font(.system(size: 24, weight: .semibold))
                .foregroundStyle(Color(hex: 0x0B61CA))
                .frame(width: 50, height: 50)
                .background(Color(hex: 0x0B61CA).opacity(0.10), in: Circle())

            VStack(alignment: .leading, spacing: 4) {
                Text(phase.title)
                    .font(.system(size: 18, weight: .semibold))
                    .foregroundStyle(.primary)
                Text(phase.helperText)
                    .font(.system(size: 12))
                    .foregroundStyle(.secondary)
            }
        }
    }

    private var kmField: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text(phase.kmTitle)
                .font(.system(size: 13, weight: .semibold))
                .foregroundStyle(.primary)

            TextField("Enter Details", text: $kmText)
                .keyboardType(.decimalPad)
                .textInputAutocapitalization(.never)
                .padding(.horizontal, 14)
                .frame(height: 48)
                .background(Color.appFieldBackground, in: RoundedRectangle(cornerRadius: 12))
                .overlay(
                    RoundedRectangle(cornerRadius: 12)
                        .stroke(Color.appSeparator, lineWidth: 1)
                )

            if let minimumKm, phase == .end {
                Text("Starting KM: \(formatKm(minimumKm))")
                    .font(.system(size: 11))
                    .foregroundStyle(.secondary)
            }
        }
    }

    private var photoSection: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text(phase.photoTitle)
                .font(.system(size: 13, weight: .semibold))
                .foregroundStyle(.primary)

            Button {
                showCamera = true
            } label: {
                HStack(spacing: 12) {
                    if let capturedImage {
                        Image(uiImage: capturedImage)
                            .resizable()
                            .scaledToFill()
                            .frame(width: 58, height: 58)
                            .clipShape(RoundedRectangle(cornerRadius: 12))
                    } else {
                        Image(systemName: "camera.fill")
                            .font(.system(size: 22, weight: .semibold))
                            .foregroundStyle(Color(hex: 0x0B61CA))
                            .frame(width: 58, height: 58)
                            .background(Color(hex: 0x0B61CA).opacity(0.10), in: RoundedRectangle(cornerRadius: 12))
                    }

                    VStack(alignment: .leading, spacing: 4) {
                        Text(capturedImage == nil ? "Upload Image" : "Retake Image")
                            .font(.system(size: 13, weight: .semibold))
                            .foregroundStyle(.primary)
                        Text(phase.photoHelp)
                            .font(.system(size: 11))
                            .foregroundStyle(.secondary)
                            .fixedSize(horizontal: false, vertical: true)
                    }

                    Spacer()
                    Image(systemName: "chevron.right")
                        .font(.system(size: 13, weight: .semibold))
                        .foregroundStyle(Color.appTertiaryText)
                }
                .padding(12)
                .background(Color.appSurface, in: RoundedRectangle(cornerRadius: 14))
                .overlay(
                    RoundedRectangle(cornerRadius: 14)
                        .stroke(Color.appSeparator, lineWidth: 1)
                )
            }
            .buttonStyle(.plain)
        }
    }

    private func submit() {
        errorMessage = nil
        let trimmed = kmText.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let km = Double(trimmed), km >= 0 else {
            errorMessage = "Please enter a valid \(phase.kmTitle.lowercased())."
            return
        }
        if let minimumKm, phase == .end, km < minimumKm {
            errorMessage = "Ending KM cannot be less than starting KM (\(formatKm(minimumKm)))."
            return
        }
        guard let capturedImage else {
            errorMessage = "Please capture a photo of the odometer."
            return
        }
        onSubmit(DriverOdometerProof(km: km, image: capturedImage))
    }

    private func formatKm(_ km: Double) -> String {
        if km.rounded() == km { return "\(Int(km)) KM" }
        return String(format: "%.1f KM", km)
    }
}

private struct CpClientSeenSheet: View {
    let onYes: () -> Void
    let onNo: () -> Void

    var body: some View {
        VStack(spacing: 18) {
            Capsule()
                .fill(Color.secondary.opacity(0.25))
                .frame(width: 38, height: 5)
                .padding(.top, 8)

            Image(systemName: "person.2.fill")
                .font(.system(size: 28, weight: .semibold))
                .foregroundStyle(Color(hex: 0x0B61CA))
                .frame(width: 60, height: 60)
                .background(Color(hex: 0x0B61CA).opacity(0.10), in: Circle())

            VStack(spacing: 6) {
                Text("Did you meet the client?")
                    .font(.title3.weight(.semibold))

                Text("Confirm whether the client is available at this location before continuing.")
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
                    .multilineTextAlignment(.center)
                    .fixedSize(horizontal: false, vertical: true)
            }
            .padding(.horizontal, 24)

            VStack(spacing: 10) {
                Button(action: onYes) {
                    Label("Yes, client met", systemImage: "checkmark.circle.fill")
                        .font(.headline)
                        .frame(maxWidth: .infinity)
                }
                .buttonStyle(.borderedProminent)
                .controlSize(.large)
                .tint(Color(hex: 0x2DAE12))

                Button(action: onNo) {
                    Label("No, client not available", systemImage: "xmark.circle")
                        .font(.headline)
                        .frame(maxWidth: .infinity)
                }
                .buttonStyle(.bordered)
                .controlSize(.large)
                .tint(Color(hex: 0xB42318))
            }
            .padding(.horizontal, 20)

            Spacer(minLength: 8)
        }
        .frame(maxWidth: .infinity)
        .background(Color(.systemBackground))
    }
}

private struct JointCpReviewerRemarksSheet: View {
    let outcomeSummary: String?
    let isSubmitting: Bool
    let onComplete: (String) -> Void

    @Environment(\.dismiss) private var dismiss
    @State private var remarks = ""
    @State private var showRequiredError = false

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            HStack {
                VStack(alignment: .leading, spacing: 4) {
                    Text("Complete Joint CP")
                        .font(.title3.weight(.semibold))
                    Text("Your review completes the trip for both staff.")
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                }
                Spacer()
                Button { dismiss() } label: {
                    Image(systemName: "xmark")
                        .frame(width: 32, height: 32)
                }
                .buttonStyle(.plain)
                .accessibilityLabel("Close")
            }

            if let outcome = outcomeSummary?.nilIfBlank {
                VStack(alignment: .leading, spacing: 5) {
                    Text("Submitted outcome")
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(.secondary)
                    Text(outcome)
                        .font(.subheadline.weight(.medium))
                }
                .padding(12)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(Color.appFieldBackground, in: RoundedRectangle(cornerRadius: 8))
            }

            Text("Review remarks *")
                .font(.subheadline.weight(.semibold))
            TextEditor(text: $remarks)
                .frame(minHeight: 90)
                .padding(8)
                .background(Color.appFieldBackground, in: RoundedRectangle(cornerRadius: 8))
                .overlay(
                    RoundedRectangle(cornerRadius: 8)
                        .stroke(showRequiredError ? Color.red : Color.appSeparator, lineWidth: 1)
                )
            if showRequiredError {
                Text("Review remarks are required")
                    .font(.caption.weight(.medium))
                    .foregroundStyle(.red)
            }

            Button {
                let value = remarks.trimmingCharacters(in: .whitespacesAndNewlines)
                guard !value.isEmpty else {
                    showRequiredError = true
                    return
                }
                onComplete(value)
            } label: {
                HStack {
                    if isSubmitting { ProgressView().tint(.white) }
                    Text("Complete Joint CP")
                        .font(.headline)
                }
                .frame(maxWidth: .infinity)
                .frame(height: 50)
            }
            .buttonStyle(.borderedProminent)
            .buttonBorderShape(.capsule)
            .tint(Color(hex: 0x1BCA0B))
            .disabled(isSubmitting)
        }
        .padding(20)
        .background(Color.appSurface)
        .presentationDragIndicator(.visible)
    }

}

/// MMS-279: what the CP trip shows once the outcome is saved.
private struct CpCompletionNotice: Identifiable {
    let id = UUID()
    let title: String
    let message: String
    let detail: String?
    let icon: String
    let tint: Color

    static func outcomeCompleted(_ outcome: String) -> CpCompletionNotice {
        CpCompletionNotice(
            title: "Outcome Completed",
            message: "The outcome is recorded and this CP visit is complete.",
            detail: "\(outcome) · Outcome recorded",
            icon: "checkmark.circle.fill",
            tint: Color(hex: 0x2DAE12)
        )
    }

    static func outcomeSaved(_ outcome: String) -> CpCompletionNotice {
        CpCompletionNotice(
            title: "Outcome Saved",
            message: "The outcome is saved and waiting for GM approval.",
            detail: "\(outcome) · Waiting for GM approval",
            icon: "clock.badge.checkmark.fill",
            tint: Color(hex: 0xD97706)
        )
    }

    /// Client not met on a Same Area SV's CP: the GM decides on the SV.
    static let sentToGm = CpCompletionNotice(
        title: "Sent to GM",
        message: "You marked that you did not see the client. The GM will confirm the site visit or send this CP back to you.",
        detail: "Client not seen · Waiting for GM approval",
        icon: "person.badge.clock.fill",
        tint: Color(hex: 0xD97706)
    )
}

private struct CpTripCompletedSheet: View {
    var title = "CP Visit Completed"
    var message = "The client-not-available outcome has been recorded and the trip is closed."
    var detail: String? = nil
    var icon = "checkmark.circle.fill"
    var tint = Color(hex: 0x2DAE12)
    let onBackHome: () -> Void

    var body: some View {
        VStack(spacing: 16) {
            Image(systemName: icon)
                .font(.system(size: 38, weight: .semibold))
                .foregroundStyle(tint)
                .frame(width: 72, height: 72)
                .background(tint.opacity(0.10), in: Circle())
            .padding(.top, 22)

            Text(title)
                .font(.title3.weight(.semibold))

            Text(message)
                .font(.subheadline)
                .foregroundStyle(.secondary)
                .multilineTextAlignment(.center)
                .frame(maxWidth: 280)

            if let detail {
                Text(detail)
                    .font(.system(size: 13, weight: .semibold))
                    .foregroundStyle(tint)
                    .padding(.horizontal, 14)
                    .padding(.vertical, 8)
                    .background(tint.opacity(0.10), in: Capsule())
            }

            Button(action: onBackHome) {
                Label("Back Home", systemImage: "house.fill")
                    .font(.headline)
                    .frame(maxWidth: .infinity)
            }
            .buttonStyle(.borderedProminent)
            .controlSize(.large)
            .tint(Color(hex: 0x2DAE12))
            .padding(.horizontal, 20)
            .padding(.top, 6)

            Spacer(minLength: 0)
        }
        .padding(.bottom, 14)
        .background(Color.appSurface)
    }
}

/// A CP proof photo waiting for its upload to be retried, and what to do
/// once it is uploaded.
private struct PhotoUploadRetry: Identifiable {
    enum Next { case showOtp, completeWithoutClient }
    let id = UUID()
    let image: UIImage
    let next: Next
    let message: String
}

private enum CpSpecialCompletionKind: String, Identifiable {
    case collection
    case oldClient
    case giftDistribution

    init?(cpType: String?) {
        switch cpType.normalizedTripCpMarker {
        case "collection_cp": self = .collection
        case "old_client": self = .oldClient
        case "gift_distribution": self = .giftDistribution
        default: return nil
        }
    }

    var id: String { rawValue }

    var title: String {
        switch self {
        case .collection: return "Payment Entry"
        case .oldClient: return "Old Client Visit"
        case .giftDistribution: return "Gift Distribution"
        }
    }

    var subtitle: String {
        switch self {
        case .collection: return "Submit payment collected from the client."
        case .oldClient: return "Add remarks from the old-client visit."
        case .giftDistribution: return "Confirm the gift handover."
        }
    }

    var primaryTitle: String {
        switch self {
        case .collection: return "Submit Payment"
        case .oldClient: return "Save Remarks"
        case .giftDistribution: return "Confirm Gift"
        }
    }

    var terminalOutcome: String {
        switch self {
        case .collection: return "collection_done"
        case .oldClient: return "old_client_visited"
        case .giftDistribution: return "gift_distributed"
        }
    }

    /// Outcome for the "client not seen" close. Collection must not reuse
    /// terminalOutcome: that recorded "collection_done" for a visit where
    /// nobody was home, so reports showed money collected when none was.
    /// Android sends "not_collected" here; the backend accepts it without a
    /// follow-up date when the client was not met.
    var clientNotSeenOutcome: String {
        switch self {
        case .collection: return "not_collected"
        case .oldClient, .giftDistribution: return terminalOutcome
        }
    }

    var clientNotSeenNotes: String {
        switch self {
        case .collection: return "Collection visit — client not present"
        case .oldClient: return "Old client visit — client not present"
        case .giftDistribution: return "Gift distribution — client not present"
        }
    }
}

private struct SpecialCpCompletionSheet: View {
    @Environment(AuthStore.self) private var authStore
    @Environment(\.dismiss) private var dismiss

    let kind: CpSpecialCompletionKind
    let cpVisitId: String
    let arrivalProofStorageId: String?
    let initialCollectionNotCollected: Bool
    let onTripCompletion: (CpTripCompletionPayload) -> Void
    let onCompleted: (String?, CpRevisitInfo?) -> Void

    @State private var cpVisit: CpVisitDetail?
    @State private var cases: [PostSaleCaseSummary] = []
    @State private var selectedCaseId = ""
    @State private var amount = ""
    @State private var paymentMode = "upi"
    @State private var reference = ""
    @State private var bankName = ""
    @State private var branchName = ""
    @State private var paymentInstrumentDate = Date()
    @State private var remarks = ""
    @State private var oldClientOutcome = "old_client_visited"
    @State private var proofImage: UIImage?
    @State private var collectionProofFile: PostSalesUploadedFile?
    @State private var collectionNotCollected: Bool
    @State private var showProofCamera = false
    @State private var showCollectionProofImporter = false
    @State private var isUploadingCollectionProof = false
    @State private var isLoading = false
    @State private var isSaving = false
    @State private var errorMessage: String?
    // Collection follow-up: when the staff returns to collect a pending balance
    // (nothing collected, or a partial). Defaults to tomorrow.
    @State private var followUpDate =
        Calendar.current.date(byAdding: .day, value: 1, to: Date()) ?? Date()

    init(
        kind: CpSpecialCompletionKind,
        cpVisitId: String,
        arrivalProofStorageId: String?,
        initialCollectionNotCollected: Bool = false,
        onTripCompletion: @escaping (CpTripCompletionPayload) -> Void,
        onCompleted: @escaping (String?, CpRevisitInfo?) -> Void
    ) {
        self.kind = kind
        self.cpVisitId = cpVisitId
        self.arrivalProofStorageId = arrivalProofStorageId
        self.initialCollectionNotCollected = initialCollectionNotCollected
        self.onTripCompletion = onTripCompletion
        self.onCompleted = onCompleted
        _collectionNotCollected = State(initialValue: initialCollectionNotCollected)
    }

    private var selectedCasePending: Double { selectedCase?.balanceAmount ?? 0 }

    private var cpVisitDetailCacheKey: String {
        "marketing.site-visit.detail.\(cpVisitId)"
    }

    private func collectionCasesCacheKey(phone: String) -> String {
        let staffId = authStore.viewer?.subject ?? authStore.currentSession?.user._id ?? "anonymous"
        return "postsales.collection-cases.\(staffId).\(phone)"
    }

    var body: some View {
        VStack(spacing: 0) {
            header

            ScrollView {
                VStack(alignment: .leading, spacing: 14) {
                    if isLoading {
                        ProgressView("Loading details...")
                            .frame(maxWidth: .infinity, minHeight: 120)
                    } else if kind == .collection {
                        collectionFields
                    } else {
                        remarksFields
                    }

                    if let errorMessage {
                        Text(errorMessage)
                            .font(.system(size: 12, weight: .medium))
                            .foregroundStyle(.red)
                            .frame(maxWidth: .infinity, alignment: .leading)
                    }
                }
                .padding(.horizontal, 20)
                .padding(.bottom, 96)
            }

            footer
        }
        .background(Color.appScreenBackground.ignoresSafeArea())
        .task { await load() }
        .fullScreenCover(isPresented: $showProofCamera) {
            PunchCameraView(capturedImage: $proofImage)
        }
        .fileImporter(
            isPresented: $showCollectionProofImporter,
            allowedContentTypes: [.pdf, .jpeg, .png, .webP],
            allowsMultipleSelection: false
        ) { result in
            Task { await importCollectionProof(result) }
        }
        .onChange(of: proofImage) { _, image in
            if image != nil { collectionProofFile = nil }
        }
    }

    private var header: some View {
        HStack(alignment: .top, spacing: 12) {
            VStack(alignment: .leading, spacing: 5) {
                Text(collectionNotCollected ? "Collection not done" : kind.title)
                    .font(.system(size: 22, weight: .bold))
                    .foregroundStyle(.primary)
                Text(
                    collectionNotCollected
                        ? "Choose a follow-up date and close this visit at ₹0."
                        : kind.subtitle
                )
                    .font(.system(size: 13, weight: .medium))
                    .foregroundStyle(.secondary)
            }
            Spacer()
            Button {
                dismiss()
            } label: {
                Image(systemName: "xmark")
                    .font(.system(size: 15, weight: .semibold))
                    .foregroundStyle(.primary)
                    .frame(width: 44, height: 44)
            }
            .buttonStyle(TripGlassCircleButtonStyle())
            .accessibilityLabel("Close")
        }
        .padding(.horizontal, 20)
        .padding(.bottom, 18)
    }

    private var collectionFields: some View {
        VStack(alignment: .leading, spacing: 14) {
            if collectionNotCollected {
                VStack(alignment: .leading, spacing: 8) {
                    Text("Nothing collected")
                        .font(.system(size: 15, weight: .bold))
                        .foregroundStyle(Color(hex: 0xB54708))
                    Text("This visit will close as Not Collected with amount ₹0. Choose when the collection should be followed up.")
                        .font(.system(size: 12, weight: .medium))
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
                .padding(14)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(
                    Color(hex: 0xB54708).opacity(0.10),
                    in: RoundedRectangle(cornerRadius: 14, style: .continuous)
                )

                sheetTextField(
                    "Reason (optional)",
                    text: $remarks,
                    placeholder: "Why was no amount collected?",
                    axis: .vertical
                )
            } else if cases.isEmpty {
                // Amber, not red: an empty lookup is usually recoverable. It
                // can mean the number is stored in a shape the search missed,
                // that the booking sits outside this staff's scope, or that a
                // read-heavy query failed. Saying "no booking exists" as a
                // hard error is what made staff distrust this screen.
                VStack(alignment: .leading, spacing: 10) {
                    Text("No booking found for this client's mobile")
                        .font(.system(size: 14, weight: .semibold))
                        .foregroundStyle(Color(hex: 0xB54708))
                    Text("If the client does have a booking, retry — the lookup can miss a number saved with a country code.")
                        .font(.system(size: 12))
                        .foregroundStyle(Color(hex: 0x92400E))
                        .fixedSize(horizontal: false, vertical: true)

                    Button {
                        Task { await load() }
                    } label: {
                        Label("Retry", systemImage: "arrow.clockwise")
                            .font(.system(size: 13, weight: .semibold))
                            .frame(maxWidth: .infinity)
                            .padding(.vertical, 10)
                    }
                    .buttonStyle(.borderedProminent)
                    .tint(Color(hex: 0xB54708))
                    .disabled(isLoading)
                }
                .padding(14)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(
                    Color(hex: 0xB54708).opacity(0.12),
                    in: RoundedRectangle(cornerRadius: 14, style: .continuous)
                )
            } else {
                VStack(alignment: .leading, spacing: 6) {
                    Text("Booking")
                        .font(.system(size: 13, weight: .semibold))
                        .foregroundStyle(.primary)
                    Menu {
                        ForEach(cases) { item in
                            Button(item.title) {
                                selectedCaseId = item.id
                            }
                        }
                    } label: {
                        pickerRow(selectedCase?.title ?? "Select Booking", subtitle: selectedCase?.subtitle)
                    }
                }
            }

            if !collectionNotCollected {
                sheetTextField("Amount *", text: $amount, placeholder: "Enter amount", keyboard: .decimalPad)

                VStack(alignment: .leading, spacing: 6) {
                    Text("Payment Mode")
                        .font(.system(size: 13, weight: .semibold))
                        .foregroundStyle(.primary)
                    Menu {
                        Picker("Payment Mode", selection: $paymentMode) {
                            ForEach(collectionPaymentModes, id: \.id) { mode in
                                Text(mode.label).tag(mode.id)
                            }
                        }
                    } label: {
                        pickerRow(selectedPaymentModeLabel, subtitle: nil)
                    }
                }

                sheetTextField(
                    paymentReferenceTitle,
                    text: $reference,
                    placeholder: paymentReferencePlaceholder
                )
                if isInstrumentPayment {
                    sheetTextField("Bank Name *", text: $bankName, placeholder: "Enter bank name")
                    sheetTextField("Branch Name *", text: $branchName, placeholder: "Enter branch name")
                    VStack(alignment: .leading, spacing: 6) {
                        Text("Cheque / DD Date *")
                            .font(.system(size: 13, weight: .semibold))
                            .foregroundStyle(.primary)
                        DatePicker(
                            "Cheque / DD Date",
                            selection: $paymentInstrumentDate,
                            displayedComponents: .date
                        )
                        .labelsHidden()
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .padding(.horizontal, 14)
                        .frame(minHeight: 54)
                        .background(Color.appSurface, in: RoundedRectangle(cornerRadius: 14, style: .continuous))
                        .overlay {
                            RoundedRectangle(cornerRadius: 14, style: .continuous)
                                .stroke(Color.appSeparator, lineWidth: 1)
                        }
                    }
                }
                proofCapture(
                    title: "Payment Proof",
                    help: "Capture the receipt, cheque, or transfer confirmation."
                )
                sheetTextField("Notes", text: $remarks, placeholder: "Payment notes", axis: .vertical)
            }

            if let selectedCase {
                Text("Payable \(AppModuleFormatters.rupees(selectedCase.totalAmount ?? 0)) · Paid \(AppModuleFormatters.rupees(selectedCase.approvedCollectedAmount ?? 0)) · Pending \(AppModuleFormatters.rupees(selectedCase.balanceAmount ?? 0))")
                    .font(.system(size: 12, weight: .medium))
                    .foregroundStyle(.secondary)
                    .frame(maxWidth: .infinity, alignment: .leading)
            }

            if needsCollectionFollowUp {
                VStack(alignment: .leading, spacing: 6) {
                Text("Follow-up visit (if a balance remains)")
                    .font(.system(size: 13, weight: .semibold))
                    .foregroundStyle(.primary)
                DatePicker(
                    "Follow-up",
                    selection: $followUpDate,
                    in: Date()...(Calendar.current.date(byAdding: .day, value: 5, to: Date()) ?? Date()),
                    displayedComponents: [.date, .hourAndMinute]
                )
                .labelsHidden()
                .frame(maxWidth: .infinity, alignment: .leading)
                }
            }
        }
    }

    private var remarksFields: some View {
        VStack(alignment: .leading, spacing: 14) {
            if kind == .oldClient {
                VStack(alignment: .leading, spacing: 6) {
                    Text("Outcome")
                        .font(.system(size: 13, weight: .semibold))
                        .foregroundStyle(.primary)
                    Picker("Outcome", selection: $oldClientOutcome) {
                        Text("Visited").tag("old_client_visited")
                        Text("Others").tag("other")
                    }
                    .pickerStyle(.segmented)
                    Text(
                        oldClientOutcome == "other"
                            ? "Add remarks to explain why this Old Client CP is being closed."
                            : "Confirm the Old Client visit and save the staff remarks."
                    )
                    .font(.system(size: 12, weight: .medium))
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
                }
            }
            Text(kind == .giftDistribution ? "Gift handover will be marked completed for this CP visit." : "Remarks are saved against this CP visit.")
                .font(.system(size: 13, weight: .medium))
                .foregroundStyle(.secondary)
                .padding(14)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(Color.appFieldBackground, in: RoundedRectangle(cornerRadius: 14, style: .continuous))
            if kind == .giftDistribution {
                proofCapture(
                    title: "Gift Handover Photo *",
                    help: "Capture the gift being handed to the OTP-verified client."
                )
            }
            sheetTextField(kind == .giftDistribution ? "Notes" : "Remarks *", text: $remarks, placeholder: kind == .giftDistribution ? "Optional handover notes" : "Enter visit remarks", axis: .vertical)
        }
    }

    private func proofCapture(title: String, help: String) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            Text(title)
                .font(.system(size: 13, weight: .semibold))
                .foregroundStyle(.primary)
            Button {
                showProofCamera = true
            } label: {
                HStack(spacing: 12) {
                    if let proofImage {
                        Image(uiImage: proofImage)
                            .resizable()
                            .scaledToFill()
                            .frame(width: 58, height: 58)
                            .clipShape(.rect(cornerRadius: 12))
                    } else {
                        Image(systemName: "camera.fill")
                            .font(.system(size: 22, weight: .semibold))
                            .foregroundStyle(Color(hex: 0x0B61CA))
                            .frame(width: 58, height: 58)
                            .background(Color(hex: 0x0B61CA).opacity(0.10), in: RoundedRectangle(cornerRadius: 12))
                    }
                    VStack(alignment: .leading, spacing: 4) {
                        Text(proofImage == nil ? "Capture photo" : "Retake photo")
                            .font(.system(size: 13, weight: .semibold))
                            .foregroundStyle(.primary)
                        Text(help)
                            .font(.system(size: 11))
                            .foregroundStyle(.secondary)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                    Spacer()
                    Image(systemName: "chevron.right")
                        .foregroundStyle(Color.appTertiaryText)
                }
                .padding(12)
                .background(Color.appSurface, in: RoundedRectangle(cornerRadius: 14))
                .overlay {
                    RoundedRectangle(cornerRadius: 14)
                        .stroke(Color.appSeparator, lineWidth: 1)
                }
            }
            .buttonStyle(.plain)
            if kind == .collection {
                Button {
                    showCollectionProofImporter = true
                } label: {
                    Label("Attach PDF or image", systemImage: "paperclip")
                        .font(.system(size: 13, weight: .semibold))
                }
                .buttonStyle(.bordered)
            }
            if isUploadingCollectionProof {
                ProgressView("Uploading proof...")
                    .font(.caption)
            } else if let collectionProofFile, kind == .collection {
                Label(collectionProofFile.fileName, systemImage: "doc.fill")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
            }
        }
    }

    private var footer: some View {
        VStack(spacing: 10) {
            Divider()
                .overlay(Color.appSeparator)
            Button {
                Task { await submit(notCollected: false) }
            } label: {
                if isSaving {
                    ProgressView()
                        .tint(.white)
                } else {
                    Text(submitTitle)
                }
            }
            // MMS-289: the screen's main action = CTA (brand blue).
            .buttonStyle(.mconnect(.cta))
            .disabled(
                isSaving || isLoading || isUploadingCollectionProof ||
                    (kind == .collection && !collectionNotCollected && selectedCaseId.isEmpty) ||
                    (kind == .collection && !collectionNotCollected && !hasValidCollectionPayment)
            )
            .padding(.horizontal, 24)
        }
        .padding(.vertical, 14)
        .background(Color.appSurface)
    }

    private var submitTitle: String {
        if kind == .collection && collectionNotCollected {
            return "Mark Not Collected"
        }
        if kind == .oldClient && oldClientOutcome == "other" {
            return "Complete with Remarks"
        }
        return kind.primaryTitle
    }

    private var selectedCase: PostSaleCaseSummary? {
        cases.first { $0.id == selectedCaseId }
    }

    private var collectionPaymentModes: [(id: String, label: String)] {
        [
            ("upi", "UPI"),
            ("cash", "Cash"),
            ("neft", "NEFT"),
            ("rtgs", "RTGS"),
            ("cheque", "Cheque"),
            ("dd", "DD"),
            ("bank", "Bank")
        ]
    }

    private var selectedPaymentModeLabel: String {
        collectionPaymentModes.first { $0.id == paymentMode }?.label ?? paymentMode.uppercased()
    }

    private var isCashPayment: Bool { paymentMode == "cash" }

    private var isInstrumentPayment: Bool { paymentMode == "cheque" || paymentMode == "dd" }

    private var paymentReferenceTitle: String {
        if isCashPayment { return "Reference (optional)" }
        if isInstrumentPayment { return "\(selectedPaymentModeLabel) Number *" }
        return "Transaction ID *"
    }

    private var paymentReferencePlaceholder: String {
        if isCashPayment { return "Optional receipt / reference" }
        if isInstrumentPayment { return "Enter \(selectedPaymentModeLabel) number" }
        return "UTR / transaction reference"
    }

    private var hasValidCollectionPayment: Bool {
        guard (Double(amount) ?? 0) > 0 else { return false }
        if !isCashPayment && reference.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            return false
        }
        if isInstrumentPayment {
            return !bankName.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
                && !branchName.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        }
        return true
    }

    private var needsCollectionFollowUp: Bool {
        guard kind == .collection else { return false }
        if collectionNotCollected { return true }
        guard let amountValue = Double(amount), amountValue > 0 else { return false }
        return selectedCasePending > 0.005 && amountValue < selectedCasePending - 0.005
    }

    private func pickerRow(_ title: String, subtitle: String?) -> some View {
        HStack(spacing: 10) {
            VStack(alignment: .leading, spacing: 2) {
                Text(title)
                    .font(.system(size: 14, weight: .semibold))
                    .foregroundStyle(.primary)
                    .lineLimit(1)
                if let subtitle, !subtitle.isEmpty {
                    Text(subtitle)
                        .font(.system(size: 11, weight: .medium))
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                }
            }
            Spacer()
            Image(systemName: "chevron.down")
                .font(.system(size: 13, weight: .bold))
                .foregroundStyle(.secondary)
        }
        .padding(.horizontal, 14)
        .frame(height: 54)
        .background(Color.appSurface, in: RoundedRectangle(cornerRadius: 14, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 14, style: .continuous)
                .stroke(Color.appSeparator, lineWidth: 1)
        )
    }

    private func sheetTextField(
        _ title: String,
        text: Binding<String>,
        placeholder: String,
        keyboard: UIKeyboardType = .default,
        axis: Axis = .horizontal
    ) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            Text(title)
                .font(.system(size: 13, weight: .semibold))
                .foregroundStyle(.primary)
            TextField(placeholder, text: text, axis: axis)
                .font(.system(size: 15, weight: .medium))
                .keyboardType(keyboard)
                .lineLimit(axis == .vertical ? 3...5 : 1...1)
                .padding(.horizontal, 14)
                .padding(.vertical, axis == .vertical ? 12 : 0)
                .frame(minHeight: axis == .vertical ? 92 : 54, alignment: axis == .vertical ? .top : .center)
                .background(Color.appSurface, in: RoundedRectangle(cornerRadius: 14, style: .continuous))
                .overlay(
                    RoundedRectangle(cornerRadius: 14, style: .continuous)
                        .stroke(Color.appSeparator, lineWidth: 1)
                )
        }
    }

    @MainActor
    private func load() async {
        // The No path does not need client booking data. Keep it instant and
        // show only follow-up date + optional reason.
        if kind == .collection && collectionNotCollected { return }
        guard !isLoading else { return }
        guard let token = authStore.currentSession?.token else { return }

        if cpVisit == nil,
           let cachedDetail = LocalCache.get(cpVisitDetailCacheKey, as: CpVisitDetail.self) {
            cpVisit = cachedDetail
            restoreCachedCollectionCases(from: cachedDetail)
        }

        isLoading = cpVisit == nil || (kind == .collection && cases.isEmpty)
        defer { isLoading = false }
        do {
            let detail = try await MarketingConvexAPIService.getCpVisitDetail(token: token, id: cpVisitId)
            cpVisit = detail
            LocalCache.put(cpVisitDetailCacheKey, detail)
            guard kind == .collection, !collectionNotCollected else { return }
            let phone = collectionPhone(from: detail)
            guard let phone else {
                errorMessage = "Client mobile is missing for payment collection."
                return
            }
            cases = try await PostSalesConvexAPIService.getCasesByMobile(token: token, mobile: phone)
            LocalCache.put(collectionCasesCacheKey(phone: phone), cases)
            // An empty `cases` used to CLOSE the CP as "rejected - client has
            // no confirmed booking", automatically and irreversibly. An empty
            // list is not proof of that: it also happens when the lookup is
            // scoped away from this staff, when the number is stored in a
            // shape the search missed, or when a read-heavy query fails. Field
            // staff reported exactly that - a real booking, and a CP closed out
            // from under them.
            //
            // Now it simply stays empty, which drives the recoverable notice in
            // collectionFields, and the staff decides.
            if let first = cases.first,
               !cases.contains(where: { $0.id == selectedCaseId }) {
                selectedCaseId = first.id
            }
        } catch {
            if cpVisit == nil || (kind == .collection && cases.isEmpty) {
                errorMessage = error.localizedDescription
            }
        }
    }

    private func collectionPhone(from detail: CpVisitDetail) -> String? {
        [
            detail.client?.mobileNumber,
            detail.lead?.mobileNumber,
            detail.clientPlace?.contactPhone
        ]
        .compactMap { $0 }
        .map(AppModuleFormatters.normalizePhone)
        .first { $0.count == 10 }
    }

    @MainActor
    private func restoreCachedCollectionCases(from detail: CpVisitDetail) {
        guard kind == .collection,
              let phone = collectionPhone(from: detail),
              let cached = LocalCache.get(
                collectionCasesCacheKey(phone: phone),
                as: [PostSaleCaseSummary].self
              )
        else { return }
        cases = cached
        if !cached.contains(where: { $0.id == selectedCaseId }) {
            selectedCaseId = cached.first?.id ?? ""
        }
    }

    @MainActor
    private func submit(notCollected: Bool) async {
        guard let token = authStore.currentSession?.token else { return }
        if kind == .oldClient, remarks.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            errorMessage = "Please enter visit remarks."
            return
        }
        if kind == .giftDistribution, proofImage == nil {
            errorMessage = "Capture the gift handover photo."
            return
        }

        let effectiveNotCollected = notCollected || collectionNotCollected
        // Wire values: POSIX (Gregorian, 24-hour) whatever the phone's settings.
        let followUpDateValue = AppModuleFormatters.ymd.string(from: followUpDate)
        let followUpTimeValue = CachedDateFormatters.formatter("HH:mm", posix: true).string(from: followUpDate)

        isSaving = true
        defer { isSaving = false }
        do {
            var notes = remarks.trimmingCharacters(in: .whitespacesAndNewlines)
            var replacementProofId: String?
            var outcome = kind == .oldClient ? oldClientOutcome : kind.terminalOutcome
            var sendFollowUp = false

            if kind == .collection {
                if effectiveNotCollected {
                    outcome = "not_collected"
                    sendFollowUp = true
                    notes = notes.isEmpty ? "Not collected" : "Not collected — \(notes)"
                } else {
                    guard !selectedCaseId.isEmpty else {
                        errorMessage = "Select the booking you collected against."
                        return
                    }
                    guard let amountValue = Double(amount), amountValue > 0 else {
                        errorMessage = "Enter the amount received (greater than zero)."
                        return
                    }
                    let trimmedReference = reference.trimmingCharacters(in: .whitespacesAndNewlines)
                    if !isCashPayment && trimmedReference.isEmpty {
                        errorMessage = "Transaction ID is required (UTR / Cheque / Ref no)."
                        return
                    }
                    let trimmedBankName = bankName.trimmingCharacters(in: .whitespacesAndNewlines)
                    let trimmedBranchName = branchName.trimmingCharacters(in: .whitespacesAndNewlines)
                    if isInstrumentPayment && (trimmedBankName.isEmpty || trimmedBranchName.isEmpty) {
                        errorMessage = "Enter bank, branch and cheque/DD date."
                        return
                    }
                    let paymentProofId: String?
                    if let uploadedProofId = collectionProofFile?.storageId {
                        paymentProofId = uploadedProofId
                    } else {
                        paymentProofId = try await uploadProofIfPresent(token: token)
                    }
                    let submission = try await PostSalesConvexAPIService.submitCollection(
                        token: token,
                        request: SubmitCollectionRequest(
                            cpVisitId: cpVisitId,
                            caseId: selectedCaseId,
                            amount: amountValue,
                            paymentMode: paymentMode,
                            transactionReference: trimmedReference.nilIfEmpty,
                            bankName: isInstrumentPayment ? trimmedBankName.nilIfEmpty : nil,
                            branchName: isInstrumentPayment ? trimmedBranchName.nilIfEmpty : nil,
                            paymentInstrumentDate: isInstrumentPayment ? collectionDateString(paymentInstrumentDate) : nil,
                            proofStorageId: paymentProofId,
                            proofFileName: collectionProofFile?.fileName
                                ?? (paymentProofId == nil ? nil : "cp-collection-proof.jpg"),
                            notes: notes.nilIfEmpty
                        )
                    )
                    sendFollowUp = selectedCasePending > 0.005
                        && amountValue < selectedCasePending - 0.005
                    notes = [
                        "Collection submitted: \(AppModuleFormatters.rupees(amountValue))",
                        submission.reference.isEmpty ? nil : "Receipt: \(submission.reference)",
                        submission.alreadySubmitted ? "Collection was already submitted" : nil,
                        trimmedReference.nilIfEmpty,
                        notes.nilIfEmpty
                    ]
                    .compactMap { $0 }
                    .joined(separator: "\n")
                }
            } else if kind == .giftDistribution {
                replacementProofId = try await uploadProofIfPresent(token: token)
                notes = notes.isEmpty
                    ? "Gift distributed — handover photo attached"
                    : "Gift distributed — handover photo attached\n\(notes)"
            }

            try await MarketingConvexAPIService.markClientMet(
                token: token,
                request: MarkClientMetRequest(id: cpVisitId, clientMet: true)
            )
            let revisit = try await MarketingConvexAPIService.setCpVisitOutcome(
                token: token,
                request: SetCpVisitOutcomeRequest(
                    id: cpVisitId,
                    outcome: outcome,
                    postponeReasons: nil,
                    notes: notes.nilIfEmpty,
                    arrivalPhotoStorageId: kind == .giftDistribution ? replacementProofId : nil,
                    followUpDate: sendFollowUp ? followUpDateValue : nil,
                    followUpTime: sendFollowUp ? followUpTimeValue : nil
                )
            )
            onTripCompletion(
                CpTripCompletionPayload(
                    clientMet: true,
                    outcome: outcome,
                    notes: notes.nilIfEmpty,
                    postponeReasons: nil,
                    followUpDate: sendFollowUp ? followUpDateValue : nil,
                    followUpTime: sendFollowUp ? followUpTimeValue : nil
                )
            )
            onCompleted(replacementProofId, revisit)
            dismiss()
        } catch {
            errorMessage = error.localizedDescription
        }
    }

    private func uploadProofIfPresent(token: String) async throws -> String? {
        guard let proofImage else { return nil }
        guard let data = proofImage.jpegData(compressionQuality: 0.72) else {
            throw TripError.message("Could not encode proof photo")
        }
        return try await HRConvexAPIService.uploadPhoto(token: token, imageData: data)
    }

    @MainActor
    private func importCollectionProof(_ result: Result<[URL], Error>) async {
        guard let token = authStore.currentSession?.token else { return }
        do {
            guard let url = try result.get().first else { return }
            let values = try url.resourceValues(forKeys: [.fileSizeKey])
            let fileSize = values.fileSize ?? 0
            let allowedTypes: Set<UTType> = [.pdf, .jpeg, .png, .webP]
            guard let type = UTType(filenameExtension: url.pathExtension),
                  allowedTypes.contains(type) else {
                errorMessage = "Proof must be PDF, JPG, PNG or WebP."
                return
            }
            guard fileSize <= 10 * 1024 * 1024 else {
                errorMessage = "Proof must be 10 MB or smaller."
                return
            }
            isUploadingCollectionProof = true
            defer { isUploadingCollectionProof = false }
            collectionProofFile = try await PostSalesStorageService.uploadFile(token: token, fileURL: url)
            proofImage = nil
        } catch {
            errorMessage = error.localizedDescription
        }
    }

    private func collectionDateString(_ date: Date) -> String {
        let formatter = DateFormatter()
        formatter.calendar = Calendar(identifier: .gregorian)
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.timeZone = .current
        formatter.dateFormat = "yyyy-MM-dd"
        return formatter.string(from: date)
    }
}

private struct TripGlassCircleButtonStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .background(.ultraThinMaterial, in: Circle())
            .overlay(
                Circle()
                    .fill(configuration.isPressed ? Color.white.opacity(0.28) : Color.white.opacity(0.08))
            )
            .overlay(
                Circle()
                    .stroke(Color.white.opacity(configuration.isPressed ? 0.9 : 0.72), lineWidth: 1)
            )
            .shadow(
                color: .black.opacity(configuration.isPressed ? 0.04 : 0.10),
                radius: configuration.isPressed ? 5 : 12,
                x: 0,
                y: configuration.isPressed ? 2 : 6
            )
            .scaleEffect(configuration.isPressed ? 0.88 : 1)
            .animation(.snappy(duration: 0.18, extraBounce: 0.22), value: configuration.isPressed)
    }
}

private extension Optional where Wrapped == String {
    var normalizedTripCpMarker: String {
        self?
            .trimmingCharacters(in: .whitespacesAndNewlines)
            .lowercased()
            .replacingOccurrences(of: "-", with: "_")
            .replacingOccurrences(of: " ", with: "_")
        ?? ""
    }
}

private extension String {
    var normalizedTripCpMarker: String {
        trimmingCharacters(in: .whitespacesAndNewlines)
            .lowercased()
            .replacingOccurrences(of: "-", with: "_")
            .replacingOccurrences(of: " ", with: "_")
    }

    var nilIfEmpty: String? {
        isEmpty ? nil : self
    }

    var nilIfBlank: String? {
        let value = trimmingCharacters(in: .whitespacesAndNewlines)
        return value.isEmpty ? nil : value
    }
}

// MARK: - Location

@MainActor
@Observable
final class TripLocationManager: NSObject, CLLocationManagerDelegate {
    var currentLocation: CLLocation?
    var authorizationStatus: CLAuthorizationStatus = .notDetermined

    private let manager = CLLocationManager()
    private var pendingLocation: CheckedContinuation<CLLocation, any Error>?
    private var locationTimeoutTask: Task<Void, Never>?

    override init() {
        super.init()
        manager.delegate = self
        manager.desiredAccuracy = kCLLocationAccuracyBest
    }

    func requestLocation() {
        let status = manager.authorizationStatus
        authorizationStatus = status
        if status == .notDetermined {
            manager.requestWhenInUseAuthorization()
        } else if status == .authorizedWhenInUse || status == .authorizedAlways {
            manager.requestLocation()
        }
    }

    var needsSettings: Bool {
        authorizationStatus == .denied
            || authorizationStatus == .restricted
            || (
                (authorizationStatus == .authorizedWhenInUse || authorizationStatus == .authorizedAlways)
                    && manager.accuracyAuthorization == .reducedAccuracy
            )
    }

    func openSettings() {
        guard let url = URL(string: UIApplication.openSettingsURLString) else { return }
        UIApplication.shared.open(url)
    }

    /// Android uses FusedLocationProvider.getCurrentLocation(HIGH_ACCURACY)
    /// before proximity checks. Mirror that behavior by waiting for a fresh,
    /// precise Core Location fix instead of sleeping and reading stale state.
    func freshPreciseLocation() async throws -> CLLocation {
        let status = manager.authorizationStatus
        authorizationStatus = status
        guard status != .denied && status != .restricted else {
            throw TripLocationError.permissionDenied
        }

        if status == .authorizedWhenInUse || status == .authorizedAlways,
           manager.accuracyAuthorization == .reducedAccuracy {
            throw TripLocationError.preciseLocationDisabled
        }

        pendingLocation?.resume(throwing: TripLocationError.unavailable("A newer location request replaced the previous one."))
        pendingLocation = nil
        locationTimeoutTask?.cancel()

        return try await withCheckedThrowingContinuation { continuation in
            pendingLocation = continuation

            if status == .notDetermined {
                manager.requestWhenInUseAuthorization()
            } else {
                manager.requestLocation()
            }

            locationTimeoutTask = Task { [weak self] in
                try? await Task.sleep(for: .seconds(10))
                guard !Task.isCancelled else { return }
                await MainActor.run {
                    guard let self, let pending = self.pendingLocation else { return }
                    self.pendingLocation = nil
                    pending.resume(throwing: TripLocationError.fixTimedOut)
                }
            }
        }
    }

    nonisolated func locationManager(_ manager: CLLocationManager, didUpdateLocations locations: [CLLocation]) {
        guard let loc = locations.last, loc.horizontalAccuracy >= 0 else { return }
        Task { @MainActor in
            currentLocation = loc
            locationTimeoutTask?.cancel()
            locationTimeoutTask = nil
            pendingLocation?.resume(returning: loc)
            pendingLocation = nil
        }
    }

    nonisolated func locationManager(_ manager: CLLocationManager, didFailWithError error: Error) {
        Task { @MainActor in
            locationTimeoutTask?.cancel()
            locationTimeoutTask = nil
            pendingLocation?.resume(throwing: TripLocationError.unavailable(error.localizedDescription))
            pendingLocation = nil
        }
    }

    nonisolated func locationManagerDidChangeAuthorization(_ manager: CLLocationManager) {
        let status = manager.authorizationStatus
        Task { @MainActor in
            authorizationStatus = status
            if status == .authorizedWhenInUse || status == .authorizedAlways {
                if manager.accuracyAuthorization == .reducedAccuracy {
                    locationTimeoutTask?.cancel()
                    locationTimeoutTask = nil
                    pendingLocation?.resume(throwing: TripLocationError.preciseLocationDisabled)
                    pendingLocation = nil
                } else {
                    manager.requestLocation()
                }
            } else if status == .denied || status == .restricted {
                locationTimeoutTask?.cancel()
                locationTimeoutTask = nil
                pendingLocation?.resume(throwing: TripLocationError.permissionDenied)
                pendingLocation = nil
            }
        }
    }
}
