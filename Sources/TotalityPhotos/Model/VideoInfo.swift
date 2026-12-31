import Foundation

extension PhotoImport.Info {
    /// What a video says about itself. The place is ISO 6709, like `+40.7608-111.8910+1288.000/`.
    static func video(location: String?, camera: String?) -> Self {
        var info = Self()
        let trimmed = camera?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        info.camera = trimmed.isEmpty ? nil : trimmed
        if let found = location?.firstMatch(of: /^([+-]\d+(?:\.\d+)?)([+-]\d+(?:\.\d+)?)/),
           let latitude = Double(found.1), let longitude = Double(found.2),
           abs(latitude) <= 90, abs(longitude) <= 180 {
            info.latitude = latitude
            info.longitude = longitude
        }
        return info
    }
}
