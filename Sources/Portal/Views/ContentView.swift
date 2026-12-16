// swiftlint:disable file_length type_body_length
// Legacy giant — split tracked as debt; do not add to this file.
import SwiftUI
import Combine
import os

private let log = PortalLogger(category: "ContentView")

/// The private conversation stays mounted behind optional app surfaces.
internal struct ContentView: View {
    @EnvironmentObject var settings: SettingsViewModel
    @EnvironmentObject var sessionList: SessionListViewModel
    @EnvironmentObject var spawnTreeStore: SpawnTreeStore
    @EnvironmentObject var celebrationManager: CelebrationManager
    @EnvironmentObject var ttsService: TTSService
    @EnvironmentObject var personaManager: PersonaManager
    @EnvironmentObject var capabilitiesStore: GatewayCapabilitiesStore
    @StateObject private var chatViewModel = ChatViewModel()
    @StateObject private var activityInbox = ActivityInboxViewModel()
    // Hoisted so the home-gateway wiki graph loads at connect time, not when
    // the user first opens the wiki panel. By the time the panel is visible
    // the graph is already there (or close to it) — no "Loading…" wait.
    @StateObject private var wikiViewModel = WikiGraphViewModel()
    /// The Graphs page-intent dock. Owned at app level so its per-page agent
    /// sessions persist across opening and closing the Graphs section instead
    /// of being minted anew (session + priming turn) on every visit.
    @StateObject private var intentDock = PageIntentDockModel()
    @EnvironmentObject var gatewayClientWrapper: GatewayClientWrapper
    @EnvironmentObject internal var xAuth: XAuthService
    @ObservedObject private var cronRunStore = CronRunHistoryStore.shared
    @ObservedObject private var themeManager = ThemeManager.shared
    @StateObject private var cronGraphStore: CronGraphStore
    @StateObject private var cronPoller: CronPoller
    @Environment(\.scenePhase) private var scenePhase

    @State private var showSettingsOverlay = false
    /// Hiding the sidebar takes the chat wide but leaves the 40pt chrome row —
    /// identity chip, model picker, ten surface icons — parked over it. Reported
    /// as chrome that "never seems to go away" (#261), so it collapses too, and
    /// the choice persists like the other chrome preferences.
    @AppStorage("macTopChromeCollapsed") private var isMacTopChromeCollapsed = false
    @State private var activityFirst = false
    @State private var commitmentFilter: PromptCommitment.Status?
    @State private var openedCommitment: PromptCommitment?
    @State private var commitmentDetail: PromptCommitment?
    @State private var showGatewayDebugSheet = false
    @State private var showActivitySheet = false
    @State private var showLiveSessions = false
    @State private var showCronDashboard = false
    @State private var showSkills = false
    @State private var showGraphs = false
    @State private var showFeedSheet = false
    @State private var showLearning = false
    /// Course to jump straight into when Learning opens — set when the agent
    /// generates one, cleared once Learning has consumed it.
    @State private var pendingCurriculumID: String?
    @State private var showArtifactsPane = false
    @ObservedObject private var artifactStore = ArtifactStore.shared
    /// Kept pending while the artifact store restores after launch/reconnect.
    @State private var artifactOpenRequest: ArtifactOpenRequest?
    @StateObject private var forumStore = ForumStore()
    @ObservedObject private var notificationService = NotificationService.shared
    @ObservedObject private var pushRegistration = PushRegistrationService.shared
    @State private var showFiles = false
    @State private var showProfile = false
    @State private var showOwnProfile = false
    @State private var showHistory = false
    @State private var showChatSearch = false
    @State private var inspectingSession = false
    @State private var homeScopeInUse: ChatHomeScope?
    @State private var homeDraft = ""
    @State private var homeModel: PrivateChatModelChoice?
    @State private var homeModelCatalog: ModelCatalog?
    @State private var rootModelConfirmation: RootModelConfirmation?

    private struct RootModelConfirmation {
        let root: PrivateChatThreads.Root
        let client: GatewayClient
        let identity: (runtimeID: String, stableID: String?)
        let message: String
    }
    @State private var threads = PrivateChatThreads()
    @State private var reminderSnapshot: ReminderSnapshot?
    @State private var reviewSnapshot: ReviewSnapshot?
    @State private var selectedThread: UUID?
    @State private var inspectionReturnThread: UUID?
    @State private var threadDrafts: [UUID: String] = [:]
    @State private var pendingRoots: Set<UUID> = []
    @State private var threadErrors: [UUID: String] = [:]
    @State private var busyReplyRequests: [UUID: UUID] = [:]
    @State private var busyReplyNotices: [UUID: String] = [:]
    @State private var threadReady = false
    @State private var threadLoading = false
    @State private var threadRequest = UUID()
    #if !os(macOS)
    @Environment(\.horizontalSizeClass) private var horizontalSizeClass
    #endif
    private let threadStore = PrivateChatThreadStore()
    @State private var isCreatingSession = false
    @State private var sessionCreationError: String?
    @State private var lastProcessedSelectionID: String?
    @AppStorage("chatSkin") private var activeSkin: ChatSkin = .tui
    @State private var wiredClient: GatewayClient?
    @State private var chatRunStateCancellable: AnyCancellable?
    /// Debounce for reconnect-on-edit: the URL field writes `gatewayURL` on
    /// every keystroke, and each write must reschedule rather than dial.
    @State private var settingsReconnectTask: Task<Void, Never>?
    internal init() {
        let graphStore = CronGraphStore()
        _cronGraphStore = StateObject(wrappedValue: graphStore)
        _cronPoller = StateObject(wrappedValue: CronPoller(graphStore: graphStore))
    }

    // Keep separate type-checking boundaries in the root modifier chain.
    private var rootContent: some View {
        Group {
            if settings.isConfigured, forumStore.isForumOnly {
                restrictedMemberSurface
            } else if settings.isConfigured {
                chatLayout
            } else {
                OnboardingView()
                    .environmentObject(gatewayClientWrapper)
                    .environmentObject(chatViewModel)
            }

            // Celebration effects. The EVENT is passed through, not just
            // tested for nil: this used to render 60 confetti particles
            // regardless, so a `.milestone(level:message:)` payload — "Skill
            // unlocked: X" — was computed and thrown away. The style and
            // particle count come from Settings.
            if let celebration = celebrationManager.activeCelebration {
                CelebrationStage(
                    event: celebration,
                    preferences: celebrationManager.preferences,
                    onComplete: { celebrationManager.activeCelebration = nil }
                )
                // Keyed on the event so a celebration arriving during another
                // one restarts the stage from beat 0 instead of inheriting the
                // previous performance's elapsed time and appearing mid-exit.
                .id(celebration.id)
            }
        }
        // Intercept in-app `hermesnative://` links (e.g. an activity item's
        // "Open Session" external ref in the notifications tab) and route them
        // IN-PROCESS. A plain SwiftUI `Link`/`openURL` hands the URL to the
        // default OpenURLAction, which on macOS is NSWorkspace.open → Launch
        // Services. Because `hermesnative` is a registered scheme, that bounces
        // the URL back out and spawns a SECOND app instance instead of reusing
        // this one — the notification-tab "separate application instance" bug.
        // Everything that isn't our scheme falls through to `.systemAction`
        // (browser, mail, etc.). Forum invitations are no longer actionable here.
        .environment(
            \.canShareArtifacts,
            forumStore.me?.isManager == true && capabilitiesStore.capabilities.supportsArtifactSharing)
        .environment(\.openURL, OpenURLAction { url in
            guard PortalDeepLink(url: url) != nil else { return .systemAction }
            handleDeepLink(url)
            return .handled
        })
    }

    private var connectionContent: some View {
        rootContent.task {
            if homeScopeInUse != chatHomeScope { resetChatHome() }
            // What the on-device model gets briefed on before a local discussion.
            // Wired here because this is where both view models are owned; read
            // lazily, so the briefing reflects the list at the moment a discussion
            // opens rather than at launch.
            chatViewModel.recentSessionsProvider = { [sessionList] in sessionList.sessions }
            if settings.isConfigured {
                // Bounded retry: a cold-start connect can fail before the
                // network path is up, and a failed first connect is terminal
                // (GatewayClient only auto-reconnects after a successful
                // connection). Without the retry the app sits disconnected
                // until the user taps something that reconnects.
                await gatewayClientWrapper.connectWithRetry(using: settings)
                wireUpClient()
                if gatewayClientWrapper.isConnected {
                    await sessionList.refreshSessions()
                    await capabilitiesStore.refresh(using: gatewayClientWrapper.client)
                }
            }
        }
        .onChange(of: notificationService.privateThreadTapID) { _, _ in routePrivateThreadTap() }
        .onChange(of: privateThreadTapReady, initial: true) { _, _ in routePrivateThreadTap() }
        .onChange(of: chatHomeScope) { _, _ in
            commitmentDetail = nil
            routePrivateThreadTap()
        }
        .onChange(of: gatewayClientWrapper.isConnected) { _, connected in
            if connected {
                Task { await sessionList.refreshSessions() }
                Task { await capabilitiesStore.refresh(using: gatewayClientWrapper.client) }
                // Warm both halves of the wiki surface now, at connect: the
                // graph data and the named-wiki registry that feeds its picker.
                // Keeping their freshness guards independent prevents a warm
                // default graph from leaving the dropdown stuck on "default".
                if wikiViewModel.availableWikis.isEmpty {
                    Task { await wikiViewModel.discoverWikis(client: gatewayClientWrapper.client) }
                }
                if wikiViewModel.graph.pages.isEmpty {
                    Task { await wikiViewModel.load(client: gatewayClientWrapper.client) }
                }
            }
        }
        .onChange(of: settings.isConfigured) { _, configured in
            if configured {
                Task {
                    await gatewayClientWrapper.connectWithRetry(using: settings)
                    wireUpClient()
                    await sessionList.refreshSessions()
                }
            }
        }
        .onChange(of: settings.cfAuthCookie) { _, cookie in
            if cookie != nil && settings.isConfigured {
                Task {
                    await gatewayClientWrapper.connect(using: settings)
                    wireUpClient()
                }
            }
        }
    }

