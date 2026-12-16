import SwiftUI
#if canImport(UIKit)
import UIKit
#endif

struct TaskUpdateSheet: View {
    let task: ConvexTask
    let onSubmitted: () async -> Void

    @Environment(AuthStore.self) private var authStore
    @Environment(\.dismiss) private var dismiss

    @State private var status: TaskStatus
    @State private var selectedDate = Date()
    @State private var progress: Double
    @State private var progressText: String
    @State private var todaysUpdate: String
    @State private var blocker: String
    @State private var tomorrowsPlan: String
    @State private var isSubmitting = false
    @State private var submittingLabel = "Updating"
    @State private var isLoadingPhotos = false
    @State private var errorMessage: String?
    @State private var selectedPhotoData: [Data] = []
    @State private var photoPreview: TaskPhotoPreviewItem?
    @State private var showingDatePicker = false
    @State private var didSelectDate = false

    init(task: ConvexTask, onSubmitted: @escaping () async -> Void) {
        self.task = task
        self.onSubmitted = onSubmitted
        _status = State(initialValue: task.normalizedStatus)
        _progress = State(initialValue: Double(task.displayProgress))
        _progressText = State(initialValue: "\(task.displayProgress)%")
        _todaysUpdate = State(initialValue: task.todaysUpdate ?? "")
        _blocker = State(initialValue: task.blocker ?? "")
        _tomorrowsPlan = State(initialValue: task.tomorrowsPlan ?? "")
    }

    var body: some View {
        VStack(spacing: 0) {
            ScrollView(showsIndicators: false) {
                VStack(alignment: .leading, spacing: 20) {
                    header
                    dateField
                    textArea(title: "Today’s Update", required: true, systemImage: "doc.text", text: $todaysUpdate, placeholder: "Enter today’s update", minHeight: 58)
                    progressField
                    statusField
                    singleLineField(title: "Issues/ Blockers", required: true, systemImage: "xmark.circle", text: $blocker, placeholder: "No issues")
                    singleLineField(title: "Tomorrows Plan", required: true, systemImage: "calendar.badge.clock", text: $tomorrowsPlan, placeholder: "Plan for tomorrow")
                    photosBlock

                    if let errorMessage {
                        Text(errorMessage)
                            .font(.system(size: 12, weight: .medium))
                            .foregroundStyle(.red)
                            .frame(maxWidth: .infinity, alignment: .center)
                    }
                }
                .padding(.horizontal, 24)
                .padding(.top, 16)
                .padding(.bottom, 24)
            }

            submitButton
        }
        .scrollBounceBehavior(.basedOnSize)
        .background(Color.appSurface)
        .appCompactSheetCTAContainer()
        .onChange(of: progress) { _, value in
            progressText = "\(Int(value.rounded()))%"
            updateStatusFromProgress()
        }
        .fullScreenCover(item: $photoPreview) { item in
            if selectedPhotoData.indices.contains(item.index) {
                TaskLocalPhotoPreview(data: selectedPhotoData[item.index]) {
                    photoPreview = nil
                } onRemove: {
                    if selectedPhotoData.indices.contains(item.index) {
                        selectedPhotoData.remove(at: item.index)
                    }
                    photoPreview = nil
                }
            }
        }
        .sheet(isPresented: $showingDatePicker) {
            taskUpdateDatePicker
                .appLibraryNativeSheet([.height(470)])
                .presentationBackground(Color.appElevatedSurface)
        }
        .appFormActivity()
        // Photos upload before progress is saved; swiping the sheet away
        // mid-save would drop the update, so hold it until Submit finishes.
        .interactiveDismissDisabled(isSubmitting)
    }

    private var submitButton: some View {
        VStack(spacing: 12) {
            Divider()
                .opacity(0.35)

            Button {
                submit()
            } label: {
                HStack(spacing: 10) {
                    if isSubmitting {
                        ProgressView()
                            .tint(.white)
                        Text(submittingLabel)
                            .font(.system(size: 17, weight: .bold))
                    } else {
                        Text("Update it")
                            .font(.system(size: 17, weight: .bold))
                    }
                }
                .foregroundStyle(.white)
                .frame(maxWidth: .infinity)
                .frame(height: 56)
                .background(isSubmitting ? Color(hex: 0xA6ADB8) : Color(hex: 0x12B800), in: Capsule())
            }
            .buttonStyle(.plain)
            .disabled(isSubmitting)
            .padding(.horizontal, 24)
            .padding(.bottom, 20)
        }
        .background(Color.appSurface.opacity(0.98))
    }

