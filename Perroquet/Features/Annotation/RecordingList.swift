import PerroquetCore
import SwiftUI

/// Column of recordings with one selected, under a field searching their transcriptions:
/// date and length, then one line of text.
struct RecordingList: View {
    @Binding var query: SearchQuery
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
            if recordings.isEmpty, !query.isBlank {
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
                "Search", text: $query.text,
                prompt: Text("Search").foregroundStyle(AppColors.textTertiary))
                .textFieldStyle(.plain)
                .foregroundStyle(AppColors.textPrimary)
                // The caret takes the tint: without it, it turns to the system blue once typing starts.
                .tint(AppColors.textPrimary)
                .focused($searchFocused)
            if !query.text.isEmpty {
                Button { query.text = "" } label: {
                    Image(systemName: "xmark.circle.fill")
                        .foregroundStyle(AppColors.textTertiary)
                }
                .buttonStyle(.plain)
                .help("Clear search")
            }
            HStack(spacing: 2) {
                SearchOptionToggle(isOn: $query.matchesCase, name: "Match case") {
                    Text(verbatim: "Aa")
                }
                SearchOptionToggle(isOn: $query.matchesWholeWord, name: "Match whole word") {
                    WholeWordGlyph()
                }
            }
            // The 18 pt toggles must not make the field taller than its text.
            .padding(.vertical, -1)
        }
        .font(.system(size: 13))
        .padding(.horizontal, 10)
        .padding(.vertical, 6)
        .background(
            RoundedRectangle(cornerRadius: ControlCorners.button, style: .continuous)
                .fill(searchFocused || !query.text.isEmpty ? AppColors.card : Color.clear))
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

    /// The row text with every match of `query` marked; when there is one, the text starts a few characters before
    /// the first so the single line shows it.
    private static func rowText(_ text: String, marking query: SearchQuery) -> AttributedString {
        let matches = query.matches(in: text)
        guard let first = matches.first else { return AttributedString(text) }
        let start = text.index(first.lowerBound, offsetBy: -20, limitedBy: text.startIndex) ?? text.startIndex
        var shown = AttributedString(start > text.startIndex ? "…" : "")
        var rest = start
        for match in matches {
            shown += AttributedString(text[rest..<match.lowerBound])
            var marked = AttributedString(text[match])
            marked.backgroundColor = SearchHighlight.background
            marked.foregroundColor = AppColors.textPrimary
            shown += marked
            rest = match.upperBound
        }
        return shown + AttributedString(text[rest...])
    }

    private static func title(of id: String) -> String {
        RecordingID.date(from: id)?.formatted(.dateTime.day().month(.abbreviated).hour().minute()) ?? id
    }
}

/// Small on/off button of a search option, inside the search field, as in VS Code: a grey background under the
/// pointer, a brighter glyph on that background once on (switched on release), and a small label over the field
/// naming the option.
private struct SearchOptionToggle<Label: View>: View {
    @Binding var isOn: Bool
    let name: LocalizedStringKey
    @ViewBuilder let label: Label

    @State private var isHovered = false
    @State private var showsName = false

    var body: some View {
        // A Button, not a Toggle in button style: that one flips the value twice per click on macOS.
        Button { isOn.toggle() } label: {
            label
                .font(.system(size: 11))
                .foregroundStyle(isOn ? AppColors.textPrimary : AppColors.textSecondary)
                .frame(width: 18, height: 18)
                .background(
                    RoundedRectangle(cornerRadius: 3, style: .continuous)
                        .fill(background))
                .contentShape(Rectangle())
                .animation(.easeOut(duration: 0.12), value: isOn)
                .animation(.easeOut(duration: 0.12), value: isHovered)
        }
        .buttonStyle(NoPressButtonStyle())
        .focusable(false)
        .onHover { isHovered = $0 }
        .task(id: isHovered) {
            guard isHovered else {
                showsName = false
                return
            }
            try? await Task.sleep(for: .milliseconds(150))
            if !Task.isCancelled { showsName = true }
        }
        .overlay(alignment: .bottomTrailing) {
            if showsName {
                Text(name)
                    .font(.system(size: 11))
                    .foregroundStyle(AppColors.textPrimary)
                    .fixedSize()
                    .padding(.horizontal, 6)
                    .padding(.vertical, 2)
                    .background(
                        RoundedRectangle(cornerRadius: 4, style: .continuous)
                            .fill(AppColors.button))
                    // Over the field, its right edge on the button's so it stays inside the list column.
                    .offset(y: -26)
                    .allowsHitTesting(false)
            }
        }
        .accessibilityLabel(Text(name))
        .accessibilityAddTraits(.isToggle)
        .accessibilityValue(isOn ? Text("On") : Text("Off"))
    }

    /// Three looks only, as in VS Code: nothing, under the pointer, on (whether under the pointer or not).
    private var background: Color {
        if isOn { return AppColors.buttonPressed }
        return isHovered ? AppColors.button : .clear
    }
}

/// Shows the label as is: pressing changes nothing, only the release acts.
private struct NoPressButtonStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
    }
}

/// "ab" over a bracket open at the top, the usual sign of a whole-word search. The bracket hangs under the text, so
/// "ab" sits on the same line as "Aa".
private struct WholeWordGlyph: View {
    var body: some View {
        Text(verbatim: "ab")
            .font(.system(size: 10))
            .overlay(alignment: .bottom) {
                Bracket()
                    .stroke(style: StrokeStyle(lineWidth: 1, lineCap: .round, lineJoin: .round))
                    .frame(width: 10, height: 2)
                    .offset(y: 2)
            }
            .offset(y: -2)
    }

    private struct Bracket: Shape {
        func path(in rect: CGRect) -> Path {
            var path = Path()
            path.move(to: CGPoint(x: rect.minX, y: rect.minY))
            path.addLine(to: CGPoint(x: rect.minX, y: rect.maxY))
            path.addLine(to: CGPoint(x: rect.maxX, y: rect.maxY))
            path.addLine(to: CGPoint(x: rect.maxX, y: rect.minY))
            return path
        }
    }
}