    var body: some View {
        connectionContent.onChange(of: settings.activeGatewayID) { oldID, newID in
            // User switched gateways: tear down all in-memory state tied to the
            // previous gateway, reconnect the shared client to the new one, and
            // repopulate. Guard against the initial nil→value resolution at
            // launch (no actual switch).
            guard oldID != newID, settings.isConfigured else { return }
            handleGatewaySwitch()
        }
        .onChange(of: settings.gatewayURL) { _, _ in
            // Editing the ACTIVE gateway in place reaches here with no other
            // observer firing: `updateGateway` (and the URL TextField's didSet)
            // persist the new address but never change `activeGatewayID`, so
            // `handleGatewaySwitch` doesn't run — the transport stayed dialed
            // at the OLD address while Settings displayed the new one. A user
            // whose URL was wrong could type the right one and nothing would
            // change until they restarted the app or switched to a different
            // gateway and back. ("Make Active" on the already-active entry
            // early-returns, so it couldn't kick the transport either.)
            if homeScopeInUse != nil && homeScopeInUse != chatHomeScope {
                handleGatewaySwitch()
            } else {
                scheduleSettingsReconnect()
            }
        }
        .onChange(of: settings.apiKey) { _, _ in
            // Same in-place-edit hole as the URL above: a corrected key never
            // reached the wire without a restart.
            scheduleSettingsReconnect()
        }
        .onChange(of: settings.savedGateways) { _, _ in
            // A gateway was renamed or had its avatar changed in Settings —
            // re-adopt so the header/menu-bar picture updates without a switch.
            refreshPersona()
        }
        .onReceive(NotificationCenter.default.publisher(for: .hermesReconnectRequested)) { _ in
            // The empty-transcript "Try Again" button (#258). Same funnel as a
            // Settings edit: connectWithRetry plus wireUpClient, debounced —
            // mashing the button coalesces into one dial.
            scheduleSettingsReconnect()
        }
        .task(id: privatePushTarget) { [target = privatePushTarget] in
            await pushRegistration.sync(target: target, client: gatewayClientWrapper.client) {
                privatePushTarget == target
            }
        }
    }

    /// Reconnect after an in-place edit of the live gateway URL or API key
    /// settles. Debounced because the Settings/Onboarding text fields assign
    /// `gatewayURL` per keystroke — dialing each prefix would spray half-typed
    /// addresses at the network and tear the transport down mid-edit.
    ///
    /// Safe to fire spuriously: `connectIfNeeded` compares the connection
    /// signature (URL + key + CF cookie) and an unforced call with an unchanged
    /// signature on a live connection returns without touching the transport.
    /// That also makes the overlap with `handleGatewaySwitch` benign — by the
    /// time this debounce expires after a gateway *switch*, the signature
    /// already matches and this is a no-op. `wireUpClient` is identity-guarded
    /// for the same reason.
    @MainActor
    private func scheduleSettingsReconnect() {
        guard settings.isConfigured else { return }
        settingsReconnectTask?.cancel()
        settingsReconnectTask = Task {
            do {
                try await Task.sleep(nanoseconds: 1_200_000_000)
            } catch {
                // Cancelled — a newer keystroke superseded this dial.
                return
            }
            await gatewayClientWrapper.connectWithRetry(using: settings)
            wireUpClient()
            if gatewayClientWrapper.isConnected {
                await sessionList.refreshSessions()
                await capabilitiesStore.refresh(using: gatewayClientWrapper.client)
            }
        }
    }

    /// Reset state and reconnect after the active gateway changes.
    @MainActor
    private func handleGatewaySwitch() {
        guard homeScopeInUse != chatHomeScope else { return }
        log.info("handleGatewaySwitch: switching to \(settings.gatewayURL)")
        resetChatHome()
        // Drop all conversation/session state belonging to the old gateway.
        chatViewModel.saveHistory()
        chatViewModel.resetForGatewaySwitch()
        sessionList.resetForGatewaySwitch()
        wikiViewModel.resetForGatewaySwitch()
        activityInbox.clearAll()

        Task {
            await intentDock.resetForGatewaySwitch()
            // force: the URL/key changed, so the existing signature check must
            // be bypassed to actually recreate the transport.
            await gatewayClientWrapper.connectWithRetry(using: settings)
            wireUpClient()
            if gatewayClientWrapper.isConnected {
                await sessionList.refreshSessions()
                await capabilitiesStore.refresh(using: gatewayClientWrapper.client)
            }
        }
    }

    // MARK: - Chat-first shell

