// swiftlint:disable file_length type_body_length
// Legacy giant — split tracked as debt; do not add to this file.
import SwiftUI
import Combine
import os

private let log = PortalLogger(category: "ContentView")

/// Root content view — TabView on iOS with first-class app surfaces,
/// custom split layout on macOS with app-owned chrome.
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
    @State private var showAddGateway = false
    @State private var isMacSidebarVisible = true
    /// Hiding the sidebar takes the chat wide but leaves the 40pt chrome row —
    /// identity chip, model picker, ten surface icons — parked over it. Reported
    /// as chrome that "never seems to go away" (#261), so it collapses too, and
    /// the choice persists like the other chrome preferences.
    @AppStorage("macTopChromeCollapsed") private var isMacTopChromeCollapsed = false
    private let macSidebarWidth: CGFloat = 352
    @State private var showCronSheet = false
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
    @State private var showForum = false
    /// A sign-in link the reader opened, held until they confirm the gateway it names.
    @State private var pendingForumJoin: ForumJoinRequest?
    @State private var showForumSignIn = false
    @State private var memberSurface = MemberSurface.forum
    @StateObject private var forumStore = ForumStore()
    @State private var showFiles = false
    @State private var selectedTab = 0
    @State private var isCreatingSession = false
    @State private var sessionCreationError: String?
    @State private var lastProcessedSelectionID: String?
    @AppStorage("chatSkin") private var activeSkin: ChatSkin = .tui
    @State private var wiredClient: GatewayClient?
    /// Suppresses selection-driven navigation/resume while New Session is already
    /// explicitly creating and pushing a chat. Without this, register/select can
    /// race the compact iOS NavigationStack and append the same destination twice.
    @State private var pendingCreatedSessionID: String?
    /// `ChatViewModel.createSession()` publishes `createGeneration` before
    /// `createAndSwitchToNewSession()` resumes. The explicit New Session flow does
    /// its own push afterward, so the observer must skip that intermediate push.
    @State private var shouldSuppressNextCreateGenerationPush = false
    @State private var chatRunStateCancellable: AnyCancellable?
    /// Debounce for reconnect-on-edit: the URL field writes `gatewayURL` on
    /// every keystroke, and each write must reschedule rather than dial.
    @State private var settingsReconnectTask: Task<Void, Never>?
    #if os(iOS)
    @State private var iOSNavigationPath: [String] = []
    #endif

    internal init() {
        let graphStore = CronGraphStore()
        _cronGraphStore = StateObject(wrappedValue: graphStore)
        _cronPoller = StateObject(wrappedValue: CronPoller(graphStore: graphStore))
    }

    var body: some View {
        Group {
            if settings.isConfigured, forumStore.isForumOnly {
                // Connected as a member: the gateway answers this connection for
                // the forum and what its owner has shared, so that is the app.
                memberSurfaces
            } else if settings.isConfigured {
                #if os(iOS)
                iosLayout
                #else
                macLayout
                #endif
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
        // (browser, mail, etc.). The OS-delivered URL path stays on
        // `.onOpenURL` in each layout; this only governs in-app taps.
        // A sign-in link has to work before Portal is set up and while it shows
        // only the forum, where neither layout (and so neither layout's
        // `.onOpenURL`) is on screen. Other links stay with the layouts.
        .onOpenURL { url in
            if case .forumJoin(let gateway, let token, let name) = PortalDeepLink(url: url) {
                pendingForumJoin = ForumJoinRequest(gateway: gateway, token: token, name: name)
            }
        }
        .sheet(isPresented: $showForumSignIn) {
            ForumSignInSheet(onSignedIn: adoptForumSession, gateway: settings.isConfigured ? settings.gatewayURL : "")
        }
        .environment(\.openForumSignIn) { showForumSignIn = true }
        .environment(
            \.canShareArtifacts,
            forumStore.me?.isManager == true && capabilitiesStore.capabilities.supportsArtifactSharing)
        .alert(
            "Sign in to this forum?",
            isPresented: Binding(get: { pendingForumJoin != nil }, set: { if !$0 { pendingForumJoin = nil } }),
            presenting: pendingForumJoin
        ) { request in
            Button("Sign in") { joinForum(request) }
            Button("Cancel", role: .cancel) {}
        } message: { request in
            Text("Portal will connect to \(request.host)"
                 + (request.name.isEmpty ? "" : " as \(request.name)")
                 + ". Only continue if someone you trust sent you this link: that gateway will see what you write there.")
        }
        .environment(\.openURL, OpenURLAction { url in
            guard PortalDeepLink(url: url) != nil else { return .systemAction }
            handleDeepLink(url)
            return .handled
        })
        .task {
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
                    // Auto-select the most recent session so the chat pane is
                    // populated on launch without requiring "New Session".
                    if sessionList.activeSessionID == nil,
                       let recent = sessionList.sessions.max(by: {
                           ($0.lastActive ?? $0.startedAt ?? .distantPast) <
                           ($1.lastActive ?? $1.startedAt ?? .distantPast)
                       }) {
                        sessionList.selectSession(id: recent.id)
                    }
                }
            }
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
                // Register this device's APNs token with whichever gateway we
                // just connected to (no-op until the OS grants a token, and
                // once per gateway+token thereafter).
                PushRegistrationService.shared.syncIfNeeded(
                    client: gatewayClientWrapper.client,
                    gatewayURL: settings.gatewayURL
                )
            }
        }
        .onChange(of: settings.isConfigured) { _, configured in
            if configured {
                Task {
                    await gatewayClientWrapper.connectWithRetry(using: settings)
                    wireUpClient()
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
        .onChange(of: settings.activeGatewayID) { oldID, newID in
            // User switched gateways: tear down all in-memory state tied to the
            // previous gateway, reconnect the shared client to the new one, and
            // repopulate. Guard against the initial nil→value resolution at
            // launch (no actual switch).
            guard oldID != nil, newID != nil, settings.isConfigured else { return }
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
            scheduleSettingsReconnect()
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
        .onReceive(PushRegistrationService.shared.$deviceTokenHex) { token in
            // The OS usually grants the APNs token AFTER the first connect
            // completes — re-sync when it lands so cold launch registers too.
            guard token != nil, gatewayClientWrapper.isConnected else { return }
            PushRegistrationService.shared.syncIfNeeded(
                client: gatewayClientWrapper.client,
                gatewayURL: settings.gatewayURL
            )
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
        log.info("handleGatewaySwitch: switching to \(settings.gatewayURL)")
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

    // MARK: - iOS Layout (TabView)

    #if os(iOS)
    private var iosLayout: some View {
        TabView(selection: $selectedTab) {
            iOSSessionStack
                .tabItem {
                    Label("Sessions", systemImage: "bubble.left.and.bubble.right")
                }
                .tag(0)

            NavigationStack {
                CronListView()
                    .environmentObject(gatewayClientWrapper)
            }
            .tabItem {
                Label("Cron", systemImage: "clock.badge.checkmark")
            }
            .tag(1)

            GraphsView(wikiViewModel: wikiViewModel, cronGraphStore: cronGraphStore, intentDock: intentDock)
                .environmentObject(gatewayClientWrapper)
                .tabItem {
                    Label("Graphs", systemImage: "network")
                }
                .tag(2)

            SkillsView()
                .environmentObject(gatewayClientWrapper)
                .tabItem {
                    Label("Skills", systemImage: "sparkles")
                }
                .tag(3)

            ArtifactsPane(openRequest: artifactOpenRequest) {
                selectedTab = 0
            }
            .id(artifactOpenRequest?.nonce)
            .environmentObject(gatewayClientWrapper)
            .environment(\.openCron) { _ in
                selectedTab = 1
            }
            .tabItem {
                Label("Artifacts", systemImage: "internaldrive")
            }
            .tag(4)

            if capabilitiesStore.capabilities.supportsForum {
                forumView
                    .tabItem {
                        Label("Forum", systemImage: "number")
                    }
                    .badge(forumStore.hasUnread ? Text("•") : nil)
                    .tag(40)
            }

            NavigationStack {
                FeedView()
                    .environmentObject(gatewayClientWrapper)
            }
            .tabItem {
                Label("Feed", systemImage: "newspaper")
            }
            .tag(5)

            LearningDashboardView(
                onClose: { },
                openCurriculumID: pendingCurriculumID
            )
            .tabItem {
                Label("Learning", systemImage: "books.vertical.fill")
            }
            .tag(6)

            FilesBrowserView()
                .environmentObject(gatewayClientWrapper)
                .tabItem {
                    Label("Files", systemImage: "folder")
                }
                .tag(7)
        }
    }

    /// Root content for the Sessions tab: the session list. Extracted so the
    /// NavigationStack modifier chain type-checks in reasonable time.
    @ViewBuilder
    private var iOSRootContent: some View {
        SessionListView(
            currentSessionID: chatViewModel.currentSessionID,
            onCreateSession: {
                Task { await createAndSwitchToNewSession() }
            },
            onOpenPanel: {
                showCronSheet = true
            }
        )
        .equatable()
        .environmentObject(sessionList)
    }

    private var iOSSessionStack: some View {
        NavigationStack(path: $iOSNavigationPath) {
            iOSRootContent
            .navigationTitle("Sessions")
            .navigationBarTitleDisplayMode(.inline)
            .safeAreaInset(edge: .top) {
                HStack {
                    EditButton()
                    Spacer()
                    newSessionControl
                        .accessibilityIdentifier("newSessionButton")
                }
                .padding(.horizontal, 16)
                .padding(.vertical, 6)
                .background(.bar)
            }
            .navigationDestination(for: String.self) { _ in
                ChatView()
                    .environmentObject(chatViewModel)
                    .environmentObject(gatewayClientWrapper)
                    .id(chatViewModel.currentSessionID)
            }
            .safeAreaInset(edge: .bottom) {
                sessionCreationStatusBar
            }
            .toolbar {
                ToolbarItem(placement: .topBarLeading) {
                    Button {
                        showGatewayDebugSheet = true
                    } label: {
                        Image(systemName: "wave.3.right.circle")
                    }
                    .accessibilityLabel("Harness Debug")
                }
                ToolbarItem(placement: .topBarTrailing) {
                    Button {
                        showLiveSessions = true
                    } label: {
                        Image(systemName: "square.grid.2x2")
                    }
                    .accessibilityLabel("Sessions")
                }
            }
            .onOpenURL { url in
                handleDeepLink(url)
            }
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
        .onChange(of: chatViewModel.createGeneration) { _, _ in
            guard let sid = chatViewModel.currentSessionID else { return }
            sessionList.registerOwnedSession(shortHexID: sid)
            if shouldSuppressNextCreateGenerationPush {
                shouldSuppressNextCreateGenerationPush = false
            } else {
                pushOwnedSessionOnIOS(sid)
            }
        }
        .onChange(of: iOSNavigationPath) { _, newPath in
            if newPath.isEmpty {
                sessionList.activeSessionID = nil
            }
        }
        .sheet(isPresented: $showGatewayDebugSheet) {
            GatewayDebugPanelView(client: gatewayClientWrapper.client, sessions: sessionList, chat: chatViewModel)
                .presentationDetents([.large])
        }
        .sheet(isPresented: $showCronSheet) {
            NavigationStack {
                CronListView()
                    .environmentObject(gatewayClientWrapper)
                    .presentationDetents([.large])
            }
        }
        .onChange(of: showCronSheet) { _, presented in
            if presented { cronRunStore.markAllCronRunsRead() }
        }
        .sheet(isPresented: $showActivitySheet) {
            CommitmentAttentionView(viewModel: activityInbox, onOpenSession: openCommitmentSource)
            .presentationDetents([.large])
        }
        .sheet(isPresented: $showLiveSessions) {
            SessionsDashboard(onOpenSession: { sessionID in
                showLiveSessions = false
                selectedTab = 0
                sessionList.selectSession(id: sessionID)
            })
            .environmentObject(sessionList)
            .environmentObject(gatewayClientWrapper)
            .presentationDetents([.large])
        }
    }

    #endif

    // MARK: - macOS Layout (custom split view + app-owned chrome)

    private var macLayout: some View {
        VStack(spacing: 0) {
            macTopChromeRow
                // Paint the chrome row over the content below it. Siblings
                // paint in declaration order, so anything the row overflows —
                // the toolbar icons' hover name chips hang below the 40pt bar
                // — was drawn BEHIND the split content and showed only its top
                // half. zIndex changes paint order only; layout is untouched.
                .zIndex(1)
            macSplitContent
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
        .sheet(isPresented: $showAddGateway) {
            // AddGatewaySheet is macOS-only (the toolbar switcher that
            // presents it is too); give iOS an inert branch so the shared
            // modifier chain compiles on both platforms.
            #if os(macOS)
            AddGatewaySheet { name, url, key in
                settings.addGateway(name: name, url: url, apiKey: key)
                showAddGateway = false
            } onCancel: {
                showAddGateway = false
            }
            #else
            EmptyView()
            #endif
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
        .onChange(of: chatViewModel.createGeneration) { _, _ in
            guard let sid = chatViewModel.currentSessionID else { return }
            sessionList.registerOwnedSession(shortHexID: sid)
            if shouldSuppressNextCreateGenerationPush {
                shouldSuppressNextCreateGenerationPush = false
            } else {
                pushOwnedSessionOnIOS(sid)
            }
        }
    }

    private var isOverlayActive: Bool {
        showCronDashboard || showLiveSessions || showActivitySheet
            || showFeedSheet || showSkills || showGraphs || showLearning
            || showArtifactsPane || showFiles || showForum || showSettingsOverlay
    }

    private var overlayTitle: String {
        if showSettingsOverlay { return "Settings" }
        if showGraphs { return "Graphs" }
        if showArtifactsPane { return "Artifacts" }
        if showFiles { return "Files" }
        if showForum { return "Forum" }
        if showFeedSheet { return "Feed" }
        if showSkills { return "Skills" }
        if showLiveSessions { return "Sessions" }
        if showCronDashboard { return "Cron Activity" }
        if showActivitySheet { return "Activity" }
        if showLearning { return "Learning" }
        return ""
    }

    private var macTopChromeRow: some View {
        let mode = MacTopChrome.mode(
            isSurfaceOpen: isOverlayActive,
            isCollapsed: isMacTopChromeCollapsed
        )
        return HStack(spacing: 0) {
            switch mode {
            case .surface:
                overlayHeaderBar
            case .collapsed:
                collapsedChromeBar
            case .chat:
                HStack(spacing: 0) {
                    // Sidebar toggle flush left
                    Button {
                        withAnimation(.easeInOut(duration: 0.18)) {
                            isMacSidebarVisible.toggle()
                        }
                    } label: {
                        Image(systemName: isMacSidebarVisible ? "sidebar.left" : "sidebar.right")
                            .font(.system(size: 13, weight: .medium))
                            .foregroundStyle(Theme.secondary)
                    }
                    .buttonStyle(.borderless)
                    .padding(.leading, 12)
                    .help(isMacSidebarVisible ? "Hide the sidebar" : "Show the sidebar")
                    .accessibilityLabel("Toggle Sidebar")
                    .accessibilityIdentifier("sidebarToggleButton")

                    // Agent name + model right next to the toggle
                    chatToolbarPills
                        .padding(.leading, 8)

                    Spacer(minLength: 0)

                    #if os(macOS)
                    macOverlayIcons
                        .padding(.trailing, 8)
                    chromeCollapseToggle
                        .padding(.trailing, 10)
                    #endif
                }
                .frame(
                    maxWidth: .infinity,
                    minHeight: MacTopChrome.expandedHeight,
                    maxHeight: MacTopChrome.expandedHeight,
                    alignment: .leading
                )
                .background(Theme.background)
            }
        }
        .frame(height: MacTopChrome.height(for: mode))
        .background(Theme.background)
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
        showCronDashboard = false
        showLiveSessions = false
        showActivitySheet = false
        showSkills = false
        showGraphs = false
        showArtifactsPane = false
        artifactOpenRequest = nil
        showFiles = false
        showForum = false
        showFeedSheet = false
        showLearning = false
        showSettingsOverlay = false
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

            Text(overlayTitle)
                .font(.system(size: 14, weight: .semibold))
                .foregroundStyle(Theme.primary)

            Spacer(minLength: 0)

            #if os(macOS)
            macOverlayIcons
            #endif
        }
        .padding(.leading, 12)
        .padding(.trailing, 14)
        .frame(maxWidth: .infinity, minHeight: 40, maxHeight: 40, alignment: .leading)
        .background(Theme.background)
    }


    /// Identity the chat chrome presents: the adopted harness persona.
    private var displayPersona: Persona {
        personaManager.activePersona
    }

    private var chatToolbarPills: some View {
        HStack(spacing: 8) {
            identityChip

            ModelPickerMenu()
                .environmentObject(chatViewModel)

            // Stopping a run lives on the composer's send/stop toggle
            // (bottom-right), right where the user is typing — no duplicate
            // Stop control up here in the toolbar.
        }
        .frame(height: 40)
    }

    /// The single identity chip: harness persona avatar + name + a status dot.
    /// On macOS it doubles as the harness switcher — clicking opens the list of
    /// saved harnesses. This is the one place the active harness is shown;
    /// there used to be a second, redundant control on the right (box icon +
    /// name) that has been folded into this chip.
    @ViewBuilder
    private var identityChip: some View {
        #if os(macOS)
        Menu {
            harnessSwitcherMenu
        } label: {
            chipLabel(dot: gatewayHealthColor)
        }
        .menuStyle(.borderlessButton)
        .fixedSize()
        .help(gatewayHealthHelp)
        .accessibilityIdentifier("gatewaySwitcher")
        #else
        chipLabel(dot: chatViewModel.isStreaming ? Color.orange : Color.green)
        #endif
    }

    private func chipLabel(dot: Color) -> some View {
        HStack(spacing: 6) {
            displayPersona.bubbleAvatar(size: 22)
            Text(displayPersona.name)
                .font(.caption)
                .fontWeight(.medium)
                .lineLimit(1)
            Circle()
                .fill(dot)
                .frame(width: 6, height: 6)
        }
        .padding(.horizontal, 8)
        .padding(.vertical, 4)
        .background(.quaternary, in: Capsule())
    }

    #if os(macOS)
    /// Switcher selection = "take me there": activate the harness, which
    /// reconnects the transport and reloads every surface onto it.
    private func switchToGateway(_ gateway: SavedGateway) {
        settings.selectGateway(gateway)
    }

    /// Menu contents for switching harnesses — the list of saved harnesses plus
    /// reconnect/add/manage actions. Rendered as the identity chip's menu (the
    /// chip is the single control that both shows the active harness and lets
    /// the operator click to switch between harnesses).
    @ViewBuilder
    private var harnessSwitcherMenu: some View {
        ForEach(settings.savedGateways) { gateway in
            Button {
                switchToGateway(gateway)
            } label: {
                if settings.isActive(gateway) {
                    Label(gateway.displayName, systemImage: "checkmark")
                } else {
                    Label(gateway.displayName, systemImage: "server.rack")
                }
            }
        }
        if !settings.savedGateways.isEmpty {
            Divider()
        }
        if !gatewayClientWrapper.isConnected && !gatewayClientWrapper.isConnecting {
            Button("Reconnect") {
                Task {
                    await gatewayClientWrapper.connectWithRetry(using: settings)
                    wireUpClient()
                }
            }
        }
        Button("Add Harness…") { showAddGateway = true }
        Button("Manage Harnesses…") {
            closeAllOverlays()
            showSettingsOverlay = true
        }
    }

    /// Health color: green = connected (amber if RTT is degraded),
    /// amber = connecting, red = disconnected.
    private var gatewayHealthColor: Color {
        if gatewayClientWrapper.isConnected {
            // Degraded when the keepalive RTT crosses 750ms.
            if let rtt = gatewayClientWrapper.lastPingRTT, rtt > 0.75 {
                return .yellow
            }
            return .green
        }
        return gatewayClientWrapper.isConnecting ? .yellow : .red
    }

    private var gatewayHealthHelp: String {
        if gatewayClientWrapper.isConnected {
            if let rtt = gatewayClientWrapper.lastPingRTT {
                return String(format: "Connected — %.0fms round-trip. Click to switch harness.", rtt * 1000)
            }
            return "Connected. Click to switch harness."
        }
        // statusLabel, not a bare "Connecting…": an exhausted retry loop and a
        // first dial both set isConnecting, and collapsing them here is what
        // made an endless reconnect look like a connect that never finished.
        if gatewayClientWrapper.isConnecting {
            return gatewayClientWrapper.statusLabel
        }
        if let message = gatewayClientWrapper.connectionErrorMessage {
            return "\(message) Open the menu to retry or switch harness."
        }
        return "Disconnected — open the menu to reconnect or switch harness."
    }

    private var macOverlayIcons: some View {
        HStack(spacing: 8) {
            // The harness switcher lives on the identity chip (chatToolbarPills),
            // the single control that shows the active harness and switches
            // between them — no separate switcher button here.

            Button {
                closeAllOverlays()
                showSettingsOverlay = true
            } label: {
                Label("Settings", systemImage: "gearshape")
                    .labelStyle(.iconOnly)
            }
            .toolbarIcon(.settings)
            .keyboardShortcut(",", modifiers: .command)
            .accessibilityLabel("Settings")

            Button {
                closeAllOverlays()
                showLiveSessions = true
            } label: {
                Label("Sessions", systemImage: "square.grid.2x2")
                    .labelStyle(.iconOnly)
            }
            .toolbarIcon(.sessions)
            .keyboardShortcut("l", modifiers: .command)
            .accessibilityLabel("Sessions")

            Button {
                closeAllOverlays()
                showCronDashboard = true
                CronRunHistoryStore.shared.markAllCronRunsRead()
            } label: {
                Label("Cron", systemImage: "clock.badge.checkmark")
                    .labelStyle(.iconOnly)
            }
            .toolbarIcon(.cron)
            .overlay(alignment: .topTrailing) {
                if cronRunStore.unreadCronRunCount > 0 {
                    Text("\(cronRunStore.unreadCronRunCount)")
                        .font(.system(size: 9, weight: .bold))
                        .foregroundStyle(.white)
                        .padding(.horizontal, 4)
                        .padding(.vertical, 1)
                        .background(Circle().fill(.red))
                        .offset(x: 6, y: -4)
                }
            }
            .keyboardShortcut("k", modifiers: .command)
            .accessibilityLabel("Cron Dashboard")

            Button {
                closeAllOverlays()
                showActivitySheet = true
            } label: {
                Label("Activity", systemImage: activityInbox.unreadCount > 0 ? "bell.badge.fill" : "bell")
                    .labelStyle(.iconOnly)
            }
            .toolbarIcon(.activity)
            .accessibilityLabel("Activity")
            .accessibilityIdentifier("activityInboxButton")

            Button {
                closeAllOverlays()
                showSkills = true
            } label: {
                Label("Skills", systemImage: "sparkles")
                    .labelStyle(.iconOnly)
            }
            .toolbarIcon(.skills)
            .keyboardShortcut("j", modifiers: .command)
            .accessibilityLabel("Skills")

            Button {
                closeAllOverlays()
                showFeedSheet = true
            } label: {
                Label("Feed", systemImage: "newspaper")
                    .labelStyle(.iconOnly)
            }
            .toolbarIcon(.feed)
            .keyboardShortcut("f", modifiers: .command)
            .accessibilityLabel("Feed")

            Button {
                closeAllOverlays()
                showLearning = true
            } label: {
                Label("Learning", systemImage: "books.vertical.fill")
                    .labelStyle(.iconOnly)
            }
            .toolbarIcon(.learning)
            .keyboardShortcut("e", modifiers: .command)
            .accessibilityLabel("Learning")

            Button {
                closeAllOverlays()
                showGraphs = true
            } label: {
                Label("Graphs", systemImage: "network")
                    .labelStyle(.iconOnly)
            }
            .toolbarIcon(.wiki)
            .keyboardShortcut("w", modifiers: .command)
            .accessibilityLabel("Graphs")

            Button {
                closeAllOverlays()
                showFiles = true
            } label: {
                Label("Files", systemImage: "folder")
                    .labelStyle(.iconOnly)
            }
            .toolbarIcon(.files)
            .keyboardShortcut("b", modifiers: .command)
            .accessibilityLabel("Files")

            // Living artifacts — named models any writer maintains (chat,
            // cron, workflows), rendered live. Cross-backend surface.
            Button {
                closeAllOverlays()
                showArtifactsPane = true
            } label: {
                Label("Artifacts", systemImage: "internaldrive")
                    .labelStyle(.iconOnly)
            }
            .toolbarIcon(.artifacts)
            .keyboardShortcut("d", modifiers: .command)
            .accessibilityLabel("Artifacts")

            // Channels everyone on this gateway shares. Only where the
            // gateway has a forum.
            if capabilitiesStore.capabilities.supportsForum {
                Button {
                    closeAllOverlays()
                    showForum = true
                } label: {
                    Label("Forum", systemImage: forumStore.hasUnread
                          ? "bubble.left.and.bubble.right.fill" : "bubble.left.and.bubble.right")
                        .labelStyle(.iconOnly)
                }
                .toolbarIcon(.forum)
                .accessibilityLabel(forumStore.hasUnread ? "Forum, unread messages" : "Forum")
            }
        }
        .foregroundStyle(Theme.primary)
    }
    #endif

    private var macSplitContent: some View {
        ZStack {
            HStack(spacing: 0) {
                if isMacSidebarVisible {
                    SessionListView(
                        currentSessionID: chatViewModel.currentSessionID,
                        onCreateSession: {
                            Task { await createAndSwitchToNewSession() }
                        },
                        onOpenPanel: {
                            closeAllOverlays()
                            showCronDashboard = true
                        }
                    )
                    .equatable()
                    .environmentObject(sessionList)
                    .frame(width: macSidebarWidth)
                    // Creation feedback docks under the sidebar that owns the
                    // New Session button — see sessionCreationStatusBar for
                    // the silent-failure incident this closes.
                    .overlay(alignment: .bottom) {
                        sessionCreationStatusBar
                            .background(Theme.surface)
                            .overlay(alignment: .top) {
                                Rectangle().fill(Theme.border).frame(height: 0.5)
                            }
                    }
                    .transition(.move(edge: .leading).combined(with: .opacity))

                    Rectangle()
                        .fill(Theme.border)
                        .frame(width: 1)
                }

                #if os(macOS)
                if let activeSession = sessionList.sessions.first(where: { $0.id == sessionList.activeSessionID }),
                   activeSession.source?.lowercased() == "cron" {
                    CronSessionView(session: activeSession)
                        .environmentObject(chatViewModel)
                        .environmentObject(gatewayClientWrapper)
                        .id(activeSession.id)
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                } else {
                    ChatView()
                        .environmentObject(chatViewModel)
                        .environmentObject(gatewayClientWrapper)
                        .environmentObject(capabilitiesStore)
                        .id(chatViewModel.currentSessionID)
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                }
                #else
                ChatView()
                    .environmentObject(chatViewModel)
                    .environmentObject(gatewayClientWrapper)
                    .environmentObject(capabilitiesStore)
                    .id(chatViewModel.currentSessionID)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                #endif
            }
            #if os(macOS)
            // The chat stays mounted under every surface below; tell it so,
            // or its click monitor pulls the keyboard back from their fields.
            .environment(\.chatPaneIsCovered, isOverlayActive)
            #endif

            if showLiveSessions {
                #if os(macOS)
                SessionsDashboardCanvas(onOpenSession: { sessionID in
                    showLiveSessions = false
                    sessionList.selectSession(id: sessionID)
                })
                .environmentObject(sessionList)
                .environmentObject(gatewayClientWrapper)
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .background(Theme.background)
                .transition(.opacity)
                #endif
            }

            if showActivitySheet {
                CommitmentAttentionView(viewModel: activityInbox, onOpenSession: openCommitmentSource)
                    .environmentObject(gatewayClientWrapper)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                    .background(Theme.background)
                    .transition(.opacity)
            }

            if showCronDashboard {
                let cronNavigator = CronSessionNavigator(
                    sessions: sessionList.sessions,
                    open: { sessionID in
                        closeAllOverlays()
                        sessionList.selectSession(id: sessionID)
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
                CronDashboardView()
                    .environmentObject(gatewayClientWrapper)
                    .environmentObject(sessionList)
                    .cronSessionNavigator(cronNavigator)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                    .background(Theme.background)
                    .transition(.opacity)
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
                FeedView()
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

            if showForum {
                forumView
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
                        showArtifactsPane = false
                        selectedTab = 1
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

    private func pushOwnedSessionOnIOS(_ sessionID: String) {
        #if os(iOS)
        // Check CONTAINMENT, not just .last: the createGeneration observer and
        // createAndSwitchToNewSession can both push the same session in one
        // runloop turn, before SwiftUI commits the first append — .last still
        // reads the old value, so the same destination lands twice and the
        // NavigationStack crashes or breaks back-navigation.
        if !iOSNavigationPath.contains(sessionID) {
            log.info("push iOS session \(sessionID)")
            iOSNavigationPath.append(sessionID)
        }
        #endif
    }

    private func handleSessionSelection(_ newID: String?, previousID: String? = nil) {
        guard let newID else { return }

        // Find the session and use its database ID for resume.
        guard let session = sessionList.sessions.first(where: { $0.id == newID }) else { return }
        let rpcID = session.rpcID

        // (Re)wire the chat pipeline to the harness. setGatewayClient is
        // identity-guarded, so re-setting the same client is a no-op.
        chatViewModel.setGatewayClient(gatewayClientWrapper.client)

        if session.isOwned {
            // Don't resume the session we just finished creating — the sentinel
            // is set before createSession and stays set until the user clicks a
            // different session, so all activeSessionID changes during creation
            // (including the title-discovery dbID flip) are silently ignored.
            if pendingCreatedSessionID == newID || pendingCreatedSessionID == rpcID || pendingCreatedSessionID == "__creating__" {
                return
            }
            pendingCreatedSessionID = nil

            pushOwnedSessionOnIOS(newID)

            chatViewModel.bindRuntimeSession(displayID: newID, runtimeID: rpcID)
            spawnTreeStore.bindRuntimeSession(displayID: newID, runtimeID: rpcID)

            if rpcID == chatViewModel.currentSessionID {
                return
            }
            let generation = chatViewModel.beginSwitchToSession(key: newID)
            chatViewModel.refocusInput += 1
            Task {
                // session.resume expects the database-format ID.
                let resumed = await chatViewModel.resumeSession(key: newID, generation: generation)
                guard resumed else { return }
                if let runtimeID = chatViewModel.currentSessionID {
                    chatViewModel.bindRuntimeSession(displayID: newID, runtimeID: runtimeID)
                    spawnTreeStore.bindRuntimeSession(displayID: newID, runtimeID: runtimeID)
                }
            }
        } else {
            // Non-owned session (Telegram/TUI/etc) — resume it into the chat
            // view like any other. It loads read-only-ish (the transcript is
            // shown; sending is gated by the session's own ownership), the same
            // one session surface now used everywhere.
            pushOwnedSessionOnIOS(newID)
            chatViewModel.bindRuntimeSession(displayID: newID, runtimeID: rpcID)
            spawnTreeStore.bindRuntimeSession(displayID: newID, runtimeID: rpcID)
            if rpcID == chatViewModel.currentSessionID { return }
            let generation = chatViewModel.beginSwitchToSession(key: newID)
            chatViewModel.refocusInput += 1
            Task {
                let resumed = await chatViewModel.resumeSession(key: newID, generation: generation)
                guard resumed else { return }
                if let runtimeID = chatViewModel.currentSessionID {
                    chatViewModel.bindRuntimeSession(displayID: newID, runtimeID: runtimeID)
                    spawnTreeStore.bindRuntimeSession(displayID: newID, runtimeID: runtimeID)
                }
            }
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
        if isCreatingSession || sessionCreationError != nil || chatViewModel.error != nil {
            HStack(spacing: 8) {
                if isCreatingSession {
                    PortalProgressView()
                        .scaleEffect(0.7)
                    Text("Creating session — connecting to the harness…")
                        .font(.caption)
                } else if let error = sessionCreationError ?? chatViewModel.error {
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

    /// Create a session on the active harness.
    @MainActor
    private func createAndSwitchToNewSession() async {
        guard !isCreatingSession else { return }
        isCreatingSession = true
        sessionCreationError = nil
        // The status bar falls back to `chatViewModel.error`, so a failure left
        // over from the PREVIOUS session (a dropped submit, a stale reconnect)
        // kept reading as this create's failure — a successful create still
        // ended on "Session connection lost. Please try again." with a Retry
        // button that made yet another session.
        chatViewModel.error = nil
        defer { isCreatingSession = false }

        // connectWithRetry, not a single connectIfNeeded: on iOS the socket
        // dies on every backgrounding, and the first reconnect attempt after
        // foregrounding often races the network path coming back up (radio
        // wake). A failed first connect is terminal without retry, which made
        // "New Session" right after foregrounding reliably fail on iOS.
        await gatewayClientWrapper.connectWithRetry(using: settings)
        guard let connectedClient = await gatewayClientWrapper.connectedClient(using: settings, timeout: 12) else {
            log.error("createAndSwitchToNewSession failed: gateway not connected")
            sessionCreationError = "Harness is not connected"
            return
        }
        wireUpClient(connectedClient)

        log.info("createAndSwitchToNewSession starting session.create")
        shouldSuppressNextCreateGenerationPush = true
        pendingCreatedSessionID = "__creating__"
        await chatViewModel.createSession()

        // Every failure exit below MUST release the "__creating__" sentinel:
        // handleSessionSelection early-returns while it is set, so a leaked
        // sentinel swallows every subsequent session selection (new AND
        // existing) until app restart (#178).
        if let error = chatViewModel.error {
            shouldSuppressNextCreateGenerationPush = false
            pendingCreatedSessionID = nil
            sessionCreationError = error
            return
        }

        guard let sid = chatViewModel.currentSessionID else {
            shouldSuppressNextCreateGenerationPush = false
            pendingCreatedSessionID = nil
            sessionCreationError = "Session create returned no session ID"
            return
        }

        pendingCreatedSessionID = sid
        sessionList.registerOwnedSession(shortHexID: sid)
        sessionList.setRunState(.queued, for: sid)
        sessionList.selectSession(id: sid)
        chatViewModel.bindRuntimeSession(displayID: sid, runtimeID: sid)
        spawnTreeStore.createTree(sessionID: sid)
        spawnTreeStore.bindRuntimeSession(displayID: sid, runtimeID: sid)
        pushOwnedSessionOnIOS(sid)
    }

    // MARK: - Wiring

    /// New Session control: a plain button when only the home gateway
    /// exists; a menu offering each backend when session-scoped entries
    /// are saved.
    @ViewBuilder
    private var newSessionControl: some View {
        // Plain button: New Session always targets the active harness; the
        // harness switcher is the single place to change which that is.
        Button("New Session") {
            Task { await createAndSwitchToNewSession() }
        }
        .portalButton(prominent: true)
        .help(newSessionHelp)
    }

    private var newSessionHelp: String {
        guard let active = settings.activeGateway else { return "Create a new session" }
        return "Create a new session on \(active.displayName)"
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

    /// A durable source may no longer be in the paginated sidebar. Resume its
    /// real transcript directly, with the chat pipeline's normal switch fence.
    private func openCommitmentSource(_ sourceID: String) {
        revealChatSurface()
        chatViewModel.setGatewayClient(gatewayClientWrapper.client)
        let generation = chatViewModel.beginSwitchToSession(key: sourceID)
        Task {
            guard await chatViewModel.resumeSession(key: sourceID, generation: generation) else { return }
            if let runtimeID = chatViewModel.currentSessionID {
                chatViewModel.bindRuntimeSession(displayID: sourceID, runtimeID: runtimeID)
                spawnTreeStore.bindRuntimeSession(displayID: sourceID, runtimeID: runtimeID)
            }
            _ = resolveAndSelectSession(sourceID)
            pushOwnedSessionOnIOS(sourceID)
        }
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

    /// Bring the chat to the front so a session switch is visible: on macOS
    /// every top-level surface is an opaque overlay above the chat; on iOS the
    /// chat is tab 0 and the artifact pane / sheets sit over it.
    private func revealChatSurface() {
        #if os(macOS)
        closeAllOverlays()
        #else
        showActivitySheet = false
        showLiveSessions = false
        showArtifactsPane = false
        selectedTab = 0
        #endif
    }

    /// Select the sidebar row matching a stable DB id OR a runtime gateway id.
    /// Returns false when no row matches.
    @discardableResult
    private func resolveAndSelectSession(_ sessionID: String) -> Bool {
        guard let session = sessionList.sessions.first(where: {
            $0.id == sessionID || $0.gatewayID == sessionID
        }) else { return false }
        sessionList.selectSession(id: session.id)
        return true
    }

    /// What a member sees: the forum, and the artifacts shared with them.
    private var memberSurfaces: some View {
        VStack(spacing: 0) {
            if capabilitiesStore.capabilities.supportsArtifactSharing {
                Picker("Surface", selection: $memberSurface) {
                    Text("Forum").tag(MemberSurface.forum)
                    Text("Shared artifacts").tag(MemberSurface.artifacts)
                }
                .pickerStyle(.segmented)
                .labelsHidden()
                .frame(maxWidth: 320)
                .padding(.vertical, 8)
                .accessibilityIdentifier("memberSurfacePicker")
            }
            switch memberSurface {
            case .forum:
                forumView
            case .artifacts:
                // The artifact list asks the gateway, which answers a member
                // with the shared ones only.
                ArtifactsPane { memberSurface = .forum }
                    .environmentObject(gatewayClientWrapper)
                    .environmentObject(capabilitiesStore)
            }
        }
        .background(Theme.background)
    }

    /// The Forum, wired to this app's settings: who is signed in, with what,
    /// and how to leave or switch.
    private var forumView: some View {
        ForumView(
            gatewayAddress: settings.gatewayURL, sessionToken: settings.apiKey,
            onSignOut: signOutOfForum, onSwitchAccount: { showForumSignIn = true },
            onAdminAccount: { adoptForumSession(gateway: settings.gatewayURL, $0) })
            .environmentObject(forumStore)
    }

    /// A username and password were accepted: keep the token the gateway
    /// gave back as a saved gateway under the person's name, and switch to it.
    /// The password itself is not kept anywhere.
    private func adoptForumSession(gateway: String, _ session: ForumSignIn.Session) {
        let name = ForumSignIn.gatewayName(for: gateway, member: session.member)
        // Signing in again as the same person on the same gateway replaces the old
        // token instead of leaving a second entry beside one that no longer works.
        if var existing = settings.savedGateways.first(where: { $0.name == name && $0.url == gateway }) {
            existing.apiKey = session.token
            settings.updateGateway(existing)
            settings.selectGateway(existing)
        } else {
            settings.addGateway(name: name, url: gateway, apiKey: session.token)
        }
        settings.validate()
    }

    /// Sign in from an invitation the reader confirmed: the forum becomes a
    /// saved gateway under their name, and the active one.
    private func joinForum(_ request: ForumJoinRequest) {
        settings.addGateway(name: request.gatewayName, url: request.gateway, apiKey: request.token)
        // A first launch has no gateway yet; this is what onboarding would have done.
        settings.validate()
    }

    /// Leave a forum joined from an invitation: forget its gateway and token.
    /// Another saved gateway takes over; with none left, Portal returns to setup.
    private func signOutOfForum() {
        guard let active = settings.savedGateways.first(where: settings.isActive) else { return }
        settings.removeGateway(active)
        if settings.savedGateways.isEmpty {
            settings.apiKey = ""
            settings.isConfigured = false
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
            showActivitySheet = true
        case .xOAuth(let code, let state):
            Task { await xAuth.handleCallback(code: code, state: state) }
        case .forumJoin(let gateway, let token, let name):
            // Reached from an in-app tap; the OS-delivered link is caught at the root.
            pendingForumJoin = ForumJoinRequest(gateway: gateway, token: token, name: name)
        }
    }

    /// A generated course is already persisted by the time this fires, so open
    /// Learning on it and drop the signal. On iOS that means selecting the
    /// Learning tab; on macOS, raising the Learning overlay.
    private func handleCurriculumReady(_ course: Curriculum?) {
        guard let course else { return }
        pendingCurriculumID = course.id
        #if os(iOS)
        selectedTab = 6
        #else
        closeAllOverlays()
        showLearning = true
        #endif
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
