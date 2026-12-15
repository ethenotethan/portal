#if os(macOS)
import AppKit
import SwiftUI

/// Keep both views at the same structural position during resize and expansion;
/// remounting the thread would reset the transcript, editor focus, and activity.
internal struct DesktopPrivateChatSplit<Home: View, Thread: View>: View {
    internal let hasThread: Bool
    @ViewBuilder internal let home: () -> Home
    @ViewBuilder internal let thread: (_ toggleExpansion: (() -> Void)?, _ expanded: Bool) -> Thread

    @State private var expanded = false
    @State private var preferredWidth: CGFloat = 440
    @GestureState private var drag: CGFloat = 0

    private let minimumPane: CGFloat = 320
    private let dividerWidth: CGFloat = 9

    internal var body: some View {
        GeometryReader { geometry in
            let width = geometry.size.width
            let canSplit = width >= 2 * minimumPane + dividerWidth
            let showSplit = hasThread && canSplit && !expanded
            let threadWidth = clamped(preferredWidth, available: width)
            let visibleWidth = clamped(threadWidth - drag, available: width)
            ZStack(alignment: .trailing) {
                home()
                    .frame(width: hasThread && canSplit ? width - visibleWidth - dividerWidth : width)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .opacity(hasThread && !showSplit ? 0 : 1)
                    .allowsHitTesting(!hasThread || showSplit)
                    .accessibilityHidden(hasThread && !showSplit)
                if hasThread {
                    thread(canSplit ? { expanded.toggle() } : nil, !showSplit)
                        .frame(width: showSplit ? visibleWidth : width)
                }
                if showSplit {
                    divider(available: width, current: threadWidth)
                        .padding(.trailing, visibleWidth)
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
        .onChange(of: hasThread) { _, open in if !open { expanded = false } }
    }

    private func clamped(_ width: CGFloat, available: CGFloat) -> CGFloat {
        max(minimumPane, min(width, available - minimumPane - dividerWidth))
    }

    private func divider(available: CGFloat, current: CGFloat) -> some View {
        Rectangle()
            .fill(Theme.border)
            .frame(width: 1)
            .frame(width: dividerWidth)
            .contentShape(Rectangle())
            .gesture(DragGesture(minimumDistance: 1, coordinateSpace: .global)
                .updating($drag) { value, offset, _ in offset = value.translation.width }
                .onEnded { value in preferredWidth = clamped(current - value.translation.width, available: available) })
            .background {
                ResizeCursor().allowsHitTesting(false)
            }
            .accessibilityLabel("Thread width")
            .accessibilityIdentifier("portalThreadDivider")
            .accessibilityAdjustableAction { direction in
                switch direction {
                case .increment: preferredWidth = clamped(current + 32, available: available)
                case .decrement: preferredWidth = clamped(current - 32, available: available)
                @unknown default: break
                }
            }
    }

    private struct ResizeCursor: NSViewRepresentable {
        func makeNSView(context: Context) -> CursorView { CursorView() }
        func updateNSView(_ nsView: CursorView, context: Context) {}

        final class CursorView: NSView {
            override func resetCursorRects() { addCursorRect(bounds, cursor: .resizeLeftRight) }
        }
    }
}
#endif