    private var chatLayout: some View {
        VStack(spacing: 0) {
            chatChrome
                // Paint the chrome row over the content below it. Siblings
                // paint in declaration order, so anything the row overflows —
                // the toolbar icons' hover name chips hang below the 40pt bar
                // — was drawn BEHIND the split content and showed only its top
                // half. zIndex changes paint order only; layout is untouched.
                .zIndex(1)
            surfaceStack
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(Theme.background)
        // While an immersive world is suspended (the user clicked through to
        // the session an intent started), offer the way back in — bottom
        // center, over whatever surface they're on, gone the moment the world
        // resumes or closes.
        .overlay(alignment: .bottom) {
            #if os(macOS)
            ReturnToWorldPill()
                .padding(.bottom, 14)
            #else
            EmptyView()
            #endif
        }
        .onOpenURL { url in
            handleDeepLink(url)
        }
        .sheet(isPresented: $showGatewayDebugSheet) {
            GatewayDebugPanelView(client: gatewayClientWrapper.client, sessions: sessionList, chat: chatViewModel)
                .frame(minWidth: 560, minHeight: 620)
        }
        .onChange(of: sessionList.activeSessionID) { oldID, newID in
            handleSelectionChangeAfterViewUpdate(from: oldID, to: newID)
        }
        .onChange(of: chatViewModel.sessionTitle) { oldTitle, newTitle in
            handleTitleChangeAfterViewUpdate(oldTitle: oldTitle, newTitle: newTitle)
        }
        .onReceive(NotificationCenter.default.publisher(for: .hermesSwitchToSession)) { notification in
            switchToSession(from: notification)
        }
        .onReceive(NotificationCenter.default.publisher(for: .hermesOpenDeepLink)) { notification in
            if let urlString = notification.userInfo?["url"] as? String,
               let url = URL(string: urlString) {
                handleDeepLink(url)
            }
        }
        .onChange(of: chatViewModel.curriculumReady) { _, course in
            handleCurriculumReady(course)
        }
        .onChange(of: scenePhase) { _, newPhase in
            handleScenePhaseChange(newPhase)
        }
        .onChange(of: chatViewModel.currentSessionID) { _, newID in
            NotificationService.shared.activeSessionID = newID
        }
        .onChange(of: sessionList.sessions) { _, _ in resolveThreadSessions() }
        .onReceive(chatViewModel.$privateThreadReplies) { replies in
            guard homeScopeInUse == chatHomeScope else { return }
            for (key, count) in replies { threads.recordReplyCount(count, forSession: key) }
            persistThreads()
        }
        .sheet(isPresented: $showHistory) { historySheet }
        .sheet(isPresented: $showChatSearch) { chatSearchSheet }
        .sheet(isPresented: $showProfile) { profileSheet }
        .sheet(isPresented: $showOwnProfile) { PortalOwnChatProfile() }
        .alert("Change model for new thread?", isPresented: Binding(
            get: { rootModelConfirmation != nil },
            set: { if !$0 { rootModelConfirmation = nil } }
        ), presenting: rootModelConfirmation) { confirmation in
            Button("Switch and Send") { startPrivateRoot(confirmation.root, confirmed: confirmation) }
            Button("Cancel", role: .cancel) {}
        } message: { confirmation in
            Text(confirmation.message)
        }
        #if os(iOS)
        .sheet(isPresented: $showLiveSessions) {
            SessionsDashboard(onOpenSession: { sessionID in
                showLiveSessions = false
                inspectSession(sessionID)
            })
            .environmentObject(sessionList)
            .environmentObject(gatewayClientWrapper)
        }
        #endif
    }

    private var isOverlayActive: Bool {
        showCronDashboard || showLiveSessions || showActivitySheet
            || showFeedSheet || showSkills || showGraphs || showLearning
            || showArtifactsPane || showFiles || showSettingsOverlay
    }

    private var overlayTitle: String {
        if showSettingsOverlay { return "Settings" }
        if showGraphs { return "Graphs" }
        if showArtifactsPane { return "Artifacts" }
        if showFiles { return "Files" }
        if showFeedSheet { return "Feed" }
        if showSkills { return "Skills" }
        if showLiveSessions { return "Sessions" }
        if showCronDashboard { return "Cron Activity" }
        if showActivitySheet { return activityFirst ? "Activity" : "Autopilot" }
        if showLearning { return "Learning" }
        return ""
    }

    @ViewBuilder
    private var chatChrome: some View {
        if isOverlayActive {
            overlayHeaderBar
        } else {
            #if os(macOS)
            if isMacTopChromeCollapsed {
                collapsedChromeBar
            } else {
                homeHeader
            }
            #else
            homeHeader
            #endif
        }
    }

    private var homeHeader: some View {
        HStack(spacing: homeHeaderSpacing) {
            Button {
                showProfile = true
            } label: {
                HStack(spacing: 7) {
                    displayPersona.bubbleAvatar(size: 30)
                    VStack(alignment: .leading, spacing: 1) {
                        Text(displayPersona.name).font(.headline).lineLimit(1)
                        Text(inspectingSession ? "Session" : "Chat")
                            .font(.caption2).foregroundStyle(.secondary).lineLimit(1)
                    }
                }
            }
            .buttonStyle(.plain)
            .accessibilityLabel("\(displayPersona.name) Profile")
            .accessibilityIdentifier("portalProfileButton")
            Spacer(minLength: 0)
            if inspectingSession {
                Button("Back to Chat", systemImage: "chevron.left") { returnToChatHome() }
                    .labelStyle(.iconOnly)
                    .help("Back to Chat")
                    .accessibilityIdentifier("portalReturnToChat")
            } else if homeScopeInUse == chatHomeScope {
                Button("Search Chat", systemImage: "magnifyingglass") { showChatSearch = true }
                    .labelStyle(.iconOnly)
                    .help("Search Chat")
                    .accessibilityIdentifier("portalChatSearchButton")
            }
            Button("History", systemImage: "clock.arrow.circlepath") { showHistory = true }
                .accessibilityIdentifier("portalHistoryButton")
                #if os(macOS)
                .keyboardShortcut("l", modifiers: .command)
                #endif
            Button("Autopilot", systemImage: "flag.checkered") {
                commitmentDetail = nil
                commitmentFilter = nil
                activityFirst = false
                showActivitySheet = true
            }
            .accessibilityIdentifier("portalAutopilotButton")
            secondarySurfacesMenu
            #if os(macOS)
            chromeCollapseToggle
            #endif
        }
        .disabled(isCreatingSession)
        .buttonStyle(.borderless)
        #if os(iOS)
        .labelStyle(.iconOnly)
        #endif
        .padding(.leading, 14)
        .padding(.trailing, homeHeaderTrailingPadding)
        .frame(minHeight: 52)
        .background(Theme.background)
    }

    private var homeHeaderTrailingPadding: CGFloat {
        #if os(iOS)
        40
        #else
        14
        #endif
    }

    private var homeHeaderSpacing: CGFloat {
        #if os(iOS)
        6
        #else
        10
        #endif
    }

    private var profileSheet: some View {
        PortalChatProfile(
            persona: displayPersona,
            status: gatewayClientWrapper.statusLabel,
            onSettings: { openSurface { showSettingsOverlay = true } },
            onReconnect: gatewayClientWrapper.isConnected ? nil : { scheduleSettingsReconnect() }
        )
        #if os(iOS)
        .presentationDetents([.medium, .large])
        #endif
    }

    @ViewBuilder private var chatSearchSheet: some View {
        let scope = chatHomeScope
        if homeScopeInUse == scope, !inspectingSession {
            PrivateChatSearchView(threads: threads, cachedMessages: { root in
                guard scope == chatHomeScope, scope == homeScopeInUse, let key = root.sessionKey else { return [] }
                return chatViewModel.cachedPrivateThreadMessages(for: key)
            }, open: { id in
                showChatSearch = false
                guard scope == chatHomeScope, scope == homeScopeInUse, !inspectingSession else { return }
                if selectedThread != id { openPrivateThread(id) }
            }, close: { showChatSearch = false })
            .id(scope.threadStorageKey)
        }
    }

    private var historySheet: some View {
        VStack(spacing: 0) {
            HStack {
                Text("History").font(.headline)
                Spacer()
                Button("New Session") { Task { await createAndSwitchToNewSession() } }
                    .accessibilityIdentifier("newSessionButton")
                Button("Current Chat") {
                    showHistory = false
                    returnToChatHome()
                }
                Button("Done") { showHistory = false }
                    .keyboardShortcut(.cancelAction)
            }
            .padding()
            SessionListView(
                currentSessionID: chatViewModel.currentSessionID,
                onCreateSession: { Task { await createAndSwitchToNewSession() } },
                onOpenPanel: { openSurface { showCronDashboard = true } },
                onSelectSession: inspectSession
            )
            .environmentObject(sessionList)
            sessionCreationStatusBar
        }
        #if os(macOS)
        .frame(minWidth: 430, minHeight: 530)
        #endif
    }

    /// All that's left of the chrome once it's collapsed: a strip holding the
    /// control that brings it back. Keeping a visible affordance (rather than
    /// hiding the row outright and relying on ⌥⌘T) is what makes the dismissal
    /// reversible without guesswork.
    private var collapsedChromeBar: some View {
        HStack(spacing: 0) {
            chromeCollapseToggle
                .padding(.leading, 12)
            Spacer(minLength: 0)
        }
        .frame(
            maxWidth: .infinity,
            minHeight: MacTopChrome.collapsedHeight,
            maxHeight: MacTopChrome.collapsedHeight,
            alignment: .leading
        )
        .background(Theme.background)
    }

    /// Hides / reveals the chrome row. Same glyph vocabulary as the collapsed
    /// bars on the dashboard canvases — chevron.up puts it away, chevron.down
    /// brings it back — and it carries ⌥⌘T, the system's Hide Toolbar shortcut.
    private var chromeCollapseToggle: some View {
        Button {
            withAnimation(.easeInOut(duration: 0.18)) {
                isMacTopChromeCollapsed.toggle()
            }
        } label: {
            Image(systemName: isMacTopChromeCollapsed ? "chevron.down" : "chevron.up")
                .font(.system(size: 10, weight: .semibold))
                .foregroundStyle(Theme.secondary)
                .frame(width: 22, height: 18)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .keyboardShortcut("t", modifiers: [.command, .option])
        .help(isMacTopChromeCollapsed ? "Show the toolbar (⌥⌘T)" : "Hide the toolbar (⌥⌘T)")
        .accessibilityLabel(isMacTopChromeCollapsed ? "Show Toolbar" : "Hide Toolbar")
        .accessibilityIdentifier("topChromeToggleButton")
    }

    /// Clear every top-level surface flag at once. The macOS surfaces are
    /// independent opaque overlays stacked in a fixed z-order (see
    /// `macSplitContent`), so opening B while A is still set can leave A
    /// covering B. Every open path routes through here first to keep exactly
    /// one surface active — mutual exclusion the boolean model doesn't give us.
    private func closeAllOverlays() {
        commitmentDetail = nil
        showCronDashboard = false
        showLiveSessions = false
        showActivitySheet = false
        showSkills = false
        showGraphs = false
        showArtifactsPane = false
        artifactOpenRequest = nil
        showFiles = false
        showFeedSheet = false
        showLearning = false
        showSettingsOverlay = false
        showHistory = false
        showChatSearch = false
        showProfile = false
    }

    private var overlayHeaderBar: some View {
        HStack(spacing: 12) {

            Button {
                closeAllOverlays()
                chatViewModel.refocusInput += 1
            } label: {
                HStack(spacing: 6) {
                    Image(systemName: "chevron.left")
                        .font(.system(size: 13, weight: .semibold))
                    Text("Back")
                        .font(.system(size: 13, weight: .medium))
                }
                .foregroundStyle(Theme.accent)
            }
            .buttonStyle(.borderless)
            .keyboardShortcut(.escape, modifiers: [])
            .accessibilityIdentifier("portalSurfaceBack")

            Text(overlayTitle)
                .font(.system(size: 14, weight: .semibold))
                .foregroundStyle(Theme.primary)

            Spacer(minLength: 0)

            secondarySurfacesMenu
        }
        .padding(.leading, 12)
        .padding(.trailing, 14)
        .frame(maxWidth: .infinity, minHeight: 40, maxHeight: 40, alignment: .leading)
        .background(Theme.background)
    }


    /// Keep the configured persona; never use a bare gateway hostname as a sender name.
    private var displayPersona: Persona {
        var persona = personaManager.activePersona
        if persona == .defaultPersona || persona.name == URL(string: settings.gatewayURL)?.host {
            persona.name = "Hermes"
        }
        return persona
    }

    private func openActivity() {
        openSurface {
            activityFirst = true
            showActivitySheet = true
        }
    }

    private func openSurface(_ open: () -> Void) {
        closeAllOverlays()
        open()
    }

    private var secondarySurfacesMenu: some View {
        Menu {
            Button("Settings", systemImage: "gearshape") { openSurface { showSettingsOverlay = true } }
                .keyboardShortcut(",", modifiers: .command)
            Button("Sessions", systemImage: "square.grid.2x2") { openSurface { showLiveSessions = true } }
            Button("Crons", systemImage: "clock.badge.checkmark") {
                openSurface { showCronDashboard = true }
                cronRunStore.markAllCronRunsRead()
            }
            .keyboardShortcut("k", modifiers: .command)
            Button("Activity", systemImage: "bell") { openActivity() }
                .accessibilityIdentifier("activityInboxButton")
            Button("Skills", systemImage: "sparkles") { openSurface { showSkills = true } }
                .keyboardShortcut("j", modifiers: .command)
            Button("Feed", systemImage: "newspaper") { openSurface { showFeedSheet = true } }
                .keyboardShortcut("f", modifiers: .command)
            Button("Learning", systemImage: "books.vertical") { openSurface { showLearning = true } }
                .keyboardShortcut("e", modifiers: .command)
            Button("Graphs", systemImage: "network") { openSurface { showGraphs = true } }
                .keyboardShortcut("w", modifiers: .command)
            Button("Files", systemImage: "folder") { openSurface { showFiles = true } }
                .keyboardShortcut("b", modifiers: .command)
            Button("Artifacts", systemImage: "internaldrive") { openSurface { showArtifactsPane = true } }
                .keyboardShortcut("d", modifiers: .command)
            Divider()
            Button("Connection Debug", systemImage: "wave.3.right.circle") { showGatewayDebugSheet = true }
        } label: {
            Label("More", systemImage: "ellipsis.circle")
                .labelStyle(.iconOnly)
                .frame(minWidth: 44, minHeight: 44)
                .contentShape(Rectangle())
        }
        .accessibilityIdentifier("portalMoreButton")
    }

    @ViewBuilder
    private var chatWithCreationStatus: some View {
        if inspectingSession && (isCreatingSession || sessionCreationError != nil) {
            visibleChat.safeAreaInset(edge: .bottom, spacing: 0) {
                sessionCreationStatusBar
            }
        } else {
            visibleChat
        }
    }

    private var surfaceStack: some View {
        ZStack {
            chatWithCreationStatus
                #if os(macOS)
                .environment(\.chatPaneIsCovered, isOverlayActive || showHistory || showProfile)
                #endif
                .accessibilityHidden(isOverlayActive)

            if showLiveSessions {
                #if os(macOS)
                SessionsDashboardCanvas(onOpenSession: { sessionID in
                    showLiveSessions = false
                    inspectSession(sessionID)
                })
                .environmentObject(sessionList)
                .environmentObject(gatewayClientWrapper)
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .background(Theme.background)
                .transition(.opacity)
                #endif
            }

            if showActivitySheet {
                Group {
                    if activityFirst {
                        ActivityInboxView(viewModel: activityInbox, onOpenSession: openDurableSession)
                    } else {
                        commitmentInbox
                    }
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .background(Theme.background)
                .transition(.opacity)
            }

            if showCronDashboard {
                let cronNavigator = CronSessionNavigator(
                    sessions: sessionList.sessions,
                    open: { sessionID in
                        closeAllOverlays()
                        inspectSession(sessionID)
                    }
                )
                #if os(macOS)
                CronDashboardCanvas()
                    .environmentObject(gatewayClientWrapper)
                    .environmentObject(sessionList)
                    .cronSessionNavigator(cronNavigator)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                    .background(Theme.background)
                    .transition(.opacity)
                #else
                NavigationStack {
                    CronListView().cronSessionNavigator(cronNavigator)
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .background(Theme.background)
                #endif
            }

            if showSkills {
                #if os(macOS)
                SkillsCanvasView()
                    .environmentObject(gatewayClientWrapper)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                    .background(Theme.background)
                    .transition(.opacity)
                #else
                SkillsView()
                    .environmentObject(gatewayClientWrapper)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                    .background(Theme.background)
                    .transition(.opacity)
                #endif
            }

            if showFeedSheet {
                NavigationStack { FeedView() }
                    .environmentObject(gatewayClientWrapper)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                    .background(Theme.background)
                    .transition(.opacity)
            }

            if showLearning {
                LearningDashboardView(
                    onClose: {
                        showLearning = false
                        pendingCurriculumID = nil
                        chatViewModel.refocusInput += 1
                    },
                    // Quizzes/flashcards now play INLINE inside the Learning
                    // view. This hook only fires if the user explicitly chooses
                    // "Review with Agent" from the results screen — that's the
                    // one case where routing into a chat session is intended.
                    onReviewWithAgent: { prompt in
                        showLearning = false
                        chatViewModel.refocusInput += 1
                        NotificationCenter.default.post(
                            name: .hermesReviewQuiz,
                            object: nil,
                            userInfo: ["reviewPrompt": prompt]
                        )
                    },
                    openCurriculumID: pendingCurriculumID
                )
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .background(Theme.background)
                .transition(.opacity)
            }

            if showGraphs {
                GraphsView(wikiViewModel: wikiViewModel, cronGraphStore: cronGraphStore, intentDock: intentDock)
                    .environmentObject(gatewayClientWrapper)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                    .background(Theme.background)
                    .transition(.opacity)
            }


            if showFiles {
                FilesBrowserView()
                    .environmentObject(gatewayClientWrapper)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                    .background(Theme.background)
                    .transition(.opacity)
            }

            if showArtifactsPane {
                #if os(macOS)
                ArtifactCanvasView()
                    .environmentObject(gatewayClientWrapper)
                    .environmentObject(capabilitiesStore)
                    .environment(\.openCron) { _ in
                        closeAllOverlays()
                        showCronDashboard = true
                    }
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                    .background(Theme.background)
                    .transition(.opacity)
                #else
                ArtifactsPane { showArtifactsPane = false }
                    .environmentObject(gatewayClientWrapper)
                    .environment(\.openCron) { _ in
                        openSurface { showCronDashboard = true }
                    }
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                    .background(Theme.background)
                    .transition(.opacity)
                #endif
            }

            if let request = artifactOpenRequest,
               let artifactID = ArtifactOpenRequest.resolvedRequestedID(
                   request.artifactID,
                   availableIDs: Array(artifactStore.artifacts.keys)
               ),
               let artifact = artifactStore.artifacts[artifactID] {
                ArtifactExpandedOverlay(artifact: artifact) { artifactOpenRequest = nil }
                    .id(request.nonce)
                    .environmentObject(gatewayClientWrapper)
                    .environmentObject(capabilitiesStore)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                    .background(Theme.background)
                    .transition(.opacity)
            }

            if showSettingsOverlay {
                SettingsView()
                    .environmentObject(settings)
                    .environmentObject(personaManager)
                    .environmentObject(capabilitiesStore)
                    .environmentObject(gatewayClientWrapper)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                    .background(Theme.background)
                    .transition(.opacity)
            }

            #if os(macOS)
            // Full-window HTML/file preview overlay (driven by HTMLPreviewPresenter).
            // Top of the stack so it covers everything when active.
            HTMLPreviewOverlay()
            #endif
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(Theme.background)
    }

    // MARK: - Session Selection

    /// `List(selection:)` writes into `sessionList.activeSessionID` during
    /// SwiftUI's own view update pass. Resuming a chat synchronously from that
    /// `onChange` immediately publishes several observable values (`messages`,
    /// readiness, runtime session IDs), which triggers SwiftUI's
    /// “Publishing changes from within view updates” warning on macOS. Hop one
    /// main-actor turn before doing selection side effects so the list binding
    /// can finish its update transaction first.
    private func handleSelectionChangeAfterViewUpdate(from oldID: String?, to newID: String?) {
        guard newID != lastProcessedSelectionID else { return }
        if sessionList.isSuppressingSelectionHandler {
            sessionList.isSuppressingSelectionHandler = false
            return
        }
        lastProcessedSelectionID = newID
        Task { @MainActor in
            await Task.yield()
            handleSessionSelection(newID, previousID: oldID)
        }
    }

    private func handleTitleChangeAfterViewUpdate(oldTitle: String, newTitle: String) {
        Task { @MainActor in
            await Task.yield()
            updateSelectedSessionTitle(oldTitle: oldTitle, newTitle: newTitle)
        }
    }

    private func handleSessionSelection(_ newID: String?, previousID: String? = nil) {
        guard let newID, newID == sessionList.activeSessionID,
              let session = sessionList.sessions.first(where: { $0.id == newID }) else { return }
        resumeVisibleSession(session.id, runtimeID: session.rpcID)
    }

    private func resumeVisibleSession(_ id: String, runtimeID: String) {
        chatViewModel.setGatewayClient(gatewayClientWrapper.client)
        chatViewModel.bindRuntimeSession(displayID: id, runtimeID: runtimeID)
        spawnTreeStore.bindRuntimeSession(displayID: id, runtimeID: runtimeID)
        guard chatViewModel.currentSessionID != runtimeID else { return }
        let generation = chatViewModel.beginSwitchToSession(key: id)
        chatViewModel.refocusInput += 1
        Task {
            guard await chatViewModel.resumeSession(key: id, generation: generation),
                  let runtimeID = chatViewModel.currentSessionID else { return }
            spawnTreeStore.bindRuntimeSession(displayID: id, runtimeID: runtimeID)
        }
    }

    /// Session-creation feedback: a spinner while the create's connect
    /// retries run, an error with Retry when it failed. Cross-platform —
    /// this was `#if os(iOS)` only, which made macOS creation SILENT in
    /// exactly the state where feedback matters: press New Session while the
    /// transport is mid-reconnect (the gateway resets connections
    /// periodically) and the first press's task spends up to ~26s in
    /// `connectWithRetry` + `connectedClient(timeout:)` with nothing on
    /// screen, the eventual "Harness is not connected" goes nowhere, and
    /// every impatient re-press is swallowed by the `isCreatingSession`
    /// guard. Existing sessions keep working throughout, so the button just
    /// reads as dead — reported as "unable to start new sessions, some
    /// stateful permutation of the application is blocking it."
    @ViewBuilder
    private var sessionCreationStatusBar: some View {
        if isCreatingSession || sessionCreationError != nil {
            HStack(spacing: 8) {
                if isCreatingSession {
                    PortalProgressView()
                        .scaleEffect(0.7)
                    Text("Creating session — connecting to the harness…")
                        .font(.caption)
                } else if let error = sessionCreationError {
                    Image(systemName: "exclamationmark.triangle.fill")
                    Text(error)
                        .font(.caption)
                        .lineLimit(2)
                    Spacer(minLength: 0)
                    Button("Retry") {
                        Task { await createAndSwitchToNewSession() }
                    }
                    .font(.caption)
                }
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 8)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(Theme.surface)
            .foregroundStyle(Theme.primary)
            .accessibilityIdentifier("sessionCreationStatus")
        }
    }

    private var chatHomeScope: ChatHomeScope {
        ChatHomeScope(gatewayID: settings.activeGatewayID, address: settings.gatewayURL)
    }

    private func resetChatHome() {
        homeScopeInUse = chatHomeScope
        threads = threadStore.load(for: chatHomeScope)
        reminderSnapshot = nil
        reviewSnapshot = nil
        inspectionReturnThread = nil
        homeDraft = ""
        homeModel = nil
        homeModelCatalog = nil
        rootModelConfirmation = nil
        showOwnProfile = false
        threadDrafts = [:]
        pendingRoots = []
        threadErrors = [:]
        busyReplyRequests = [:]
        busyReplyNotices = [:]
        closePrivateThread()
        chatViewModel.inputText = ""
        chatViewModel.pendingAttachments = []
        sessionCreationError = nil
        inspectingSession = false
        closeAllOverlays()
    }

    @ViewBuilder
    private var visibleChat: some View {
        if homeScopeInUse == chatHomeScope && inspectingSession {
            #if os(macOS)
            if let session = sessionList.sessions.first(where: { $0.id == sessionList.activeSessionID }),
               session.source?.lowercased() == "cron" {
                CronSessionView(session: session).id(session.id)
                    .environmentObject(chatViewModel)
            } else {
                nativeChat
            }
            #else
            nativeChat
            #endif
        } else if homeScopeInUse == chatHomeScope {
            privateChatSurface
                .task(id: reminderRequest) { [request = reminderRequest] in
                    await refreshThreadReminders(for: request)
                }
                .task(id: reviewRequest) { [request = reviewRequest] in
                    await refreshScheduledReviews(for: request)
                }
        } else {
            Color.clear
        }
    }

    @ViewBuilder
    private var privateChatSurface: some View {
        #if os(macOS)
        let root = threads.roots.first(where: { $0.id == selectedThread })
        DesktopPrivateChatSplit(hasThread: root != nil) {
            privateChatHome
        } thread: { toggle, expanded in
            if let root { privateThread(root, toggleExpansion: toggle, expanded: expanded) }
        }
        #else
        if let selectedThread, let root = threads.roots.first(where: { $0.id == selectedThread }) {
            if horizontalSizeClass == .compact {
                privateThread(root)
            } else {
                HStack(spacing: 0) {
                    privateChatHome
                    Divider()
                    privateThread(root).frame(idealWidth: 420, maxWidth: 520)
                }
            }
        } else {
            privateChatHome
        }
        #endif
    }

    private struct ReminderScope: Equatable {
        let gateway: ChatHomeScope
        let connection: UUID
        let sources: [UUID: String]

        static func == (lhs: Self, rhs: Self) -> Bool {
            lhs.gateway == rhs.gateway && lhs.connection == rhs.connection && lhs.sources == rhs.sources
        }
    }

    private struct ReminderRequest: Equatable {
        let scope: ReminderScope
        let selectedThread: UUID?

        static func == (lhs: Self, rhs: Self) -> Bool {
            lhs.scope == rhs.scope && lhs.selectedThread == rhs.selectedThread
        }
    }

    private struct ReminderSnapshot {
        let scope: ReminderScope
        let ledger: CommitmentThreadSnapshot
    }

    private var reminderScope: ReminderScope? {
        guard homeScopeInUse == chatHomeScope, gatewayClientWrapper.isConnected(to: settings) else { return nil }
        let sources = Dictionary(threads.roots.compactMap { root in root.stableID.map { (root.id, $0) } },
                                 uniquingKeysWith: { first, _ in first })
        guard !sources.isEmpty else { return nil }
        return ReminderScope(gateway: chatHomeScope, connection: gatewayClientWrapper.connectionInstanceID,
                             sources: sources)
    }

    private var reminderRequest: ReminderRequest? {
        guard scenePhase == .active, !inspectingSession, let scope = reminderScope else { return nil }
        return ReminderRequest(scope: scope, selectedThread: selectedThread)
    }

    private var visibleCommitments: CommitmentThreadSnapshot {
        guard let snapshot = reminderSnapshot, snapshot.scope == reminderScope else { return .init() }
        return snapshot.ledger
    }

    private func refreshThreadReminders(for request: ReminderRequest?) async {
        guard let request, request == reminderRequest else { return }
        let index = threads
        while !Task.isCancelled, request == reminderRequest {
            do {
                let ledger = try await gatewayClientWrapper.commitmentThreadSnapshot(in: index, connection: request.scope.connection)
                guard !Task.isCancelled, request == reminderRequest else { return }
                reminderSnapshot = ReminderSnapshot(scope: request.scope, ledger: ledger)
            } catch {
                // Keep the last snapshot during transient failures; never log ledger contents.
                guard !Task.isCancelled, request == reminderRequest else { return }
                log.debug("Private thread reminder refresh unavailable")
            }
            // A quiet ledger has no push signal. Poll only while private chat is in the foreground.
            do { try await Task.sleep(for: .seconds(30)) } catch { return }
        }
    }

    private struct ReviewRequest: Equatable {
        let gateway: ChatHomeScope
        let connection: UUID
        let selection: UUID
        let root: UUID
        let source: String
    }

    private struct ReviewSnapshot {
        let request: ReviewRequest
        let rows: [CommitmentReviewActivity]
    }

    private var reviewRequest: ReviewRequest? {
        guard scenePhase == .active, !inspectingSession, threadReady,
              homeScopeInUse == chatHomeScope, gatewayClientWrapper.isConnected(to: settings),
              let root = selectedThread, let source = threads.roots.first(where: { $0.id == root })?.stableID,
              threads.rootID(forCommitmentSource: source) == root else { return nil }
        return ReviewRequest(gateway: chatHomeScope, connection: gatewayClientWrapper.connectionInstanceID,
                             selection: threadRequest, root: root, source: source)
    }

    private func refreshScheduledReviews(for request: ReviewRequest?) async {
        guard let request, request == reviewRequest else { return }
        var checkAdvertisement = true
        while !Task.isCancelled, request == reviewRequest {
            do {
                let rows = try await gatewayClientWrapper.scheduledCommitmentReviews(
                    source: request.source, connection: request.connection, checkAdvertisement: checkAdvertisement
                )
                guard !Task.isCancelled, request == reviewRequest else { return }
                reviewSnapshot = rows.map { ReviewSnapshot(request: request, rows: $0) }
                guard rows != nil else { return }  // Not advertised on this connection.
                checkAdvertisement = false
            } catch {
                guard !Task.isCancelled, request == reviewRequest else { return }
                reviewSnapshot = nil
                checkAdvertisement = true
            }
            do { try await Task.sleep(for: .seconds(5)) } catch { return }
        }
    }

    private func visibleScheduledReviews(for root: UUID) -> [CommitmentReviewActivity] {
        guard let snapshot = reviewSnapshot, snapshot.request.root == root,
              snapshot.request == reviewRequest else { return [] }
        return snapshot.rows
    }

    private var privateChatHome: some View {
        let request = HomeCatalogRequest(scope: chatHomeScope, client: gatewayClientWrapper.clientIdentity,
                                         connected: gatewayClientWrapper.isConnected)
        return PrivateChatView(persona: displayPersona, roots: threads.roots, selected: selectedThread,
                               reminderCounts: visibleCommitments.replies.mapValues { $0.filter(\.isReminder).count },
                               open: openPrivateThread, send: sendPrivateRoot, ownProfile: { showOwnProfile = true },
                               status: privateRootStatus, catalog: homeModelCatalog, model: $homeModel, draft: $homeDraft)
            .task(id: request) {
                guard request.connected else { return }
                let catalog: ModelCatalog?
                do {
                    catalog = try await gatewayClientWrapper.homeModelOptions(for: request.client)
                } catch {
                    log.debug("Private chat model catalog unavailable")
                    catalog = nil
                }
                guard !Task.isCancelled, request.scope == chatHomeScope, request.scope == homeScopeInUse,
                      request.client == gatewayClientWrapper.clientIdentity else { return }
                homeModelCatalog = catalog
            }
    }

    private struct HomeCatalogRequest: Equatable {
        let scope: ChatHomeScope
        let client: ObjectIdentifier
        let connected: Bool
    }

    private func privateRootStatus(_ root: PrivateChatThreads.Root) -> PrivateChatThreads.Status {
        let key = root.sessionKey ?? ""
        return root.status(pending: pendingRoots.contains(root.id),
                           running: gatewayClientWrapper.isConnected && chatViewModel.streamingSessionIDs.contains(key),
                           failed: threadErrors[root.id] != nil || chatViewModel.privateThreadFailures.contains(key))
    }

    private func privateThread(_ root: PrivateChatThreads.Root, toggleExpansion: (() -> Void)? = nil,
                               expanded: Bool = false) -> some View {
        let scope = chatHomeScope
        let ledger = visibleCommitments
        let linked = ledger.commitments[root.id, default: []]
        let focused = openedCommitment.flatMap { item in linked.first { $0.id == item.id } }
        return PrivateChatThreadView(
            root: root, persona: displayPersona, ready: threadReady, connected: gatewayClientWrapper.isConnected,
            waiting: pendingRoots.contains(root.id) || threadLoading,
            error: threadErrors[root.id] ?? (threadReady && chatViewModel.error != nil ? "This thread encountered an error." : nil),
            busyReplyNotice: busyReplyNotices[root.id], sendingBusyReply: busyReplyRequests[root.id] != nil,
            commitments: linked, focusedCommitment: focused,
            followControl: focused.flatMap { followControl(for: $0, root: root) },
            commitmentUpdates: ledger.replies[root.id, default: []],
            scheduledReviews: visibleScheduledReviews(for: root.id),
            openCommitment: { item in openLinkedCommitment(item, root: root.id, scope: scope) },
            draft: Binding(get: { threadDrafts[root.id, default: ""] }, set: { threadDrafts[root.id] = $0 }),
            toggleExpansion: toggleExpansion, expanded: expanded,
            close: closePrivateThread, profile: { showProfile = true }, ownProfile: { showOwnProfile = true },
            retry: {
                if root.sessionKey == nil { startPrivateRoot(root) } else { openPrivateThread(root.id) }
            },
            send: { sendPrivateReply(root.id) },
            sendBusy: { sendPrivateBusyReply(root.id, action: $0) }
        )
        .environmentObject(chatViewModel)
        .environment(\.openAttachedChildSession, { childID in
            guard scope == chatHomeScope, scope == homeScopeInUse else { return }
            openDurableSession(childID)
        })
        .id(root.id)
    }

    private func followControl(for item: PromptCommitment, root: PrivateChatThreads.Root) -> CommitmentFollowControl? {
        let scope = chatHomeScope
        let request = threadRequest
        let client = gatewayClientWrapper.client
        let connection = client.connectionInstanceID
        let isCurrent = {
            scope == chatHomeScope && scope == homeScopeInUse && !inspectingSession
                && selectedThread == root.id && threadRequest == request
                && openedCommitment?.id == item.id && openedCommitment?.sourceSessionID == item.sourceSessionID
                && threads.rootID(forCommitmentSource: item.sourceSessionID) == root.id
                && gatewayClientWrapper.isConnected(to: settings) && gatewayClientWrapper.client === client
                && client.connectionInstanceID == connection
        }
        guard isCurrent() else { return nil }
        return CommitmentFollowControl(item: item, client: client, isCurrent: isCurrent,
                                       identity: [item.id, request.uuidString, connection.uuidString])
    }

    private var nativeChat: some View {
        let scope = chatHomeScope
        return ChatView()
            .environmentObject(chatViewModel)
            .environment(\.openAttachedChildSession, { childID in
                guard scope == chatHomeScope, scope == homeScopeInUse else { return }
                openDurableSession(childID)
            })
            .id(chatViewModel.currentSessionID)
            .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    private func persistThreads() { threadStore.save(threads, for: chatHomeScope) }

    private func resolveThreadSessions() {
        guard homeScopeInUse == chatHomeScope else { return }
        var changed = false
        for root in threads.roots where root.stableID == nil {
            guard let runtimeID = root.runtimeID,
                  let stable = sessionList.sessions.first(where: { $0.gatewayID == runtimeID && $0.id != runtimeID }) else {
                continue
            }
            threads.resolveStableID(stable.id, forRuntime: runtimeID)
            chatViewModel.bindRuntimeSession(displayID: stable.id, runtimeID: runtimeID)
            spawnTreeStore.bindRuntimeSession(displayID: stable.id, runtimeID: runtimeID)
            changed = true
        }
        if changed { persistThreads() }
    }

    private func sendPrivateRoot() {
        guard homeScopeInUse == chatHomeScope, !forumStore.isForumOnly,
              let root = threads.addRoot(homeDraft, model: homeModel) else { return }
        homeDraft = ""
        persistThreads()
        startPrivateRoot(root)
    }

    private func startPrivateRoot(_ root: PrivateChatThreads.Root, confirmed: RootModelConfirmation? = nil) {
        let scope = chatHomeScope
        guard homeScopeInUse == scope, !forumStore.isForumOnly,
              threads.roots.contains(where: { $0.id == root.id && $0.runtimeID == nil }),
              pendingRoots.insert(root.id).inserted else { return }
        threadErrors[root.id] = nil
        Task { @MainActor in
            var runtimeID: String?
            do {
                guard let client = await gatewayClientWrapper.connectedClient(using: settings, timeout: 12),
                      scope == chatHomeScope, scope == homeScopeInUse, !forumStore.isForumOnly else {
                    throw GatewayError.notConnected
                }
                wireUpClient(client)
                let identity: (runtimeID: String, stableID: String?)
                if let confirmed {
                    guard confirmed.client === client else { throw GatewayError.notConnected }
                    identity = confirmed.identity
                } else {
                    identity = try await client.createSessionIdentity()
                }
                let runtime = identity.runtimeID
                guard scope == chatHomeScope, scope == homeScopeInUse, !forumStore.isForumOnly,
                      client === gatewayClientWrapper.client else { throw GatewayError.notConnected }
                var appliedModel: String?
                if let choice = root.model {
                    let outcome = try await chatViewModel.configurePrivateThreadModel(choice, runtimeID: runtime,
                                                                                         using: client, confirmed: confirmed != nil)
                    guard scope == chatHomeScope, scope == homeScopeInUse, !forumStore.isForumOnly,
                          client === gatewayClientWrapper.client else { throw GatewayError.notConnected }
                    if outcome.confirmRequired {
                        pendingRoots.remove(root.id)
                        threadErrors[root.id] = "Model approval required. Retry to send this message."
                        if rootModelConfirmation == nil {
                            rootModelConfirmation = RootModelConfirmation(root: root, client: client, identity: identity,
                                                                        message: choice.confirmationText(outcome))
                        }
                        return
                    }
                    appliedModel = outcome.value.isEmpty ? choice.id : outcome.value
                }
                runtimeID = runtime
                threads.bindRuntime(runtime, to: root.id)
                if let stable = identity.stableID {
                    threads.resolveStableID(stable, forRuntime: runtime)
                    chatViewModel.bindRuntimeSession(displayID: stable, runtimeID: runtime)
                    spawnTreeStore.bindRuntimeSession(displayID: stable, runtimeID: runtime)
                }
                persistThreads()
                sessionList.registerOwnedSession(shortHexID: runtime, select: false)
                spawnTreeStore.createTree(sessionID: runtime)
                try await chatViewModel.submitPrivateRoot(root.text, runtimeID: runtime, using: client,
                                                          sentAt: root.sentAt, appliedModel: appliedModel)
            } catch {
                guard scope == chatHomeScope, scope == homeScopeInUse else { return }
                threadErrors[root.id] = runtimeID == nil
                    ? (root.model == nil ? "Couldn’t start this thread. Check the connection and retry."
                       : "Couldn’t start this thread with the selected model. No message was sent.")
                    : "Couldn’t confirm delivery. Reopen the thread before sending again."
            }
            guard scope == chatHomeScope, scope == homeScopeInUse else { return }
            pendingRoots.remove(root.id)
            if selectedThread == root.id, runtimeID != nil { openPrivateThread(root.id, keepError: true) }
        }
    }

    private func openPrivateThread(_ id: UUID) { openPrivateThread(id, keepError: false) }

    private func openPrivateThread(_ id: UUID, keepError: Bool) {
        let scope = chatHomeScope
        guard homeScopeInUse == scope, !forumStore.isForumOnly,
              let root = threads.roots.first(where: { $0.id == id }) else { return }
        openedCommitment = nil
        chatViewModel.invalidatePrivateThreadSelection()
        selectedThread = id
        threadReady = false
        let request = UUID()
        threadRequest = request
        threadLoading = false
        guard !pendingRoots.contains(id) else { return }
        guard let key = root.sessionKey else {
            threadErrors[id] = "This thread hasn’t been sent. Retry to send its first message."
            return
        }
        if !keepError { threadErrors[id] = nil }
        threadLoading = true
        Task { @MainActor in
            let client = await gatewayClientWrapper.connectedClient(using: settings, timeout: 12)
            guard threadRequest == request, scope == chatHomeScope, !forumStore.isForumOnly else { return }
            let opened: Bool
            if let client, client === gatewayClientWrapper.client {
                wireUpClient(client)
                opened = await chatViewModel.selectPrivateThread(key: key, freshRuntime: root.runtimeID)
            } else {
                opened = false
            }
            guard threadRequest == request, scope == chatHomeScope, !forumStore.isForumOnly else { return }
            threadLoading = false
            threadReady = opened
            if opened {
                threads.recordReplyCount(PrivateChatThreads.replyCount(in: chatViewModel.messages), forSession: key)
                persistThreads()
            } else {
                threadErrors[id] = "Couldn’t open this thread. Reconnect and retry."
            }
        }
    }

    private func sendPrivateReply(_ id: UUID) {
        guard !inspectingSession, selectedThread == id, threadReady, gatewayClientWrapper.isConnected,
              busyReplyRequests[id] == nil,
              homeScopeInUse == chatHomeScope,
              let key = threads.roots.first(where: { $0.id == id })?.sessionKey,
              let draft = threadDrafts[id], !draft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return }
        let scope = chatHomeScope
        let request = threadRequest
        Task { @MainActor in
            guard request == threadRequest, scope == chatHomeScope, !chatViewModel.isStreaming,
                  threadDrafts[id] == draft else { return }
            chatViewModel.inputText = draft
            chatViewModel.pendingAttachments = []
            threadErrors[id] = nil
            busyReplyNotices[id] = nil
            await chatViewModel.submitPrivateReply(expectedKey: key) {
                guard scope == chatHomeScope, threadDrafts[id] == draft else { return }
                threadDrafts[id] = nil
            }
        }
    }

    private func sendPrivateBusyReply(_ id: UUID, action: PrivateThreadBusyAction) {
        guard !inspectingSession, selectedThread == id, threadReady, gatewayClientWrapper.isConnected,
              homeScopeInUse == chatHomeScope, busyReplyRequests[id] == nil,
              let key = threads.roots.first(where: { $0.id == id })?.sessionKey,
              let draft = threadDrafts[id], !draft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return }
        let selection = threadRequest
        let operation = UUID()
        busyReplyRequests[id] = operation
        busyReplyNotices[id] = nil
        let scope = chatHomeScope
        Task { @MainActor in
            defer { if busyReplyRequests[id] == operation { busyReplyRequests[id] = nil } }
            guard selection == threadRequest, scope == chatHomeScope else { return }
            do {
                let receipt = try await chatViewModel.submitPrivateBusyReply(draft, expectedKey: key, action: action)
                guard scope == chatHomeScope, busyReplyRequests[id] == operation else { return }
                if receipt != .steerRejected, threadDrafts[id] == draft { threadDrafts[id] = nil }
                busyReplyNotices[id] = switch receipt {
                case .steerAccepted: "Steering request accepted."
                case .queued: "Follow-up queued."
                case .started: "Follow-up started."
                case .steerRejected: "Steering was not accepted. Your draft is still here."
                }
            } catch {
                guard scope == chatHomeScope, busyReplyRequests[id] == operation else { return }
                busyReplyNotices[id] = "Couldn’t confirm delivery. Check the thread before sending again."
            }
        }
    }

    private func closePrivateThread() {
        openedCommitment = nil
        if selectedThread != nil { chatViewModel.invalidatePrivateThreadSelection() }
        selectedThread = nil
        threadRequest = UUID()
        threadReady = false
        threadLoading = false
    }

    private func beginInspection() -> Bool {
        guard !isCreatingSession else { return false }
        if !inspectingSession { inspectionReturnThread = selectedThread }
        closePrivateThread()
        chatViewModel.inputText = ""
        chatViewModel.pendingAttachments = []
        inspectingSession = true
        closeAllOverlays()
        return true
    }

    private func selectVisibleRow(_ id: String?) {
        lastProcessedSelectionID = id
        sessionList.isSuppressingSelectionHandler = false
        sessionList.activeSessionID = id
    }

    private func inspectSession(_ id: String) {
        guard let session = sessionList.sessions.first(where: { $0.id == id || $0.rpcID == id }) else { return }
        guard beginInspection() else { return }
        selectVisibleRow(session.id)
        resumeVisibleSession(session.id, runtimeID: session.rpcID)
    }

    private func returnToChatHome() {
        guard !isCreatingSession else { return }
        closeAllOverlays()
        guard inspectingSession else { return }
        inspectingSession = false
        selectVisibleRow(nil)
        if let id = inspectionReturnThread {
            inspectionReturnThread = nil
            openPrivateThread(id)
        }
    }

    @MainActor
    private func createAndSwitchToNewSession() async {
        let scope = chatHomeScope
        if homeScopeInUse != scope { resetChatHome() }
        guard beginInspection() else { return }
        isCreatingSession = true
        closeAllOverlays()
        sessionCreationError = nil
        chatViewModel.error = nil
        defer { isCreatingSession = false }

        await gatewayClientWrapper.connectWithRetry(using: settings)
        guard scope == chatHomeScope else { return }
        guard let client = await gatewayClientWrapper.connectedClient(using: settings, timeout: 12) else {
            if scope == chatHomeScope { sessionCreationError = "Harness is not connected. Try again when it’s available." }
            return
        }
        guard scope == chatHomeScope, !forumStore.isForumOnly else { return }
        wireUpClient(client)
        let previousID = chatViewModel.currentSessionID
        await chatViewModel.createSession()
        guard scope == chatHomeScope, client === gatewayClientWrapper.client else { return }
        guard chatViewModel.error == nil, let sid = chatViewModel.currentSessionID, sid != previousID else {
            sessionCreationError = chatViewModel.error ?? "Session create returned no new session ID."
            return
        }

        sessionList.registerOwnedSession(shortHexID: sid)
        selectVisibleRow(sid)
        chatViewModel.bindRuntimeSession(displayID: sid, runtimeID: sid)
        spawnTreeStore.createTree(sessionID: sid)
        spawnTreeStore.bindRuntimeSession(displayID: sid, runtimeID: sid)
        chatViewModel.pendingAttachments = []
        chatViewModel.inputText = ""
    }

    private func wireUpClient(_ client: GatewayClient? = nil) {
        let client = client ?? gatewayClientWrapper.client
        chatViewModel.setGatewayClient(client)
        sessionList.setGatewayClient(client)
        activityInbox.setGatewayClient(client)
        SkillStore.shared.setGatewayClient(client)
        ArtifactStore.shared.setClient(client)
        forumStore.setClient(client)
        LearningStore.shared.setClient(client)
        observeChatRunState()
        spawnTreeStore.subscribe(to: client)
        cronPoller.setGatewayClient(client)
        refreshPersona()
    }

    /// Adopt the persona of the active harness so all chat chrome (header
    /// badge, composer placeholder, menu bar) presents that harness by name and
    /// picture. The harness's name *is* the persona name; a harness with no
    /// uploaded avatar gets a stable identicon. Called whenever the active
    /// harness changes.
    @MainActor
    private func refreshPersona() {
        guard let gateway = settings.activeGateway else { return }
        personaManager.adoptGatewayPersona(gateway)
    }

    /// Keep the sidebar's live dots in step with every session that has a turn
    /// in flight — not just the one on screen. This observed
    /// `chatViewModel.$isStreaming`, which describes the VISIBLE chat only, and
    /// wrote the run state for `currentSessionID`: a second session streaming in
    /// the background never lit up (and never went dark when it finished) until
    /// the user clicked into it, which republished the flag.
    private func observeChatRunState() {
        guard chatRunStateCancellable == nil else { return }
        chatRunStateCancellable = chatViewModel.$streamingSessionIDs
            .receive(on: RunLoop.main)
            .sink { streamingIDs in
                #if os(iOS)
                // No turn running anywhere — release the background assertion.
                if streamingIDs.isEmpty {
                    gatewayClientWrapper.endBackgroundGracePeriod()
                }
                #endif
                sessionList.applyStreamingSessions(streamingIDs)
            }
    }

    private func updateSelectedSessionTitle(oldTitle: String, newTitle: String) {
        guard let sid = chatViewModel.currentSessionID,
              newTitle != oldTitle else { return }
        sessionList.updateSessionTitle(id: sid, title: newTitle)
    }

    /// Workers and commitment sources need not appear in the paginated sidebar.
    /// Resume by stable key through the normal session switch fence.
    private func openDurableSession(_ sourceID: String) {
        guard beginInspection() else { return }
        selectVisibleRow(nil)
        chatViewModel.setGatewayClient(gatewayClientWrapper.client)
        let generation = chatViewModel.beginSwitchToSession(key: sourceID)
        Task {
            guard await chatViewModel.resumeSession(key: sourceID, generation: generation) else { return }
            if let runtimeID = chatViewModel.currentSessionID {
                chatViewModel.bindRuntimeSession(displayID: sourceID, runtimeID: runtimeID)
                spawnTreeStore.bindRuntimeSession(displayID: sourceID, runtimeID: runtimeID)
            }
        }
    }

    private func openCommitment(_ item: PromptCommitment) {
        guard homeScopeInUse == chatHomeScope, !isCreatingSession else { return }
        guard let root = threads.rootID(forCommitmentSource: item.sourceSessionID) else {
            openDurableSession(item.sourceSessionID)
            return
        }
        revealPrivateThread(root)
        openedCommitment = item
    }

    private var commitmentInbox: some View {
        let scope = chatHomeScope
        let client = gatewayClientWrapper.client
        let connection = client.connectionInstanceID
        let isCurrent = {
            scope == chatHomeScope && scope == homeScopeInUse && gatewayClientWrapper.isConnected(to: settings)
                && gatewayClientWrapper.client === client && client.connectionInstanceID == connection
        }
        return CommitmentInboxView(
            gateway: client, filter: $commitmentFilter, hasThread: { threads.rootID(forCommitmentSource: $0) != nil },
            onOpen: openCommitment, detail: $commitmentDetail,
            linkedThreads: { item in linkedCommitmentThreads(item) },
            onOpenLinkedThread: { root, item in
                guard linkedCommitmentThreads(item).contains(where: { $0.id == root.id }) else { return }
                revealPrivateThread(root.id)
            }, isCurrent: isCurrent
        )
        .id(connection)
    }

    private func linkedCommitmentThreads(_ item: PromptCommitment) -> [PrivateChatThreads.Root] {
        let sources = Set(item.sourceSessionIDs ?? []).subtracting([item.sourceSessionID])
        return threads.roots.filter { root in
            guard let source = root.stableID, sources.contains(source) else { return false }
            return threads.rootID(forCommitmentSource: source) == root.id
        }
    }

    private func openLinkedCommitment(_ item: PromptCommitment, root: UUID, scope: ChatHomeScope) {
        guard scope == chatHomeScope, selectedThread == root,
              visibleCommitments.commitments[root]?.contains(where: { $0.id == item.id && $0.sourceSessionID == item.sourceSessionID }) == true else { return }
        openSurface {
            commitmentFilter = nil
            commitmentDetail = item
            activityFirst = false
            showActivitySheet = true
        }
    }

    private var privateThreadTapReady: Bool {
        scenePhase == .active && settings.isConfigured && !forumStore.isForumOnly && !isCreatingSession
            && homeScopeInUse == chatHomeScope && gatewayClientWrapper.isConnected(to: settings)
    }

    private var privateNotificationScope: String? {
        settings.activeGateway.map {
            PrivateThreadNotificationRoute.scopeToken(gatewayID: $0.id, address: settings.gatewayURL)
        }
    }

    private var privatePushTarget: PushRegistrationService.Target? {
        guard settings.isConfigured, !forumStore.isForumOnly, gatewayClientWrapper.isConnected(to: settings),
              let gateway = settings.activeGateway, let scope = privateNotificationScope, let token = pushRegistration.deviceTokenHex else { return nil }
        return .init(gatewayID: gateway.id, connectionID: gatewayClientWrapper.connectionInstanceID,
                     token: token, scope: scope)
    }

    private func routePrivateThreadTap() {
        guard let route = notificationService.takePrivateThreadTap(gateway: privateNotificationScope,
                                                                   ready: privateThreadTapReady),
              let root = threads.rootID(forCommitmentSource: route.sourceSessionID) else { return }
        revealPrivateThread(root)
    }

    private func revealPrivateThread(_ root: UUID) {
        closeAllOverlays()
        inspectingSession = false
        inspectionReturnThread = nil
        selectVisibleRow(nil)
        openPrivateThread(root)
    }

    private func switchToSession(from notification: Notification) {
        guard let sessionID = notification.userInfo?["session_id"] as? String else { return }
        // Notifications carry whatever ID the gateway event had — usually the
        // runtime short-hex ID, while the sidebar list is keyed by stable
        // database IDs. selectSession(id:) with an unknown ID is a silent
        // no-op (handleSessionSelection can't find the row), which made
        // notification taps land in the app but never open the session.
        // Resolve either form to the list row before selecting; if the list
        // hasn't loaded yet (cold launch from a tap), refresh and retry.
        Task { @MainActor in
            // A switch is a request to SEE the session. The inbox and dashboard
            // handlers close their own surface before selecting; this path is
            // posted from surfaces that can't — an artifact intent's "Started
            // session" chip lives inside the Artifacts overlay on macOS and a
            // non-chat tab on iOS, and a system notification tap arrives with
            // whatever was on screen. The session used to switch underneath a
            // pane that stayed on top, so the tap read as dead.
            revealChatSurface()
            if resolveAndSelectSession(sessionID) { return }
            // A session spawned server-side (an artifact intent) gets its list
            // row when the gateway seeds its first prompt, which on a slow host
            // can land a beat after the response the chip was built from. Give
            // the list a few refreshes before calling it missing.
            for attempt in 1...3 {
                await sessionList.refreshSessions()
                if resolveAndSelectSession(sessionID) { return }
                do {
                    try await Task.sleep(for: .milliseconds(350 * attempt))
                } catch {
                    return
                }
            }
            log.warning("session switch: \(sessionID) not found in list after retries")
            chatViewModel.showTransientStatus(
                "That session isn't in the list yet — it should appear in the sidebar in a moment."
            )
        }
    }

    private func revealChatSurface() {
        closeAllOverlays()
    }

    /// Select the sidebar row matching a stable DB id OR a runtime gateway id.
    /// Returns false when no row matches.
    @discardableResult
    private func resolveAndSelectSession(_ sessionID: String) -> Bool {
        guard let session = sessionList.sessions.first(where: {
            $0.id == sessionID || $0.gatewayID == sessionID
        }) else { return false }
        inspectSession(session.id)
        return true
    }

    /// Existing restricted credentials must never fall through into private chat.
    private var restrictedMemberSurface: some View {
        VStack {
            HStack {
                Spacer()
                Button("Sign Out", action: signOutOfForum).padding()
            }
            if capabilitiesStore.capabilities.supportsArtifactSharing {
                ArtifactsPane { }
                    .environmentObject(gatewayClientWrapper)
                    .environmentObject(capabilitiesStore)
            } else {
                ContentUnavailableView("Chat unavailable", systemImage: "lock",
                    description: Text("This account does not have access to Chat."))
            }
        }
        .background(Theme.background)
    }

    /// Leave a forum joined from an invitation: forget its gateway and token.
    /// Another saved gateway takes over; with none left, Portal returns to setup.
    private func signOutOfForum() {
        guard let active = settings.savedGateways.first(where: settings.isActive) else { return }
        Task {
            guard await settings.removeGateway(active, using: gatewayClientWrapper) else { return }
            if settings.savedGateways.isEmpty {
                settings.apiKey = ""
                settings.isConfigured = false
            }
        }
    }

    /// Dispatch `hermesnative://` URLs to the right in-app action. Both
    /// platforms attach this to their root view via `.onOpenURL`. The URL
    /// scheme is registered in Portal-{macOS,iOS}/Info.plist; see
    /// `PortalDeepLink` for the canonical URL grammar.
    private func handleDeepLink(_ url: URL) {
        guard let link = PortalDeepLink(url: url) else {
            log.debug("handleDeepLink: ignoring unrecognised URL \(url.absoluteString)")
            return
        }
        switch link {
        case .newSession:
            Task { await createAndSwitchToNewSession() }
        case .session(let id):
            log.info("handleDeepLink: switching to session \(id)")
            // Same ID-resolution as notification taps: the URL may carry a
            // runtime gateway ID while the list is keyed by DB IDs.
            Task { @MainActor in
                if resolveAndSelectSession(id) { return }
                await sessionList.refreshSessions()
                resolveAndSelectSession(id)
            }
        case .artifact(let id):
            closeAllOverlays()
            artifactOpenRequest = ArtifactOpenRequest(artifactID: id)
            Task { await artifactStore.pull() }
        case .activity:
            openActivity()
        case .xOAuth(let code, let state):
            Task { await xAuth.handleCallback(code: code, state: state) }
        case .forumJoin:
            break // Kept in the decoder for legacy links; no native route.
        }
    }

    /// A generated course is already persisted by the time this fires, so open
    /// Learning on it and drop the signal. On iOS that means selecting the
    /// Learning tab; on macOS, raising the Learning overlay.
    private func handleCurriculumReady(_ course: Curriculum?) {
        guard let course else { return }
        pendingCurriculumID = course.id
        openSurface { showLearning = true }
        chatViewModel.clearCurriculumSignal()
    }

    private func handleScenePhaseChange(_ newPhase: ScenePhase) {
        if newPhase != .active {
            chatViewModel.saveHistory()
            #if os(iOS)
            // If a turn is streaming, ask iOS for the short background grace
            // period (~30s) so the socket stays up long enough for quick turns
            // to finish and post their completion notification.
            if newPhase == .background, chatViewModel.isStreaming {
                gatewayClientWrapper.beginBackgroundGracePeriod()
            }
            #endif
        } else {
            #if os(iOS)
            gatewayClientWrapper.endBackgroundGracePeriod()
            #endif
            if settings.isConfigured {
                // Foregrounding grants a fresh auto-reconnect budget: iOS
                // kills the socket on every backgrounding, so a flaky stretch
                // can exhaust the retry cap and park the client in a terminal
                // error state that otherwise survives until app restart (#178).
                gatewayClientWrapper.resetReconnectBudget()
                Task {
                    if gatewayClientWrapper.reconnectAttempt != nil {
                        // Auto-reconnect is already working through its backoff.
                        // Dialing again here would rebuild the transport with a
                        // brand-new client whose attempt counter starts at zero,
                        // so on macOS — where scenePhase flips on mere window
                        // focus — clicking away and back restarted the retry
                        // sequence indefinitely and the cap was never reached.
                        // Let the existing schedule run; it ends in either a
                        // connection or a terminal error. The outcome is
                        // deliberately dropped: the retry loop owns what happens
                        // next either way, and this await exists only to keep the
                        // task alive while it does.
                        _ = await gatewayClientWrapper.waitUntilConnected(timeout: 12)
                    } else if !gatewayClientWrapper.isConnected, !gatewayClientWrapper.isConnecting {
                        await gatewayClientWrapper.connectWithRetry(using: settings)
                    } else if gatewayClientWrapper.isConnecting {
                        // A wedged in-flight connect must not make foregrounding
                        // a no-op — retry through connectIfNeeded, which rebuilds
                        // the transport when the in-flight wait times out (#178).
                        if !(await gatewayClientWrapper.waitUntilConnected(timeout: 12)) {
                            await gatewayClientWrapper.connectWithRetry(using: settings)
                        }
                    } else {
                        // Reports connected — but after a long sleep the socket
                        // is often half-open (TCP not reset), so the next send
                        // would beachball until the 15s ping notices. Probe
                        // liveness now and rebuild the transport if it's stale.
                        await gatewayClientWrapper.verifyLivenessOrReconnect()
                    }
                    // connectIfNeeded swaps the wrapper's inner GatewayClient
                    // when it recreates the transport, and an in-flight connect
                    // we merely awaited was started by a caller that won't
                    // re-wire for us — so the view models can be left
                    // subscribed to the dead pre-background client. Re-wire on
                    // every foreground; setGatewayClient targets are
                    // identity-guarded, so this is a no-op when nothing changed.
                    wireUpClient()
                    #if os(iOS)
                    // Sessions ran server-side while we were suspended; the
                    // launch task's refresh never re-runs, so resync here or
                    // the UI shows stale progress until the user pokes it.
                    // The socket can land moments after the 12s wait above
                    // gives up (foreground radio wake, worst on cellular), so
                    // keep polling instead of bailing — and re-wire once more
                    // in case the transport was swapped while we waited.
                    guard await gatewayClientWrapper.waitUntilConnected(timeout: 30) else { return }
                    wireUpClient()
                    await sessionList.refreshSessions()
                    await resyncActiveChatSession()
                    #endif
                }
            }
        }
        NotificationService.shared.isForegrounded = (newPhase == .active)
    }

    #if os(iOS)
    /// Re-attach the open chat to its server-side session after returning to
    /// the foreground. `session.resume` returns the persisted history, so a
    /// turn that progressed or completed while suspended becomes visible
    /// without manual poking. ChatViewModel's own streaming-state guards keep
    /// a genuinely live turn from being clobbered by stale history.
    private func resyncActiveChatSession() async {
        guard let activeID = sessionList.activeSessionID,
              let session = sessionList.sessions.first(where: { $0.id == activeID }),
              session.isOwned else { return }
        await chatViewModel.resumeSession(key: activeID)
    }
    #endif
}
