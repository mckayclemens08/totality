#if os(iOS) && canImport(VisionKit)
import SwiftUI
import TotalityUI
import VisionKit

/// Reads a food's barcode with the camera (issue 304, answer 2). Only the number leaves the scanner; no
/// picture is taken or kept.
struct BarcodeScanner: View {
    let onFound: (String) -> Void
    let onCancel: () -> Void

    @MainActor static var isAvailable: Bool {
        DataScannerViewController.isSupported && DataScannerViewController.isAvailable
    }

    var body: some View {
        ZStack(alignment: .top) {
            Scanner(onFound: onFound).ignoresSafeArea()
            HStack(spacing: Space.s2) {
                HeaderButton("Close", systemImage: "xmark", action: onCancel)
                Spacer()
            }
            .padding(Space.s4)
            VStack(spacing: Space.s2) {
                Spacer()
                Text("Point at the barcode")
                    .font(Typeface.callout)
                    .foregroundStyle(PhotoOverlay.ink.color)
                    .padding(.horizontal, Space.s4)
                    .padding(.vertical, Space.s2)
                    .background(Capsule().fill(.black.opacity(0.55)))
                    .padding(.bottom, Space.s8)
            }
        }
        .background(Color.black)
    }

    private struct Scanner: UIViewControllerRepresentable {
        let onFound: (String) -> Void

        func makeCoordinator() -> Coordinator { Coordinator(onFound: onFound) }

        func makeUIViewController(context: Context) -> DataScannerViewController {
            let scanner = DataScannerViewController(
                recognizedDataTypes: [.barcode(symbologies: [.ean13, .ean8, .upce, .code128])],
                qualityLevel: .balanced, recognizesMultipleItems: false, isHighFrameRateTrackingEnabled: false,
                isHighlightingEnabled: true
            )
            scanner.delegate = context.coordinator
            try? scanner.startScanning()
            return scanner
        }

        func updateUIViewController(_ controller: DataScannerViewController, context: Context) {}

        static func dismantleUIViewController(_ controller: DataScannerViewController, coordinator: Coordinator) {
            controller.stopScanning()
        }

        @MainActor
        final class Coordinator: NSObject, DataScannerViewControllerDelegate {
            let onFound: (String) -> Void
            private var done = false

            init(onFound: @escaping (String) -> Void) { self.onFound = onFound }

            func dataScanner(_ scanner: DataScannerViewController, didAdd items: [RecognizedItem], allItems: [RecognizedItem]) {
                guard !done else { return }
                for item in items {
                    guard case .barcode(let code) = item, let value = code.payloadStringValue,
                          value.count >= 6, value.count <= 14, value.allSatisfy(\.isNumber) else { continue }
                    done = true
                    scanner.stopScanning()
                    onFound(value)
                    return
                }
            }
        }
    }
}
#endif
