import Foundation
import SwiftUI

/// The two CSV files of an export, written to a folder of their own in temporary storage only while the
/// share sheet is open, then deleted.
struct HealthExportFiles: Identifiable {
    let id = UUID()
    let urls: [URL]

    static var folder: URL { FileManager.default.temporaryDirectory.appendingPathComponent("HealthExport", isDirectory: true) }

    static func clearAll() {
        try? FileManager.default.removeItem(at: folder)
    }
}

extension HealthModel {
    func exportFiles() -> HealthExportFiles? {
        HealthExportFiles.clearAll()
        let folder = HealthExportFiles.folder.appendingPathComponent(UUID().uuidString, isDirectory: true)
        do {
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
            var urls: [URL] = []
            for file in export() {
                let url = folder.appendingPathComponent(file.name)
                try Data(file.text.utf8).write(to: url, options: [.atomic, .completeFileProtection])
                urls.append(url)
            }
            return HealthExportFiles(urls: urls)
        } catch {
            notice = "The export couldn't be made. Try again."
            HealthExportFiles.clearAll()
            return nil
        }
    }

    /// Turns saving to Apple Health on or off. On asks iOS first.
    func setSavesToHealth(_ on: Bool) async {
        if on, let source {
            do {
                try await source.requestWriteAccess()
            } catch {
                notice = "Apple Health didn't open. Try again."
                return
            }
        }
        savesToHealth = on
        defaults.set(on, forKey: Self.writesKey)
        if on { await saveHikesToHealth() }
    }
}

#if os(iOS)
import UIKit

struct HealthShareSheet: UIViewControllerRepresentable {
    let items: [Any]

    func makeUIViewController(context: Context) -> UIActivityViewController {
        UIActivityViewController(activityItems: items, applicationActivities: nil)
    }

    func updateUIViewController(_ controller: UIActivityViewController, context: Context) {}
}
#endif
