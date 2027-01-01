import SwiftUI
import TotalityCore
import TotalityUI

/// Where new photos come from. The choice opens once this sheet has closed.
struct AddPhotosSheet: View {
    enum Source { case iPhone, camera, google }

    let hasCamera: Bool
    let hasGoogle: Bool
    let onChoose: (Source) -> Void
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        PhotoSheetLayout("Add photos", onClose: { dismiss() }) {
            GlassGroup {
                VStack(spacing: 0) {
                    row("From this iPhone", "photo.on.rectangle", CoverTone.all[4], .iPhone)
                    if hasCamera {
                        RowLine()
                        row("Camera", "camera", CoverTone.all[1], .camera)
                    }
                    if hasGoogle {
                        RowLine()
                        row("Google Photos", "photo.on.rectangle", CoverTone.all[5], .google)
                    }
                }
            }
        }
        .halfSheet()
    }

    private func row(_ title: String, _ systemImage: String, _ tone: ColorToken, _ source: Source) -> some View {
        Button {
            onChoose(source)
            dismiss()
        } label: {
            HStack(spacing: Space.s3) {
                TileIconSquare(systemImage, color: tone.color)
                Text(title)
            }
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(.vertical, Space.s3)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }
}