    private var header: some View {
        VStack(alignment: .center, spacing: 7) {
            Text("Today’s Update")
                .font(.system(size: 22, weight: .bold))
                .foregroundStyle(Color.appPrimaryText)

            Text("Update your daily tasks in this form")
                .font(.system(size: 13, weight: .medium))
                .foregroundStyle(Color.appSecondaryText)
        }
        .frame(maxWidth: .infinity)
        .padding(.bottom, 8)
    }

    private var dateField: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("Date")
                .font(.system(size: 12, weight: .medium))
                .foregroundStyle(Color.appSecondaryText)

            Button {
                showingDatePicker = true
            } label: {
                HStack(spacing: 16) {
                    Image(systemName: "calendar")
                        .font(.system(size: 19, weight: .semibold))
                        .foregroundStyle(Color(hex: 0x0B61CA))

                    Text(didSelectDate ? selectedDate.formatted(.dateTime.month(.abbreviated).day().year()) : "Select Date")
                        .font(.system(size: 14, weight: .medium))
                        .foregroundStyle(Color.appPrimaryText)

                    Spacer()
                }
                .padding(.horizontal, 16)
                .frame(height: 54)
                .background(Color.appSurface, in: RoundedRectangle(cornerRadius: 14, style: .continuous))
                .overlay {
                    RoundedRectangle(cornerRadius: 14, style: .continuous)
                        .stroke(Color.appSeparator, lineWidth: 1)
                }
            }
            .buttonStyle(.plain)
        }
    }

    private var progressField: some View {
        VStack(alignment: .leading, spacing: 10) {
            requiredLabel("Progress %")

            HStack(spacing: 18) {
                Slider(value: $progress, in: 0...100, step: 1)
                    .tint(Color(hex: 0x0B61CA))

                Text("\(Int(progress.rounded()))%")
                    .font(.system(size: 14, weight: .bold))
                    .foregroundStyle(Color.appPrimaryText)
                    .monospacedDigit()
                    .frame(width: 52, alignment: .trailing)
            }

            HStack(spacing: 16) {
                Image(systemName: "hourglass")
                    .font(.system(size: 20, weight: .semibold))
                    .foregroundStyle(Color(hex: 0x0B61CA))

                TextField("Select or Type Progress", text: $progressText)
                    .font(.system(size: 14, weight: .medium))
                    .keyboardType(.numberPad)
                    .foregroundStyle(Color.appPrimaryText)
                    .onChange(of: progressText) { _, value in
                        applyTypedProgress(value)
                    }

                Menu {
                    ForEach(progressOptions, id: \.self) { value in
                        Button("\(value)%") {
                            setProgress(Double(value))
                        }
                    }
                } label: {
                    Image(systemName: "chevron.down")
                        .font(.system(size: 18, weight: .semibold))
                        .foregroundStyle(Color.appPrimaryText)
                }
                .buttonStyle(.plain)
            }
            .padding(.horizontal, 16)
            .frame(height: 54)
            .background(Color.appSurface, in: RoundedRectangle(cornerRadius: 14, style: .continuous))
            .overlay {
                RoundedRectangle(cornerRadius: 14, style: .continuous)
                    .stroke(Color.appSeparator, lineWidth: 1)
            }
        }
    }

    private var statusField: some View {
        VStack(alignment: .leading, spacing: 8) {
            requiredLabel("Progress Status")

            Menu {
                ForEach(TaskStatus.allCases, id: \.rawValue) { option in
                    Button {
                        applyStatusSelection(option)
                    } label: {
                        if status == option {
                            Label(option.label, systemImage: "checkmark")
                        } else {
                            Text(option.label)
                        }
                    }
                }
            } label: {
                HStack(spacing: 16) {
                    Image(systemName: "checkmark.circle")
                        .font(.system(size: 19, weight: .semibold))
                        .foregroundStyle(Color(hex: 0x0B61CA))
                    Text(status.label)
                        .font(.system(size: 18, weight: .regular))
                        .foregroundStyle(Color.appPrimaryText)
                    Spacer()
                    Image(systemName: "chevron.down")
                        .font(.system(size: 15, weight: .semibold))
                        .foregroundStyle(Color.appPrimaryText)
                }
                .padding(.horizontal, 16)
                .frame(height: 46)
                .background(Color.appSurface, in: RoundedRectangle(cornerRadius: 9, style: .continuous))
                .overlay {
                    RoundedRectangle(cornerRadius: 9, style: .continuous)
                        .stroke(Color.appTertiaryText, lineWidth: 1)
                }
            }
            .buttonStyle(.bordered)
        }
    }

    private func textArea(title: String, required: Bool, systemImage: String, text: Binding<String>, placeholder: String, minHeight: CGFloat) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            if required {
                requiredLabel(title)
            } else {
                Text(title)
                    .font(.system(size: 12, weight: .medium))
                    .foregroundStyle(Color.appSecondaryText)
            }

            HStack(alignment: .top, spacing: 16) {
                Image(systemName: systemImage)
                    .font(.system(size: 19, weight: .semibold))
                    .foregroundStyle(Color(hex: 0x0B61CA))
                    .frame(width: 24)
                    .padding(.top, 17)

                TextField(placeholder, text: text, axis: .vertical)
                    .font(.system(size: 15, weight: .medium))
                    .foregroundStyle(Color.appPrimaryText)
                    .lineLimit(1...4)
                    .padding(.vertical, 16)
            }
            .padding(.horizontal, 16)
            .frame(minHeight: minHeight)
            .background(Color.appSurface, in: RoundedRectangle(cornerRadius: 14, style: .continuous))
            .overlay {
                RoundedRectangle(cornerRadius: 14, style: .continuous)
                    .stroke(Color.appSeparator, lineWidth: 1)
            }
        }
    }

    private func singleLineField(title: String, required: Bool, systemImage: String, text: Binding<String>, placeholder: String) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            if required {
                requiredLabel(title)
            } else {
                Text(title)
                    .font(.system(size: 12, weight: .medium))
                    .foregroundStyle(Color.appSecondaryText)
            }

            HStack(spacing: 16) {
                Image(systemName: systemImage)
                    .font(.system(size: 19, weight: .semibold))
                    .foregroundStyle(Color(hex: 0x0B61CA))
                    .frame(width: 24)

                TextField(placeholder, text: text)
                    .font(.system(size: 14, weight: .medium))
                    .foregroundStyle(Color.appPrimaryText)
            }
            .padding(.horizontal, 16)
            .frame(height: 54)
            .background(Color.appSurface, in: RoundedRectangle(cornerRadius: 14, style: .continuous))
            .overlay {
                RoundedRectangle(cornerRadius: 14, style: .continuous)
                    .stroke(Color.appSeparator, lineWidth: 1)
            }
        }
    }

    private var taskUpdateDatePicker: some View {
        VStack(spacing: 18) {
            DatePicker("Select Date", selection: $selectedDate, displayedComponents: .date)
                .datePickerStyle(.graphical)
                .tint(Color(hex: 0x0B61CA))

            Button {
                didSelectDate = true
                showingDatePicker = false
            } label: {
                Text("Submit Date")
            }
            .buttonStyle(.borderedProminent)
            .controlSize(.large)
            .tint(Color(hex: 0x12B800))
            .frame(maxWidth: .infinity)
        }
        .padding(.horizontal, 24)
        .padding(.top, 26)
        .padding(.bottom, 20)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
        .background(Color.appSurface)
        .appCompactSheetCTAContainer()
    }

    private var photosBlock: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                Text("Photos")
                    .font(.system(size: 12, weight: .medium))
                    .foregroundStyle(Color.appSecondaryText)
                Spacer()
                Text("\(selectedPhotoData.count) \(selectedPhotoData.count == 1 ? "Photo" : "Photos")")
                    .font(.system(size: 13, weight: .semibold))
                    .foregroundStyle(Color(hex: 0x0B61CA))
            }

            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 10) {
                    ForEach(Array(selectedPhotoData.enumerated()), id: \.offset) { index, data in
                        selectedPhotoThumbnail(data: data) {
                            photoPreview = TaskPhotoPreviewItem(index: index)
                        } onRemove: {
                            selectedPhotoData.remove(at: index)
                        }
                    }

                    CameraFirstPhotoPicker(
                        maxSelectionCount: max(1, 6 - selectedPhotoData.count),
                        isDisabled: isSubmitting || isLoadingPhotos || selectedPhotoData.count >= 6
                    ) { photos in
                        isLoadingPhotos = true
                        selectedPhotoData.append(contentsOf: photos.prefix(max(0, 6 - selectedPhotoData.count)))
                        isLoadingPhotos = false
                    } label: {
                        ZStack {
                            RoundedRectangle(cornerRadius: 18, style: .continuous)
                                .fill(Color.appFieldBackground)
                            RoundedRectangle(cornerRadius: 18, style: .continuous)
                                .stroke(Color.appSeparator, lineWidth: 1)

                            if isLoadingPhotos {
                                ProgressView()
                                    .tint(Color(hex: 0x7A5AF8))
                            } else {
                                Image(systemName: "plus")
                                    .font(.system(size: 28, weight: .bold))
                                    .foregroundStyle(Color(hex: 0x7A5AF8))
                            }
                        }
                        .frame(width: 76, height: 76)
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel("Add photo")
                }
            }
        }
    }

    private var hasTimelineContent: Bool {
        todaysUpdate.trimmedForTask != nil || blocker.trimmedForTask != nil || tomorrowsPlan.trimmedForTask != nil || !selectedPhotoData.isEmpty
    }

    private var progressOptions: [Int] {
        Array(stride(from: 0, through: 100, by: 10))
    }

    private func requiredLabel(_ title: String) -> some View {
        HStack(spacing: 3) {
            Text(title)
                .foregroundStyle(Color.appSecondaryText)
            Text("*")
                .foregroundStyle(Color.red)
        }
        .font(.system(size: 12, weight: .medium))
    }

    private func setProgress(_ value: Double) {
        progress = min(max(value, 0), 100)
        progressText = "\(Int(progress.rounded()))%"
        updateStatusFromProgress()
    }

    private func applyTypedProgress(_ value: String) {
        let digits = value.filter(\.isNumber)
        guard let number = Int(digits) else {
            if value.isEmpty {
                setProgress(0)
            }
            return
        }
        setProgress(Double(min(max(number, 0), 100)))
    }

    /// Manual status pick. Mirrors Android: choosing Completed snaps progress to
    /// 100 and Not-started to 0; In Progress / Delayed keep the current value.
    private func applyStatusSelection(_ option: TaskStatus) {
        status = option
        switch option {
        case .completed:
            progress = 100
            progressText = "100%"
        case .pending:
            progress = 0
            progressText = "0%"
        case .inProgress:
            if progress.rounded() == 0 {
                progress = 10
                progressText = "10%"
            }
        case .delayed:
            break
        }
    }

    private func updateStatusFromProgress() {
        let rounded = Int(progress.rounded())
        if rounded >= 100 {
            status = .completed
        } else if rounded <= 0 {
            status = .pending
        } else {
            status = .inProgress
        }
    }

    private func selectedPhotoThumbnail(
        data: Data,
        onPreview: @escaping () -> Void,
        onRemove: @escaping () -> Void
    ) -> some View {
        ZStack(alignment: .topTrailing) {
            Button(action: onPreview) {
            Group {
                #if canImport(UIKit)
                if let image = UIImage(data: data) {
                    Image(uiImage: image)
                        .resizable()
                        .scaledToFill()
                } else {
                    Color.appFieldBackground
                }
                #else
                Color.appFieldBackground
                #endif
            }
            .frame(width: 76, height: 76)
            .clipShape(RoundedRectangle(cornerRadius: 18, style: .continuous))
            .overlay {
                RoundedRectangle(cornerRadius: 18, style: .continuous)
                    .stroke(Color.appSeparator, lineWidth: 1)
            }
            }
            .buttonStyle(.plain)
            .accessibilityLabel("Preview photo")

            Button(action: onRemove) {
                Image(systemName: "xmark")
                    .font(.system(size: 10, weight: .bold))
                    .foregroundStyle(.white)
                    .frame(width: 22, height: 22)
                    .background(Color.black.opacity(0.65), in: Circle())
            }
            .buttonStyle(.plain)
            .offset(x: 6, y: -6)
            .accessibilityLabel("Remove photo")
        }
    }

    private func submit() {
        guard let token = authStore.currentSession?.token else {
            errorMessage = "Not signed in"
            return
        }
        let newProgress = Int(progress.rounded())
        let selectedDateString = AppModuleFormatters.ymd.string(from: selectedDate)
        let actualToday = AppModuleFormatters.ymd.string(from: Date())

        Task {
            submittingLabel = selectedPhotoData.isEmpty ? "Updating" : "Uploading photos"
            isSubmitting = true
            defer { isSubmitting = false }
            do {
                let uploadedImages = try await uploadSelectedPhotos(token: token)
                submittingLabel = "Updating"
                try await TasksConvexAPIService.updateTask(
                    token: token,
                    taskId: task._id,
                    status: status.serverValue,
                    progress: newProgress,
                    actualStartDate: (status == .inProgress || status == .completed) ? actualToday : nil,
                    actualEndDate: status == .completed ? actualToday : nil
                )

                if hasTimelineContent {
                    try await TasksConvexAPIService.addTimelineUpdate(
                        token: token,
                        taskId: task._id,
                        date: selectedDateString,
                        todaysUpdate: todaysUpdate.trimmedForTask,
                        blocker: blocker.trimmedForTask,
                        tomorrowsPlan: tomorrowsPlan.trimmedForTask,
                        progressSnapshot: newProgress,
                        images: uploadedImages.isEmpty ? nil : uploadedImages
                    )
                }

                await onSubmitted()
                dismiss()
            } catch {
                errorMessage = error.localizedDescription
            }
        }
    }

    private func uploadSelectedPhotos(token: String) async throws -> [TaskUpdateImage] {
        guard !selectedPhotoData.isEmpty else { return [] }

        var uploaded: [TaskUpdateImage] = []
        for (index, data) in selectedPhotoData.enumerated() {
            let storageId = try await HRConvexAPIService.uploadPhoto(
                token: token,
                imageData: data,
                fileName: "task-update.jpg",
                purpose: .projectMedia
            )
            uploaded.append(TaskUpdateImage(storageId: storageId, url: nil, name: "task_update_\(index + 1).jpg"))
        }
        return uploaded
    }
}

