import SwiftUI

struct LibrarySidebarView: View {
    @Binding var selectedFilter: LibraryFilter
    let documents: [DocumentRecord]

    var body: some View {
        List(selection: $selectedFilter) {
            Section("文库") {
                ForEach(LibraryFilter.allCases) { filter in
                    let count = countForFilter(filter)
                    Label {
                        HStack {
                            Text(filter.rawValue)
                            Spacer()
                            if count > 0 {
                                Text("\(count)")
                                    .font(.caption.monospacedDigit())
                                    .foregroundStyle(.secondary)
                            }
                        }
                    } icon: {
                        Image(systemName: filter.systemImage)
                    }
                    .tag(filter)
                }
            }
        }
        .listStyle(.sidebar)
        .navigationSplitViewColumnWidth(min: 185, ideal: 208, max: 250)
    }

    private func countForFilter(_ filter: LibraryFilter) -> Int {
        documents.reduce(into: 0) { partial, doc in
            if filter.matches(doc) {
                partial += 1
            }
        }
    }
}
