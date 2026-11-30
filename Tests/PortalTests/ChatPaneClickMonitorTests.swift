#if os(macOS)
import AppKit
import Testing
@testable import Portal

// The chat pane's click monitor hands the keyboard to the chat composer when
// the reader clicks around the transcript. It keeps seeing clicks while another
// surface is drawn over the chat, and must leave those alone.

@Suite("Chat pane click monitor", .serialized)
@MainActor
internal struct ChatPaneClickMonitorTests {
    private struct Stage {
        let window: NSWindow
        let monitor: ClickMonitorView
        let composer: FocusableTextView
        let other: NSTextView
    }

    private func stage() -> Stage {
        let window = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 400, height: 300),
            styleMask: [.titled], backing: .buffered, defer: false)
        let content = NSView(frame: NSRect(x: 0, y: 0, width: 400, height: 300))
        window.contentView = content
        let monitor = ClickMonitorView(frame: content.bounds)
        let composer = FocusableTextView(frame: NSRect(x: 0, y: 0, width: 400, height: 30))
        let other = NSTextView(frame: NSRect(x: 0, y: 200, width: 400, height: 30))
        other.isEditable = true
        content.addSubview(monitor)
        content.addSubview(composer)
        content.addSubview(other)
        monitor.textViewRef = composer
        return Stage(window: window, monitor: monitor, composer: composer, other: other)
    }

    /// A mouse-up in the empty middle of the pane.
    private func click(in window: NSWindow) -> NSEvent? {
        NSEvent.mouseEvent(
            with: .leftMouseUp, location: NSPoint(x: 200, y: 120), modifierFlags: [], timestamp: 0,
            windowNumber: window.windowNumber, context: nil, eventNumber: 0, clickCount: 1, pressure: 0)
    }

    @Test("a click on the bare pane hands the keyboard to the composer")
    internal func reclaimsOnBarePane() throws {
        let stage = stage()
        stage.window.makeFirstResponder(nil)
        stage.monitor.handleClick(try #require(click(in: stage.window)))
        #expect(stage.window.firstResponder === stage.composer)
    }

    @Test("while another surface covers the chat, clicks are not the composer's")
    internal func standsDownWhenCovered() throws {
        let stage = stage()
        stage.window.makeFirstResponder(nil)
        stage.monitor.isCovered = true
        stage.monitor.handleClick(try #require(click(in: stage.window)))
        #expect(stage.window.firstResponder !== stage.composer)
    }

    @Test("a text field the click just focused keeps the keyboard")
    internal func leavesOtherEditableText() throws {
        let stage = stage()
        #expect(stage.window.makeFirstResponder(stage.other))
        stage.monitor.handleClick(try #require(click(in: stage.window)))
        #expect(stage.window.firstResponder === stage.other)

        // Selectable but not editable text is not typing: the composer takes over.
        stage.other.isEditable = false
        stage.monitor.handleClick(try #require(click(in: stage.window)))
        #expect(stage.window.firstResponder === stage.composer)
    }

    @Test("the rule itself")
    internal func rule() {
        #expect(ClickMonitorView.shouldReclaimFocus(isCovered: false, responderIsOtherEditableText: false))
        #expect(!ClickMonitorView.shouldReclaimFocus(isCovered: true, responderIsOtherEditableText: false))
        #expect(!ClickMonitorView.shouldReclaimFocus(isCovered: false, responderIsOtherEditableText: true))
    }
}
#endif
