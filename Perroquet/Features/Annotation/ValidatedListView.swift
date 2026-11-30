import PerroquetCore
import SwiftUI

/// "Validated" page: the validated dictations as a list, with the selected one open for correction.
struct ValidatedListView: View {
    @Environment(ValidatedStore.self) private var store
    @Environment(TranscriptSearch.self) private var search

    @State private var draft = ""

    var body: some View {
        @Bindable var search = search
        VStack(spacing: 0) {
            PageHeader(title: "Validated")
            if store.validatedCount == 0 {
                ContentUnavailableView("No validated dictations", systemImage: "tray")
                    .foregroundStyle(AppColors.textTertiary)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                HStack(spacing: 0) {
                    RecordingList(
                        query: $search.query,
                        recordings: store.recordings,
                        selectedID: store.selectedID,
                        rows: store.rows,
                        hasMore: store.hasMore,
                        onSelect: store.select,
                        onLoadMore: store.loadMore
                    )
                    .frame(width: 280)
                    detail
                }
            }
        }
        .background(AppColors.background)
        .task { await store.reload() }
        .onChange(of: store.selectedID, initial: true) { draft = store.currentText }
        .task(id: search.query) {
            // Each change rescans every transcription: wait for a pause in the typing, the next keystroke cancels this.
            try? await Task.sleep(for: .milliseconds(150))
            guard !Task.isCancelled else { return }
            await store.search(search.query)
        }
    }

    @ViewBuilder
    private var detail: some View {
        if let current = store.current {
            RecordingEditor(
                recording: current,
                text: $draft,
                shouldAutoplay: store.takeAutoplayRequest,
                highlight: search.query,
                onDelete: store.delete,
                onValidate: { try store.save(draft) })
        } else {
            Color.clear
        }
    }
}
