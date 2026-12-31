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
                    row("From this iPhone", "photo.on.rectangle", .iPhone)
                    if hasCamera {
                        RowLine()
                        row("Camera", "camera", .camera)
                    }
                    if hasGoogle {
                        RowLine()
                        row("Google Photos", "square.and.arrow.down.on.square", .google)
                    }
                }
            }
        }
        .halfSheet()
    }

    private func row(_ title: String, _ systemImage: String, _ source: Source) -> some View {
        Button {
            onChoose(source)
            dismiss()
        } label: {
            Label(title, systemImage: systemImage)
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(.vertical, Space.s3)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }
}
