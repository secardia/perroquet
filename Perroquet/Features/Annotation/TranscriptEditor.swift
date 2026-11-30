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
        // A plain-text view falls back on these when its text is emptied; without them, text typed into an empty
        // editor has no colour and draws black.
        textView.font = Self.attributes[.font] as? NSFont
        textView.textColor = Self.attributes[.foregroundColor] as? NSColor
        textView.defaultParagraphStyle = Self.attributes[.paragraphStyle] as? NSParagraphStyle
        textView.typingAttributes = Self.attributes
        return scrollView
    }

    func updateNSView(_ scrollView: NSScrollView, context: Context) {
        let textView = Self.textView(in: scrollView)
        let coordinator = context.coordinator
        coordinator.text = $text
        let replaced = textView.string != text
        if replaced {
            // Another transcript (or a reloaded one): start at its top, and forget the undo history of the previous
            // text, whose ranges no longer apply.
            textView.textStorage?.setAttributedString(NSAttributedString(string: text, attributes: Self.attributes))
            textView.typingAttributes = Self.attributes
            textView.setSelectedRange(NSRange(location: 0, length: 0))
            textView.scrollToBeginningOfDocument(nil)
            coordinator.undo.removeAllActions()
        }
        // SwiftUI updates the view on every redraw of the editor (each tick of the player): mark only on change.
        if replaced || coordinator.highlight != highlight {
            coordinator.highlight = highlight
            coordinator.mark(in: textView)
        }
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
        /// Undo history of this editor alone: the window's one is shared with the search field and outlives a
        /// transcript, so ⌘Z there could replay edits of the previous recording on the current one.
        let undo = UndoManager()

        init(text: Binding<String>) {
            self.text = text
        }

        func undoManager(for view: NSTextView) -> UndoManager? {
            undo
        }

        /// Every insertion (typing, paste, drop, accented letters composed with a dead key) takes the editor's
        /// attributes, whatever the text view derived from the text around it.
        func textView(
            _ textView: NSTextView, shouldChangeTextIn affectedCharRange: NSRange, replacementString: String?
        ) -> Bool {
            textView.typingAttributes = TranscriptEditor.attributes
            return true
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
