import CoreGraphics
import Vision

/// What Apple's on-device recognition sees in a picture, like "dog" or "snow". It runs on this device and
/// sends nothing. The words are kept in the photo's sealed details, like its caption.
enum PictureLabels {
    /// Nil when it couldn't look, so it's tried again another time. Empty when it saw nothing it's sure of.
    static func read(_ picture: Data) -> [String]? {
        guard let image = PhotoImport.image(from: picture, side: PhotoImport.thumbnailSide) else { return nil }
        let request = VNClassifyImageRequest()
        guard (try? VNImageRequestHandler(cgImage: image).perform([request])) != nil, let results = request.results else { return nil }
        return results.filter { $0.hasMinimumRecall(0.01, forPrecision: 0.9) }
            .prefix(20).map { $0.identifier.replacingOccurrences(of: "_", with: " ") }
    }
}
