import SwiftUI

struct RootWorkspaceView: View {
    @State private var activeDocumentID: UUID?

    var body: some View {
        Group {
            if let activeDocumentID {
                ReaderWorkspaceView(
                    documentID: activeDocumentID,
                    onReturnToLibrary: {
                        withAnimation(.easeInOut(duration: 0.16)) {
                            self.activeDocumentID = nil
                        }
                    }
                )
                .id(activeDocumentID)
            } else {
                LibraryView(
                    onOpenDocument: { docID in
                        withAnimation(.easeInOut(duration: 0.16)) {
                            self.activeDocumentID = docID
                        }
                    }
                )
            }
        }
        .frame(minWidth: 880, minHeight: 580)
    }
}
