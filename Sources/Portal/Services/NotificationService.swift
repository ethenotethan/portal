import CryptoKit
import Foundation
import UserNotifications
import os
#if canImport(AppKit)
import AppKit
#endif
#if canImport(UIKit)
import UIKit
#endif

private let log = PortalLogger(category: "NotificationService")

/// Navigation-only payload naming the receiving device's exact saved gateway
/// scope without putting its address on the wire.
internal struct PrivateThreadNotificationRoute: Equatable, Sendable {
    internal static let payloadKey = "portal_route"
    internal let gatewayScope: String
    internal let sourceSessionID: String

    internal static func scopeToken(gatewayID: UUID, address: String) -> String {
        SHA256.hash(data: Data("portal-private-thread-v1\n\(gatewayID.uuidString)\n\(address)".utf8))
            .map { String(format: "%02x", $0) }.joined()
    }

    internal init?(payload: [AnyHashable: Any]) {
        guard payload[Self.payloadKey] as? String == "private_thread_v1",
              let gatewayScope = payload["gateway_scope"] as? String, gatewayScope.utf8.prefix(65).count == 64,
              gatewayScope.utf8.allSatisfy({ (48...57).contains($0) || (97...102).contains($0) }),
              let source = payload["source_session_id"] as? String,
              !source.isEmpty, source.utf8.prefix(257).count <= 256,
              source.utf8.allSatisfy({ byte in
                  (48...57).contains(byte) || (65...90).contains(byte) || (97...122).contains(byte)
                      || byte == 45 || byte == 95 || byte == 46 || byte == 58
              }) else { return nil }
        self.gatewayScope = gatewayScope
        self.sourceSessionID = source
    }
}

/// A tap can arrive before SwiftUI mounts. Hold only the latest validated
/// intent, never write it to disk, and never replay it on later reconnects.
internal struct PrivateThreadNotificationInbox {
    private var pending: (route: PrivateThreadNotificationRoute, deadline: ContinuousClock.Instant)?

    internal mutating func stage(_ route: PrivateThreadNotificationRoute, now: ContinuousClock.Instant) {
        pending = (route, now + .seconds(30))
    }

    internal mutating func take(gateway: String?, ready: Bool, now: ContinuousClock.Instant)
        -> PrivateThreadNotificationRoute? {
        guard let pending else { return nil }
        guard now < pending.deadline, gateway == nil || gateway == pending.route.gatewayScope else {
            self.pending = nil
            return nil
        }
        guard ready, gateway == pending.route.gatewayScope else { return nil }
        self.pending = nil
        return pending.route
    }
}

/// Posts local notifications for gateway events that require user action.
/// Fires when the app is backgrounded or the event is for a non-active session.
/// Suppresses notifications for the session the user is currently viewing.
@MainActor
final class NotificationService: NSObject, ObservableObject {
    static let shared = NotificationService()

    @Published internal private(set) var privateThreadTapID: UUID?
    private var privateThreadInbox = PrivateThreadNotificationInbox()

    internal func takePrivateThreadTap(gateway: String?, ready: Bool) -> PrivateThreadNotificationRoute? {
        privateThreadInbox.take(gateway: gateway, ready: ready, now: ContinuousClock.now)
    }

    private func stagePrivateThreadTap(_ route: PrivateThreadNotificationRoute) {
        privateThreadInbox.stage(route, now: ContinuousClock.now)
        privateThreadTapID = UUID()
    }

    /// Auto-detected: UNUserNotificationCenter throws NSInternalInconsistency
    /// ("bundleProxyForCurrentProcess is nil") in bundle-less test runners,
    /// and whether tests crashed depended on which suite touched .shared
    /// first (two suites set this manually; ordering decided the rest).
    /// Kept settable for explicit opt-in from UI-test hosts.
    static var isTestEnvironment: Bool = ProcessInfo.isTestProcess

    /// Set by ChatViewModel — the session the user is currently viewing.
    var activeSessionID: String? {
        didSet { UserDefaults.standard.set(activeSessionID, forKey: "portal.notificationActiveSessionID") }
    }

    /// Whether the app is in the foreground.
    var isForegrounded: Bool = true {
        didSet { UserDefaults.standard.set(isForegrounded, forKey: "portal.notificationIsForegrounded") }
    }

    override private init() {
        super.init()
        guard !Self.isTestEnvironment else { return }
        UNUserNotificationCenter.current().delegate = self
    }

    /// Call on app launch to request permission.
    func requestAuthorization() async -> Bool {
        guard !Self.isTestEnvironment else { return false }
        do {
            return try await UNUserNotificationCenter.current()
                .requestAuthorization(options: [.alert, .sound, .badge])
        } catch {
            log.error("Authorization failed: \(error)")
            return false
        }
    }

