import CoreGraphics
import Foundation
import Vision

/// What Apple's on-device recognition sees in a picture, like "dog" or "snow". It runs on this device and
/// sends nothing. The words are kept in the photo's sealed details, like its caption.
enum PictureLabels {
    /// One picture at a time, away from Swift's shared threads. Recognition needs one of those itself, so
    /// blocking them all while waiting for it would freeze it for good.
    private static let line = DispatchQueue(label: "photos.picture-labels", qos: .utility)

    /// Nil when it couldn't look, so it's tried again another time. Empty when it saw nothing it's sure of.
    static func read(_ picture: Data) async -> [String]? {
        await withCheckedContinuation { done in
            line.async { done.resume(returning: look(at: picture)) }
        }
    }

    private static func look(at picture: Data) -> [String]? {
        guard let image = PhotoImport.image(from: picture, side: PhotoImport.thumbnailSide) else { return nil }
        let request = VNClassifyImageRequest()
        guard (try? VNImageRequestHandler(cgImage: image).perform([request])) != nil, let results = request.results else { return nil }
        return results.filter { $0.hasMinimumRecall(0.01, forPrecision: 0.9) }
            .prefix(20).map { $0.identifier.replacingOccurrences(of: "_", with: " ") }
    }
}
