import SwiftUI
import PhotosUI
import UIKit
import AVFoundation

struct CameraFirstPhotoPicker<Label: View>: View {
    let maxSelectionCount: Int
    let isDisabled: Bool
    let onPhotos: ([Data]) async -> Void
    @ViewBuilder let label: () -> Label

    @State private var showSourceOptions = false
    @State private var showCamera = false
    @State private var showGallery = false
    @State private var showCameraDenied = false
    @State private var galleryItems: [PhotosPickerItem] = []

    /// Delay before presenting the camera/gallery after the "Add Photo" dialog
    /// closes. Presenting while the dialog is still dismissing is silently
    /// ignored by UIKit when the picker itself lives inside a sheet (e.g. the
    /// PM task "Today's Update" sheet), which made Camera look dead.
    private static var presentDelay: TimeInterval { 0.35 }

    init(
        maxSelectionCount: Int = 1,
        isDisabled: Bool = false,
        onPhotos: @escaping ([Data]) async -> Void,
        @ViewBuilder label: @escaping () -> Label
    ) {
        self.maxSelectionCount = max(1, maxSelectionCount)
        self.isDisabled = isDisabled
        self.onPhotos = onPhotos
        self.label = label
    }

    var body: some View {
        Button {
            showSourceOptions = true
        } label: {
            label()
        }
        .buttonStyle(.plain)
        .disabled(isDisabled)
        .confirmationDialog("Add Photo", isPresented: $showSourceOptions, titleVisibility: .visible) {
            Button("Camera") {
                afterDialogCloses { openCamera() }
            }
            Button("Gallery") {
                afterDialogCloses { showGallery = true }
            }
            Button("Cancel", role: .cancel) {}
        }
        .fullScreenCover(isPresented: $showCamera) {
            NativeCameraCaptureView { image in
                showCamera = false
                guard let image else { return }
                Task {
                    if let data = image.cameraFirstJPEGData() {
                        await onPhotos([data])
                    }
                }
            }
            .ignoresSafeArea()
        }
        .photosPicker(
            isPresented: $showGallery,
            selection: $galleryItems,
            maxSelectionCount: maxSelectionCount,
            matching: .images
        )
        .alert("Camera access is off", isPresented: $showCameraDenied) {
            Button("Open Settings") {
                if let url = URL(string: UIApplication.openSettingsURLString) {
                    UIApplication.shared.open(url)
                }
            }
            Button("Use Gallery") {
                afterDialogCloses { showGallery = true }
            }
            Button("Cancel", role: .cancel) {}
        } message: {
            Text("Allow camera access for M-Chat in Settings to take a photo.")
        }
        .onChange(of: galleryItems) { _, items in
            guard !items.isEmpty else { return }
            Task {
                var loaded: [Data] = []
                for item in items.prefix(maxSelectionCount) {
                    if let data = try? await item.loadTransferable(type: Data.self),
                       let compressed = UIImage(data: data)?.cameraFirstJPEGData() {
                        loaded.append(compressed)
                    } else if let data = try? await item.loadTransferable(type: Data.self), !data.isEmpty {
                        loaded.append(data)
                    }
                }
                galleryItems = []
                if !loaded.isEmpty {
                    await onPhotos(loaded)
                }
            }
        }
    }

    private func afterDialogCloses(_ action: @escaping @MainActor () -> Void) {
        DispatchQueue.main.asyncAfter(deadline: .now() + Self.presentDelay) {
            MainActor.assumeIsolated { action() }
        }
    }

    private func openCamera() {
        guard UIImagePickerController.isSourceTypeAvailable(.camera) else {
            // Simulator / no camera: fall back to the gallery as before.
            showGallery = true
            return
        }
        switch AVCaptureDevice.authorizationStatus(for: .video) {
        case .authorized:
            showCamera = true
        case .notDetermined:
            AVCaptureDevice.requestAccess(for: .video) { granted in
                DispatchQueue.main.async {
                    if granted {
                        showCamera = true
                    } else {
                        showCameraDenied = true
                    }
                }
            }
        default:
            showCameraDenied = true
        }
    }
}

private struct NativeCameraCaptureView: UIViewControllerRepresentable {
    /// Called once with the captured photo, or nil when cancelled. The owner
    /// closes the camera itself, so this does not depend on reading
    /// `@Environment(\.dismiss)` from the UIKit coordinator.
    let onFinish: (UIImage?) -> Void

    func makeUIViewController(context: Context) -> UIImagePickerController {
        let picker = UIImagePickerController()
        picker.delegate = context.coordinator
        picker.sourceType = UIImagePickerController.isSourceTypeAvailable(.camera) ? .camera : .photoLibrary
        if picker.sourceType == .camera {
            picker.cameraCaptureMode = .photo
            picker.showsCameraControls = true
        }
        return picker
    }

    func updateUIViewController(_ uiViewController: UIImagePickerController, context: Context) {
        context.coordinator.onFinish = onFinish
    }

    func makeCoordinator() -> Coordinator {
        Coordinator(onFinish: onFinish)
    }

    final class Coordinator: NSObject, UINavigationControllerDelegate, UIImagePickerControllerDelegate {
        var onFinish: (UIImage?) -> Void
        private var didFinish = false

        init(onFinish: @escaping (UIImage?) -> Void) {
            self.onFinish = onFinish
        }

        func imagePickerController(
            _ picker: UIImagePickerController,
            didFinishPickingMediaWithInfo info: [UIImagePickerController.InfoKey: Any]
        ) {
            finish(info[.editedImage] as? UIImage ?? info[.originalImage] as? UIImage)
        }

        func imagePickerControllerDidCancel(_ picker: UIImagePickerController) {
            finish(nil)
        }

        private func finish(_ image: UIImage?) {
            guard !didFinish else { return }
            didFinish = true
            onFinish(image)
        }
    }
}

private extension UIImage {
    func cameraFirstJPEGData(maxEdge: CGFloat = 1080, quality: CGFloat = 0.82) -> Data? {
        let longest = max(size.width, size.height)
        let scale = longest > 0 ? min(1, maxEdge / longest) : 1
        let targetSize = CGSize(width: size.width * scale, height: size.height * scale)
        let renderer = UIGraphicsImageRenderer(size: targetSize)
        let resized = renderer.image { _ in
            draw(in: CGRect(origin: .zero, size: targetSize))
        }
        return resized.jpegData(compressionQuality: quality)
    }
}
