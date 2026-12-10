import AVFoundation
import CoreImage
import CoreMedia
import CoreVideo
import Foundation
import ImageIO
import QuartzCore
import UniformTypeIdentifiers
import Vision

// On-device face capture for Lens enrollment.
//
// Front camera frames (portrait, NOT mirrored) go through Vision: face
// rectangles (rev 3: continuous yaw / pitch / roll), landmarks (eyes, lips,
// nose, pupils) and face-capture quality. A frame only counts when exactly one
// face is level, eyes open, mouth closed, big enough, evenly lit, sharp and
// STILL (motion detector over the last ~400 ms) at the asked pose's angle.
// Nothing is captured automatically: while frames count the snapshot is
// `ready` (shutter enabled) and the best recent good frame is kept; the
// person's shutter tap (`shoot()`) turns that frame into the photo.
//
// Side comes from geometry, not the sign of Vision's yaw: in an unmirrored
// image a head turned to the subject's left puts the nose right of the eye
// midpoint. Magnitude comes from Vision's yaw.

nonisolated enum LensPose: String, CaseIterable, Identifiable, Sendable {
    case straight
    case slightLeft = "slight_left"
    case moreLeft = "more_left"
    case slightRight = "slight_right"
    case moreRight = "more_right"

    var id: String { rawValue }

    /// Every pose the server knows, guided order. The more_* poses are only
    /// here so old five-photo enrollments still show and delete.
    static let guidedOrder: [LensPose] = [.straight, .slightLeft, .moreLeft, .slightRight, .moreRight]

    /// What the shutter flow asks for: straight, left, right.
    static let captureOrder: [LensPose] = LensSelfEnrollRules.capturePoseKeys.compactMap(LensPose.init(rawValue:))

    /// Poses a saved-photos screen shows: the three capture poses, plus an
    /// old more_* pose only while a saved photo of it exists.
    static func displayed(savedPoses: [String?]) -> [LensPose] {
        LensSelfEnrollRules.displayPoseKeys(savedPoses: savedPoses).compactMap(LensPose.init(rawValue:))
    }

    var title: String {
        switch self {
        case .straight: return "Straight"
        case .slightLeft: return "Left"
        case .moreLeft: return "More left"
        case .slightRight: return "Right"
        case .moreRight: return "More right"
        }
    }

    /// Straight, left and right are mandatory (no skip, no "Optional" tag).
    var isRequired: Bool { LensSelfEnrollRules.requiredPoseKeys.contains(rawValue) }

    /// -1 subject's left, +1 subject's right, 0 straight.
    var side: Int {
        switch self {
        case .straight: return 0
        case .slightLeft, .moreLeft: return -1
        case .slightRight, .moreRight: return 1
        }
    }

    /// Ideal head turn in degrees for scoring.
    var idealYaw: Double {
        switch self {
        case .straight: return 0
        case .slightLeft, .slightRight: return 20
        case .moreLeft, .moreRight: return LensSelfEnrollRules.sideTargetYaw
        }
    }

    /// Shutter angles (10 Dec): straight |yaw| <= 8, left / right 12..30
    /// toward that side (LensSelfEnrollRules.shutterFits).
    func fits(yaw: Double, side: Int) -> Bool {
        LensSelfEnrollRules.shutterFits(pose: rawValue, absYaw: yaw, side: side, ease: LensSideEase.shared.degrees)
    }
}

nonisolated enum LensHint: Equatable, Sendable {
    case noFace, multipleFaces, moveCloser, moveBack, centerFace, keepLevel, openEyes, closeMouth
    case tooDark, tooBright, backlight, faceCovered, holdStill, turnLess, turnMore, blurry, turnOtherWay

    var text: String {
        switch self {
        case .noFace: return "Bring your face into the oval"
        case .multipleFaces: return "Only one person in the frame"
        case .moveCloser: return "Move closer"
        case .moveBack: return "Move back a little"
        case .centerFace: return "Centre your face in the oval"
        case .keepLevel: return "Keep your head level"
        case .openEyes: return "Open your eyes"
        case .closeMouth: return "Close your mouth, neutral face"
        case .tooDark: return "Too dark — find more light"
        case .tooBright: return "Too bright — avoid direct light"
        case .backlight: return "Light is behind you — face the light"
        case .faceCovered: return "Remove mask or sunglasses"
        case .holdStill: return "Hold still"
        case .turnLess: return "Turn a little less"
        case .turnMore: return "Turn a little more"
        case .blurry: return "Hold the phone steady"
        case .turnOtherWay: return "Turn the other way"
        }
    }
}

