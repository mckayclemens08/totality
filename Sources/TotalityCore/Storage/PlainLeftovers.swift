import Foundation

/// Readable copies Totality makes for a moment: a file for the share sheet, a clip being recorded, an
/// export. Each is deleted when it's done with, unless Totality is stopped first or the account leaves
/// with a sheet open. This clears those, at launch and when an account leaves. Never on a key change: the
/// account stays then, and a video it's sending is still being read from one of these.
public enum PlainLeftovers {
    static let folders: Set<String> = ["SharedCards", "HealthExport", "GroupExports", "MusicPlayback", "MessagesVideo"]
    static let prefixes = ["chooser-movie-", "camera-movie-", "GPXExport-", "photo-", "voice-", "totality-"]

    /// Files and folders named only by a random ID are recordings, trimmed clips and Ask's exports.
    static func isLeftover(_ name: String) -> Bool {
        folders.contains(name) || prefixes.contains { name.hasPrefix($0) }
            || UUID(uuidString: (name as NSString).deletingPathExtension) != nil
    }

    public static func sweep(in folder: URL = FileManager.default.temporaryDirectory) {
        let files = FileManager.default
        for name in (try? files.contentsOfDirectory(atPath: folder.path)) ?? [] where isLeftover(name) {
            try? files.removeItem(at: folder.appendingPathComponent(name))
        }
    }
}
