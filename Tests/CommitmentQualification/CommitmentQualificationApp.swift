import SwiftUI
#if os(macOS)
import AppKit
#endif

/// Dedicated native app host for the shipping commitment screen. It never
/// constructs SettingsViewModel or reads/writes the user's harness Keychain.
/// Both qualification targets compile the exact production Sources/Portal tree.
@main
internal struct CommitmentQualificationApp: App {
    #if os(macOS)
    @NSApplicationDelegateAdaptor(QualificationWindowDelegate.self) private var windowDelegate
    #endif
    internal var body: some Scene {
        #if os(macOS)
        Settings { EmptyView() }
        #else
        WindowGroup("Portal · Commitment qualification") {
            CommitmentQualificationRoot()
        }
        #endif
    }
}

#if os(macOS)
@MainActor
private final class QualificationWindowDelegate: NSObject, NSApplicationDelegate {
    private var window: NSWindow?

    func applicationDidFinishLaunching(_ notification: Notification) {
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 760, height: 680),
                              styleMask: [.titled, .closable, .resizable], backing: .buffered, defer: false)
        window.title = "Portal · Commitment qualification"
        window.contentView = NSHostingView(rootView: CommitmentQualificationRoot())
        window.center()
        window.orderFront(nil)
        self.window = window
    }
}
#endif

private struct CommitmentQualificationRoot: View {
    @StateObject private var client: GatewayClient
    @State private var filter: PromptCommitment.Status?
    @State private var detail: PromptCommitment?
    @State private var resumedSource = "No source resumed"

    init() {
        let address = ProcessInfo.processInfo.environment["COMMITMENT_QUALIFICATION_URL"] ?? "ws://127.0.0.1:18783/v1/ws"
        // This entry point can only contact an isolated loopback test backend.
        let candidate = URL(string: address)
        let url = candidate.flatMap { ["127.0.0.1", "localhost"].contains($0.host ?? "") ? $0 : nil }
        _client = StateObject(wrappedValue: GatewayClient(
            gatewayURL: url ?? URL(fileURLWithPath: "/invalid-qualification-url"), apiKey: ""
        ))
    }

    var body: some View {
        VStack(spacing: 0) {
            Text("Synthetic qualification · production screen + live gateway")
                .font(.caption).foregroundStyle(.secondary).padding(8)
            if case .connected = client.connectionState {
                CommitmentInboxView(gateway: client, filter: $filter, hasThread: { _ in false }, onOpen: { item in
                    Task {
                        let source = item.sourceSessionID
                        do {
                            let resumed = try await client.resumeSession(key: source)
                            resumedSource = "Resumed \(source) → \(resumed.sessionID)"
                        } catch {
                            resumedSource = error.localizedDescription
                        }
                    }
                }, detail: $detail)
            } else {
                ProgressView("Connecting to isolated backend")
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            }
            Text(resumedSource).font(.caption).padding(8)
                .accessibilityIdentifier("commitmentResumedSource")
        }
        .task {
            client.connect()
            #if os(macOS)
            guard let path = ProcessInfo.processInfo.environment["COMMITMENT_QUALIFICATION_SCREENSHOT_PATH"] else { return }
            try? await Task.sleep(for: .seconds(3))
            // Capture the actual running native window, not an ImageRenderer preview.
            if let view = NSApp.windows.first(where: { $0.isVisible })?.contentView,
               let bitmap = view.bitmapImageRepForCachingDisplay(in: view.bounds) {
                view.cacheDisplay(in: view.bounds, to: bitmap)
                try? bitmap.representation(using: .png, properties: [:])?.write(to: URL(fileURLWithPath: path))
            }
            #endif
        }
    }
}