nonisolated struct LensShot: Sendable, Equatable {
    let pose: LensPose
    let jpeg: Data
    let quality: Double      // 0...1 combined score
    let faceWidthPx: Int
}

nonisolated struct LensEngineSnapshot: Sendable {
    var target: LensPose?
    var hint: LensHint?
    var faceFound = false
    var yaw: Double = 0          // signed: negative = subject's left
    /// The live frame passes every check for the current pose: shutter enabled.
    var ready = false
    var captured: [LensPose: LensShot] = [:]
    var justCaptured: LensPose?
    var isFinished = false
}

nonisolated final class LensFaceEngine: NSObject, AVCaptureVideoDataOutputSampleBufferDelegate, @unchecked Sendable {
    enum CameraState: Sendable { case starting, running, denied, unavailable }

    let session = AVCaptureSession()
    private let sessionQueue = DispatchQueue(label: "com.manju.lens.session", qos: .userInitiated)
    private let videoQueue = DispatchQueue(label: "com.manju.lens.video", qos: .userInitiated)
    private let ciContext = CIContext(options: [.useSoftwareRenderer: false])

    // Tunables (contract capture rules).
    // Stillness is time-based (two samples spanning the window), so a slow
    // Vision loop still reaches "still"; limits sit above detector jitter.
    private let stableWindow: Double = 0.40
    /// The shutter stays enabled this long after the last good frame (no flicker).
    private let readyGrace: Double = 0.35
    /// A kept good frame older than this is replaced by the newest good one.
    private let bestMaxAge: Double = 1.0
    private let maxAngleDrift: Double = 6.0
    private let maxCentreDrift: Double = 0.05
    private let minFaceWidthPx: Double = 120
    private let goodFaceWidthPx: Double = 200
    private let maxPitch: Double = 15
    private let maxRoll: Double = 12
    private let minEyeOpenRatio: Double = 0.14
    private let maxMouthOpenRatio: Double = 0.16
    private let minQuality: Double = 0.18
    private let minSharpness: Double = 12

    // State below is touched on videoQueue only.
    private var targets: [LensPose] = LensPose.captureOrder
    private var captured: [LensPose: LensShot] = [:]
    private var history: [(t: Double, yaw: Double, pitch: Double, roll: Double, cx: Double, cy: Double)] = []
    /// Best recent good frame of the current pose, with the face box (normalized,
    /// top-left origin) for the head crop. `ignored`: small background faces
    /// (normalized, top-left) painted over in the crop. `t`: when it was seen.
    private var readyBest: (pose: LensPose, score: Double, image: CGImage, widthPx: Int, face: CGRect, ignored: [CGRect], yaw: Double, t: Double)?
    /// Last time a frame passed every check for the current pose.
    private var lastReadyAt: Double = -.infinity
    /// Latest face reading, for snapshots published outside a frame (shutter tap).
    private var liveFaceFound = false
    private var liveYaw: Double = 0
    private var lastPublish: Double = 0
    private var finished = false

    private let onSnapshot: @MainActor @Sendable (LensEngineSnapshot) -> Void
    private let onCamera: @MainActor @Sendable (CameraState) -> Void

    init(
        onSnapshot: @escaping @MainActor @Sendable (LensEngineSnapshot) -> Void,
        onCamera: @escaping @MainActor @Sendable (CameraState) -> Void
    ) {
        self.onSnapshot = onSnapshot
        self.onCamera = onCamera
        super.init()
    }

    // MARK: Control

    func start() {
        switch AVCaptureDevice.authorizationStatus(for: .video) {
        case .authorized:
            sessionQueue.async { self.configureAndRun() }
        case .notDetermined:
            AVCaptureDevice.requestAccess(for: .video) { granted in
                if granted {
                    self.sessionQueue.async { self.configureAndRun() }
                } else {
                    self.report(.denied)
                }
            }
        default:
            report(.denied)
        }
    }

    func stop() {
        sessionQueue.async {
            if self.session.isRunning { self.session.stopRunning() }
        }
    }

    /// Capture these poses (straight, left, right for a new session, one for a retake).
    func reset(targets: [LensPose]) {
        videoQueue.async {
            self.targets = LensPose.guidedOrder.filter { targets.contains($0) }
            self.captured = [:]
            self.history = []
            self.readyBest = nil
            self.lastReadyAt = -.infinity
            self.finished = false
            self.publish(now: CACurrentMediaTime(), force: true)
        }
    }

    /// Shutter tap: the best recent good frame of the current pose becomes its
    /// photo (same head crop and JPEG as always), then the next pose is asked
    /// for. Ignored unless the pose is ready.
    func shoot() {
        videoQueue.async {
            let now = CACurrentMediaTime()
            guard !self.finished, let pose = self.currentTarget, let best = self.readyBest, best.pose == pose,
                  now - self.lastReadyAt <= self.readyGrace else { return }
            let cropped = self.faceCrop(best.image, face: best.face, ignored: best.ignored, absYaw: best.yaw)
            guard let jpeg = self.jpegData(cropped.image) else { return }
            let faceWidth = Int(Double(best.widthPx) * cropped.scale)
            self.captured[pose] = LensShot(pose: pose, jpeg: jpeg, quality: best.score, faceWidthPx: faceWidth)
            self.readyBest = nil
            self.lastReadyAt = -.infinity
            // The next pose needs its own still moment.
            self.history = []
            self.checkFinished()
            self.publish(now: now, force: true, justCaptured: pose)
        }
    }

    private func report(_ state: CameraState) {
        let handler = onCamera
        Task { @MainActor in handler(state) }
    }

    /// Back camera by default: an admin photographs the staff member. Touched on sessionQueue.
    private var position: AVCaptureDevice.Position = .back

    private func cameraDevice() -> AVCaptureDevice? {
        AVCaptureDevice.default(.builtInWideAngleCamera, for: .video, position: position)
            ?? AVCaptureDevice.default(.builtInWideAngleCamera, for: .video, position: position == .back ? .front : .back)
    }

    private func applyConnectionSettings() {
        for output in session.outputs {
            guard let connection = output.connection(with: .video) else { continue }
            // Upright portrait pixels, not mirrored: what Lens receives.
            if connection.isVideoRotationAngleSupported(90) { connection.videoRotationAngle = 90 }
            if connection.isVideoMirroringSupported {
                connection.automaticallyAdjustsVideoMirroring = false
                connection.isVideoMirrored = false
            }
        }
    }

    /// Flip between the back and front camera; stillness history restarts.
    func switchCamera(toFront front: Bool) {
        sessionQueue.async {
            self.position = front ? .front : .back
            guard !self.session.inputs.isEmpty, let device = self.cameraDevice(),
                  let input = try? AVCaptureDeviceInput(device: device) else { return }
            self.session.beginConfiguration()
            for old in self.session.inputs { self.session.removeInput(old) }
            if self.session.canAddInput(input) { self.session.addInput(input) }
            self.applyConnectionSettings()
            self.session.commitConfiguration()
            if (try? device.lockForConfiguration()) != nil {
                if device.isFocusModeSupported(.continuousAutoFocus) { device.focusMode = .continuousAutoFocus }
                if device.isExposureModeSupported(.continuousAutoExposure) { device.exposureMode = .continuousAutoExposure }
                device.unlockForConfiguration()
            }
            self.videoQueue.async {
                self.history = []
                self.readyBest = nil
                self.lastReadyAt = -.infinity
            }
        }
    }

    private func configureAndRun() {
        if session.inputs.isEmpty {
            guard let device = cameraDevice(),
                  let input = try? AVCaptureDeviceInput(device: device) else {
                report(.unavailable)
                return
            }
            session.beginConfiguration()
            session.sessionPreset = session.canSetSessionPreset(.hd1280x720) ? .hd1280x720 : .high
            guard session.canAddInput(input) else {
                session.commitConfiguration()
                report(.unavailable)
                return
            }
            session.addInput(input)
            let output = AVCaptureVideoDataOutput()
            output.videoSettings = [kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_32BGRA]
            output.alwaysDiscardsLateVideoFrames = true
            output.setSampleBufferDelegate(self, queue: videoQueue)
            if session.canAddOutput(output) { session.addOutput(output) }
            applyConnectionSettings()
            session.commitConfiguration()
            if (try? device.lockForConfiguration()) != nil {
                if device.isFocusModeSupported(.continuousAutoFocus) { device.focusMode = .continuousAutoFocus }
                if device.isExposureModeSupported(.continuousAutoExposure) { device.exposureMode = .continuousAutoExposure }
                device.unlockForConfiguration()
            }
        }
        if !session.isRunning { session.startRunning() }
        report(.running)
    }

    // MARK: Frames

    func captureOutput(_ output: AVCaptureOutput, didOutput sampleBuffer: CMSampleBuffer, from connection: AVCaptureConnection) {
        guard !finished, let pixelBuffer = CMSampleBufferGetImageBuffer(sampleBuffer) else { return }
        let now = CACurrentMediaTime()
        let analysis = analyze(pixelBuffer)
        process(analysis, pixelBuffer: pixelBuffer, now: now)
    }

    private struct Analysis {
        var faceCount = 0
        var yaw: Double = 0          // magnitude, degrees
        var side = 0
        var pitch: Double = 0
        var roll: Double = 0
        var cx: Double = 0.5
        var cy: Double = 0.5
        var widthNorm: Double = 0
        var widthPx: Double = 0
        var rectTopLeft = CGRect.zero // normalized, top-left origin
        /// Small, far faces (< 50% of the main face width): ignored, masked in the crop.
        var ignoredTopLeft: [CGRect] = []
        var eyesOpen = true
        var mouthClosed = true
        var landmarksOK = false
        /// Nose centre lies between the two eye centres (a side view still shows both eyes).
        var noseBetweenEyes = false
        var quality: Double = 0
        var sharpness: Double = 0
        var faceLuma: Double = 128
        var frameLuma: Double = 128
    }

    private func analyze(_ pixelBuffer: CVPixelBuffer) -> Analysis {
        var result = Analysis()
        let width = Double(CVPixelBufferGetWidth(pixelBuffer))
        let height = Double(CVPixelBufferGetHeight(pixelBuffer))
        let handler = VNImageRequestHandler(cvPixelBuffer: pixelBuffer, orientation: .up, options: [:])

        let rectangles = VNDetectFaceRectanglesRequest()
        rectangles.revision = VNDetectFaceRectanglesRequestRevision3
        guard (try? handler.perform([rectangles])) != nil,
              let faces = rectangles.results, !faces.isEmpty else { return result }
        // Main face = the largest box. Faces under half its width are far
        // away (ignored, painted over in the photo); comparable ones still block.
        let boxes = faces.map { observation -> LensFaceBox in
            let b = observation.boundingBox
            return LensFaceBox(x: Double(b.minX), y: Double(1 - b.maxY), width: Double(b.width), height: Double(b.height))
        }
        let choice = LensFaceChoice.choose(boxes)
        guard let mainIndex = choice.main else { return result }
        result.faceCount = choice.peopleCount
        result.ignoredTopLeft = choice.ignored.map {
            CGRect(x: boxes[$0].x, y: boxes[$0].y, width: boxes[$0].width, height: boxes[$0].height)
        }
        let face = faces[mainIndex]

        let box = face.boundingBox
        result.widthNorm = Double(box.width)
        result.widthPx = Double(box.width) * width
        result.rectTopLeft = CGRect(x: box.minX, y: 1 - box.maxY, width: box.width, height: box.height)
        result.cx = Double(box.midX)
        result.cy = Double(1 - box.midY)
        let yawDeg = (face.yaw?.doubleValue ?? 0) * 180 / .pi
        result.pitch = abs((face.pitch?.doubleValue ?? 0) * 180 / .pi)
        result.roll = abs((face.roll?.doubleValue ?? 0) * 180 / .pi)

        let landmarks = VNDetectFaceLandmarksRequest()
        landmarks.revision = VNDetectFaceLandmarksRequestRevision3
        landmarks.inputFaceObservations = [face]
        let quality = VNDetectFaceCaptureQualityRequest()
        quality.inputFaceObservations = [face]
        try? handler.perform([landmarks, quality])
        result.quality = Double(quality.results?.first?.faceCaptureQuality ?? 0)

        let size = CGSize(width: width, height: height)
        if let marks = landmarks.results?.first?.landmarks,
           let leftEye = marks.leftEye?.pointsInImage(imageSize: size),
           let rightEye = marks.rightEye?.pointsInImage(imageSize: size),
           let nose = (marks.nose ?? marks.noseCrest)?.pointsInImage(imageSize: size),
           !leftEye.isEmpty, !rightEye.isEmpty, !nose.isEmpty {
            result.landmarksOK = true
            let eyeA = centroid(leftEye), eyeB = centroid(rightEye)
            let eyeMidX = (eyeA.x + eyeB.x) / 2
            let interocular = max(1, hypot(eyeA.x - eyeB.x, eyeA.y - eyeB.y))
            let noseX = centroid(nose).x
            result.noseBetweenEyes = noseX >= min(eyeA.x, eyeB.x) && noseX <= max(eyeA.x, eyeB.x)
            let offset = Double((noseX - eyeMidX) / interocular)
            // Unmirrored image: nose right of the eyes = turned to subject's left.
            result.side = abs(offset) < 0.03 ? 0 : (offset > 0 ? -1 : 1)
            // Vision's yaw for magnitude; geometry estimate when it's missing.
            let geometric = min(45, asin(min(1, abs(offset) * 1.7)) * 180 / .pi)
            result.yaw = face.yaw == nil ? geometric : abs(yawDeg)
            if result.yaw > 8 && result.side == 0 { result.side = yawDeg < 0 ? 1 : -1 }

            result.eyesOpen = openness(leftEye) >= minEyeOpenRatio && openness(rightEye) >= minEyeOpenRatio
            if let inner = marks.innerLips?.pointsInImage(imageSize: size), inner.count >= 4 {
                result.mouthClosed = openness(inner) <= maxMouthOpenRatio
            }
        } else {
            // No eye/nose landmarks (typical of a real side turn): Vision's yaw
            // still gives the angle and the side.
            result.yaw = abs(yawDeg)
            if result.yaw > 8 { result.side = yawDeg < 0 ? 1 : -1 }
        }

        lumaAndSharpness(pixelBuffer, faceTopLeft: result.rectTopLeft, into: &result)
        return result
    }

    private func centroid(_ points: [CGPoint]) -> CGPoint {
        let sum = points.reduce(CGPoint.zero) { CGPoint(x: $0.x + $1.x, y: $0.y + $1.y) }
        return CGPoint(x: sum.x / CGFloat(points.count), y: sum.y / CGFloat(points.count))
    }

    /// Height / width of a contour's bounding box (eye or inner-lip opening).
    private func openness(_ points: [CGPoint]) -> Double {
        let xs = points.map(\.x), ys = points.map(\.y)
        guard let minX = xs.min(), let maxX = xs.max(), let minY = ys.min(), let maxY = ys.max(), maxX > minX else { return 0 }
        return Double((maxY - minY) / (maxX - minX))
    }

    /// Mean luma of the face and of the frame, and Laplacian variance of the
    /// face (motion blur / focus), sampled on a grid straight from BGRA.
    private func lumaAndSharpness(_ pixelBuffer: CVPixelBuffer, faceTopLeft: CGRect, into result: inout Analysis) {
        CVPixelBufferLockBaseAddress(pixelBuffer, .readOnly)
        defer { CVPixelBufferUnlockBaseAddress(pixelBuffer, .readOnly) }
        guard let base = CVPixelBufferGetBaseAddress(pixelBuffer) else { return }
        let width = CVPixelBufferGetWidth(pixelBuffer)
        let height = CVPixelBufferGetHeight(pixelBuffer)
        let rowBytes = CVPixelBufferGetBytesPerRow(pixelBuffer)
        let bytes = base.assumingMemoryBound(to: UInt8.self)

        func luma(_ x: Int, _ y: Int) -> Double {
            let px = min(max(x, 0), width - 1), py = min(max(y, 0), height - 1)
            let p = bytes + py * rowBytes + px * 4
            return 0.114 * Double(p[0]) + 0.587 * Double(p[1]) + 0.299 * Double(p[2])
        }

        var frameSum = 0.0
        let coarse = 24
        for gy in 0..<coarse {
            for gx in 0..<coarse {
                frameSum += luma(gx * width / coarse + width / (2 * coarse), gy * height / coarse + height / (2 * coarse))
            }
        }
        result.frameLuma = frameSum / Double(coarse * coarse)

        guard faceTopLeft.width > 0 else { return }
        let n = 72
        let fx = faceTopLeft.minX * CGFloat(width), fy = faceTopLeft.minY * CGFloat(height)
        let fw = faceTopLeft.width * CGFloat(width), fh = faceTopLeft.height * CGFloat(height)
        var grid = [Double](repeating: 0, count: n * n)
        var faceSum = 0.0
        for gy in 0..<n {
            for gx in 0..<n {
                let x = Int(fx + fw * (CGFloat(gx) + 0.5) / CGFloat(n))
                let y = Int(fy + fh * (CGFloat(gy) + 0.5) / CGFloat(n))
                let v = luma(x, y)
                grid[gy * n + gx] = v
                faceSum += v
            }
        }
        result.faceLuma = faceSum / Double(n * n)
        var lapSum = 0.0, lapSq = 0.0, count = 0.0
        for gy in 1..<(n - 1) {
            for gx in 1..<(n - 1) {
                let i = gy * n + gx
                let lap = grid[i - 1] + grid[i + 1] + grid[i - n] + grid[i + n] - 4 * grid[i]
                lapSum += lap
                lapSq += lap * lap
                count += 1
            }
        }
        let mean = lapSum / count
        result.sharpness = lapSq / count - mean * mean
    }

    // MARK: Decisions

    private func hint(for a: Analysis) -> LensHint? {
        if a.faceCount == 0 { return .noFace }
        if a.faceCount > 1 { return .multipleFaces }
        if a.widthPx < minFaceWidthPx { return .moveCloser }
        if a.widthNorm > 0.78 { return .moveBack }
        if abs(a.cx - 0.5) > 0.2 || abs(a.cy - 0.45) > 0.22
            || a.rectTopLeft.minY < 0.02 || a.rectTopLeft.maxY > 0.98 { return .centerFace }
        // Turned past the shutter window (30), or turned so far the face no
        // longer shows both eyes with the nose between them: turn less.
        let sideTurn = a.yaw > LensSelfEnrollRules.sideWindowMinYaw
        if LensSelfEnrollRules.shutterNeedsTurnLess(
            absYaw: a.yaw, landmarksOK: a.landmarksOK, noseBetweenEyes: a.noseBetweenEyes
        ) { return .turnLess }
        if !a.landmarksOK { return .faceCovered }
        if a.pitch > maxPitch || a.roll > maxRoll { return .keepLevel }
        if !a.eyesOpen && !sideTurn { return .openEyes }
        if !a.mouthClosed { return .closeMouth }
        if a.faceLuma < 55 { return .tooDark }
        if a.faceLuma > 220 { return .tooBright }
        if a.frameLuma - a.faceLuma > 55 { return .backlight }
        if a.sharpness < minSharpness || a.quality < minQuality { return .blurry }
        return nil
    }

    private func isStill(now: Double) -> Bool {
        // Newest sample at or before the window start anchors the window.
        guard let anchorIndex = history.lastIndex(where: { now - $0.t >= stableWindow }) else { return false }
        let recent = Array(history[anchorIndex...])
        guard recent.count >= 2 else { return false }
        func spread(_ values: [Double]) -> Double { (values.max() ?? 0) - (values.min() ?? 0) }
        return spread(recent.map(\.yaw)) <= maxAngleDrift
            && spread(recent.map(\.pitch)) <= maxAngleDrift
            && spread(recent.map(\.roll)) <= maxAngleDrift
            && spread(recent.map(\.cx)) <= maxCentreDrift
            && spread(recent.map(\.cy)) <= maxCentreDrift
    }

    private var remaining: [LensPose] {
        targets.filter { captured[$0] == nil }
    }

    private var currentTarget: LensPose? { remaining.first }

    private func process(_ a: Analysis, pixelBuffer: CVPixelBuffer, now: Double) {
        var liveHint = hint(for: a)
        if a.faceCount == 1 {
            history.append((now, a.yaw * Double(a.side == 0 ? 1 : a.side), a.pitch, a.roll, a.cx, a.cy))
        } else {
            history.removeAll()
        }
        history.removeAll { now - $0.t > 1.0 }

        // Only the pose being asked for (guided order) can be taken, and only
        // at its angle: straight |yaw| <= 8, left / right 12..30 that way.
        let target = currentTarget
        let fits = liveHint == nil && (target?.fits(yaw: a.yaw, side: a.side) ?? false)
        let still = isStill(now: now)

        if liveHint == nil, let target, !fits {
            // Guide toward the target pose.
            switch LensSelfEnrollRules.shutterTurnHint(
                pose: target.rawValue, absYaw: a.yaw, side: a.side, ease: LensSideEase.shared.degrees
            ) {
            case "other": liveHint = .turnOtherWay
            case "more": liveHint = .turnMore
            case "less": liveHint = .turnLess
            default: break
            }
        }

        if let target, fits, still {
            // Good frame: keep the best of the last second for the shutter tap.
            let score = self.score(a, pose: target)
            let replace = readyBest.map { $0.pose != target || score > $0.score || now - $0.t > bestMaxAge } ?? true
            if replace, let image = makeImage(pixelBuffer) {
                readyBest = (target, score, image, Int(a.widthPx), a.rectTopLeft, a.ignoredTopLeft, a.yaw, now)
            }
            lastReadyAt = now
        } else {
            if fits && !still && liveHint == nil { liveHint = .holdStill }
            if now - lastReadyAt > readyGrace { readyBest = nil }
        }
        publish(now: now, force: false, hint: liveHint, analysis: a)
    }

    private func score(_ a: Analysis, pose: LensPose) -> Double {
        let size = min(1, a.widthPx / goodFaceWidthPx)
        let sharp = min(1, a.sharpness / 180)
        let angle = max(0, 1 - abs(a.yaw - pose.idealYaw) / 10)
        let level = max(0, 1 - (a.pitch + a.roll) / 20)
        return a.quality * 0.5 + sharp * 0.2 + size * 0.1 + angle * 0.1 + level * 0.1
    }

    private func checkFinished() {
        if remaining.isEmpty { finished = true }
    }

    private func makeImage(_ pixelBuffer: CVPixelBuffer) -> CGImage? {
        let image = CIImage(cvPixelBuffer: pixelBuffer)
        return ciContext.createCGImage(image, from: image.extent)
    }

    /// The head with a small margin (LensFaceCrop), never the shirt and waist:
    /// native pixels, upscaled only when the crop is tiny. Full frame if the crop fails.
    /// Ignored background faces inside the crop are painted flat gray so Lens
    /// sees only the main face.
    /// Side views (|yaw| >= 35) use a wider crop so the ear and back of the head stay in.
    private func faceCrop(_ image: CGImage, face: CGRect, ignored: [CGRect] = [], absYaw: Double = 0) -> (image: CGImage, scale: Double) {
        let w = image.width, h = image.height
        let factors = LensSelfEnrollRules.cropFactors(absYaw: absYaw)
        let box = LensFaceCrop.cropBox(
            faceLeft: Double(face.minX) * Double(w), faceTop: Double(face.minY) * Double(h),
            faceWidth: Double(face.width) * Double(w), faceHeight: Double(face.height) * Double(h),
            imageWidth: w, imageHeight: h,
            widthFactor: factors.width, heightFactor: factors.height
        )
        guard let crop = image.cropping(to: CGRect(x: box.left, y: box.top, width: box.width, height: box.height)) else {
            return (image, 1)
        }
        let out = LensFaceCrop.outputSize(cropWidth: box.width, cropHeight: box.height)
        let masks = LensFaceChoice.maskRects(
            ignored: ignored.map {
                LensFaceBox(x: Double($0.minX), y: Double($0.minY), width: Double($0.width), height: Double($0.height))
                    .scaled(x: Double(w), y: Double(h))
            },
            crop: LensFaceBox(x: Double(box.left), y: Double(box.top), width: Double(box.width), height: Double(box.height))
        )
        guard out.width != box.width || out.height != box.height || !masks.isEmpty else { return (crop, 1) }
        guard let space = crop.colorSpace ?? CGColorSpace(name: CGColorSpace.sRGB),
              let context = CGContext(
                data: nil, width: out.width, height: out.height, bitsPerComponent: 8, bytesPerRow: 0,
                space: space, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
              ) else { return (crop, 1) }
        context.interpolationQuality = .high
        context.draw(crop, in: CGRect(x: 0, y: 0, width: out.width, height: out.height))
        let scale = Double(out.width) / Double(box.width)
        if !masks.isEmpty {
            // Flat neutral gray; CGContext is bottom-left origin, masks are top-left crop pixels.
            let gray = CGFloat(LensFaceChoice.maskGray)
            context.setFillColor(red: gray, green: gray, blue: gray, alpha: 1)
            let sy = Double(out.height) / Double(box.height)
            for mask in masks {
                let m = mask.scaled(x: scale, y: sy)
                context.fill(CGRect(x: m.x, y: Double(out.height) - m.maxY, width: m.width, height: m.height))
            }
        }
        guard let rendered = context.makeImage() else { return (crop, 1) }
        return (rendered, scale)
    }

    private func jpegData(_ image: CGImage) -> Data? {
        let data = NSMutableData()
        guard let destination = CGImageDestinationCreateWithData(data as CFMutableData, UTType.jpeg.identifier as CFString, 1, nil) else { return nil }
        CGImageDestinationAddImage(destination, image, [kCGImageDestinationLossyCompressionQuality: 0.92] as CFDictionary)
        guard CGImageDestinationFinalize(destination) else { return nil }
        return data as Data
    }

    // MARK: Publishing

    // Hint hysteresis: a new hint shows only after holding 0.45 s, so the line
    // doesn't flicker between reasons frame to frame.
    private var shownHint: LensHint?
    private var candidateHint: LensHint?
    private var candidateSince: Double = 0
    private var hintShownOnce = false

    private func stableHint(_ hint: LensHint?, now: Double) -> LensHint? {
        if hint != candidateHint {
            candidateHint = hint
            candidateSince = now
        }
        if !hintShownOnce || hint == shownHint || now - candidateSince >= 0.45 {
            shownHint = hint
            hintShownOnce = true
        }
        return shownHint
    }

    private func publish(now: Double, force: Bool, hint: LensHint? = nil, analysis: Analysis? = nil, justCaptured: LensPose? = nil) {
        let steadyHint = stableHint(hint, now: now)
        guard force || now - lastPublish >= 1.0 / 15.0 else { return }
        lastPublish = now
        var snapshot = LensEngineSnapshot()
        snapshot.target = currentTarget
        snapshot.hint = steadyHint
        if let analysis {
            liveFaceFound = analysis.faceCount > 0
            liveYaw = analysis.yaw * Double(analysis.side == 0 ? 1 : analysis.side)
        }
        snapshot.faceFound = liveFaceFound
        snapshot.yaw = liveYaw
        snapshot.ready = !finished && readyBest?.pose == currentTarget && readyBest != nil && now - lastReadyAt <= readyGrace
        snapshot.captured = captured
        snapshot.justCaptured = justCaptured
        snapshot.isFinished = finished
        let handler = onSnapshot
        Task { @MainActor in handler(snapshot) }
    }
}