private extension String {
    var trimmedForTask: String? {
        let trimmed = trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.isEmpty ? nil : trimmed
    }
}

/// Which picked photo is open in the full-screen preview.
private struct TaskPhotoPreviewItem: Identifiable {
    let index: Int
    var id: Int { index }
}

/// Full-screen preview of a photo picked for a PM task update, before Submit.
/// Pinch or double-tap to zoom; Close keeps it, Remove drops it.
private struct TaskLocalPhotoPreview: View {
    let data: Data
    let onClose: () -> Void
    let onRemove: () -> Void

    @State private var scale: CGFloat = 1
    @State private var lastScale: CGFloat = 1
    @State private var offset: CGSize = .zero
    @State private var lastOffset: CGSize = .zero

    var body: some View {
        ZStack {
            Color.black.ignoresSafeArea()

            #if canImport(UIKit)
            if let image = UIImage(data: data) {
                Image(uiImage: image)
                    .resizable()
                    .scaledToFit()
                    .scaleEffect(scale)
                    .offset(offset)
                    .gesture(
                        MagnifyGesture()
                            .onChanged { value in
                                scale = min(max(lastScale * value.magnification, 1), 5)
                            }
                            .onEnded { _ in
                                lastScale = scale
                                if scale <= 1 { resetZoom() }
                            }
                            .simultaneously(with: DragGesture()
                                .onChanged { value in
                                    guard scale > 1 else { return }
                                    offset = CGSize(
                                        width: lastOffset.width + value.translation.width,
                                        height: lastOffset.height + value.translation.height
                                    )
                                }
                                .onEnded { _ in lastOffset = offset })
                    )
                    .onTapGesture(count: 2) {
                        withAnimation(.easeInOut(duration: 0.2)) {
                            if scale > 1 { resetZoom() } else { scale = 2.5; lastScale = 2.5 }
                        }
                    }
                    .accessibilityLabel("Photo preview")
            } else {
                Text("Unable to show photo")
                    .foregroundStyle(.white)
            }
            #endif

            VStack {
                HStack {
                    Button(action: onClose) {
                        Image(systemName: "xmark")
                            .font(.system(size: 15, weight: .bold))
                            .foregroundStyle(.white)
                            .frame(width: 40, height: 40)
                            .background(Color.white.opacity(0.18), in: Circle())
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel("Close preview")
                    Spacer()
                }
                .padding(.horizontal, 20)
                .padding(.top, 12)

                Spacer()

                Button(role: .destructive, action: onRemove) {
                    Label("Remove photo", systemImage: "trash")
                        .font(.system(size: 15, weight: .semibold))
                        .foregroundStyle(.white)
                        .padding(.horizontal, 22)
                        .frame(height: 46)
                        .background(Color.red.opacity(0.85), in: Capsule())
                }
                .buttonStyle(.plain)
                .padding(.bottom, 28)
            }
        }
    }

    private func resetZoom() {
        scale = 1
        lastScale = 1
        offset = .zero
        lastOffset = .zero
    }
}