    // MARK: - Notification Triggers

    /// Post notification for approval request.
    func notifyApproval(sessionTitle: String, command: String, sessionID: String) {
        post(
            id: "approval-\(sessionID)",
            title: "Approval Required",
            body: command.truncated(to: 80),
            subtitle: sessionTitle,
            category: .approval,
            sessionID: sessionID
        )
    }

    /// Post notification for clarify request.
    func notifyClarify(sessionTitle: String, question: String, sessionID: String) {
        post(
            id: "clarify-\(sessionID)",
            title: "Question",
            body: question.truncated(to: 80),
            subtitle: sessionTitle,
            category: .clarify,
            sessionID: sessionID
        )
    }

    /// Post notification when agent finishes a response (non-blocking, just informational).
    func notifyResponseComplete(sessionTitle: String, preview: String, sessionID: String) {
        guard responseCompleteNotificationsEnabled else { return }
        post(
            id: "complete-\(sessionID)-\(UUID().uuidString.prefix(8))",
            title: sessionTitle,
            body: preview.truncated(to: 80),
            category: .responseComplete,
            sessionID: sessionID
        )
    }

    /// Post notification when a turn finishes (message.complete). Fires when
    /// the app is backgrounded OR the session isn't the active one; `post()`
    /// suppresses it for the foregrounded active session, matching the other
    /// triggers.
    func notifyTurnComplete(sessionTitle: String, preview: String, sessionID: String) {
        guard responseCompleteNotificationsEnabled else { return }
        post(
            id: "turn-complete-\(sessionID)-\(UUID().uuidString.prefix(8))",
            title: sessionTitle.isEmpty ? "Turn Complete" : sessionTitle,
            body: preview.isEmpty ? "Response complete" : preview.truncated(to: 80),
            category: .responseComplete,
            sessionID: sessionID
        )
    }

    /// Post notification for a gateway activity event.
    func notifyActivity(_ item: ActivityItem) {
        guard !item.isRead else { return }
        let prefix: String
        switch item.severity {
        case .error: prefix = "✗"
        case .warning: prefix = "⚠"
        case .info: prefix = "•"
        }
        post(
            id: "activity-\(item.id)",
            title: "\(prefix) \(item.title)",
            body: item.summary.truncated(to: 80),
            category: .activity,
            sessionID: item.sessionID
        )
    }

    /// Post notification for background task completion.
    func notifyBackgroundComplete(taskID: String, text: String) {
        post(
            id: "bg-\(taskID)",
            title: "Background Task Done",
            body: text.truncated(to: 80),
            category: .backgroundComplete,
            sessionID: nil
        )
    }

    /// Post notification when a cron job completes.
    func notifyCronComplete(jobName: String, status: String, jobID: String) {
        let statusLabel = status == "ok" ? "✓" : "✗"
        post(
            id: "cron-\(jobID)-\(UUID().uuidString.prefix(8))",
            title: "Cron: \(jobName)",
            body: "\(statusLabel) \(status)",
            category: .cronComplete,
            sessionID: nil
        )
    }

    /// The session health monitor wrote a diagnostic bundle: say where, and why.
    internal func notifyDiagnosticsBundle(folder: String, reasons: [String]) {
        post(
            id: "diagnostics-\(UUID().uuidString.prefix(8))",
            title: reasons.isEmpty ? "Diagnostics captured" : "Portal is degraded — diagnostics captured",
            body: reasons.isEmpty ? folder : reasons.joined(separator: "; "),
            subtitle: reasons.isEmpty ? nil : folder,
            category: .activity,
            sessionID: nil
        )
    }

    // MARK: - Private

    private enum NotificationCategory: String {
        case approval
        case clarify
        case responseComplete
        case backgroundComplete
        case cronComplete
        case activity
    }

    private var responseCompleteNotificationsEnabled: Bool {
        UserDefaults.standard.object(forKey: SettingsViewModel.responseCompleteNotificationsKey) as? Bool ?? true
    }

    private func post(
        id: String,
        title: String,
        body: String,
        subtitle: String? = nil,
        category: NotificationCategory,
        sessionID: String?
    ) {
        guard !Self.isTestEnvironment else { return }

        // Suppress if user is foregrounded AND viewing this session
        if isForegrounded, let sessionID, sessionID == activeSessionID {
            return
        }

        let content = UNMutableNotificationContent()
        content.title = title
        content.body = body
        if let subtitle { content.subtitle = subtitle }
        content.sound = .default
        content.categoryIdentifier = category.rawValue
        if let sessionID {
            content.userInfo["session_id"] = sessionID
            if let url = PortalDeepLink.session(sessionID).url {
                content.userInfo["url"] = url.absoluteString
            }
        }

        let request = UNNotificationRequest(
            identifier: id,
            content: content,
            trigger: nil // Immediate
        )

        Task {
            guard await ensureAuthorizedForPosting() else { return }
            do {
                try await UNUserNotificationCenter.current().add(request)
            } catch {
                log.error("Failed to post: \(error)")
            }
        }
    }

