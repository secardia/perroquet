import AppKit
import PerroquetCore
import SwiftUI

/// Menu bar item label. Every icon is drawn on a canvas the size of the parrot, so the status item keeps
/// one width and does not shift when the icon changes.
/// Each change of `shakeTrigger` shakes the icon side to side, the macOS "no", for a shortcut press that was refused.
struct MenuBarLabel: View {
    let icon: MenuBarIcon
    let shakeTrigger: Int

    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    /// Horizontal shift of the icon on its canvas during a shake, in points.
    @State private var shakeOffset: CGFloat = 0
    @State private var shaking: Task<Void, Never>?

    /// Point size of the SF Symbols drawn in place of the parrot.
    private static let symbolPointSize: CGFloat = 14
    /// Successive shifts of a shake, a damped left-right swing ending at rest.
    private static let shakeOffsets: [CGFloat] = [-2, 2, -2, 1.5, -1, 1, 0]
    private static let shakeFrameDuration = Duration.milliseconds(45)

    var body: some View {
        let image = Self.image(for: icon)
        Image(nsImage: shakeOffset == 0 ? image : Self.shifted(image, by: shakeOffset))
            .accessibilityLabel(Self.accessibilityLabel(for: icon))
            .onChange(of: shakeTrigger) {
                guard !reduceMotion else { return }
                shaking?.cancel()
                shaking = Task { await shake() }
            }
    }

    private func shake() async {
        for offset in Self.shakeOffsets {
            shakeOffset = offset
            guard (try? await Task.sleep(for: Self.shakeFrameDuration)) != nil else { return }
        }
    }

    private static func accessibilityLabel(for icon: MenuBarIcon) -> Text {
        switch icon {
        case .idle: Text(verbatim: Bundle.main.appName)
        case .transcribing: Text("Transcribing")
        case .cancelled: Text("Dictation cancelled")
        case .problem: Text("Problem")
        }
    }

    private static let parrot: NSImage = {
        let image = NSImage(resource: .menuBarIcon)
        image.isTemplate = true
        return image
    }()

    private static func image(for icon: MenuBarIcon) -> NSImage {
        switch icon {
        case .idle: parrot
        case .transcribing: centredSymbol("ellipsis")
        case .cancelled: centredSymbol("xmark")
        case .problem: centredSymbol("exclamationmark.triangle")
        }
    }

    /// `image` moved `offset` points sideways on a canvas of its own size; the edge that goes past is clipped.
    private static func shifted(_ image: NSImage, by offset: CGFloat) -> NSImage {
        let shifted = NSImage(size: image.size, flipped: false) { rect in
            image.draw(in: rect.offsetBy(dx: offset, dy: 0))
            return true
        }
        shifted.isTemplate = true
        return shifted
    }

    /// Draws the symbol centred on a transparent canvas the size of the parrot.
    private static func centredSymbol(_ name: String) -> NSImage {
        let configuration = NSImage.SymbolConfiguration(pointSize: symbolPointSize, weight: .regular)
        guard
            let symbol = NSImage(systemSymbolName: name, accessibilityDescription: nil)?
                .withSymbolConfiguration(configuration)
        else {
            assertionFailure("Unknown SF Symbol \(name)")
            return parrot
        }
        let canvas = parrot.size
        let image = NSImage(size: canvas, flipped: false) { _ in
            let origin = NSPoint(x: (canvas.width - symbol.size.width) / 2, y: (canvas.height - symbol.size.height) / 2)
            symbol.draw(in: NSRect(origin: origin, size: symbol.size))
            return true
        }
        image.isTemplate = true
        return image
    }
}
