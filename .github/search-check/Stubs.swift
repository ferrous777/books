import Observation
import SwiftUI

@MainActor @Observable
final class LibraryStore {
    private(set) var downloading: Set<String> = []
    func contains(_ entry: CatalogEntry) -> Bool { false }
    func add(_ entry: CatalogEntry) async throws {}
}

struct CoverView: View {
    let url: URL?
    var body: some View { Color.gray.frame(width: 44, height: 64) }
}