    private func ensureAuthorizedForPosting() async -> Bool {
        let center = UNUserNotificationCenter.current()
        let settings = await center.notificationSettings()
        switch settings.authorizationStatus {
        case .authorized, .provisional, .ephemeral:
            return true
        case .notDetermined:
            return await requestAuthorization()
        case .denied:
            return false
        @unknown default:
            return false
        }
    }
}

// MARK: - UNUserNotificationCenterDelegate

extension NotificationService: UNUserNotificationCenterDelegate {
    /// Show notifications even when app is in foreground — but suppress for active session.
    nonisolated func userNotificationCenter(
        _ center: UNUserNotificationCenter,
        willPresent notification: UNNotification,
        withCompletionHandler completionHandler: @escaping (UNNotificationPresentationOptions) -> Void
    ) {
        let sessionID = notification.request.content.userInfo["session_id"] as? String
        let isFG = UserDefaults.standard.bool(forKey: "portal.notificationIsForegrounded")
        let activeID = UserDefaults.standard.string(forKey: "portal.notificationActiveSessionID")
        if isFG, let sessionID, sessionID == activeID {
            completionHandler([]) // Deliver silently, no banner/sound
        } else {
            completionHandler([.banner, .sound])
        }
    }

    /// The system has already launched/reused the app. Route in-process;
    /// opening our own URL through the OS can spawn a duplicate on macOS.
    nonisolated func userNotificationCenter(
        _ center: UNUserNotificationCenter,
        didReceive response: UNNotificationResponse
    ) async {
        guard response.actionIdentifier == UNNotificationDefaultActionIdentifier else { return }
        let userInfo = response.notification.request.content.userInfo
        if userInfo[PrivateThreadNotificationRoute.payloadKey] != nil {
            // A malformed or unknown versioned payload must not fall back to
            // legacy session/URL handling, even if it carries those fields.
            guard let route = PrivateThreadNotificationRoute(payload: userInfo) else { return }
            await MainActor.run {
                self.stagePrivateThreadTap(route)
                Self.activateAppForUserInteraction()
            }
            return
        }
        let sessionID = userInfo["session_id"] as? String
        let urlString = userInfo["url"] as? String

        await MainActor.run {
            Self.activateAppForUserInteraction()

            // This delegate already runs inside the live app process (the
            // system reuses/launches the running instance to deliver the
            // tap). Route the session switch IN-PROCESS. Calling
            // NSWorkspace.open(hermesnative://…) here on macOS bounces the
            // URL back out through Launch Services, which spawns a second
            // app instance instead of reusing this one — the exact bug we
            // saw. Post directly to the running UI instead.
            if let sessionID {
                NotificationCenter.default.post(
                    name: .hermesSwitchToSession,
                    object: nil,
                    userInfo: ["session_id": sessionID]
                )
            } else if let urlString, let url = URL(string: urlString) {
                // No session_id (e.g. a generic deep link) — hand the URL to
                // the in-process router rather than reopening via the OS.
                NotificationCenter.default.post(
                    name: .hermesOpenDeepLink,
                    object: nil,
                    userInfo: ["url": url.absoluteString]
                )
            }
        }
    }

    /// Bring the app to the foreground. macOS will not auto-activate on a
    /// notification tap and will silently spawn a duplicate if activation
    /// is missing. We make any existing window key and order it forward.
    /// On iOS the system handles activation for us.
    @MainActor
    static func activateAppForUserInteraction() {
        #if os(macOS)
        NSApp.activate(ignoringOtherApps: true)
        for window in NSApp.windows where window.canBecomeKey {
            window.makeKeyAndOrderFront(nil)
        }
        #endif
    }
}

// MARK: - Notification Names

extension Notification.Name {
    static let hermesSwitchToSession = Notification.Name("portal.switchToSession")
    static let hermesOpenDeepLink = Notification.Name("portal.openDeepLink")
    /// Posted when the user chooses "Review with Agent" after an inline quiz in
    /// the Learning view; userInfo["reviewPrompt"] carries the prompt.
    static let hermesReviewQuiz = Notification.Name("portal.reviewQuiz")
    /// Posted by the empty-transcript "Try Again" button (#258). Handled by
    /// ContentView's debounced reconnect so the dial also re-wires the view
    /// models — a connect can replace the wrapper's inner client, and only
    /// ContentView holds the wiring.
    internal static let hermesReconnectRequested = Notification.Name("portal.reconnectRequested")
}