/// Face crop for the photo sent to Lens: the face and its sides (ears, hair)
/// only, never the neck, chest or shirt (same math as Android's LensFaceCrop).
/// Lens rule: never cut the chin or forehead. About 1.45x the face width and
/// 1.6x its height, moved up 8% of the face height, 4:5 portrait by growing the short
/// side, kept inside the frame (slides; shrinks only when the frame is smaller,
/// never below the face plus a small margin).
nonisolated enum LensFaceCrop {
    struct Box: Equatable, Sendable {
        let left: Int, top: Int, width: Int, height: Int
    }

    static let widthFactor = 1.45
    static let heightFactor = 1.6
    static let shiftUp = 0.08
    static let aspect = 0.8
    static let minMargin = 0.08
    static let upscaleBelow = 360
    static let upscaleTo = 480

    static func cropBox(
        faceLeft: Double, faceTop: Double, faceWidth: Double, faceHeight: Double,
        imageWidth: Int, imageHeight: Int,
        widthFactor: Double = LensFaceCrop.widthFactor, heightFactor: Double = LensFaceCrop.heightFactor
    ) -> Box {
        guard imageWidth > 0, imageHeight > 0 else { return Box(left: 0, top: 0, width: max(0, imageWidth), height: max(0, imageHeight)) }
        guard faceWidth > 0, faceHeight > 0 else { return Box(left: 0, top: 0, width: imageWidth, height: imageHeight) }
        let cx = faceLeft + faceWidth / 2
        let cy = faceTop + faceHeight / 2 - shiftUp * faceHeight
        var w = faceWidth * widthFactor
        var h = faceHeight * heightFactor
        if w / h < aspect { w = h * aspect } else { h = w / aspect }
        let minW = faceWidth * (1 + 2 * minMargin)
        let minH = faceHeight * (1 + 2 * minMargin)
        w = min(w, Double(imageWidth))
        h = min(h, Double(imageHeight))
        if w / h > aspect { w = max(h * aspect, min(w, minW)) } else { h = max(w / aspect, min(h, minH)) }
        w = min(w, Double(imageWidth))
        h = min(h, Double(imageHeight))
        let width = min(max(1, Int(w.rounded())), imageWidth)
        let height = min(max(1, Int(h.rounded())), imageHeight)
        let left = min(max(0, Int((cx - Double(width) / 2).rounded())), imageWidth - width)
        let top = min(max(0, Int((cy - Double(height) / 2).rounded())), imageHeight - height)
        return Box(left: left, top: top, width: width, height: height)
    }

    /// Native pixels, or upscaled to `upscaleTo` wide when the crop is tiny.
    static func outputSize(cropWidth: Int, cropHeight: Int) -> (width: Int, height: Int) {
        guard cropWidth > 0, cropHeight > 0, cropWidth < upscaleBelow else { return (cropWidth, cropHeight) }
        let scale = Double(upscaleTo) / Double(cropWidth)
        return (upscaleTo, Int((Double(cropHeight) * scale).rounded()))
    }
}
