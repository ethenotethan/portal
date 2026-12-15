#if os(macOS)
import AppKit
import SwiftUI

/// The same AppKit editor serves both private-chat composers. AppKit owns caret,
/// selection, scrolling, and text input (including marked text during IME input).
internal struct DesktopPrivateChatComposer: NSViewRepresentable {
    @Binding internal var draft: String
    internal let prompt: String
    internal let identifier: String
    internal let canSend: Bool
    internal let send: () -> Void

    private static let font = NSFont.systemFont(ofSize: NSFont.systemFontSize)
    private static let inset = NSSize(width: 0, height: 4)

    internal func makeNSView(context: Context) -> NSScrollView {
        let scroll = NSScrollView(frame: NSRect(x: 0, y: 0, width: 100, height: 28))
        scroll.drawsBackground = false
        scroll.hasVerticalScroller = true
        scroll.autohidesScrollers = true
        scroll.scrollerStyle = .overlay
        scroll.borderType = .noBorder
        let editor = Editor(frame: NSRect(origin: .zero, size: scroll.contentSize))
        editor.drawsBackground = false
        editor.textColor = .labelColor
        editor.font = Self.font
        editor.isRichText = false
        editor.importsGraphics = false
        editor.allowsUndo = true
        editor.isVerticallyResizable = true
        editor.isHorizontallyResizable = false
        editor.minSize = .zero
        editor.autoresizingMask = [.width]
        editor.textContainerInset = Self.inset
        editor.textContainer?.lineFragmentPadding = 0
        editor.textContainer?.widthTracksTextView = true
        editor.delegate = context.coordinator
        scroll.documentView = editor
        return scroll
    }

    internal func updateNSView(_ scroll: NSScrollView, context: Context) {
        context.coordinator.parent = self
        guard let editor = scroll.documentView as? Editor else { return }
        if editor.string != draft {
            // A completed send should not undo back into already-sent text.
            editor.breakUndoCoalescing()
            editor.undoManager?.removeAllActions(withTarget: editor)
            editor.string = draft
            editor.scrollRangeToVisible(NSRange(location: editor.string.utf16.count, length: 0))
        }
        editor.placeholder = prompt
        editor.setAccessibilityLabel(prompt)
        editor.setAccessibilityIdentifier(identifier)
        editor.setAccessibilityHelp("Return to send. Shift–Return for a new line.")
    }

    internal func sizeThatFits(_ proposal: ProposedViewSize, nsView: NSScrollView, context: Context) -> CGSize? {
        guard let width = proposal.width, width > 0 else { return nil }
        return CGSize(width: width, height: Self.editorHeight(for: draft, width: width))
    }

    internal static func editorHeight(for draft: String, width: CGFloat) -> CGFloat {
        let line = ceil(Self.font.ascender - Self.font.descender + Self.font.leading)
        // Include an empty last line when the caret follows a trailing Return.
        let text = draft.isEmpty || draft.hasSuffix("\n") ? draft + "\u{200B}" : draft
        let measured = (text as NSString).boundingRect(
            with: CGSize(width: width, height: .greatestFiniteMagnitude),
            options: [.usesLineFragmentOrigin, .usesFontLeading], attributes: [.font: Self.font]
        ).height
        return min(max(ceil(measured), line), 6 * line) + 2 * Self.inset.height
    }

    internal func makeCoordinator() -> Coordinator { Coordinator(parent: self) }

    internal final class Coordinator: NSObject, NSTextViewDelegate {
        fileprivate var parent: DesktopPrivateChatComposer

        fileprivate init(parent: DesktopPrivateChatComposer) { self.parent = parent }

        internal func textDidChange(_ notification: Notification) {
            guard let editor = notification.object as? NSTextView else { return }
            parent.draft = editor.string
        }

        internal func textView(_ textView: NSTextView, doCommandBy commandSelector: Selector) -> Bool {
            guard commandSelector == #selector(NSResponder.insertNewline(_:)),
                  !textView.hasMarkedText(), let event = NSApp.currentEvent, event.type == .keyDown,
                  event.keyCode == 36 || event.keyCode == 76 else { return false }
            let modifiers = event.modifierFlags.intersection([.shift, .control, .option, .command])
            guard modifiers.isEmpty else { return false }
            if !event.isARepeat, parent.canSend { parent.send() }
            return true
        }
    }

    private final class Editor: NSTextView {
        var placeholder = "" { didSet { if placeholder != oldValue { needsDisplay = true } } }

        override func draw(_ dirtyRect: NSRect) {
            super.draw(dirtyRect)
            guard string.isEmpty else { return }
            (placeholder as NSString).draw(at: textContainerOrigin, withAttributes: [
                .font: DesktopPrivateChatComposer.font, .foregroundColor: NSColor.placeholderTextColor
            ])
        }
    }
}
#endif
