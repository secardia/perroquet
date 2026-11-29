import AppKit
import SwiftUI

/// Colour marking the occurrences of the searched text.
enum SearchHighlight {
    static let background = AppColors.accent.opacity(0.35)
}

/// Plain-text editor of a transcript that marks every occurrence of `highlight`, ignoring case, with temporary
/// attributes of the layout manager: the edited text never carries the marking, and every change is redrawn.
struct TranscriptEditor: NSViewRepresentable {
    @Binding var text: String
    /// Text to mark; blank marks nothing.
    let highlight: String

    func makeCoordinator() -> Coordinator {
        Coordinator(text: $text)
    }

    func makeNSView(context: Context) -> NSScrollView {
        let scrollView = NSScrollView()
        scrollView.drawsBackground = false
        scrollView.borderType = .noBorder
        scrollView.hasVerticalScroller = true
        scrollView.autohidesScrollers = true
        // TextKit 1: its temporary attributes redraw when removed, unlike TextKit 2 rendering attributes.
        let textView = NSTextView(usingTextLayoutManager: false)
        textView.minSize = .zero
        textView.maxSize = NSSize(width: CGFloat.greatestFiniteMagnitude, height: CGFloat.greatestFiniteMagnitude)
        textView.isVerticallyResizable = true
        textView.isHorizontallyResizable = false
        textView.autoresizingMask = [.width]
        textView.textContainer?.widthTracksTextView = true
        scrollView.documentView = textView
        textView.delegate = context.coordinator
        textView.isRichText = false
        textView.importsGraphics = false
        textView.allowsUndo = true
        // The transcript is a reference: nothing may change it behind the user's back, and nothing is underlined.
        textView.isAutomaticSpellingCorrectionEnabled = false
        textView.isAutomaticTextReplacementEnabled = false
        textView.isAutomaticQuoteSubstitutionEnabled = false
        textView.isAutomaticDashSubstitutionEnabled = false
        textView.isAutomaticTextCompletionEnabled = false
        textView.isAutomaticDataDetectionEnabled = false
        textView.isAutomaticLinkDetectionEnabled = false
        textView.inlinePredictionType = .no
        textView.isGrammarCheckingEnabled = false
        textView.isContinuousSpellCheckingEnabled = false
        textView.drawsBackground = false
        textView.insertionPointColor = NSColor(AppColors.textPrimary)
        textView.typingAttributes = Self.attributes
        return scrollView
    }

    func updateNSView(_ scrollView: NSScrollView, context: Context) {
        let textView = Self.textView(in: scrollView)
        context.coordinator.text = $text
        if textView.string != text {
            textView.textStorage?.setAttributedString(NSAttributedString(string: text, attributes: Self.attributes))
        }
        context.coordinator.highlight = highlight
        context.coordinator.mark(in: textView)
    }

    private static let attributes: [NSAttributedString.Key: Any] = {
        let paragraph = NSMutableParagraphStyle()
        paragraph.lineSpacing = 4
        return [
            .font: NSFont.systemFont(ofSize: 15),
            .foregroundColor: NSColor(AppColors.textPrimary),
            .paragraphStyle: paragraph,
        ]
    }()

    private static func textView(in scrollView: NSScrollView) -> NSTextView {
        scrollView.documentView as! NSTextView
    }

    @MainActor
    final class Coordinator: NSObject, NSTextViewDelegate {
        var text: Binding<String>
        var highlight = ""

        init(text: Binding<String>) {
            self.text = text
        }

        func textDidChange(_ notification: Notification) {
            guard let textView = notification.object as? NSTextView else { return }
            text.wrappedValue = textView.string
            mark(in: textView)
        }

        /// Replaces the marking with the occurrences of `highlight` in the current text.
        func mark(in textView: NSTextView) {
            guard let layout = textView.layoutManager else { return }
            let string = textView.string as NSString
            layout.removeTemporaryAttribute(.backgroundColor, forCharacterRange: NSRange(location: 0, length: string.length))
            guard !highlight.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return }
            let color = NSColor(SearchHighlight.background)
            var from = 0
            while from < string.length {
                let found = string.range(
                    of: highlight, options: .caseInsensitive, range: NSRange(location: from, length: string.length - from))
                guard found.location != NSNotFound else { break }
                layout.addTemporaryAttribute(.backgroundColor, value: color, forCharacterRange: found)
                from = NSMaxRange(found)
            }
        }
    }
}
