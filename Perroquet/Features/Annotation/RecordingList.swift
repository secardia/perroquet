import PerroquetCore
import SwiftUI

/// Column of recordings with one selected, under a field searching their transcriptions:
/// date and length, then one line of text.
struct RecordingList: View {
    @Binding var query: String
    let recordings: [DatasetRecording]
    let selectedID: String?
    let rows: RecordingRows
    let hasMore: Bool
    let onSelect: (String) -> Void
    let onLoadMore: () -> Void

    @FocusState private var searchFocused: Bool

    var body: some View {
        VStack(spacing: 8) {
            searchField
            if recordings.isEmpty, !query.isEmpty {
                Text("No match")
                    .font(.system(size: 13))
                    .foregroundStyle(AppColors.textTertiary)
                    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
                    .padding(.top, 12)
            } else {
                ScrollView {
                    LazyVStack(spacing: 2) {
                        ForEach(recordings) { recording in
                            row(recording)
                        }
                    }
                    .padding(.horizontal, 10)
                    .padding(.bottom, 10)
                }
            }
        }
    }

    private var searchField: some View {
        HStack(spacing: 6) {
            Image(systemName: "magnifyingglass")
                .foregroundStyle(AppColors.textTertiary)
            TextField(
                "Search", text: $query,
                prompt: Text("Search").foregroundStyle(AppColors.textTertiary))
                .textFieldStyle(.plain)
                .foregroundStyle(AppColors.textPrimary)
                .focused($searchFocused)
            if !query.isEmpty {
                Button { query = "" } label: {
                    Image(systemName: "xmark.circle.fill")
                        .foregroundStyle(AppColors.textTertiary)
                }
                .buttonStyle(.plain)
                .help("Clear search")
            }
        }
        .font(.system(size: 13))
        .padding(.horizontal, 10)
        .padding(.vertical, 6)
        .background(
            RoundedRectangle(cornerRadius: ControlCorners.button, style: .continuous)
                .fill(searchFocused || !query.isEmpty ? AppColors.card : Color.clear))
        .overlay(
            RoundedRectangle(cornerRadius: ControlCorners.button, style: .continuous)
                .strokeBorder(AppColors.textTertiary, lineWidth: 1))
        .padding(.horizontal, 10)
        .padding(.top, 2)
    }

    private func row(_ recording: DatasetRecording) -> some View {
        let isSelected = selectedID == recording.id
        return Button { onSelect(recording.id) } label: {
            VStack(alignment: .leading, spacing: 2) {
                HStack {
                    Text(Self.title(of: recording.id))
                    Spacer(minLength: 8)
                    if let duration = rows.durations[recording.id] {
                        Text(verbatim: duration.clockText).monospacedDigit()
                    }
                }
                .font(.system(size: 11))
                .foregroundStyle(AppColors.textTertiary)
                Text(Self.rowText(rows.texts[recording.id] ?? " ", marking: query))
                    .font(.system(size: 13))
                    .lineLimit(1)
                    .truncationMode(.tail)
                    .foregroundStyle(isSelected ? AppColors.textPrimary : AppColors.text)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.horizontal, 10)
            .padding(.vertical, 7)
            .background(
                RoundedRectangle(cornerRadius: ControlCorners.button, style: .continuous)
                    .fill(isSelected ? AppColors.selection : Color.clear))
            .contentShape(RoundedRectangle(cornerRadius: ControlCorners.button, style: .continuous))
        }
        .buttonStyle(.plain)
        .focusable(false)
        .accessibilityAddTraits(isSelected ? .isSelected : [])
        .task { await rows.load(recording) }
        .onAppear {
            if hasMore, recording.id == recordings.last?.id { onLoadMore() }
        }
    }

    /// The row text with every occurrence of `query` marked, ignoring case; when there is one, the text starts
    /// a few characters before the first so the single line shows it.
    private static func rowText(_ text: String, marking query: String) -> AttributedString {
        guard !query.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
            let first = text.range(of: query, options: .caseInsensitive)
        else { return AttributedString(text) }
        let start = text.index(first.lowerBound, offsetBy: -20, limitedBy: text.startIndex) ?? text.startIndex
        var shown = AttributedString((start > text.startIndex ? "…" : "") + text[start...])
        var rest = shown.startIndex
        while let match = shown[rest...].range(of: query, options: .caseInsensitive) {
            shown[match].backgroundColor = SearchHighlight.background
            shown[match].foregroundColor = AppColors.textPrimary
            rest = match.upperBound
        }
        return shown
    }

    private static func title(of id: String) -> String {
        RecordingID.date(from: id)?.formatted(.dateTime.day().month(.abbreviated).hour().minute()) ?? id
    }
}
