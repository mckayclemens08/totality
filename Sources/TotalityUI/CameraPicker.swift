#if os(iOS)
import AVFoundation
import SwiftUI
import UIKit
import UniformTypeIdentifiers

/// What the camera gave back.
public enum CameraResult {
    case photo(Data)
    /// A file already moved where the caller asked for it.
    case video(URL)
}

/// The system camera, for every module. Nothing it takes is saved to the photo library.
public struct CameraPicker: UIViewControllerRepresentable {
    let kinds: ChooserKinds
    let longestVideo: TimeInterval
    let place: (URL) -> URL?
    let onDone: (CameraResult?) -> Void

    /// `place` moves a new video out of the camera's temporary folder and says where it went.
    public init(
        kinds: ChooserKinds = .photosAndVideos, longestVideo: TimeInterval = 60,
        place: @escaping (URL) -> URL? = CameraPicker.sealedCopy, onDone: @escaping (CameraResult?) -> Void
    ) {
        self.kinds = kinds
        self.longestVideo = longestVideo
        self.place = place
        self.onDone = onDone
    }

    public static var isAvailable: Bool { UIImagePickerController.isSourceTypeAvailable(.camera) }

    /// Whether the person turned the camera off for Totality, which only Settings can change.
    static var isRefused: Bool { [.denied, .restricted].contains(AVCaptureDevice.authorizationStatus(for: .video)) }

    /// The caller's own temporary copy, unreadable while the phone is locked.
    nonisolated public static func sealedCopy(_ movie: URL) -> URL? {
        let copy = FileManager.default.temporaryDirectory
            .appendingPathComponent("camera-movie-" + UUID().uuidString).appendingPathExtension(movie.pathExtension)
        guard (try? FileManager.default.moveItem(at: movie, to: copy)) != nil else { return nil }
        try? FileManager.default.setAttributes([.protectionKey: FileProtectionType.complete], ofItemAtPath: copy.path)
        return copy
    }

    public func makeUIViewController(context: Context) -> UIImagePickerController {
        let picker = UIImagePickerController()
        picker.sourceType = .camera
        picker.mediaTypes = [
            kinds.allows(isVideo: false) ? UTType.image.identifier : nil, kinds.allows(isVideo: true) ? UTType.movie.identifier : nil,
        ].compactMap { $0 }
        picker.videoMaximumDuration = longestVideo
        picker.videoQuality = .typeMedium
        picker.delegate = context.coordinator
        return picker
    }

    public func updateUIViewController(_ controller: UIImagePickerController, context: Context) {}

    public func makeCoordinator() -> Coordinator { Coordinator(place: place, onDone: onDone) }

    public final class Coordinator: NSObject, UIImagePickerControllerDelegate, UINavigationControllerDelegate {
        let place: (URL) -> URL?
        let onDone: (CameraResult?) -> Void

        init(place: @escaping (URL) -> URL?, onDone: @escaping (CameraResult?) -> Void) {
            self.place = place
            self.onDone = onDone
        }

        public func imagePickerController(_ picker: UIImagePickerController, didFinishPickingMediaWithInfo info: [UIImagePickerController.InfoKey: Any]) {
            if let movie = info[.mediaURL] as? URL {
                onDone(place(movie).map(CameraResult.video))
            } else {
                onDone((info[.originalImage] as? UIImage)?.jpegData(compressionQuality: 0.95).map(CameraResult.photo))
            }
        }

        public func imagePickerControllerDidCancel(_ picker: UIImagePickerController) { onDone(nil) }
    }
}
#endif
