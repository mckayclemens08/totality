import SwiftUI
import TotalityCore
import TotalityUI

extension PhotosModel {
    /// Matches in the library by caption, and albums by name. Read on this device only.
    func matches(_ query: String) -> (captions: [PhotoItem], albums: [PhotoAlbum]) {
        let terms = SearchText.terms(in: query)
        guard !terms.isEmpty else { return ([], []) }
        func found(_ text: String) -> Bool { terms.allSatisfy { SearchText.find($0, in: text) != nil } }
        return (
            items(in: .library).filter { found($0.details.caption ?? "") },
            albums.filter { found($0.name) }
        )
    }
}

struct PhotoSearchResultsView: View {
    let model: PhotosModel
    let query: String
    let onOpen: (PhotoItem) -> Void
    let onOpenAlbum: (UUID) -> Void

    var body: some View {
        let theme = Theme.current
        let results = model.matches(query)
        let gap = Space.s1 / 2
        let columns = Array(repeating: GridItem(.flexible(), spacing: gap), count: PhotosModel.defaultColumns)
        ScrollView {
            LazyVStack(alignment: .leading, spacing: Space.s3) {
                if results.captions.isEmpty && results.albums.isEmpty {
                    EmptyCard("No matches", systemImage: "magnifyingglass")
                }
                if !results.albums.isEmpty {
                    SectionLabel("Albums")
                    LazyVGrid(columns: [GridItem(.adaptive(minimum: Metric.albumCell), spacing: Space.s4)], alignment: .leading, spacing: Space.s4) {
                        ForEach(results.albums) { album in
                            AlbumCard(model: model, title: album.name, systemImage: "rectangle.stack",
                                      items: model.summary(for: .album(album.id))) { onOpenAlbum(album.id) }
                        }
                    }
                }
                if !results.captions.isEmpty {
                    SectionLabel("Captions")
                    LazyVGrid(columns: columns, spacing: gap) {
                        ForEach(results.captions) { item in
                            Button { onOpen(item) } label: {
                                PhotoCell(model: model, item: item)
                                    .clipShape(RoundedRectangle(cornerRadius: Space.s1, style: .continuous))
                            }
                            .buttonStyle(.plain)
                        }
                    }
                }
            }
            .foregroundStyle(theme.textPrimary.color)
            .padding(Space.s4)
        }
    }
}
