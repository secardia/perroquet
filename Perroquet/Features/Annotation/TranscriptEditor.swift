import AppKit
import PerroquetCore
import SwiftUI

/// Colour marking the occurrences of the searched text.
enum SearchHighlight {
    static let background = AppColors.accent.opacity(0.35)
}

/// Plain-text editor of a transcript that marks every match of the search `highlight` with temporary
/// attributes of the layout manager: the edited text never carries the marking, and every change is redrawn.
struct TranscriptEditor: NSViewRepresentable {
    @Binding var text: String
    /// Search to mark; blank marks nothing.
    let highlight: SearchQuery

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
        let textView = TranscriptTextView(usingTextLayoutManager: false)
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
        // SwiftUI updates the view on every redraw of the editor: mark only on change.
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
        var highlight = SearchQuery()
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

        /// Replaces the marking with the matches of `highlight` in the current text.
        func mark(in textView: NSTextView) {
            guard let layout = textView.layoutManager else { return }
            let string = textView.string
            layout.removeTemporaryAttribute(.backgroundColor, forCharacterRange: NSRange(string.startIndex..., in: string))
            let color = NSColor(SearchHighlight.background)
            for match in highlight.matches(in: string) {
                layout.addTemporaryAttribute(.backgroundColor, value: color, forCharacterRange: NSRange(match, in: string))
            }
        }
    }
}

/// Text view where a click under the last line puts the caret on that line, under the pointer, from the press on: by
/// default the press puts the caret at the end of the text and only the release moves it under the pointer.
final class TranscriptTextView: NSTextView {
    override func mouseDown(with event: NSEvent) {
        // Only a plain single click is handled here: AppKit's own tracking would read the release, still under the
        // text, as the end of the text and select up to it. Double clicks, modified clicks (shift extends, control
        // opens the menu), and clicks while a dead key is pending keep the default behavior.
        guard event.clickCount == 1, !hasMarkedText(),
            event.modifierFlags.intersection(.deviceIndependentFlagsMask)
                .isDisjoint(with: [.shift, .command, .option, .control]),
            let index = insertionIndexOnLastLine(under: event)
        else { return super.mouseDown(with: event) }
        window?.makeFirstResponder(self)
        setSelectedRange(NSRange(location: index, length: 0))
    }

    /// Insertion index on the last line at the pointer's x when `event` is under that line; nil otherwise.
    private func insertionIndexOnLastLine(under event: NSEvent) -> Int? {
        guard let layout = layoutManager, let container = textContainer else { return nil }
        layout.ensureLayout(for: container)
        var line = layout.extraLineFragmentRect
        if line.isEmpty {
            guard layout.numberOfGlyphs > 0 else { return nil }
            line = layout.lineFragmentRect(forGlyphAt: layout.numberOfGlyphs - 1, effectiveRange: nil)
        }
        line.origin.y += textContainerOrigin.y
        var point = convert(event.locationInWindow, from: nil)
        guard point.y > line.maxY else { return nil }
        point.y = line.midY
        return characterIndexForInsertion(at: point)
    }
}
