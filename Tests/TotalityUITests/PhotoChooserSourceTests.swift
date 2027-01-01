#if os(iOS)
import SwiftUI
import Testing
@testable import TotalityUI

@MainActor
@Test func selectedPhotoLibraryMatchesPhonePillHeight() throws {
    let library = try #require(ImageRenderer(content: PhotoChooserSheet.selectedSource).cgImage)
    let phone = try #require(ImageRenderer(content: HeaderPill("iPhone") {}).cgImage)
    #expect(library.height == phone.height)
    #expect(CGFloat(library.height) >= Metric.headerButton)
}
#endif
