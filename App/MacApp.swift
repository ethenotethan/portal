import SwiftUI
import AppKit

@main
struct PortalAppMac: App {
    @NSApplicationDelegateAdaptor(PortalAppDelegate.self) private var appDelegate
    @StateObject private var settings = SettingsViewModel()
    @StateObject private var sessionList = SessionListViewModel()
    @StateObject private var personaManager = PersonaManager()
    @StateObject private var spawnTreeStore = SpawnTreeStore()
    @StateObject private var gatewayClientWrapper = GatewayClientWrapper()
    @StateObject private var capabilitiesStore = GatewayCapabilitiesStore()
    @StateObject private var celebrationManager = CelebrationManager.shared
    @StateObject private var ttsService = TTSService.shared
    @StateObject private var xAuth = XAuthService()

    init() {
        configurePortalMacApplication()
        startPortalPerfInstrumentation()
        startPortalLogSink()
        startPortalSessionHealthMonitor()
    }

    var body: some Scene {
        WindowGroup {
            ContentView()
                .task { attachPortalSessionHealthSources(gateway: gatewayClientWrapper, sessions: sessionList) }
                .environmentObject(settings)
                .environmentObject(sessionList)
                .environmentObject(personaManager)
                .environmentObject(spawnTreeStore)
                .environmentObject(gatewayClientWrapper)
                .environmentObject(capabilitiesStore)
                .environmentObject(celebrationManager)
                .environmentObject(ttsService)
                .environmentObject(xAuth)
                .background(MacWindowConfigurator())
                .perfOverlay()
                // Applied per scene root rather than once: SwiftUI scenes are
                // siblings, so a modifier on one does not reach the others, and
                // the settings window is exactly where the user is looking when
                // they change this.
                .portalAppFont()
        }
        .windowStyle(.hiddenTitleBar)
        .defaultSize(width: 900, height: 700)
        .commands {
            // Keep the app alive when the last window closes so notifications
            // (approval requests, cron completions) still surface in the menu bar.
            CommandGroup(replacing: .appTermination) {}
            // Help ▸ Capture Diagnostics Now: a session-health bundle on demand,
            // for the moment the app is visibly in its bad state.
            CommandGroup(after: .help) {
                Button("Capture Diagnostics Now") {
                    Task { await capturePortalDiagnostics() }
                }
                .keyboardShortcut("d", modifiers: [.command, .option, .shift])
            }
        }

        Settings {
            SettingsView()
                .environmentObject(settings)
                .environmentObject(personaManager)
                .environmentObject(capabilitiesStore)
                .environmentObject(gatewayClientWrapper)
                .portalAppFont()
        }

        // A menu-bar item that stays reachable when every window is closed
        // (the app keeps running in the background). Shows live connection +
        // session state and routes quick actions through the deep-link scheme.
        MenuBarExtra {
            PortalMenuBarContent(
                sessionList: sessionList,
                gateway: gatewayClientWrapper,
                personaManager: personaManager
            )
            .portalAppFont()
        } label: {
            // Not the label: that is a menu-bar glyph rendered by the system
            // next to the OS's own items, and restyling it makes Portal the odd
            // one out in the menu bar.
            PortalMenuBarLabel()
        }
        .menuBarExtraStyle(.window)
    }
}

/// AppKit-level hooks that SwiftUI doesn't expose directly.
///
/// Two responsibilities matter for the notification / deep-link fix:
///   1. `applicationShouldHandleReopen` — when the user clicks the Dock icon
///      or re-activates a hidden window, bring it back to the front. Without
///      this, the running app can sit behind other windows and the user
///      perceives a "nothing happened" tap.
///   2. `application(_:open:)` is the AppKit-level entry point for
///      `hermesnative://` URLs. SwiftUI's `.onOpenURL` already handles this,
///      but having the delegate in place keeps the activation flow reliable
///      across the whole app lifecycle.
final class PortalAppDelegate: NSObject, NSApplicationDelegate {
    func applicationWillFinishLaunching(_ notification: Notification) {
        requestPortalNotificationAuthorization()
    }

    func applicationDidFinishLaunching(_ notification: Notification) {
        // Ask the OS for an APNs device token. Silently unavailable when the
        // build lacks the push entitlement/provisioning (e.g. unsigned CI
        // builds) — local notifications keep working either way.
        PushRegistrationService.requestDeviceToken()
    }

    func application(_ application: NSApplication, didRegisterForRemoteNotificationsWithDeviceToken deviceToken: Data) {
        PushRegistrationService.shared.store(deviceToken: deviceToken)
    }

    func application(_ application: NSApplication, didFailToRegisterForRemoteNotificationsWithError error: Error) {
        PushRegistrationService.shared.registrationFailed(error)
    }

    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows flag: Bool) -> Bool {
        if !flag {
            // Reopen the main window group if every window was closed.
            for window in NSApp.windows {
                window.makeKeyAndOrderFront(nil)
            }
        } else {
            for window in NSApp.windows where window.canBecomeKey {
                window.makeKeyAndOrderFront(nil)
            }
        }
        NSApp.activate(ignoringOtherApps: true)
        return true
    }

    func application(_ application: NSApplication, open urls: [URL]) {
        // SwiftUI's .onOpenURL handles routing, but we still need to ensure
        // the running app is the active one so the user sees the result.
        NSApp.activate(ignoringOtherApps: true)
    }

    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool {
        // Stay alive in the background so notification permission and the
        // gateway WebSocket remain functional. The user can quit explicitly
        // via Cmd-Q. (AppKit's default is true; we override to false.)
        false
    }
}
