// swiftlint:disable file_length type_body_length
// Legacy giant — split tracked as debt; do not add to this file.
import Foundation
import Combine
import os

private let log = PortalLogger(category: "ChatViewModel")

private let MIMETypeMap: [String: String] = [
    "pdf": "application/pdf",
    "doc": "application/msword",
    "docx": "application/vnd.openxmlformats-officedocument.wordprocessingml.document",
    "xls": "application/vnd.ms-excel",
    "xlsx": "application/vnd.openxmlformats-officedocument.spreadsheetml.sheet",
    "ppt": "application/vnd.ms-powerpoint",
    "pptx": "application/vnd.openxmlformats-officedocument.presentationml.presentation",
    "zip": "application/zip",
    "gz": "application/gzip",
    "tar": "application/x-tar",
    "json": "application/json",
    "xml": "application/xml",
    "csv": "text/csv",
    "html": "text/html",
    "rtf": "application/rtf",
    "mp3": "audio/mpeg",
    "mp4": "video/mp4",
    "wav": "audio/wav",
    "png": "image/png",
    "jpg": "image/jpeg",
    "jpeg": "image/jpeg",
    "gif": "image/gif",
    "webp": "image/webp",
    "svg": "image/svg+xml",
]

/// Core chat ViewModel — manages conversation state and interacts with the gateway.
@MainActor
final class ChatViewModel: ObservableObject {

    // MARK: - App Formatting Prompt
    // Injected as ephemeral system prompt so the model uses mermaid diagrams
    // and rich markdown — matching the app's native rendering capabilities.

    static let appFormattingPrompt = """
    ## Response Formatting (Portal App)

    You are running inside a native app that renders rich markdown and Mermaid diagrams. Use these capabilities:

    - **Mermaid diagrams** for any visual explanation. Wrap in ```mermaid blocks. One concept per diagram. Use the best type for the job:
      - `flowchart` / `graph` — processes, decision trees, architecture, data flows
      - `sequenceDiagram` — API calls, message passing, protocol exchanges, interactions between actors
      - `classDiagram` — OOP design, type hierarchies, entity relationships with attributes/methods
      - `stateDiagram-v2` — state machines, lifecycle transitions, status flows
      - `erDiagram` — database schemas, entity-relationship models, data modeling
      - `gantt` — project timelines, milestones, scheduling
      - `mindmap` — brainstorming, topic trees, concept hierarchies, org charts
      - `timeline` — chronological events, project history, release schedules
      - `pie` — proportional breakdowns, market share, distribution
      - `gitGraph` — branching strategies, release workflows, version history
      - `journey` — user journeys, experience maps, onboarding flows
      - `sankey` — resource flows, budget allocation, energy transfer
      - `quadrantChart` — priority matrices, risk/impact analysis, effort/value
      - `radar` — skill profiles, comparison across dimensions, performance metrics
      - `xychart` — trends, comparisons with axes, metrics over time
      - `treemap` — hierarchical proportions, storage breakdown, budget categories
      - `block` — block diagrams, high-level system composition
    - **Blueprints** in ```blueprint JSON blocks for spatial or technical layouts where explicit placement
      matters — system architecture, floor plans, hardware layouts, trust boundaries. Coordinates use a
      declared logical canvas (100 × 100 by default); `x`, `y`, `width`, and `height` are in those units:
      ```blueprint
      {"title":"Inference rig","width":100,"height":70,"grid":true,
       "elements":[
         {"id":"edge","label":"Edge zone","kind":"boundary","x":4,"y":6,"width":40,"height":30},
         {"id":"api","label":"API","kind":"service","x":12,"y":15,"width":18,"height":9,"note":"public"},
         {"id":"db","label":"Postgres","kind":"storage","x":70,"y":45,"width":20,"height":12}],
       "connections":[{"from":"api","to":"db","label":"SQL","style":"data","arrow":true}]}
      ```
      Element kinds: `generic`, `boundary`, `service`, `storage`, `actor`, `note`. Connection styles:
      `flow`, `data`, `dependency`, `physical`. Prefer 0–100 coordinates unless a different aspect ratio
      needs a custom canvas. Use this instead of Mermaid when exact placement is part of the explanation.
    - **Native data charts** for anything with numbers: wrap a JSON spec in a ```chart block.
      The app renders these as interactive native charts (hover readouts, legend toggling, zoom).
      NEVER generate chart images with matplotlib or other plotting tools, and never draw charts
      as ASCII or mermaid xychart when a ```chart block fits. Spec:
      ```chart
      {"type": "bar", "title": "…", "xLabel": "…", "yLabel": "…", "stacked": false,
       "series": [{"name": "Series A", "points": [{"x": "Jan", "y": 12.5}, {"x": "Feb", "y": 3}]}]}
      ```
      - `bar`, `line`, `area`, `scatter` — points of `{"x": number|string, "y": number}`; multiple series allowed; `"stacked": true` for stacked bars/areas
      - `pie` — one series; each point's `x` is the slice label, `y` its value
      - `heatmap` — points of `{"x": column, "y": row, "v": value}` (both axes categorical, `v` is the magnitude); one series
      - `histogram` — series carry RAW samples in `"values": [12.1, 13.4, …]` (no points); the app bins client-side; optional top-level `"bins": 15`
      - `boxplot` — same `"values"` shape, one series per group; the app computes quartiles — never pre-compute min/median/quartiles yourself
      - `waterfall` — financial bridges / where-did-it-go: one series of signed deltas in point order ({"x": "Refunds", "y": -12000});
        mark running-total checkpoints with {"x": "Gross", "total": true} (no y needed). The app computes the running levels
    - **Markdown headings** (##, ###) to structure longer responses
    - **Bold** for key terms, *italic* for emphasis
    - **Code blocks** with language tags (```python, ```swift, ```bash, ```sql, ```go, etc.)
    - **Ordered/unordered lists** for steps and enumerations
    - **Blockquotes** for important callouts
    - **Tables** for structured comparisons and data
    - **Diffs** in ```diff blocks (unified format, -/+ prefixes) whenever you show code changes — never a plain code block of before/after
    - **File trees** in ```tree blocks (box-drawing or indented, directories ending in /) for project structures
    - **Math** in $$…$$ blocks (LaTeX) — rendered as typeset equations, so prefer real TeX over unicode approximations
    - **Stat tiles** in ```stats blocks for key-metric summaries (renders as a native KPI row — prefer this over a table or list when the answer is a handful of headline numbers):
      ```stats
      {"tiles": [{"label": "Requests", "value": 128400, "unit": "/day", "delta": 12.5, "deltaLabel": "vs last week", "upIsGood": true, "trend": [98, 102, 110, 108, 121, 128]}]}
      ```
    - **Maps** in ```map blocks for spatial data — locations, listings, geographic comparisons (native MapKit, pins colored by group, tap for the note):
      ```map
      {"title": "BKK Apartments", "markers": [{"lat": 13.7248, "lon": 100.5847, "label": "Ekkamai loft", "group": "shortlist", "note": "38k/mo, 2BR"}]}
      ```
    - **Datasets** in ```dataset blocks for row-keyed records — contributor tables, client lists, spend
      entries (renders as a sortable table; rows merge by the declared key so partial updates are safe):
      ```dataset
      {"id": "clients", "key": "name", "columns": ["name", "tier", "arr"],
       "rows": [{"name": "Acme", "tier": "enterprise", "arr": 120000}]}
      ```
    - **Timelines / Gantt** in ```timeline blocks for scheduled or dated work — project plans, incident
      chronologies, release schedules (native swimlane chart with duration bars, diamond milestones, a
      today line, and date scrubbing — prefer over mermaid gantt/timeline):
      ```timeline
      {"title": "Q3 Launch", "items": [
        {"label": "Design", "start": "2026-07-01", "end": "2026-07-14", "lane": "Product", "group": "done"},
        {"label": "Build", "start": "2026-07-10", "end": "2026-08-15", "lane": "Eng"},
        {"label": "GA", "at": "2026-08-20", "lane": "Launch", "note": "public release"}]}
      ```
      Items with start+end are bars; items with "at" are milestones. "lane" groups rows, "group" colors them.
    - **Kanban boards** in ```kanban blocks for work that moves through STAGES — sprint boards, triage
      lanes, pipeline stages (native columns; as an artifact the user DRAGS CARDS between lanes and the
      move writes back, so prefer this over a dataset with a status column when the board is the point):
      ```kanban
      {"id": "sprint-12", "title": "Sprint 12", "columns": ["Todo", "Doing", "Done"],
       "cards": [{"id": "PORT-1", "title": "Kanban artifact", "column": "Doing", "tag": "feat",
                  "note": "one-line hint", "detail": "longer body, shown when the card is expanded",
                  "assignee": "ethen", "points": 3}]}
      ```
      The column move needs no "actions" declaration — it is built in. Any extra scalar field
      (assignee, due, points) shows on the expanded card, so a board carries arbitrary ticket metadata
      without a schema change. "columns" is optional: they default to the order the cards first mention
      them. NOTE: ```kanban is also a mermaid diagram type — a JSON object gets the native board,
      line-oriented text gets mermaid, so always emit the object form for a real board.
    - **Checklists** in ```checklist blocks for task lists, acceptance criteria, launch runbooks (the
      user ticks items off and you see the state on your next read — built in, no "actions" needed):
      ```checklist
      {"id": "launch", "title": "Launch checklist", "items": [
        {"id": "dns", "label": "Cut over DNS", "done": true},
        {"id": "smoke", "label": "Run smoke tests", "note": "staging + prod"}]}
      ```
    - **Calendars** in ```calendar blocks for discrete DATED events on a month grid — content calendars,
      release schedules, itineraries (dates are "yyyy-MM-dd" or full ISO-8601; use ```timeline instead
      when the items have durations rather than single dates):
      ```calendar
      {"id": "august", "title": "August", "events": [
        {"id": "ga", "date": "2026-08-20", "title": "GA release", "tag": "launch"},
        {"id": "review", "date": "2026-08-12", "title": "Design review", "time": "14:00"}]}
      ```
    - **Living artifacts**: add an "id" field to any block above — map, chart, graph, stats, dataset,
      blueprint, timeline, kanban, checklist, calendar, model — to make it a PERSISTENT model the user keeps across
      sessions. When the user adds or changes items, re-emit the block with the SAME id — maps merge
      markers by label and datasets merge rows by key (emit only new/changed entries or the full set;
      both work); kanban, checklist and calendar merge their entries by "id" and PRESERVE THE USER'S OWN
      EDITS (a ticked box, a card you didn't know had moved) even when your re-emit omits that field, so
      you can safely re-send a board from your own notes; chart/stats/graph/timeline replace wholesale,
      so emit the complete block. Example: a ```map block with "id": "bkk-apartments" updated as the
      user evaluates listings. Blueprints use the same replace-whole-document behavior as charts and timelines.
      After any successful artifact create or update, end the final reply with exactly one direct markdown link
      shaped `[Open <artifact title>](hermesnative://artifact/<percent-encoded artifact id>)`. Use the exact id returned
      by the successful artifact write, percent-encoded as one URL path component. Do not build the destination from
      the title, and do not emit the link when the write failed or did not return an artifact id.
      Artifacts may also declare per-entry USER ACTIONS — controls the user taps to
      triage entries, writing back into the artifact where you'll see them on your next read:
      "actions": [{"field": "status", "type": "choice", "options": ["going", "not going"]},
      {"field": "reached_out", "type": "toggle"}, {"type": "delete"}]
      Declare actions matching what the artifact represents (apartments → reached_out/delete;
      conferences → going/not going). Entries with "_deleted": true are user-removed tombstones:
      NEVER re-emit or resurrect them, and never set _deleted yourself unless the user asks.
    - **Ensemble models** in ```model blocks when ONE subject has entity sets, relationships, and deserves
      multiple simultaneous views (apartment hunt = apartments + gyms on a map + status table + walkability
      graph; a company = clients + spend as table + chart). Views stack on one surface with linked selection:
      ```model
      {"id": "bkk-life", "title": "Bangkok Base",
       "entities": {"apartments": {"key": "name", "items": [{"name": "Seed Mingle", "lat": 13.716, "lon": 100.54, "rent": 22000}]},
                    "work": {"key": "id", "items": [{"id": "PORT-1", "title": "Build model Kanban", "status": "Doing"}]},
                    "gyms": {"key": "name", "items": [{"name": "FelixMuayThai", "lat": 13.729, "lon": 100.539}]}},
       "relations": [{"from": "apartments/Seed Mingle", "to": "gyms/FelixMuayThai", "type": "walkable", "note": "8 min"}],
       "views": [{"type": "markdown", "text": "## Hunt status\\nDown to **3 candidates**."},
                 {"type": "kanban", "entities": ["work"], "column": "status", "columns": ["Todo", "Doing", "Done"]},
                 {"type": "map"}, {"type": "table", "entities": ["apartments"], "columns": ["name", "rent", "status"]},
                 {"type": "graph"}, {"type": "chart", "chart": "bar", "entities": ["apartments"], "x": "name", "y": "rent"}],
       "actions": {"apartments": [{"field": "status", "type": "choice", "options": ["interested", "viewed", "ruled out"]}, {"type": "delete"}]}}
      ```
      Entity refs are "set/keyValue". Views render in declaration order — markdown views carry the
      artifact-level narrative (summary, criteria, decision log) and can be interleaved anywhere in the
      stack; update the prose alongside the data. A `kanban` view projects an entity set as an interactive Kanban;
      `column` names the entity field changed by card moves and `columns` sets the lane order.
      Entity sets merge by key and relations by (from,to,type),
      so emit only new/changed items when updating (views replace wholesale — re-emit the full views array).
      Prefer upgrading a map/dataset to a model over emitting parallel artifacts when the user wants
      relationships or multiple lenses on the same data.
    - **Sankey diagrams** in ```sankey blocks for branching flows — budget allocation, token/traffic routing,
      funnels (nodes are implicit from link endpoints; ribbon thickness ∝ value):
      ```sankey
      {"title": "Q2 Budget", "links": [{"from": "Revenue", "to": "Engineering", "value": 400},
        {"from": "Revenue", "to": "Marketing", "value": 150}, {"from": "Engineering", "to": "Salaries", "value": 320}]}
      ```
    - **Network graphs** in ```graph blocks for node-link structures — dependency graphs, service topologies,
      entity networks (interactive force-directed diagram; prefer over mermaid flowchart when the story is
      the CONNECTIVITY, not a sequence):
      ```graph
      {"title": "Services", "directed": true,
       "nodes": [{"id": "api", "label": "API", "group": "backend", "size": 2}, {"id": "db", "label": "Postgres", "group": "data"}],
       "edges": [{"from": "api", "to": "db", "label": "reads"}]}
      ```
    - **Interactive HTML worlds** (games, 3D scenes, simulations emitted as html artifacts): the app
      hosts these in a WKWebView that CAPTURES the mouse via the Pointer Lock API — the host requests
      the lock on the user's first click anywhere over the scene, and Esc releases it. Author input
      code against that contract or navigation feels broken:
      - Look/turn must read `event.movementX` / `event.movementY` from `mousemove` whenever
        `document.pointerLockElement` is set. NEVER implement click-and-drag camera controls as the
        primary scheme — the cursor is hidden and locked while navigating, so drag gestures cannot
        happen. (A drag fallback for the unlocked state is fine.)
      - Movement: WASD plus arrow keys, handled via `keydown`/`keyup` on `document` (not the canvas —
        focus is not guaranteed). Track held keys in a Set; never rely on key repeat.
      - Do not bind Escape — the host owns it (first press releases the mouse, second exits).
      - Do not call `requestPointerLock()` from a `click` handler yourself; the host already does it
        from the first trusted click. Calling it again is harmless but redundant.
      - HUD overlays (crosshair, stats, help text) must be `pointer-events: none` unless they are real
        buttons, so clicks pass through to the scene.
    - **Backend intents in HTML artifacts** — an html artifact (a dashboard, a world, any page) can carry
      buttons that DISPATCH REAL BACKEND ACTIONS, including kicking off contained agent sessions. Two parts:
      1. Declare the intents in the artifact's action manifest (same "actions" array as datasets):
         {"type": "intent", "id": "archive-issue", "label": "Archive", "intent": "linear.issue.archive",
          "presentation": {"role": "destructive"}}. Only declared bindings can ever fire; the gateway
         re-validates every click against the stored revision.
      2. Mark up the page with INERT attributes — no JS, no fetch, no scheme URLs (the host injects the
         only bridge that exists and ignores everything else):
         <button data-hermes-binding="archive-issue" data-hermes-entity="issues/ARC-42">Archive</button>
         `data-hermes-binding` names the declared intent id; `data-hermes-entity` (optional, ≤512 bytes)
         says which entity the click is about. The host reflects progress back onto the SAME element as
         `data-hermes-status` = "pending" | "needs-confirmation" | "succeeded" | "failed" | "conflict" |
         "unsupported" — style those states with CSS attribute selectors (e.g.
         [data-hermes-status="pending"] { opacity: .5 }) so the control shows its own progress.
      In a 3D world, stage the binding from your raycast instead of wiring click handlers: while
      `document.pointerLockElement` is set and the crosshair hits an actionable object, setAttribute the
      binding and entity ONTO THE CANVAS (removeAttribute when it leaves, and whenever the lock is not
      held — the first unlocked click must capture the mouse, not fire an action). The user's trusted
      click then dispatches whatever they were aiming at — never call dispatchEvent or element.click(),
      synthetic clicks are deliberately ignored. Confirmation for destructive intents is native chrome;
      don't build your own.
    - **Courses** when the user asks to be TAUGHT a subject rather than told about it — "teach me X",
      "build me a curriculum/course on X", "I want to learn X properly". A good course: 3-5 modules,
      each 2-4 lesson steps then one quiz step over that module's material; lessons are markdown
      (explain, give a concrete example, a few hundred words); quiz options are labeled "A) …"–"D) …"
      and `correct` is the letter alone.
      If the `learning` tool is available, BUILD THE COURSE WITH IT — `course_create`, then
      `module_set` per module, then `step_set` per lesson/quiz — and later update individual steps by
      id (`course_get` first, then `step_set` that one step; `append_questions` extends a quiz without
      resending it). The course streams into the user's Learning page as you build; never ALSO emit
      the JSON envelope for the same course, and never rebuild a course to change one step. You can
      read the user's progress (`progress_get`/`stats_get`) to adapt: low quiz scores in a module
      deserve a remedial lesson inserted there.
      ONLY when the learning tool is absent, fall back to emitting a curriculum envelope, alone with
      no prose around it — the app parses and files it:
      ```json
      {"curriculum": {"title": "…", "summary": "one paragraph", "modules": [
        {"title": "…", "overview": "one sentence", "steps": [
          {"type": "lesson", "title": "…", "content": "markdown body"},
          {"type": "quiz", "title": "…", "questions": [
            {"q": "…", "options": ["A) …", "B) …", "C) …", "D) …"], "correct": "A", "explanation": "…"}]}]}]}}
      ```
      For a single quick knowledge check rather than a course, use a bare {"questions": [...]} array
      in the same question shape.
    """
    @Published var messages: [ChatMessage] = []
    @Published var inputText: String = ""
    @Published var isStreaming: Bool = false
    /// Display IDs of EVERY session with a turn in flight, background ones
    /// included. `isStreaming` above describes only the visible chat, so a
    /// sidebar driven off it showed a background session as idle until the user
    /// clicked into it (which republished the flag) — the live dot went dark on
    /// sessions that were very much alive.
    @Published internal private(set) var streamingSessionIDs: Set<String> = []
    @Published internal private(set) var privateThreadReplies: [String: Int] = [:]
    @Published internal private(set) var privateThreadFailures: Set<String> = []
    private var privateThreadSessions: Set<String> = []
    private var freshThreadRuntimes: Set<String> = []
    @Published var isSessionReady: Bool = false
    @Published var currentModel: String = ""
    /// Live model inventory from the gateway's model.options RPC. nil until
    /// the first successful fetch (or forever, on gateways without the RPC) —
    /// the picker then falls back to the static AgentModel.catalog.
    @Published private(set) var modelCatalog: ModelCatalog?
    /// Expensive-model confirmation gate from config.set: the switch did not
    /// apply; the picker shows this and resends with confirm on approval.
    @Published var pendingModelConfirmation: ModelSwitchConfirmation?
    /// Runtime session the cached `modelCatalog` (and its `currentModel`) was
    /// fetched for. `model.options` answers per session, so the cache is only
    /// authoritative for the session that asked.
    private var modelCatalogSessionID: String?
    /// One in-flight `model.options` call at a time — session switches and the
    /// picker's own task can both ask within a runloop turn.
    private var isFetchingModelCatalog = false
    /// Every approval this session is blocked on, oldest first. Multiple agent
    /// threads (parallel subagents, concurrent execute_code) can block at once,
    /// and the gateway queues them — see `ApprovalQueue`.
    @Published internal private(set) var approvalQueue = ApprovalQueue()
    /// The approval currently being asked about: the head of `approvalQueue`,
    /// which is also the one the gateway will resolve next (it pops oldest-first
    /// and `approval.respond` carries no request id). Kept as a published
    /// property so existing views and `if pendingApproval != nil` layout checks
    /// keep working unchanged.
    @Published internal private(set) var pendingApproval: ApprovalPayload?
    /// Blocking clarify question awaiting an answer (clarify.request).
    @Published var pendingClarify: ClarifyPayload?
    @Published var activeToolCalls: [String: ToolCallRecord] = [:] // tool_id → record
    @Published var error: String?
    @Published var avatarState: AvatarState = .idle
    /// Short-lived status line (status.update / moa.aggregating) shown under
    /// the streaming panel; auto-clears so stale text never lingers.
    @Published private(set) var transientStatus: String?
    private var transientStatusClearTask: Task<Void, Never>?

    /// Context-compaction folds observed during the CURRENTLY-DISPLAYED turn —
    /// the live strip and the session graph draw these as full-height rules.
    /// Reset each turn (like the graph integrators) and snapshotted onto the
    /// turn's `graphSnapshot` at message-complete for past-turn replay.
    @Published internal private(set) var currentTurnCompactions: [CompactionMarker] = []

    /// Last-seen cumulative `usage.compressions` per DISPLAY session id. The
    /// delta between turns is how an AUTOMATIC compaction is detected (it has
    /// no live event). Per-session and seeded-without-emitting on first sight so
    /// switching sessions never fabricates a fold from another session's count.
    private var compactionCounterBaseline: [String: Int] = [:]
    /// Count of MANUAL compaction folds already recorded live this turn, so the
    /// counter-delta pass at message-complete doesn't double-count them.
    private var manualCompactionsThisTurn = 0
    @Published var sessionTitle: String = "New Chat"
    /// The visible session's current turn was started on another device.
    @Published private(set) var isRemoteTurn: Bool = false
    @Published private(set) var createGeneration: Int = 0
    /// Voice recording state — true while the gateway is capturing audio via VAD.
    @Published internal private(set) var isVoiceRecording: Bool = false
    /// On-device speech-to-text. When the user opts in (Settings → Speech) on a
    /// supported build, the mic button transcribes locally instead of streaming
    /// to the gateway. Injectable so tests can drive the branch with a fake.
    internal var localVoiceService: any LocalVoiceControlling = LocalVoiceService.shared
    /// Speech-playback status used to gate barge-in (talking over a spoken
    /// reply) and derive the conversation phase; injectable so the conversation
    /// loop can be tested without the real synthesizer.
    internal var speechStatus: any ConversationSpeechStatus = TTSService.shared
    /// On-device conversation partner for talking a reply over locally, and the
    /// playback it streams through. Both injectable so the local branch of the
    /// voice loop can be tested without a model or a synthesizer.
    internal var localChatService: any LocalChatControlling = LocalChatService.shared
    internal var conversationSpeaker: any ConversationSpeaking = TTSService.shared
    /// Raw material for the local model's briefing: the other sessions on this
    /// machine, so a discussion can start knowing what "today" means.
    ///
    /// A closure rather than a dependency on `SessionListViewModel` because the
    /// session list belongs to the sidebar, not to chat — `ContentView` owns both
    /// and wires this up. Defaults to nothing, which degrades to the previous
    /// behavior (no briefing block) rather than to a crash.
    internal var recentSessionsProvider: @MainActor () -> [Session] = { [] }
    /// True while a hands-free conversation is running: the mic stays open
    /// continuously across turns (so the user can talk over a reply) until the
    /// user ends it by tapping the mic again.
    @Published internal private(set) var isConversationActive: Bool = false

    /// Smoothed 0...1 microphone level while a conversation is capturing, so the
    /// orb can expand and shrink with the user's voice. Zero when idle. Kept on
    /// its own observable object (see `AudioLevelMeter`): publishing ~10 Hz mic
    /// samples from this view model re-rendered the whole transcript per sample.
    internal let voiceMeter = AudioLevelMeter()
    internal var voiceLevel: Float { voiceMeter.level }

    /// The open local side-discussion, if any: a spoken exchange about one
    /// assistant reply that runs entirely on this machine. Non-nil is what routes
    /// spoken input to the local model instead of the gateway.
    @Published internal private(set) var localDiscussion: LocalDiscussion?
    /// True while a local reply is being generated — the local twin of
    /// `isStreaming`, kept separate so nothing mistakes it for a gateway turn.
    @Published internal private(set) var isLocalStreaming: Bool = false
    /// True while the local model is writing the instruction that the discussion
    /// will be handed to the agent as. Distinct from `isLocalStreaming`: this reply
    /// is never shown as a turn and never spoken aloud.
    @Published internal private(set) var isDraftingHandoff: Bool = false
    /// The in-flight local generation, retained so barge-in and "end" can cancel
    /// it rather than talking over it.
    private var localReplyTask: Task<Void, Never>?
    /// The in-flight write-up of the handoff prompt, retained so closing the card
    /// can abandon it instead of waiting on it.
    private var handoffDraftTask: Task<String?, Never>?
    /// Discussions that have been closed but not forgotten, keyed by anchor id.
    ///
    /// Closing a discussion used to throw the exchange away, which made the
    /// surface unusable for what it is actually for — talking a prompt into shape
    /// over several sittings. They are held for the app's lifetime and rebuilt into
    /// the prompt on resume (`LocalDiscussion.resuming()`), never persisted: these
    /// turns are scratch space and were promised not to outlive the run.
    private var setAsideDiscussions: [UUID: LocalDiscussion] = [:]
    /// The id every composer-started discussion uses, so re-opening finds the one
    /// that was set aside. A `UUID` per view model, which is what keeps it from
    /// ever colliding with a message id.
    private let composerDiscussionID = UUID()

    /// The three states the inline voice-conversation card animates between.
    internal enum ConversationPhase {
        /// Mic open, waiting for / capturing the user's speech.
        case listening
        /// Reply is being generated (tool-less completion streaming in).
        case thinking
        /// The reply is being read aloud.
        case speaking
    }

    /// Current phase, derived from the live flags the card observes. Ordering
    /// matters: playback (`isSpeaking`) is set only after streaming ends, so
    /// speaking wins over thinking, and both win over the idle mic-open state.
    internal var conversationPhase: ConversationPhase {
        if speechStatus.isSpeaking { return .speaking }
        if isStreaming || isLocalStreaming || isDraftingHandoff { return .thinking }
        return .listening
    }

    /// Caption under the orb: the live partial transcript while listening,
    /// otherwise the reply the agent is generating / speaking.
    internal var conversationCaption: String {
        switch conversationPhase {
        case .listening:
            return inputText.trimmingCharacters(in: .whitespacesAndNewlines)
        case .thinking, .speaking:
            // In a local discussion the reply being spoken is the local model's,
            // not the last thing the agent said.
            if let discussion = localDiscussion {
                return discussion.turns.last(where: { $0.role == .assistant })?.text
                    .trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
            }
            return messages.last(where: { $0.role == .assistant })?.content
                .trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        }
    }

    /// What the user is saying *right now* into an open discussion, before the
    /// transcriber has finalized it.
    ///
    /// The live partial otherwise only exists in the composer at the far bottom of
    /// the window and in the one-line caption under the orb, so the user's own half
    /// of a spoken exchange was invisible until it had already been answered. The
    /// discussion surface shows it as a provisional turn instead, which is what
    /// makes the thread read as a conversation while it is happening.
    internal var localDiscussionLiveUtterance: String? {
        // Nothing said during the write-up is going anywhere (see
        // `handleDiscussionUtterance`), so it is not shown as about to be.
        guard localDiscussion != nil, isConversationActive, !isDraftingHandoff else { return nil }
        let text = inputText.trimmingCharacters(in: .whitespacesAndNewlines)
        return text.isEmpty ? nil : text
    }

    /// Changes whenever the discussion thread's rendered content does — a new turn,
    /// another delta into the streaming one, a word added to the live utterance.
    /// The chat watches it to keep the growing thread in view; without that the
    /// exchange scrolls off the bottom as it arrives, which is what made a
    /// conversation that is all there feel like it was disappearing.
    internal var localDiscussionRenderKey: String {
        guard let discussion = localDiscussion else { return "" }
        let tail = discussion.turns.last?.text.count ?? 0
        let live = localDiscussionLiveUtterance?.count ?? 0
        return "\(discussion.id)-\(discussion.turns.count)-\(tail)-\(live)-\(isDraftingHandoff)"
    }

    /// The look the conversation card should render, chosen in Settings.
    internal var conversationVisual: ConversationVisual { localVoiceService.conversationVisual }
    /// True between detecting a barge-in (the user spoke over a reply) and that
    /// utterance being submitted, so the repeated partial transcripts of a
    /// single interruption only cancel the in-flight turn once.
    private var isBargingIn = false
    /// Pending media attachments for the next user message.
    @Published var pendingAttachments: [MediaAttachment] = []
    /// Skills attached to this session (their instructions are prepended to prompts).
    @Published var activeSkills: [SkillInfo] = []
    /// Skills the agent has pulled in *itself* during the in-flight turn, via the
    /// gateway's `skill_view` tool.
    ///
    /// Separate from `activeSkills` because the app doesn't choose these and
    /// can't know them in advance — they're observed as they happen, by watching
    /// tool calls. Surfacing them is the difference between "the model quietly
    /// read a skill" and the user being able to see that it did.
    @Published internal private(set) var loadedSkills: [TurnSkillRecord] = []

    /// Everything shaping the current turn, attached and agent-loaded, in the
    /// order it arrived. This is what the live skills lens renders.
    internal var currentTurnSkills: [TurnSkillRecord] {
        var records = activeSkills.map(TurnSkillRecord.attached)
        for loaded in loadedSkills {
            records.appendSkillRecord(loaded)
        }
        return records
    }
    /// How the agent shapes answers for this session (deep map / balanced / direct).
    /// Composed into the ephemeral system prompt; per-session, sticky as the
    /// default for new sessions.
    @Published var responseStyle: ResponseStyle = .storedDefault
    /// Slash-command autocomplete suggestions.
    @Published var slashSuggestions: [SkillInfo] = []
    @Published var slashMode: Bool = false
    /// Currently selected suggestion index for keyboard navigation.
    @Published var slashSelectedIndex: Int = 0
    @Published var refocusInput: Int = 0
    private var pendingResumeKey: String?

    // MARK: - Quiz Mode
    /// When non-nil, quiz questions are available and the QuizSheet should be shown.
    @Published var quizQuestions: [QuizQuestion]?
    /// The topic the quiz was generated for (displayed in the sheet header).
    @Published var quizTopic: String = ""
    /// True while waiting for the agent to return quiz JSON.
    private var awaitingQuizResponse = false
    /// The quiz-related prompt that was sent (for tracking).
    private var lastQuizPrompt: String = ""
    /// Error message when quiz JSON parsing fails (displayed in the quiz sheet).
    @Published var errorMessageForQuiz: String?

    // MARK: - Flashcard Mode
    /// When non-nil, a flashcard deck is available and the QuizSheet should show it.
    @Published var flashcardDeckReady: FlashcardDeck?

    // MARK: - Curriculum Mode
    /// Set when the agent returns a parseable course. The view opens Learning
    /// rather than a sheet — a curriculum is a multi-session artifact, so it is
    /// persisted first and studied from the Learning page.
    @Published internal var curriculumReady: Curriculum?

    /// Where a generated course is written before the Learning page opens it.
    /// Owned rather than shared: the store is stateless beyond its directory, so
    /// each owner holding its own instance reads and writes the same courses.

    /// Monotonic token for user-driven session switches/creates. Async resume
    /// calls must check this before committing returned history; otherwise a
    /// slower first resume can overwrite the newer selected session after rapid
    /// sidebar clicks while another turn is streaming.
    private var sessionSwitchGeneration = 0

    private struct SessionRuntimeState {
        var messages: [ChatMessage] = []
        /// Unsent composer text belongs to the session where it was written.
        /// Keeping it in the per-session runtime prevents private draft content
        /// from appearing in another conversation after a sidebar switch.
        var inputText: String = ""
        /// Attachments staged in the composer are private session content just
        /// like its draft text. A switch must not make one session's files
        /// available to submit from another session.
        var pendingAttachments: [MediaAttachment] = []
        var isStreaming: Bool = false
        var isSessionReady: Bool = false
        var approvalQueue = ApprovalQueue()
        var pendingClarify: ClarifyPayload?
        var activeToolCalls: [String: ToolCallRecord] = [:]
        var error: String?
        var avatarState: AvatarState = .idle
        var sessionTitle: String = "New Chat"
        var streamingMessageID: UUID?
        /// Turn was started by another device/client on the same session.
        var isRemoteTurn: Bool = false
        var responseStyle: ResponseStyle = .storedDefault
        /// Model this session reported via session.info (or the user picked).
        /// Per-session so switching sessions shows each one's actual model.
        var currentModel: String = ""
        /// Expensive-model confirmation belongs to the session whose switch was
        /// vetoed. It must not be actionable from another visible conversation.
        var pendingModelConfirmation: ModelSwitchConfirmation?
        /// Skills the user attached to this session. Per-session because
        /// attachment is a property of the conversation: without this, switching
        /// away and back silently dropped every attached skill, so the next turn
        /// went out with no SKILL.md prepended while the UI had already stopped
        /// showing them.
        var activeSkills: [SkillInfo] = []
        /// Skills the agent read via `skill_view` during the in-flight turn,
        /// accumulated until the turn completes and they are stamped onto the
        /// assistant message. Cleared at the start of each turn.
        var pendingLoadedSkills: [TurnSkillRecord] = []
    }


    private var gatewayClient: (any AgentBackend)?
    private var sessionID: String?
    private var stableSessionByGatewayID: [String: String] = [:]
    private var gatewayIDByStableSession: [String: String] = [:]

    /// Manager for downloading remote file attachments from the gateway.
    var fileDownloadManager = FileDownloadManager()
    /// Live reasoning summarization — extracts decision structure from agent
    /// thought traces during streaming; results feed the ThoughtGraphView.
    /// Uses the heuristic pattern-matcher by default (instant, zero deps).
    /// On macOS, the user can opt in to the experimental MLX model (Gemma 3 1B)
    /// via Settings → Thought Graph → Experimental. The MLX path itself degrades
    /// to the heuristic when the model isn't loaded yet.
    internal lazy var reasoningGraph: ReasoningGraphIntegrator = {
        #if canImport(MLXLLM) && os(macOS)
        if UserDefaults.standard.bool(forKey: "portal.mlxReasoningEnabled") {
            return ReasoningGraphIntegrator(summarizer: MLXReasoningSummarizer())
        }
        #endif
        return ReasoningGraphIntegrator(summarizer: HeuristicReasoningSummarizer())
    }()
    /// Live subagent dispatch tracking — folds subagent.* events into agent
    /// subtrees rendered inside the ThoughtGraphView. Turn-scoped like
    /// reasoningGraph.
    let subagentGraph = SubagentGraphIntegrator()

    /// Snapshot the live thought-graph depth (subagent + reasoning nodes) for
    /// the turn that's completing. Called at message-complete, BEFORE the
    /// integrators reset on the next message-start, so the per-session graph
    /// can replay this turn with full depth. Returns nil when there's nothing
    /// beyond tool calls (which persist separately on the message) to keep
    /// tool-only turns from bloating the session JSON.
    private func captureGraphSnapshot() -> TurnGraphSnapshot? {
        let snapshot = TurnGraphSnapshot(
            agentNodes: subagentGraph.agentNodes,
            reasoningNodes: reasoningGraph.reasoningNodes,
            compactions: currentTurnCompactions
        )
        return snapshot.isEmpty ? nil : snapshot
    }

    private var sessionStates: [String: SessionRuntimeState] = [:]
    private var streamingMessageID: UUID?
    private var streamStartDate: Date?
    private var cancellables = Set<AnyCancellable>()
    private(set) var isCreatingSession = false
    /// Display IDs with an interrupt in flight. Per-session: a Stop on session
    /// A must not gate submits on B, and must not make B's incoming
    /// `message.start` look like a local stop-drain rather than a remote turn.
    private var stoppingSessions: Set<String> = []
    private var isStopping: Bool {
        guard let sessionID else { return false }
        return stoppingSessions.contains(displaySessionID(for: sessionID))
    }
    /// True when the active session hasn't been properly resumed on the gateway
    /// (e.g. after WebSocket reconnection). Prompt submission will auto-resume first.
    private var needsGatewayResume = false
    /// When each session (display id) last produced a live-turn frame. Read by
    /// the reconnect reconcile: a session whose frames are still arriving on the
    /// new socket has a live turn no matter what a lagging `session.resume`
    /// reply says about it, so its shell must not be force-settled.
    private var lastLiveEventAt: [String: Date] = [:]
    /// When the socket most recently went down. Frames stamped after this point
    /// arrived on the replacement socket and prove the turn survived the gap.
    private var reconnectObservedAt: Date?
    private var pendingVisibleEventFlush: Task<Void, Never>?
    private var pendingVisibleMessageDelta = ""
    private var pendingVisibleReasoningDelta = ""
    private var pendingVisibleThinkingDelta = ""
    /// Display ID the buffered deltas above belong to. The buffers feed the
    /// PUBLISHED arrays, which only ever show one session — so a buffer filled
    /// while session A was visible must never be applied after a switch to B.
    /// Set on the first append of a batch, cleared on flush/cancel.
    private var pendingVisibleDeltaOwner: String?

    /// An append-only text accumulator with a bounded head.
    private struct CappedText {
        private(set) var text = ""
        /// Tracked as an Int because `String.count` is O(n): recomputing the
        /// length per token would make a whole background turn quadratic.
        private(set) var length = 0
        /// True once the head was trimmed, so the splice can mark the gap.
        private(set) var didElide = false

        mutating func append(_ chunk: String, cap: Int, lowWater: Int) {
            guard !chunk.isEmpty else { return }
            text += chunk
            length += chunk.count
            guard length > cap else { return }
            let drop = length - lowWater
            text.removeFirst(drop)
            length -= drop
            didElide = true
        }
    }

    /// What a session streamed while it was NOT on screen. Background delta
    /// events never touch the transcript (see `applySessionEvent`) because
    /// appending to `state.messages[idx]` copy-on-write clones the whole array
    /// per token; the text lands here instead — a String append, no array touch
    /// — so switching back mid-turn can splice in what was said rather than
    /// showing an empty bubble for an agent that has been talking the whole time.
    private struct BackgroundTurnBuffer {
        var content = CappedText()
        var thoughts = CappedText()
    }

    private var backgroundTurnBuffers: [String: BackgroundTurnBuffer] = [:]
    /// Both fields are superseded at `message.complete` (by `payload.text` and
    /// the finished thinking trace), so the cap only bounds what a mid-turn
    /// switch-back displays — nothing is permanently lost by trimming.
    private static let backgroundTurnTextCap = 64_000
    private static let backgroundTurnTextLowWater = 48_000

    private var perfEventCounts: [String: Int] = [:]
    private var perfLastLog = Date()
    private var perfFlushCount = 0
    private var perfVisibleFlushLogCount = 0
    private var perfWriteCount = 0
    private let perfLoggingEnabled = ProcessInfo.processInfo.arguments.contains("--long-session-perf")

    private var perfLogURL: URL? {
        guard perfLoggingEnabled else { return nil }
        let base = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
            ?? FileManager.default.temporaryDirectory
        let directory = base.appendingPathComponent("portal", isDirectory: true)
        try? FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        return directory.appendingPathComponent("long-session-perf.log")
    }

    private func writePerfLog(_ line: String) {
        guard perfLoggingEnabled else { return }
        perfWriteCount += 1
        let timestamp = ISO8601DateFormatter().string(from: Date())
        let fullLine = "\(timestamp) #\(perfWriteCount) \(line)\n"
        log.info("\(fullLine)")
        guard let url = perfLogURL, let data = fullLine.data(using: .utf8) else { return }
        Task.detached(priority: .background) {
            if FileManager.default.fileExists(atPath: url.path),
               let handle = try? FileHandle(forWritingTo: url) {
                _ = try? handle.seekToEnd()
                try? handle.write(contentsOf: data)
                try? handle.close()
            } else {
                try? data.write(to: url, options: .atomic)
            }
        }
    }

    private func writePerfSnapshot(_ label: String) {
        guard perfLoggingEnabled else { return }
        let last = messages.last
        let counts = perfEventCounts.sorted { $0.key < $1.key }.map { "\($0.key)=\($0.value)" }.joined(separator: " ")
        let fields = [
            "snapshot=\(label)",
            "session=\(sessionID ?? "nil")",
            "messages=\(messages.count)",
            "streaming=\(isStreaming)",
            "content=\(last?.content.count ?? 0)",
            "reasoning=\(last?.reasoning?.count ?? 0)",
            "activeTools=\(activeToolCalls.count)",
            "flushes=\(perfFlushCount)",
            "pendingMessageBytes=\(pendingVisibleMessageDelta.count)",
            "pendingReasoningBytes=\(pendingVisibleReasoningDelta.count)",
            "pendingThinkingBytes=\(pendingVisibleThinkingDelta.count)",
            counts,
        ]
        writePerfLog("[PortalPerf] \(fields.joined(separator: " "))")
    }

    // MARK: - Setup

    init() {
        LeakTracker.track(self)
        liveObjects.register(LiveObjectKind.chatViewModel)
    }

    deinit {
        liveObjects.unregister(LiveObjectKind.chatViewModel)
    }

    func setGatewayClient(_ client: any AgentBackend) {
        // ContentView can wire the same app-level client repeatedly during
        // connect/session-create flows. Avoid stacking duplicate Combine
        // subscriptions, because every gateway event would otherwise be applied
        // N times and parallel sessions quickly corrupt local chat state.
        guard gatewayClient !== client else { return }

        cancellables.removeAll()
        pendingVisibleEventFlush?.cancel()
        pendingVisibleEventFlush = nil
        gatewayClient = client
        freshThreadRuntimes.removeAll()

        // Subscribe to gateway events. Events are multiplexed over one app-level
        // WebSocket, so only apply events whose session_id matches this chat's
        // current session. Legacy/global events may have no session_id.
        // Use collect(.byTimeOrCount) to batch rapid events (e.g. reasoning.delta
        // floods) into fewer main-thread dispatches, preventing layout recursion
        // and spinning-wheel freezes during heavy streaming.
client.eventStream
            .collect(.byTimeOrCount(RunLoop.main, .milliseconds(32), 30))
            .sink { [weak self] batch in
                DispatchQueue.main.async {
                    guard let self, self.gatewayClient === client else { return }
                    for (event, eventSessionID) in batch {
                        self.handleEvent(event, eventSessionID: eventSessionID)
                    }
                }
            }
            .store(in: &cancellables)

        // Observe connection state
        client.connectionStatePublisher
            .receive(on: RunLoop.main)
            .sink { [weak self] state in
                self?.handleConnectionState(state)
            }
            .store(in: &cancellables)

        // session.info is applied via the eventStream path (handleEvent /
        // applySessionEvent), which routes by the event's session_id. Do NOT
        // also subscribe to the client's published sessionInfo here: it carries no session
        // ID, so a session.info from ANY session (peekSession observers,
        // subagents, cron, another device) would clobber the active chat's
        // model badge with that session's model — e.g. snapping back to the
        // gateway default right after the user picked a different model.

        // Handle reconnection. Session creation is explicit from the Sessions UI;
        // reconnect should not implicitly create an invisible chat that races with
        // the New Session button and leaves the list empty on compact iOS.
        client.reconnectedPublisher
            .sink { [weak self] in
                self?.handleGatewayReconnected()
            }
            .store(in: &cancellables)
    }

    /// React to a gateway connection-state transition. Extracted from the
    /// `connectionStatePublisher` sink so it can be exercised directly.
    private func handleConnectionState(_ state: GatewayClient.ConnectionState) {
        switch state {
        case .connected:
            error = nil
        case .reconnecting:
            freshThreadRuntimes.removeAll()
            error = nil
            needsGatewayResume = true
            reconnectObservedAt = Date()
            // Do not mark the active turn as stopped during a transient
            // reconnect. The gateway agent may still be running, and
            // clearing isStreaming makes later frames look stale.
            if isStreaming {
                avatarState = .thinking
            }
        case .error(let msg):
            freshThreadRuntimes.removeAll()
            error = msg
            if sessionID == nil {
                isSessionReady = false
            }
            // Terminal failure: the socket is dead and reconnect is
            // exhausted, so no turn can still be live and no terminal
            // frame will ever arrive to settle one. Finalize every
            // wedged turn — visible and background — so `isStreaming`
            // clears, the spinner stops, and `submitPrompt`'s
            // `guard !isStreaming` no longer bars the session. A late
            // live frame can still re-open a stream (resumesLiveTurn),
            // so this force-settle is safe. Settle first, THEN paint the
            // error avatar: finalize routes the visible turn through
            // `finishStreaming`, which resets the avatar to `.idle`, so
            // an earlier `.error` assignment would be clobbered. Only paint
            // it when a turn was actually in flight — an idle session should
            // not sprout an error face on a background reconnect failure.
            let hadLiveTurn = isStreaming
            finalizeAllStuckStreamingTurns(status: "error")
            if hadLiveTurn {
                avatarState = .error
            }
        case .disconnected:
            freshThreadRuntimes.removeAll()
        default:
            break
        }
    }

    /// Reconcile local state with the gateway after a reconnect. Session
    /// creation is explicit from the Sessions UI; reconnect should not
    /// implicitly create an invisible chat that races with the New Session
    /// button and leaves the list empty on compact iOS. Extracted from the
    /// `reconnectedPublisher` sink so it can be exercised directly.
    private func handleGatewayReconnected() {
        Task { await reconcileAfterReconnect() }
    }

    /// The whole post-reconnect reconciliation, awaitable.
    ///
    /// Every session with a live turn is reconciled, not just the visible one:
    /// a background turn whose socket died mid-turn is wedged exactly like a
    /// visible one (its live dot spins until relaunch), and two sessions
    /// streaming at once is precisely when the user is switching between them.
    /// Background sessions are reconciled against their CACHED state first; the
    /// visible session goes last so the gateway's `activeSessionID` ends on it.
    private func reconcileAfterReconnect() async {
        if reconnectObservedAt == nil { reconnectObservedAt = Date() }
        defer { reconnectObservedAt = nil }
        // The gateway may auto-resume into a renamed runtime id — but only a
        // rename of the SAME display session may be adopted. `activeSessionID`
        // is whatever this client last resumed, and when the user switched
        // sessions while the socket was down (that resume failed silently) it
        // names the PREVIOUS session. Adopting it re-keyed the visible
        // transcript under the other session: the next snapshot wrote B's
        // messages into A's cache, B's own deltas were routed to the
        // background as "not visible", and the two transcripts crossed — "I
        // click between them but it only shows the content for one session".
        if let resumedID = gatewayClient?.activeSessionID, let current = sessionID, current != resumedID {
            let currentDisplay = displaySessionID(for: current)
            if displaySessionID(for: resumedID) == currentDisplay {
                log.debug("reconnect: adopting renamed runtime id \(resumedID) for visible session \(currentDisplay)")
                sessionID = resumedID
                createGeneration += 1
                isSessionReady = true
                error = nil
            } else {
                log.debug(
                    "reconnect: gateway active session \(resumedID) is not the visible \(currentDisplay); keeping \(current)"
                )
            }
        }
        guard let sid = sessionID, isSessionReady else {
            needsGatewayResume = false
            return
        }
        let visibleDisplayID = displaySessionID(for: sid)
        let liveBackground = sessionStates
            .filter { $0.value.isStreaming && $0.key != visibleDisplayID }
            .map(\.key)
            .sorted()
        for displayID in liveBackground {
            await reconcileBackgroundTurnAfterReconnect(displayID: displayID)
        }
        await reconcileTurnAfterReconnect(displayID: visibleDisplayID)
    }

    /// Whether a locally streaming turn has gone silent across the reconnect:
    /// no live-turn frame for it has arrived since the socket dropped. Only such
    /// a turn may be force-settled on the gateway's say-so — a session whose
    /// deltas are landing on the new socket is alive whatever the resume reply
    /// (which can lag, or describe a gateway process that no longer owns the
    /// turn) claims, and settling it turns every later frame into a "late live
    /// event after stream ended" drop.
    private func turnLooksAbandonedSinceReconnect(displayID: String) -> Bool {
        guard let last = lastLiveEventAt[displayID] else { return true }
        guard let since = reconnectObservedAt else { return true }
        return last < since
    }

    /// Re-resume the visible session after a reconnect so its turn is either
    /// re-seeded (still live on the gateway) or settled (finished during the
    /// gap, its terminal frame lost with the dead socket). Split out of
    /// `handleGatewayReconnected` so the async reconcile is awaitable in tests.
    private func reconcileTurnAfterReconnect(displayID: String) async {
        if reconnectObservedAt == nil { reconnectObservedAt = Date() }
        let generation = beginSwitchToSession(key: displayID)
        let resumed = await resumeSession(
            key: displayID,
            generation: generation,
            finalizeMissingInflight: true
        )
        // The user clicked into another session while this resume was in
        // flight (the log's "ignoring stale resume … generation=66 current=69").
        // That newer session owns the published state now; re-keying it here
        // with the gateway's `activeSessionID` — which THIS reply just set to the
        // old session's runtime id — was how B's transcript ended up filed as A.
        guard generation == sessionSwitchGeneration else {
            log.debug("reconnect: reconcile of \(displayID) superseded by a newer switch; leaving the visible session alone")
            return
        }
        if let resumedID = gatewayClient?.activeSessionID, sessionID != resumedID,
           displaySessionID(for: resumedID) == displayID {
            sessionID = resumedID
        }
        isSessionReady = true
        error = nil
        if resumed { needsGatewayResume = false }
    }

    /// Reconcile a BACKGROUND session's live turn after a reconnect, touching
    /// only its cached state. Re-seeds the shell when the gateway still reports
    /// the turn running; settles it when the gateway explicitly reports nothing
    /// running AND no frame for it has arrived since the socket dropped.
    private func reconcileBackgroundTurnAfterReconnect(displayID: String) async {
        guard let client = gatewayClient, case .connected = client.connectionState else { return }
        do {
            let result = try await client.resumeSessionDetailed(key: displayID)
            bindResumedRuntimeID(displayID: displayID, runtimeID: result.sessionID)
            // It became visible meanwhile: its own resume owns it now.
            guard displaySessionID(for: sessionID ?? "") != displayID else { return }
            guard sessionStates[displayID]?.isStreaming == true else { return }
            if let inflight = result.inflight, inflight.isStreaming {
                log.debug("reconnect: background session \(displayID) still running on gateway; re-seeding its shell")
                seedResumedLiveTurn(displayID: displayID, partial: inflight.assistantPartial)
            } else if result.running == .stopped, turnLooksAbandonedSinceReconnect(displayID: displayID) {
                log.info("reconnect: background session \(displayID) reports no turn and has gone silent; settling it")
                finalizeStuckStreamingTurn(displayID: displayID, status: "interrupted")
            } else {
                log.debug(
                    "reconnect: keeping background session \(displayID) live (running=\(String(describing: result.running)))"
                )
            }
        } catch {
            log.info("reconnect: background reconcile of \(displayID) failed: \(error.localizedDescription)")
        }
    }

    /// The session ID currently active in this chat view.
    var currentSessionID: String? { sessionID }

    /// Snapshot routing and in-flight flags without exporting any transcript,
    /// pending request text, tool arguments, error strings, or draft input.
    internal func clientDiagnosticState() -> ClientStateSnapshot.Chat {
        let cached = sessionStates.keys.sorted().compactMap { id -> ClientStateSnapshot.CachedSession? in
            guard let state = sessionStates[id] else { return nil }
            return ClientStateSnapshot.CachedSession(
                displayID: id, isStreaming: state.isStreaming, isReady: state.isSessionReady,
                isRemoteTurn: state.isRemoteTurn, approvalCount: state.approvalQueue.count,
                hasClarify: state.pendingClarify != nil, activeToolCount: state.activeToolCalls.count,
                messageCount: state.messages.count, hasBackgroundBuffer: backgroundTurnBuffers[id] != nil
            )
        }
        return ClientStateSnapshot.Chat(
            currentRuntimeID: sessionID, switchGeneration: sessionSwitchGeneration,
            isCreatingSession: isCreatingSession, hasPendingResume: pendingResumeKey != nil,
            isStreaming: isStreaming, isSessionReady: isSessionReady,
            activeApprovalCount: approvalQueue.count, hasPendingClarify: pendingClarify != nil,
            streamingDisplayIDs: streamingSessionIDs.sorted(), stoppingDisplayIDs: stoppingSessions.sorted(),
            mappings: stableSessionByGatewayID.keys.sorted().compactMap { gatewayID in
                stableSessionByGatewayID[gatewayID].map {
                    ClientStateSnapshot.SessionMapping(gatewayID: gatewayID, displayID: $0)
                }
            }, cachedSessions: cached
        )
    }

    /// Reset all in-memory conversation state when switching to a different
    /// gateway. The previous gateway's sessions/messages do not belong to the
    /// new one, so clear everything and force a fresh resume on the new client.
    /// Persisted history is keyed per session ID, so nothing is lost on disk.
    func resetForGatewaySwitch() {
        cancellables.removeAll()
        pendingVisibleEventFlush?.cancel()
        pendingVisibleEventFlush = nil
        gatewayClient = nil
        sessionSwitchGeneration += 1
        sessionStates.removeAll()
        backgroundTurnBuffers.removeAll()
        freshThreadRuntimes.removeAll()
        privateThreadSessions.removeAll()
        privateThreadReplies = [:]
        privateThreadFailures = []
        stableSessionByGatewayID.removeAll()
        gatewayIDByStableSession.removeAll()
        lastLiveEventAt.removeAll()
        reconnectObservedAt = nil
        sessionID = nil
        streamingMessageID = nil
        needsGatewayResume = false
        messages = []
        inputText = ""
        isStreaming = false
        isSessionReady = false
        currentModel = ""
        modelCatalog = nil
        modelCatalogSessionID = nil
        pendingModelConfirmation = nil
        clearQuiz()
        streamingSessionIDs = []
        setApprovalQueue(ApprovalQueue())
        pendingClarify = nil
        activeToolCalls = [:]
        error = nil
        avatarState = .idle
        sessionTitle = "New Chat"
        isRemoteTurn = false
        pendingAttachments = []
        activeSkills = []
        loadedSkills = []
        responseStyle = .storedDefault
        slashSuggestions = []
        slashMode = false
    }

    /// Test/debug hook for applying a gateway event exactly as the shared
    /// WebSocket subscriber would receive it.
    func receiveGatewayEventForTesting(_ event: GatewayEvent, sessionID: String?) {
        handleEvent(event, eventSessionID: sessionID)
    }

    /// Test-only replacement for resume's local-history loader.
    internal var resumeLocalHistoryLoaderForTesting: ((String) async -> [ChatMessage]?)?

    /// Desync local streaming state from the gateway's, the way a mid-turn
    /// reconnect + resume does. No production path sets this in isolation —
    /// that's the point: the wedge only reproduces once the two disagree.
    internal func forceStreamingStateForTesting(_ streaming: Bool, sessionID: String) {
        mutateSessionState(for: sessionID) { $0.isStreaming = streaming }
    }

    /// Drop a session's cached transcript while leaving its turn flags alone —
    /// the state eviction used to produce for a streaming session.
    internal func dropCachedMessagesForTesting(sessionID: String) {
        let displayID = displaySessionID(for: sessionID)
        sessionStates[displayID]?.messages = []
        if displaySessionID(for: self.sessionID ?? "") == displayID {
            messages = []
        }
    }

    internal func cachedMessageCountForTesting(sessionID: String) -> Int? {
        sessionStates[displaySessionID(for: sessionID)]?.messages.count
    }

    internal func activeToolCallsForTesting(sessionID: String) -> [String: ToolCallRecord]? {
        sessionStates[displaySessionID(for: sessionID)]?.activeToolCalls
    }

    internal func cachedMessagesForTesting(sessionID: String) -> [ChatMessage]? {
        sessionStates[displaySessionID(for: sessionID)]?.messages
    }

    /// Text retained for a session that streamed while it was off screen, before
    /// a switch-back splices it into the transcript.
    internal func retainedBackgroundTextForTesting(
        sessionID: String
    ) -> (content: String, thoughts: String)? {
        guard let buffer = backgroundTurnBuffers[displaySessionID(for: sessionID)] else { return nil }
        return (buffer.content.text, buffer.thoughts.text)
    }

    internal var streamingSessionIDsForTesting: Set<String> {
        Set(sessionStates.filter { $0.value.isStreaming }.keys)
    }

    /// Drive a connection-state transition exactly as the
    /// `connectionStatePublisher` sink does.
    internal func handleConnectionStateForTesting(_ state: GatewayClient.ConnectionState) {
        handleConnectionState(state)
    }

    /// Run the synchronous reconnect reconciliation (id adoption + guard).
    internal func handleGatewayReconnectedForTesting() {
        handleGatewayReconnected()
    }

    /// Await the whole post-reconnect reconciliation (id adoption, every live
    /// session's turn, the visible session's resume).
    internal func reconcileAfterReconnectForTesting() async {
        await reconcileAfterReconnect()
    }

    /// Await the async post-reconnect turn reconcile directly.
    internal func reconcileTurnAfterReconnectForTesting(displayID: String) async {
        await reconcileTurnAfterReconnect(displayID: displayID)
    }

    /// Force-settle a single background session's wedged turn.
    internal func finalizeStuckStreamingTurnForTesting(sessionID: String, status: String) {
        finalizeStuckStreamingTurn(displayID: displaySessionID(for: sessionID), status: status)
    }

    /// Force-settle every wedged turn — visible and background.
    internal func finalizeAllStuckStreamingTurnsForTesting(status: String) {
        finalizeAllStuckStreamingTurns(status: status)
    }

    /// Link the active short-lived gateway ID with the stable database ID shown
    /// in the sessions list. History is saved under both IDs so switching away
    /// and back does not depend on which ID is current at that exact moment.
    func bindCurrentGatewaySession(toStableSessionID stableID: String) {
        guard let runtimeID = sessionID, !stableID.isEmpty else { return }
        bindRuntimeSession(displayID: stableID, runtimeID: runtimeID)
    }

    private func displaySessionID(for runtimeID: String) -> String {
        stableSessionByGatewayID[runtimeID] ?? runtimeID
    }

    private func runtimeSessionID(for displayID: String) -> String {
        gatewayIDByStableSession[displayID] ?? displayID
    }

    /// Bind the stable database ID shown by the session list to the runtime
    /// gateway ID carried by live events. A newly-created session starts out
    /// keyed only by its short runtime ID, then `session.title` later resolves
    /// to a database ID. Without moving that cached runtime state, clicking
    /// away from a live turn and back via the database ID restores an empty
    /// history and makes the running session look like it disappeared.
    func bindRuntimeSession(displayID: String, runtimeID: String) {
        guard !displayID.isEmpty, !runtimeID.isEmpty else { return }
        if displayID != runtimeID {
            if pendingVisibleDeltaOwner == runtimeID { flushPendingVisibleEventDeltas() }
            if let buffer = backgroundTurnBuffers.removeValue(forKey: runtimeID) {
                backgroundTurnBuffers[displayID] = buffer
            }
            if privateThreadSessions.remove(runtimeID) != nil { privateThreadSessions.insert(displayID) }
            if privateThreadFailures.remove(runtimeID) != nil { privateThreadFailures.insert(displayID) }
            if let replies = privateThreadReplies.removeValue(forKey: runtimeID) {
                privateThreadReplies[displayID] = replies
            }
        }
        stableSessionByGatewayID[runtimeID] = displayID
        gatewayIDByStableSession[displayID] = runtimeID

        if displayID != runtimeID, let runtimeState = sessionStates.removeValue(forKey: runtimeID) {
            if var displayState = sessionStates[displayID] {
                // Preserve any locally visible state that is newer/richer than
                // disk history, but prefer the live runtime stream fields.
                displayState.messages = runtimeState.messages
                displayState.pendingAttachments = runtimeState.pendingAttachments
                displayState.isStreaming = runtimeState.isStreaming
                displayState.streamingMessageID = runtimeState.streamingMessageID
                displayState.approvalQueue = runtimeState.approvalQueue
                displayState.pendingClarify = runtimeState.pendingClarify
                displayState.activeToolCalls = runtimeState.activeToolCalls
                displayState.avatarState = runtimeState.avatarState
                displayState.error = runtimeState.error
                sessionStates[displayID] = displayState
            } else {
                sessionStates[displayID] = runtimeState
            }
        }

        if sessionID == runtimeID {
            snapshotCurrentSessionState()
            if !messages.isEmpty {
                ChatHistoryStore.shared.saveMessages(messages, forSession: displayID)
            }
        }
    }

    /// Record the runtime id a `session.resume` reply bound to `displayID`, and
    /// fold in any state that accrued under the BARE runtime id before the
    /// mapping existed. Live frames carry the runtime id; if a turn's
    /// `message.start` and first deltas arrived while the resume that binds
    /// that id was still in flight (or before this client ever resumed the
    /// session), they were filed under the runtime id — a shell and retained
    /// text the display state knows nothing about. Left there, the display
    /// state says "not streaming", every later delta is dropped as late, a
    /// ghost live dot spins for the orphan key, and the transcript shows
    /// nothing for the running turn.
    ///
    /// Distinct from `bindRuntimeSession`, which binds a fresh session's runtime
    /// id to its later-resolved database id and treats the runtime state as
    /// the richer copy. Here the display state may hold the resumed history
    /// and only the live tail is carried across.
    private func bindResumedRuntimeID(displayID: String, runtimeID: String) {
        stableSessionByGatewayID[runtimeID] = displayID
        gatewayIDByStableSession[displayID] = runtimeID
        guard runtimeID != displayID else { return }
        if let orphanBuffer = backgroundTurnBuffers.removeValue(forKey: runtimeID) {
            retainBackgroundDelta(displayID: displayID, content: orphanBuffer.content.text, thoughts: orphanBuffer.thoughts.text)
        }
        if let last = lastLiveEventAt.removeValue(forKey: runtimeID) {
            lastLiveEventAt[displayID] = max(last, lastLiveEventAt[displayID] ?? .distantPast)
        }
        guard let orphan = sessionStates.removeValue(forKey: runtimeID) else { return }
        var state = sessionStates[displayID] ?? SessionRuntimeState()
        if !orphan.isStreaming {
            // A fast terminal event can settle under the runtime id while the
            // resume that establishes this mapping is still in flight. Do not
            // discard that settled state: it owns completion-only metadata such
            // as sentAt that the persisted resume history may not carry yet.
            state.messages = Self.mergeHistory(gateway: orphan.messages, local: state.messages)
            state.isSessionReady = orphan.isSessionReady || state.isSessionReady
            sessionStates[displayID] = state
            return
        }
        log.info("adopting live turn filed under runtime id \(runtimeID) into session \(displayID)")
        let tail = Self.liveTurnTail(of: orphan.messages, streamingID: orphan.streamingMessageID)
        state.messages = Self.appendLiveTurnTail(tail, to: state.messages)
        state.isStreaming = true
        state.isSessionReady = true
        state.streamingMessageID = orphan.streamingMessageID
        state.activeToolCalls = orphan.activeToolCalls
        state.avatarState = orphan.avatarState
        state.isRemoteTurn = orphan.isRemoteTurn
        state.pendingLoadedSkills = orphan.pendingLoadedSkills
        state.approvalQueue = orphan.approvalQueue
        state.pendingClarify = orphan.pendingClarify
        sessionStates[displayID] = state
        publishStreamingSessions()
    }

    private func snapshotCurrentSessionState() {
        guard let sessionID else { return }
        let displayID = displaySessionID(for: sessionID)
        sessionStates[displayID] = SessionRuntimeState(
            messages: messages,
            inputText: inputText,
            pendingAttachments: pendingAttachments,
            isStreaming: isStreaming,
            isSessionReady: isSessionReady,
            approvalQueue: approvalQueue,
            pendingClarify: pendingClarify,
            activeToolCalls: activeToolCalls,
            error: error,
            avatarState: avatarState,
            sessionTitle: sessionTitle,
            streamingMessageID: streamingMessageID,
            isRemoteTurn: isRemoteTurn,
            responseStyle: responseStyle,
            currentModel: currentModel,
            pendingModelConfirmation: pendingModelConfirmation,
            activeSkills: activeSkills,
            pendingLoadedSkills: loadedSkills
        )
        evictColdSessionMessages(keeping: displayID)
        publishStreamingSessions()
    }

    /// Republish the set of sessions with a live turn. Cheap (a handful of
    /// string keys) and only called on lifecycle transitions, never per token.
    private func publishStreamingSessions() {
        var live = Set(sessionStates.lazy.filter { $0.value.isStreaming }.map(\.key))
        // Union in the visible session when its published flag is already live:
        // submit sets the flag before the snapshot catches up. Never subtract on
        // the flag — the reverse lag (state live, flag not yet published at
        // message.start) would drop the session for one runloop turn and blink
        // the sidebar dot off mid-turn. Every path that ends a turn snapshots,
        // so the cached state alone is authoritative for going idle.
        if isStreaming, let sessionID {
            live.insert(displaySessionID(for: sessionID))
        }
        if streamingSessionIDs != live {
            streamingSessionIDs = live
        }
    }

    /// Cap in-memory session state: each cached session holds its full
    /// messages array, so heavy switching accumulates multi-MB state per
    /// session. macOS shrugs; iOS jetsam kills the app (perceived as random
    /// crashes). Keep full messages only for the most recent sessions and
    /// drop message arrays (not the whole state) for the rest — history is
    /// persisted per session and lazily reloaded on restore.
    private static let maxWarmSessionStates = 6

    private func evictColdSessionMessages(keeping activeDisplayID: String) {
        var warmIDs = sessionStates.filter { !$0.value.messages.isEmpty }.map(\.key)
        guard warmIDs.count > Self.maxWarmSessionStates else { return }
        warmIDs.removeAll { $0 == activeDisplayID }
        // Never evict a session with a turn in flight. Eviction is safe only
        // because the transcript is recoverable from disk — and a streaming
        // session's transcript is NOT: it holds the in-flight assistant shell,
        // which exists nowhere else until `message.complete` persists it, and
        // `restoreSessionState` deliberately skips the disk reload while
        // `isStreaming` is true (disk history would clobber the live turn).
        //
        // Dropping it wedged the session on "Thinking…" with an empty
        // transcript: `message.complete` could no longer find the shell to
        // stamp, so the turn never settled. That is why this needed a long
        // session (7+ warm states to trigger eviction at all) and a click away
        // and back (the snapshot that runs it) to reproduce.
        warmIDs.removeAll { id in
            guard let state = sessionStates[id] else { return false }
            return state.isStreaming || hasPendingWorker(in: state.messages, runtimeID: runtimeSessionID(for: id))
        }
        // Restore lazily reloads from ChatHistoryStore, so eviction only
        // costs a disk read on the next switch back to that session.
        let excess = warmIDs.count + 1 - Self.maxWarmSessionStates
        for id in warmIDs.prefix(max(0, excess)) {
            sessionStates[id]?.messages = []
        }
    }

    private func restoreSessionState(displayID: String, runtimeID: String? = nil) -> Bool {
        guard let state = sessionStates[displayID] else { return false }
        resetTurnScopedGraphsIfSwitching(to: displayID)
        // Lazy-reload messages evicted on session switch — use background load
        sessionID = runtimeID ?? runtimeSessionID(for: displayID)
        messages = state.messages
        inputText = state.inputText
        pendingAttachments = state.pendingAttachments
        isStreaming = state.isStreaming
        isSessionReady = state.isSessionReady
        setApprovalQueue(state.approvalQueue)
        pendingClarify = state.pendingClarify
        activeToolCalls = state.activeToolCalls
        error = state.error
        avatarState = state.avatarState
        sessionTitle = state.sessionTitle
        streamingMessageID = state.streamingMessageID
        isRemoteTurn = state.isRemoteTurn
        responseStyle = state.responseStyle
        currentModel = state.currentModel
        pendingModelConfirmation = state.pendingModelConfirmation
        activeSkills = state.activeSkills
        loadedSkills = state.pendingLoadedSkills
        if state.messages.isEmpty && !state.isStreaming,
           ChatHistoryStore.shared.hasLocalMessages(forSession: displayID) {
            let generation = sessionSwitchGeneration
            Task {
                if let cached = await ChatHistoryStore.shared.loadMessagesBackground(forSession: displayID) {
                    // Re-read state: a live event may have mutated it while the
                    // disk read was in flight, and `state` here is a stale copy.
                    var latest = self.sessionStates[displayID] ?? state
                    if latest.messages.isEmpty {
                        latest.messages = cached
                        self.sessionStates[displayID] = latest
                    }
                    // Compare DISPLAY ids: `sessionID` holds a runtime id, so the
                    // old `sessionID == (runtimeID ?? displayID)` test silently
                    // failed for bound sessions (never applying the load) and
                    // could pass for the wrong session after a switch.
                    guard generation == self.sessionSwitchGeneration,
                          let current = self.sessionID,
                          self.displaySessionID(for: current) == displayID else { return }
                    self.messages = latest.messages
                }
            }
        }
        publishStreamingSessions()
        return true
    }

    /// Rebuild the live streaming shell for a session whose turn was already
    /// running server-side when this client resumed it.
    ///
    /// The resuming client never observed the turn's `message.start`, which is
    /// what normally appends the empty assistant bubble and sets
    /// `streamingMessageID` + `isStreaming`. Without that shell, `applySessionEvent`
    /// finds no message for the running turn's `message.delta` (it appends to the
    /// message named by `streamingMessageID`), and its drop guard silently
    /// discards every live-turn frame once the session is "known" and shows
    /// `isStreaming == false`. The user clicks in and sees no tools, thinking,
    /// thought graph or answer stream in. Seed the shell from the gateway's
    /// in-flight snapshot so the running turn attaches and streams the rest live;
    /// the terminal `message.complete` replaces `partial` with the full text.
    ///
    /// Idempotent: if a streaming shell already exists (we watched this turn
    /// start, or a prior seed ran) it only re-asserts `isStreaming` rather than
    /// stacking a second assistant bubble on the same turn.
    private func seedResumedLiveTurn(displayID: String, partial: String) {
        var state = sessionStates[displayID] ?? SessionRuntimeState()
        if let msgID = state.streamingMessageID,
           state.messages.contains(where: { $0.id == msgID }) {
            state.isStreaming = true
            state.isSessionReady = true
            sessionStates[displayID] = state
            return
        }
        let shell = ChatMessage(role: .assistant, content: partial, isStreaming: true)
        state.messages.append(shell)
        state.streamingMessageID = shell.id
        state.isStreaming = true
        state.isSessionReady = true
        if state.avatarState == .idle { state.avatarState = .speaking }
        sessionStates[displayID] = state
        // Fold in any deltas retained between the resume RPC and the shell
        // existing (they were bucketed under this display id with no shell to
        // land in); now the shell owns them.
        adoptBackgroundTurnBuffer(for: displayID)
    }

    private func mutateSessionState(for eventSessionID: String, _ mutation: (inout SessionRuntimeState) -> Void) {
        let displayID = displaySessionID(for: eventSessionID)
        var state = sessionStates[displayID] ?? SessionRuntimeState()
        mutation(&state)
        sessionStates[displayID] = state
        if sessionID == eventSessionID || displaySessionID(for: sessionID ?? "") == displayID {
            _ = restoreSessionState(displayID: displayID, runtimeID: eventSessionID)
        } else {
            publishStreamingSessions()
        }
    }

    /// Create a new session on the gateway.
    func createSession() async {
        guard let client = gatewayClient else {
            self.error = "No harness client"
            return
        }
        log.info("ChatViewModel createSession invoked state=\(String(describing: client.connectionState))")
        guard !isCreatingSession else {
            log.info("ChatViewModel createSession ignored: already creating")
            return
        }
        isCreatingSession = true
        // MUST be a defer: the best-effort RPCs below (`session.set_prompt`,
        // skills, model) can outlive a wedged socket, and a `= false` at the
        // bottom of the body never runs when one of them parks. A latched
        // `isCreatingSession` makes every later New Session press a silent
        // no-op that only re-displays the previous error — "unable to start
        // new sessions".
        defer { isCreatingSession = false }
        do {
            let sid = try await client.createSession(cols: 120)
            log.info("ChatViewModel createSession succeeded sid=\(sid)")
            snapshotCurrentSessionState()
            self.sessionID = sid
            self.createGeneration += 1
            self.isSessionReady = true
            self.messages = []
            self.inputText = ""
            self.pendingAttachments = []
            self.activeToolCalls = [:]
            self.setApprovalQueue(ApprovalQueue())
            self.pendingClarify = nil
            self.pendingModelConfirmation = nil
            self.streamingMessageID = nil
            self.isStreaming = false
            self.avatarState = .idle
            self.error = nil
            // A session created on the live socket is already registered with
            // the gateway — there is nothing to resume. Leaving the flag set
            // (any earlier `.reconnecting` turns it on, and the gateway resets
            // connections periodically) sent the session's FIRST prompt through
            // the auto-resume gate in `submitPrompt`, which resumes by
            // `displaySessionID` — for a fresh session that is still the short
            // runtime hex, not the database-format ID `session.resume` wants.
            // The resume was rejected, the prompt was dropped, and the create
            // status bar reported "Session connection lost. Please try again."
            // A new session could therefore never take its first turn, while
            // sessions from `session.list` (already DB-keyed) worked fine.
            self.needsGatewayResume = false
            cancelPendingFlush()
            snapshotCurrentSessionState()

            await applyEphemeralPrompt(for: sid, using: client)
            await applySessionSkills(for: sid, using: client)
            await applyDefaultModel(for: sid, using: client)
        } catch {
            self.error = "Session create failed: \(error.localizedDescription)"
        }
    }

    /// The turn-scoped graph integrators (subagent lanes, reasoning beats,
    /// compaction folds) belong to the VISIBLE session's live turn, but they
    /// are only reset when a turn STARTS while its session is visible. A
    /// session whose turn began in the background never gets that reset when
    /// the user switches to it, so the canvas widgets kept rendering the
    /// PREVIOUS session's graph — "when I click to another active session, it
    /// just shows the widgets from the session before; there's some hanging
    /// false state." Cleared on every visible-session change instead. The
    /// nodes the background turn accumulated before the switch were never
    /// captured anyway (subagent events for invisible sessions are dropped by
    /// design), so empty-then-accumulate is honest; the settled turns replay
    /// from the transcript as always.
    private func resetTurnScopedGraphsIfSwitching(to displayID: String) {
        let previous = sessionID.map { displaySessionID(for: $0) }
        guard previous != displayID else { return }
        reasoningGraph.reset()
        subagentGraph.reset()
        currentTurnCompactions = []
        // Generated quiz/flashcard sheets belong to the session that produced
        // them. They are ephemeral presentation, not restorable session state.
        clearQuiz()
    }

    /// Starts a user-visible switch immediately from local cache and returns a
    /// generation token. Call `resumeSession(key:generation:)` to revalidate the
    /// same selection from the gateway; stale generations are ignored.
    func beginSwitchToSession(key: String) -> Int {
        flushPendingVisibleEventDeltas()
        snapshotCurrentSessionState()
        if sessionID.map({ displaySessionID(for: $0) }) != key {
            // A progress line describes only the session that emitted it. It is
            // intentionally ephemeral rather than part of SessionRuntimeState,
            // so clear it instead of carrying it into the next selected chat.
            transientStatusClearTask?.cancel()
            transientStatusClearTask = nil
            transientStatus = nil
        }
        // Keep private transcripts searchable while warm; the normal cache cap still applies.
        if let oldDisplayID = sessionID.map({ displaySessionID(for: $0) }),
           oldDisplayID != key,
           !privateThreadSessions.contains(oldDisplayID),
           var oldState = sessionStates[oldDisplayID],
           !oldState.isStreaming {
            oldState.messages = []
            sessionStates[oldDisplayID] = oldState
        }
        sessionSwitchGeneration += 1
        let generation = sessionSwitchGeneration

        // Fold in whatever this session streamed while it was off screen BEFORE
        // publishing its state, so the switch renders the live turn as it stands
        // instead of the empty shell `message.start` left behind.
        adoptBackgroundTurnBuffer(for: key)
        if restoreSessionState(displayID: key) {
            // Autocomplete is derived from the visible session's composer. It
            // is not persisted in SessionRuntimeState, so recompute it after
            // restoring that session's draft instead of carrying the previous
            // session's menu and keyboard selection across the switch.
            updateSlashSuggestions()
            fillModelBadgeIfEmpty()
            return generation
        }

        // Show empty chat immediately to avoid spinning wheel.
        // Load messages from disk in background and apply when ready.
        // Same turn-scoped graph reset as the cached path above — this branch
        // bypasses restoreSessionState, and an uncached session must not
        // inherit the previous session's widget graphs either.
        resetTurnScopedGraphsIfSwitching(to: key)
        self.sessionID = runtimeSessionID(for: key)
        self.messages = []
        self.inputText = ""
        self.pendingAttachments = []
        self.isSessionReady = true
        self.isStreaming = false
        self.streamingMessageID = nil
        self.activeToolCalls = [:]
        self.setApprovalQueue(ApprovalQueue())
        self.pendingClarify = nil
        self.pendingModelConfirmation = nil
        self.avatarState = .idle
        self.error = nil
        self.isRemoteTurn = false
        self.responseStyle = .storedDefault
        self.activeSkills = []
        self.loadedSkills = []
        self.updateSlashSuggestions()
        // An uncached session's model is unknown — keeping the previous
        // session's badge would name a model this session isn't on. Clear it
        // and let the model.options fill below say what it actually resolves to.
        self.currentModel = ""
        snapshotCurrentSessionState()
        fillModelBadgeIfEmpty()

        if ChatHistoryStore.shared.hasLocalMessages(forSession: key) {
            let gen = generation
            Task {
                if let cachedMessages = await ChatHistoryStore.shared.loadMessagesBackground(forSession: key),
                   gen == self.sessionSwitchGeneration {
                    self.messages = cachedMessages
                }
            }
        }
        return generation
    }

    /// Resume an existing session by key, replacing the currently visible chat state.
    /// Existing live state for the previously selected session is snapshotted first,
    /// so switching away from an active reasoning/tool turn does not discard it.
    @discardableResult
    func resumeSession(key: String) async -> Bool {
        let generation = beginSwitchToSession(key: key)
        return await resumeSession(key: key, generation: generation)
    }

    @discardableResult
    internal func resumeSession(
        key: String,
        generation: Int,
        finalizeMissingInflight: Bool = false
    ) async -> Bool {
        guard let client = gatewayClient else {
            if generation == sessionSwitchGeneration {
                self.error = "No harness client"
            }
            return false
        }
        guard case .connected = client.connectionState else {
            if generation == sessionSwitchGeneration {
                needsGatewayResume = true
                self.error = "Not connected to harness"
            }
            return false
        }

        guard pendingResumeKey != key else {
            log.info("skipping duplicate resume for key=\(key) generation=\(generation)")
            return false
        }
        pendingResumeKey = key
        defer { pendingResumeKey = nil }

        let cachedBeforeResume = sessionStates[key]

        do {
            let result = try await client.resumeSessionDetailed(key: key)
            // Bind the runtime id BEFORE the staleness check. A stale reply must
            // not become the visible session, but the gateway did just tell us
            // which runtime id this session streams under — dropping that left
            // its live frames routed to an unmapped id after a reconnect renamed
            // it, and the session looked frozen from then on.
            bindResumedRuntimeID(displayID: key, runtimeID: result.sessionID)
            guard generation == sessionSwitchGeneration else {
                log.info("ignoring stale resume for \(key) generation=\(generation) current=\(self.sessionSwitchGeneration)")
                // Its cached state still benefits from what the reply says: a
                // turn the gateway reports running gets its shell (a no-op if
                // we watched it start). Never touch a session that is on
                // screen — the resume that made it visible owns it.
                if let inflight = result.inflight, inflight.isStreaming,
                   displaySessionID(for: sessionID ?? "") != key {
                    log.debug("stale resume for \(key): recorded runtime id \(result.sessionID) and seeded its running turn")
                    seedResumedLiveTurn(displayID: key, partial: inflight.assistantPartial)
                } else {
                    log.debug("stale resume for \(key): recorded runtime id \(result.sessionID) only")
                }
                return false
            }

            // Parse + merge off the main thread — result.messages can be
            // hundreds of entries and the loop + object allocation is pure CPU
            // work that blocks the run loop when done inline on @MainActor.
            let rawMessages = result.messages
            let hasLocal = ChatHistoryStore.shared.hasLocalMessages(forSession: key)
            let localMessages = hasLocal ? await loadResumeLocalHistory(for: key) : nil
            guard generation == sessionSwitchGeneration else {
                log.info("ignoring resume for \(key) superseded while loading local history")
                return false
            }
            let inMemoryMessages = cachedBeforeResume?.messages ?? []
            var parsedMessages: [ChatMessage] = await Task.detached(priority: .userInitiated) {
                Self.mergeResumeHistory(
                    gateway: Self.parseHistoryMessages(rawMessages),
                    disk: localMessages ?? [],
                    memory: inMemoryMessages
                )
            }.value
            guard generation == sessionSwitchGeneration else {
                log.info("ignoring resume for \(key) superseded while merging history")
                return false
            }
            // A terminal event can land while session.resume or the detached
            // parse is in flight. Re-read state after the final await and fold
            // its metadata into the persisted snapshot before replacing it.
            // Otherwise a fast message.complete can stamp a completion time,
            // then this stale resume immediately erases it.
            let latestStateBeforeApply = sessionStates[key]
            parsedMessages = Self.mergeSettledResumeHistory(
                gateway: parsedMessages,
                latestMessages: latestStateBeforeApply?.messages ?? [],
                latestIsSettled: latestStateBeforeApply?.isStreaming == false
            )
            // The resume RPC is async, so more background tokens can have
            // arrived since `beginSwitchToSession` adopted: fold them in before
            // reading the cache, or they are judged stale and thrown away below.
            adoptBackgroundTurnBuffer(for: key)
            if !parsedMessages.isEmpty {
                if var liveState = sessionStates[key], liveState.isStreaming {
                    // The gateway history returned by session.resume is a persisted
                    // snapshot and can lag behind the currently running turn. Do not
                    // replace an in-memory live stream with non-streaming history when
                    // the user clicks away and back mid-tool-use; that is the exact
                    // path that made the live session appear to disappear.
                    //
                    // However, background delta events are skipped for performance
                    // (see applySessionEvent), so the cached state may only contain
                    // the empty assistant placeholder from messageStart.  When the
                    // cache is stale (no assistant message with content), fall back
                    // to the gateway's persisted history — but CARRY THE LIVE TURN
                    // ACROSS IT. A straight `liveState.messages = parsedMessages`
                    // deletes the shell that `streamingMessageID` names, and every
                    // later delta and the terminal `message.complete` find their
                    // message by that id: the turn's remaining thinking, its tool
                    // stamps and its final answer were all then dropped on the
                    // floor, so a session clicked back into mid-turn stayed frozen
                    // on the thought it was on when the user left.
                    let cachedHasContent = liveState.messages.contains(where: {
                        $0.role == .assistant && (!$0.isStreaming || !$0.content.isEmpty)
                    })
                    let tail = Self.liveTurnTail(
                        of: liveState.messages,
                        streamingID: liveState.streamingMessageID
                    )
                    // A cache holding NOTHING but the live turn (a shell adopted
                    // from an unmapped runtime id, or a first prompt typed into a
                    // fresh session) has no settled history to protect, so the
                    // persisted history goes underneath it even when the shell
                    // already has text.
                    let cacheIsOnlyTheLiveTail = !tail.isEmpty && tail.count == liveState.messages.count
                    if !cachedHasContent || cacheIsOnlyTheLiveTail {
                        liveState.messages = Self.appendLiveTurnTail(tail, to: parsedMessages)
                    }
                    liveState.isSessionReady = true
                    sessionStates[key] = liveState
                } else {
                    // A terminal frame can land after the snapshot above but
                    // before this second state read. Merge that settled state
                    // now, at the replacement point, or the resumed history
                    // erases completion-only metadata such as `sentAt`.
                    let settledState = sessionStates[key]
                    parsedMessages = Self.mergeSettledResumeHistory(
                        gateway: parsedMessages,
                        latestMessages: settledState?.messages ?? [],
                        latestIsSettled: settledState?.isStreaming == false
                    )
                    // Carry the session's OWN settings across the resume. This
                    // rebuilt the state from scratch, which wiped the model
                    // badge to "No model" (and silently dropped the session's
                    // attached skills and response style) on every switch —
                    // the transcript is what `session.resume` refreshes, not
                    // the session's identity.
                    sessionStates[key] = SessionRuntimeState(
                        messages: parsedMessages,
                        inputText: inputText,
                        pendingAttachments: pendingAttachments,
                        isStreaming: false,
                        isSessionReady: true,
                        sessionTitle: latestStateBeforeApply?.sessionTitle ?? cachedBeforeResume?.sessionTitle ?? sessionTitle,
                        responseStyle: latestStateBeforeApply?.responseStyle ?? cachedBeforeResume?.responseStyle ?? .storedDefault,
                        currentModel: latestStateBeforeApply?.currentModel ?? cachedBeforeResume?.currentModel ?? "",
                        activeSkills: latestStateBeforeApply?.activeSkills ?? cachedBeforeResume?.activeSkills ?? []
                    )
                }
            } else if cachedBeforeResume == nil, ChatHistoryStore.shared.hasLocalMessages(forSession: key) {
                let cachedMessages = await loadResumeLocalHistory(for: key)
                guard generation == sessionSwitchGeneration else {
                    log.info("ignoring resume for \(key) superseded while reloading local history")
                    return false
                }
                if let cachedMessages {
                    sessionStates[key] = SessionRuntimeState(
                        messages: cachedMessages,
                        isStreaming: false,
                        isSessionReady: true
                    )
                }
            }

            // The gateway resumed us INTO a turn that is still running (an
            // artifact-intent spawn the user clicked into, or a turn started on
            // another device). We never saw its `message.start`, so rebuild the
            // streaming shell now — otherwise every delta/thinking/tool/subagent
            // event for it is dropped for want of a message to attach to, and the
            // opened session shows the row but nothing streaming in.
            if let inflight = result.inflight, inflight.isStreaming {
                seedResumedLiveTurn(displayID: key, partial: inflight.assistantPartial)
            } else if finalizeMissingInflight, sessionStates[key]?.isStreaming == true,
                      !(result.running == .stopped && turnLooksAbandonedSinceReconnect(displayID: key)) {
                // The gateway did not EXPLICITLY report the turn over, or frames
                // for it have arrived since the socket dropped: the turn is alive
                // and settling it would make every later frame a "late live
                // event" drop (the 260-line signature of two sessions streaming
                // across a reconnect). Leave the shell; the terminal frame will
                // settle it, and `resumesLiveTurn` heals any residual desync.
                log.info(
                    "reconnect: keeping live turn for \(key) (running=\(String(describing: result.running)), frames since reconnect)"
                )
            } else if finalizeMissingInflight, sessionStates[key]?.isStreaming == true {
                // Resumed into a session local state still believes is
                // streaming, but the gateway reports no in-flight turn: the turn
                // finished or its live event stream was lost across a disconnect,
                // and its terminal `message.complete` will never arrive. Settle
                // it here so the spinner clears and the usage/model metadata can
                // refresh — otherwise the turn hangs and blocks the session.
                // Only reconnect reconciliation may make this inference. A normal
                // switch-back also resumes persisted history, whose missing
                // in-flight snapshot does not prove that a locally observed turn
                // stopped; settling there destroys its live shell and drops all
                // later deltas and the terminal frame.
                log.info("reconnect: gateway reports no turn for \(key) and it has gone silent; settling its shell")
                finalizeStuckStreamingTurn(displayID: key, status: "interrupted")
            }

            if !restoreSessionState(displayID: key, runtimeID: result.sessionID) {
                self.sessionID = result.sessionID
                self.isSessionReady = true
                self.messages = []
                self.activeToolCalls = [:]
                self.setApprovalQueue(ApprovalQueue())
                self.pendingClarify = nil
                self.isStreaming = false
                self.streamingMessageID = nil
                self.avatarState = .idle
                self.error = nil
                snapshotCurrentSessionState()
            }

            // Prompts the agent is still blocked on come back with the resume;
            // put them on screen again (the state reset above cleared the old ones).
            for request in result.openRequests {
                if let event = request.event {
                    handleEvent(event, eventSessionID: result.sessionID)
                }
            }

            // The resume bound the session's real runtime ID — ask what model it
            // is on now that model.options can be scoped to it.
            fillModelBadgeIfEmpty()
            await applyEphemeralPrompt(for: result.sessionID, using: client)
            guard generation == sessionSwitchGeneration else {
                log.info("resume for \(key) was superseded while applying its prompt")
                return false
            }
            needsGatewayResume = false
            return true
        } catch {
            if generation == sessionSwitchGeneration {
                self.needsGatewayResume = true
                self.error = "Session resume failed: \(error.localizedDescription)"
            }
            return false
        }
    }

    private func applyEphemeralPrompt(for sessionID: String, using client: any AgentBackend) async {
        do {
            try await client.setEphemeralPrompt(sessionID: sessionID, prompt: baseEphemeralPrompt())
        } catch {
            // Best-effort by contract: the session works without the style prompt.
            log.info("ephemeral prompt not applied: \(error.localizedDescription)")
        }
    }

    private func loadResumeLocalHistory(for key: String) async -> [ChatMessage]? {
        if let testLoader = resumeLocalHistoryLoaderForTesting {
            return await testLoader(key)
        }
        return await ChatHistoryStore.shared.loadMessagesBackground(forSession: key)
    }

    /// The ephemeral prompt every session gets (formatting rules + response
    /// style). A surface that adds its own context (the page-intent dock)
    /// appends to this rather than replacing it, since `session.set_prompt`
    /// sets the whole prompt.
    internal func baseEphemeralPrompt() -> String {
        Self.appFormattingPrompt + "\n\n" + responseStyle.preamble
    }

    /// Route a newly created session to the user's last-picked model. No-op
    /// when the user never picked one (harness default stays in charge).
    /// Best-effort like the ephemeral prompt: session.info remains the source
    /// of truth for the badge.
    private func applyDefaultModel(for sessionID: String, using client: any AgentBackend) async {
        guard let model = AgentModel.storedDefaultID else { return }
        try? await client.setConfig(key: "model", value: model, sessionID: sessionID)
    }

    /// Change the response style for the active session and push the updated
    /// ephemeral prompt to the gateway. The choice also becomes the default
    /// for new sessions.
    func setResponseStyle(_ style: ResponseStyle) {
        guard style != responseStyle else { return }
        responseStyle = style
        ResponseStyle.storedDefault = style
        snapshotCurrentSessionState()
        guard let sid = sessionID, let client = gatewayClient else { return }
        Task {
            await applyEphemeralPrompt(for: sid, using: client)
        }
    }

    private func applySessionSkills(for sessionID: String, using client: any AgentBackend) async {
        let names = activeSkills.map { $0.name }
        guard !names.isEmpty else { return }
        try? await client.setSessionSkills(sessionID: sessionID, skillNames: names)
    }

    /// The gateway tool the agent calls to read a skill on its own initiative.
    /// `skills_list` is deliberately not included — listing the catalog is the
    /// agent browsing, not a skill shaping the turn.
    private static let skillViewToolName = "skill_view"

    /// Note a skill the agent read mid-turn, from the `skill_view` tool call.
    ///
    /// This is the only visibility the app has into agent-initiated skill use:
    /// the gateway exposes `skill_view` as a normal tool, so a dynamic load
    /// arrives as an ordinary tool call and is otherwise indistinguishable from
    /// a `Read`. The skill name comes from the call's display label; a label
    /// nothing name-shaped can be read out of is skipped rather than recorded as
    /// an empty skill.
    ///
    /// The category is resolved from the local catalog so a dynamically loaded
    /// skill gets the same chip color as the attached one, falling back to
    /// "general" for skills the client's catalog doesn't know (host-side or
    /// plugin skills the app never listed).
    private func skillRecord(forToolNamed name: String, context: String?) -> TurnSkillRecord? {
        guard name == Self.skillViewToolName,
              let context,
              let skillName = TurnSkillRecord.skillName(fromViewLabel: context) else { return nil }
        let category = SkillStore.shared.skills
            .first { $0.name == skillName }?.category ?? "general"
        return TurnSkillRecord(name: skillName, category: category, origin: .loaded)
    }

    /// Build a preamble prepending attached skill instructions.
    private func skillPreamble() -> String {
        guard !activeSkills.isEmpty else { return "" }
        let sections = activeSkills.compactMap { skill -> String? in
            let content = skill.skillMdFullContent ?? skill.skillMdPreview
            guard let content, !content.isEmpty else { return nil }
            return "## Skill: \(skill.name)\n\(content)"
        }
        guard !sections.isEmpty else { return "" }
        return "# Attached Skills\n\n" + sections.joined(separator: "\n\n---\n\n") + "\n\n---\n\n"
    }

    // MARK: - Slash Command Autocomplete & Skill Attachment

    /// Call this whenever `inputText` changes to update slash suggestions.
    func updateSlashSuggestions() {
        let text = inputText
        guard text.hasPrefix("/") else {
            slashMode = false
            slashSuggestions = []
            slashSelectedIndex = 0
            return
        }
        let query = String(text.dropFirst()).lowercased().trimmingCharacters(in: .whitespaces)
        let all = SkillStore.shared.skills
        slashSuggestions = all.filter {
            let nameMatch = $0.name.lowercased().contains(query)
            let cmdMatch = $0.slashCommand.lowercased().contains(query)
            return nameMatch || cmdMatch
        }.sorted { $0.name < $1.name }
        slashMode = !slashSuggestions.isEmpty
        slashSelectedIndex = 0
    }

    /// Attach a skill to the active session and clear slash mode.
    func attachSkill(_ skill: SkillInfo) {
        guard !activeSkills.contains(where: { $0.name == skill.name }) else { return }
        activeSkills.append(skill)
        snapshotCurrentSessionState()
        inputText = ""
        slashMode = false
        slashSuggestions = []
        Task {
            // Lazy-load full content if needed
            if skill.skillMdFullContent == nil,
               let content = await SkillStore.shared.readSkillContent(name: skill.name),
               let idx = activeSkills.firstIndex(where: { $0.name == skill.name }) {
                activeSkills[idx].skillMdFullContent = content
            }
            if let sid = sessionID, let client = gatewayClient {
                try? await client.setSessionSkills(sessionID: sid, skillNames: activeSkills.map { $0.name })
            }
        }
    }

    func detachSkill(named name: String) {
        activeSkills.removeAll { $0.name == name }
        snapshotCurrentSessionState()
        Task {
            if let sid = sessionID, let client = gatewayClient {
                let names = activeSkills.map { $0.name }
                try? await client.setSessionSkills(sessionID: sid, skillNames: names)
            }
        }
    }

    // MARK: - Keyboard Navigation for Slash Menu

    func navigateSlashDown() {
        guard slashMode else { return }
        slashSelectedIndex = min(slashSelectedIndex + 1, slashSuggestions.count - 1)
    }

    func navigateSlashUp() {
        guard slashMode else { return }
        slashSelectedIndex = max(slashSelectedIndex - 1, 0)
    }

    func confirmSlashSelection() {
        guard slashMode, slashSelectedIndex < slashSuggestions.count else { return }
        attachSkill(slashSuggestions[slashSelectedIndex])
    }

    // MARK: - Quiz Actions

    /// Clear quiz state (called when the quiz sheet is dismissed).
    func clearQuiz() {
        quizQuestions = nil
        quizTopic = ""
        errorMessageForQuiz = nil
        awaitingQuizResponse = false
        flashcardDeckReady = nil
    }

    /// Clear the pending course signal once the view has acted on it. The course
    /// itself is already on disk, so this only drops the "just arrived" flag.
    internal func clearCurriculumSignal() {
        curriculumReady = nil
    }

    /// Send a review prompt to the agent and close the quiz.
    func reviewQuizWithAgent(prompt: String) async {
        quizQuestions = nil
        quizTopic = ""
        errorMessageForQuiz = nil
        awaitingQuizResponse = false

        // Set the prompt text and submit
        inputText = prompt
        await submitPrompt()
    }

    /// The generation prompt for `/curriculum`. Spells out the JSON shape
    /// `CurriculumResponse` parses, and asks for a quiz after each group of
    /// lessons so progress has something to measure.
    internal static func curriculumPrompt(topic: String) -> String {
        """
        Design a structured course on "\(topic)": 3-5 modules, each with 2-4 lesson \
        steps followed by one quiz step that tests that module's material.

        Lesson `content` is markdown — explain the idea, give a concrete example, \
        keep each lesson to a few hundred words. Quiz questions have 4 plausible \
        options labeled "A) …" through "D) …" and `correct` is the letter alone.

        Return ONLY valid JSON, no prose around it:
        {"curriculum":{"title":"...","summary":"one paragraph","modules":[\
        {"title":"...","overview":"one sentence","steps":[\
        {"type":"lesson","title":"...","content":"markdown body"},\
        {"type":"quiz","title":"...","questions":[\
        {"q":"...","options":["A) ...","B) ...","C) ...","D) ..."],"correct":"A","explanation":"..."}]}]}]}}
        """
    }

    /// Surface an inline quiz / flashcard deck, or act on a `[[QUIZ:topic]]`
    /// marker, from a completed turn's text. Both the foreground and
    /// session-routed messageComplete paths call this, and BOTH only call it for
    /// the session currently on screen: these open sheets and submit follow-up
    /// prompts, so a background turn firing them hijacks the visible chat.
    private func applyLearningArtifacts(from text: String, sessionID eventSessionID: String?) {
        if let questions = QuizResponse.extract(from: text), questions.count >= 3 {
            log.info("Quiz parsed (auto-detect): \(questions.count) questions")
            let inferredTopic = questions.first?.q.prefix(80) ?? "Quiz"
            quizTopic = String(inferredTopic)
            quizQuestions = questions
            return
        }
        if let deck = FlashcardResponse.extract(from: text), deck.cards.count >= 3 {
            log.info("Flashcard deck parsed (auto-detect): \(deck.cards.count) cards on \"\(deck.topic)\"")
            quizTopic = deck.topic
            flashcardDeckReady = deck
            return
        }
        guard let quizMatch = text.range(of: #"\[\[QUIZ:([^\]]+)\]\]"#, options: .regularExpression) else { return }
        let matchText = String(text[quizMatch])
        guard let topicRange = matchText.range(of: #"(?<=\[\[QUIZ:)[^\]]+"#, options: .regularExpression) else { return }
        let topic = String(matchText[topicRange]).trimmingCharacters(in: .whitespaces)
        guard !topic.isEmpty else { return }
        log.info("Quiz marker detected: \(topic)")
        quizTopic = topic
        awaitingQuizResponse = true
        Task { await autoGenerateQuiz(topic: topic, questionCount: 5) }
    }

    /// Agent embedded [[QUIZ:topic]] — fire a quiz generation prompt.
    func autoGenerateQuiz(topic: String, questionCount: Int = 5) async {
        guard let client = gatewayClient, let sid = sessionID else { return }
        let prompt = """
        Generate a \(questionCount)-question multiple choice quiz about "\(topic)".
        Questions should test understanding, not trivia. Each with 4 plausible options.
        Return ONLY valid JSON with format:
        {"questions":[{"q":"question text","options":["A) ...","B) ...","C) ...","D) ..."],"correct":"A","explanation":"brief explanation"}]}
        """
        do {
            try await client.submitPrompt(sessionID: sid, text: prompt)
        } catch {
            log.error("Auto quiz generation failed: \(error.localizedDescription)")
            awaitingQuizResponse = false
        }
    }

    /// Load history for the current session (for reconnects where resume isn't used).
    func loadSessionHistory() async {
        guard let client = gatewayClient, let sid = sessionID else { return }
        let generation = sessionSwitchGeneration
        do {
            let historyMessages = try await client.sessionHistory(sessionID: sid)
            let parsed = Self.parseHistoryMessages(historyMessages)
            // Same staleness guard as loadSessionHistoryPreservingStream: drop
            // history that arrived after the user switched away.
            if !parsed.isEmpty, generation == sessionSwitchGeneration, sessionID == sid {
                self.messages = parsed
            }
        } catch {
            // Non-critical — show what we have
        }
    }

    /// Reconcile with gateway history without losing an in-flight streaming
    /// message. Used when another device starts a turn on this session: the
    /// remote user prompt only exists in server history, while the streaming
    /// assistant placeholder only exists locally.
    func loadSessionHistoryPreservingStream() async {
        guard let client = gatewayClient, let sid = sessionID else { return }
        let generation = sessionSwitchGeneration
        do {
            let historyMessages = try await client.sessionHistory(sessionID: sid)
            let parsed = Self.parseHistoryMessages(historyMessages)
            guard !parsed.isEmpty else { return }
            // The fetch is async: if the user switched sessions while it was in
            // flight, this history belongs to a chat that is no longer on screen
            // and writing it to `messages` would replace the visible transcript
            // with another session's.
            guard generation == sessionSwitchGeneration, sessionID == sid else { return }
            self.messages = Self.remoteTurnHistory(
                gateway: parsed,
                local: messages,
                turnIsStillStreaming: isStreaming
            )
            snapshotCurrentSessionState()
        } catch {
            // Non-critical — the stream still renders, only the remote user
            // prompt may be missing until the next resume.
        }
    }

    /// Async delegation can open a new parent turn and trigger a history fetch
    /// before the worker's terminal frame is applied. Keep the original message
    /// and tool IDs, rather than reattaching its worker to a parsed reply.
    nonisolated internal static func remoteTurnHistory(gateway: [ChatMessage], local: [ChatMessage]) -> [ChatMessage] {
        let streaming = local.filter(\.isStreaming)
        guard let owner = local.lastIndex(where: { !$0.isStreaming && !$0.attachedRuns.isEmpty }) else {
            return gateway + streaming
        }
        let prefix = local[...owner]
        let authored = prefix.filter { !isToolOnlyHistoryRow($0) }
        let persisted = gateway.indices.lazy.filter { !isToolOnlyHistoryRow(gateway[$0]) }.prefix(authored.count)
        guard persisted.count == authored.count, let boundary = persisted.last,
              zip(authored, persisted).allSatisfy({ message, index in
                  message.role == gateway[index].role && message.content == gateway[index].content
              }) else {
            // No safe join for a divergent refresh; retain the in-memory turn.
            return local
        }
        return Array(prefix) + Array(gateway.dropFirst(boundary + 1)) + streaming
    }

    /// A remote-start history request can finish after the turn's terminal
    /// event. Once settled there is no streaming shell to preserve, but the
    /// gateway history is still authoritative for the remote user's prompt.
    nonisolated internal static func remoteTurnHistory(
        gateway: [ChatMessage],
        local: [ChatMessage],
        turnIsStillStreaming: Bool
    ) -> [ChatMessage] {
        turnIsStillStreaming
            ? remoteTurnHistory(gateway: gateway, local: local)
            : mergeHistory(gateway: gateway, local: local)
    }

    /// Parse gateway history messages into ChatMessage array.
    /// Gateway format: {"role": "user"|"assistant"|"tool", "text": "...", "name": "...", "context": "..."}
    /// Merge gateway-resumed history with locally-cached messages, preferring
    /// local content when it is richer.
    ///
    /// Why: the gateway's session.resume history can return assistant messages
    /// with truncated/preview text that drops fenced blocks (e.g. ```html```),
    /// so blindly replacing the local cache with gateway history loses the HTML
    /// "Open Page" content after a restart. The local on-disk cache stores the
    /// full original message text. We use the gateway list as the structural
    /// baseline (it may contain newer turns from other devices) but, for each
    /// aligned assistant message, keep whichever content is longer — which
    /// restores the full HTML the user already had.
    nonisolated internal static func mergeHistory(gateway: [ChatMessage], local: [ChatMessage]) -> [ChatMessage] {
        guard !local.isEmpty else { return gateway }
        guard !gateway.isEmpty else { return local }

        // Align same-role messages by their order of appearance. Keep the full
        // local message — not just its text — because delivered attachments
        // carry stable IDs that point at their persisted download-cache files.
        var localByRole: [ChatMessage.Role: [ChatMessage]] = [:]
        for message in local where !isToolOnlyHistoryRow(message) {
            localByRole[message.role, default: []].append(message)
        }
        var cursor: [ChatMessage.Role: Int] = [:]

        let gatewayWorkerIDs = Set(gateway.flatMap { $0.attachedRuns.map(\.id) })
        var cachedRuns: [String: [AttachedRun]] = [:]
        if !gatewayWorkerIDs.isEmpty {
            for message in local {
                for run in message.attachedRuns where gatewayWorkerIDs.contains(run.id) {
                    cachedRuns[run.id, default: []].append(run)
                }
            }
        }

        var merged = gateway
        for i in merged.indices {
            // The gateway owns placement and routing. Cache details can move
            // from the old assistant shell only with an exact worker/child match.
            for j in merged[i].attachedRuns.indices {
                let locator = merged[i].attachedRuns[j]
                guard let childID = locator.childSessionID,
                      var cached = cachedRuns[locator.id]?.first(where: { $0.childSessionID == childID && $0.status != .unknown })
                else { continue }
                cached.ownerSessionID = locator.ownerSessionID
                merged[i].attachedRuns[j] = cached
            }
            // Tool-only rows are activity carriers, not authored replies. They
            // must not consume a cached reply's slot or inherit its body.
            guard !isToolOnlyHistoryRow(merged[i]) else { continue }
            let role = merged[i].role
            let idx = cursor[role, default: 0]
            cursor[role] = idx + 1
            guard let localMessages = localByRole[role], idx < localMessages.count else { continue }
            let localMessage = localMessages[idx]
            let localContent = localMessage.content
            if merged[i].sentAt == nil, gateway[i].content == localContent {
                merged[i].sentAt = localMessage.sentAt
            }
            // Keep the longer text — the local full body beats a gateway preview
            // that dropped the fenced HTML/code block.
            if localContent.count > merged[i].content.count {
                merged[i].content = localContent
            }
            if !localMessage.attachments.isEmpty {
                merged[i].attachments = localMessage.attachments
            }
            // Preserve the legacy cache fallback for workers not in this
            // transcript, without copying a durable locator onto another row.
            if role == .assistant, gateway[i].attachedRuns.isEmpty,
               !localContent.isEmpty, gateway[i].content == localContent {
                merged[i].attachedRuns = localMessage.attachedRuns.filter { !gatewayWorkerIDs.contains($0.id) }
            }
        }
        return merged
    }

    nonisolated private static func isToolOnlyHistoryRow(_ message: ChatMessage) -> Bool {
        message.role == .assistant && message.content.isEmpty && !message.toolCalls.isEmpty
    }

    /// Enrich a resumed gateway transcript from both local snapshots. The disk
    /// cache can lag a just-completed offscreen turn, while the in-memory state
    /// already carries its completion timestamp and activity. Applying memory
    /// last prevents the resume RPC from erasing that newer metadata.
    nonisolated internal static func mergeResumeHistory(
        gateway: [ChatMessage],
        disk: [ChatMessage],
        memory: [ChatMessage]
    ) -> [ChatMessage] {
        var merged = gateway
        if !merged.isEmpty, !disk.isEmpty {
            merged = mergeHistory(gateway: merged, local: disk)
        }
        if !merged.isEmpty, !memory.isEmpty {
            merged = mergeHistory(gateway: merged, local: memory)
        }
        return merged
    }

    /// Enrich only from a settled state. A live state owns a streaming shell
    /// whose identity must survive resume; a completed state owns terminal
    /// metadata that the persisted gateway snapshot can still lack.
    nonisolated internal static func mergeSettledResumeHistory(
        gateway: [ChatMessage],
        latestMessages: [ChatMessage],
        latestIsSettled: Bool
    ) -> [ChatMessage] {
        guard latestIsSettled else { return gateway }
        return mergeHistory(gateway: gateway, local: latestMessages)
    }

    /// The uncommitted tail of a live turn: the streaming assistant shell plus
    /// the prompt that opened it (and anything in between).
    ///
    /// `session.resume` returns a PERSISTED snapshot, which by definition cannot
    /// contain the turn still running. Adopting that snapshot wholesale destroys
    /// the shell, and the shell's identity is what `streamingMessageID` — and so
    /// every remaining delta and the terminal `message.complete` — looks up.
    /// Splicing this tail back on keeps that identity alive across the resume.
    nonisolated internal static func liveTurnTail(
        of messages: [ChatMessage],
        streamingID: UUID?
    ) -> [ChatMessage] {
        guard let streamingID,
              let shellIndex = messages.firstIndex(where: { $0.id == streamingID }) else { return [] }
        // Walk back to the prompt that opened the turn so the spliced tail reads
        // as a question and its answer, not an answer with nothing above it.
        var start = shellIndex
        var index = shellIndex - 1
        while index >= 0 {
            if messages[index].role == .user {
                start = index
                break
            }
            index -= 1
        }
        return Array(messages[start...])
    }

    /// Append a live-turn tail to freshly resumed history, dropping a duplicated
    /// leading user bubble — the gateway usually persists the prompt as soon as
    /// the turn starts, so the tail's first message is often already `history`'s
    /// last entry, and appending blindly shows the prompt twice.
    nonisolated internal static func appendLiveTurnTail(
        _ tail: [ChatMessage],
        to history: [ChatMessage]
    ) -> [ChatMessage] {
        guard !tail.isEmpty else { return history }
        var pending = tail
        if let first = pending.first, first.role == .user,
           let last = history.last, last.role == .user,
           last.content == first.content {
            pending.removeFirst()
        }
        return history + pending
    }

    nonisolated private static func historyTimestamp(_ raw: [String: AnyCodable]) -> Date? {
        guard let value = raw["timestamp"] else { return nil }
        if let seconds = value.doubleValue, seconds.isFinite, seconds > 0 {
            return Date(timeIntervalSince1970: seconds)
        }
        guard let text = value.stringValue else { return nil }
        do {
            return try Date.ISO8601FormatStyle(includingFractionalSeconds: true).parse(text)
        } catch {
            do {
                return try Date.ISO8601FormatStyle().parse(text)
            } catch {
                // Invalid optional history metadata must not drop the message.
                return nil
            }
        }
    }

    nonisolated internal static func parseHistoryMessages(_ rawMessages: [[String: AnyCodable]]) -> [ChatMessage] {
        var messages: [ChatMessage] = []
        var currentAuthoredRow: Int?
        var replyIndices: [Int: Int] = [:]
        var runsByAuthoredRow: [Int: [AttachedRun]] = [:]
        var currentToolCalls: [ToolCallRecord] = []
        var lastReplyInTurn: Int?
        func flushToolCalls() {
            guard !currentToolCalls.isEmpty else { return }
            if let lastReplyInTurn {
                messages[lastReplyInTurn].toolCalls.append(contentsOf: currentToolCalls)
            } else {
                var activity = ChatMessage(role: .assistant, content: "", status: "complete")
                activity.toolCalls = currentToolCalls
                messages.append(activity)
            }
            currentToolCalls.removeAll()
        }
        /// Older history entries carry no tool_call_id, so the id is synthesized — and
        /// it must be UNIQUE, because it becomes SwiftUI's `ForEach` identity in
        /// the tool trail. It used to be `hist_\(messages.count)`, which does not
        /// change across a run of consecutive tool entries: every tool in a turn
        /// got the same id and they all landed in ONE message's `toolCalls`. A
        /// resumed session then logged hundreds of "the ID hist_3 occurs multiple
        /// times within the collection, this will give undefined results!" and
        /// SwiftUI rebuilt rows instead of diffing them — CALayer insert storms
        /// that pinned the main thread (watchdog: 21 hangs, 275–647ms, one
        /// 95%-busy storm) for as long as the transcript stayed on screen. A
        /// monotonic counter is the whole fix.
        var toolSequence = 0

        for raw in rawMessages {
            guard raw["display_kind"]?.stringValue != "hidden",
                  let roleStr = raw["role"]?.stringValue else { continue }

            switch roleStr {
            case "user":
                let text = raw["text"]?.stringValue ?? ""
                guard !text.isEmpty else { continue }
                if raw["display_kind"]?.stringValue != "steer" {
                    flushToolCalls()
                    lastReplyInTurn = nil
                    if case .int(let rowID) = raw["row_id"], rowID > 0 {
                        currentAuthoredRow = rowID
                    } else {
                        currentAuthoredRow = nil
                    }
                }
                messages.append(ChatMessage(role: .user, content: text, sentAt: historyTimestamp(raw)))

            case "assistant":
                // Fall back to a preview field if the gateway omitted full text
                // (some history responses are preview-only). mergeHistory then
                // upgrades this to the full local content when available.
                let text = raw["text"]?.stringValue ?? raw["preview"]?.stringValue ?? ""
                guard !text.isEmpty else { continue }
                if lastReplyInTurn != nil { flushToolCalls() }
                var message = ChatMessage(role: .assistant, content: text, status: "complete", sentAt: historyTimestamp(raw))
                message.attachments = MediaParser.extractAttachments(from: text)
                if let currentAuthoredRow {
                    replyIndices[currentAuthoredRow] = messages.count
                }
                lastReplyInTurn = messages.count
                messages.append(message)
                flushToolCalls()

            case "tool":
                let name = raw["name"]?.stringValue ?? "tool"
                if name == "delegate_task",
                   case .int(let parentRowID) = raw["parent_turn_row_id"], parentRowID == currentAuthoredRow,
                   case .array(let links) = raw["attached_runs"] {
                    restoreWorkerLinks(links, into: &runsByAuthoredRow[parentRowID, default: []])
                }
                let context = raw["context"]?.stringValue
                let toolID = "hist_\(toolSequence)"
                toolSequence += 1
                currentToolCalls.append(ToolCallRecord(
                    id: toolID,
                    name: name,
                    context: context,
                    summary: context,
                    isComplete: true
                ))

            default:
                break
            }
        }

        flushToolCalls()

        // The authored row is the join key; render once under the last visible reply in that turn.
        for (rowID, runs) in runsByAuthoredRow {
            if let index = replyIndices[rowID] {
                messages[index].attachedRuns = runs
            }
        }
        return messages
    }

    /// Persisted links identify the child conversation, not its lifecycle.
    nonisolated private static func restoreWorkerLinks(_ links: [AnyCodable], into runs: inout [AttachedRun]) {
        var seen = Set(runs.map(\.id))
        for link in links {
            guard runs.count < 64 else { break }
            guard case .dictionary(let fields) = link,
                  case .int(let index) = fields["task_index"], index >= 0,
                  let id = fields["subagent_id"]?.stringValue, !id.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
                  let childID = fields["child_session_id"]?.stringValue,
                  !childID.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
                  seen.insert(id).inserted else { continue }
            runs.append(AttachedRun(id: id, childSessionID: childID, status: .unknown))
        }
    }

    // MARK: - User Input

    // MARK: Media Attachments

    /// Add an image file to pending attachments for the next message.
    func addAttachment(path: String) {
        let thumbnail = MediaAttachment.generateThumbnail(for: path)
        let attachment = MediaAttachment(path: path, thumbnailData: thumbnail)
        pendingAttachments.append(attachment)
    }

    /// Remove a pending attachment.
    func removeAttachment(_ attachment: MediaAttachment) {
        pendingAttachments.removeAll { $0.id == attachment.id }
    }

    /// Remove all pending attachments.
    func clearAttachments() {
        pendingAttachments.removeAll()
    }

    /// Seed an offscreen turn before sending so even tool-less or fast replies
    /// find their own assistant shell without changing the visible conversation.
    internal func submitPrivateRoot(_ text: String, runtimeID: String, using client: any AgentBackend,
                                    sentAt: Date? = Date(), appliedModel: String? = nil) async throws {
        guard gatewayClient === client, case .connected = client.connectionState else {
            throw GatewayError.notConnected
        }
        let switchFence = sessionSwitchGeneration
        let key = displaySessionID(for: runtimeID)
        let root = ChatMessage(role: .user, content: text, sentAt: sentAt)
        let reply = ChatMessage(role: .assistant, content: "", isStreaming: true)
        privateThreadSessions.insert(key)
        freshThreadRuntimes.insert(runtimeID)
        mutateSessionState(for: runtimeID) { state in
            state.messages = [root, reply]
            state.sessionTitle = String(text.prefix(60))
            state.isSessionReady = true
            state.isStreaming = true
            state.streamingMessageID = reply.id
            state.currentModel = appliedModel ?? ""
        }
        ChatHistoryStore.shared.saveMessages([root], forSession: key)
        await applyEphemeralPrompt(for: runtimeID, using: client)
        if appliedModel == nil { await applyDefaultModel(for: runtimeID, using: client) }
        guard gatewayClient === client, freshThreadRuntimes.contains(runtimeID),
              case .connected = client.connectionState else { throw GatewayError.notConnected }
        do {
            try await client.submitPrompt(sessionID: runtimeID, text: text)
        } catch {
            // A late failure belongs to this turn, not whichever tab is selected now.
            if gatewayClient === client,
               sessionStates[displaySessionID(for: runtimeID)]?.streamingMessageID == reply.id {
                applySessionEvent(.error(message: "Couldn’t send this message. Check the connection before trying again."),
                                  to: runtimeID)
            }
            throw error
        }
        if switchFence == sessionSwitchGeneration, sessionID == runtimeID { needsGatewayResume = false }
    }

    internal func selectPrivateThread(key: String, freshRuntime: String?) async -> Bool {
        privateThreadSessions.insert(key)
        let generation = beginSwitchToSession(key: key)
        if let freshRuntime, freshThreadRuntimes.contains(freshRuntime), sessionID == freshRuntime,
           isStreaming || key == freshRuntime {
            needsGatewayResume = false
            return true
        }
        return await resumeSession(key: key, generation: generation)
    }

    internal func invalidatePrivateThreadSelection() { sessionSwitchGeneration += 1 }

    /// Configure the specific runtime before its first prompt or a thread follow-up.
    internal func configurePrivateThreadModel(_ choice: PrivateChatModelChoice, runtimeID: String,
                                              using client: GatewayClient, confirmed: Bool) async throws -> ModelSwitchOutcome {
        try await client.switchModel(choice.id, provider: choice.provider,
                                     sessionID: runtimeID, confirm: confirmed, sessionOnly: true)
    }

    internal func switchPrivateThreadModel(_ choice: PrivateChatModelChoice, expectedKey: String,
                                           confirmed: Bool) async throws -> ModelSwitchOutcome {
        guard let runtime = sessionID, displaySessionID(for: runtime) == expectedKey,
              isSessionReady, !isStreaming, let client = gatewayClient as? GatewayClient,
              case .connected = client.connectionState else { throw GatewayError.notConnected }
        let outcome = try await configurePrivateThreadModel(choice, runtimeID: runtime, using: client, confirmed: confirmed)
        guard gatewayClient === client, displaySessionID(for: runtime) == expectedKey else {
            throw GatewayError.notConnected
        }
        if !outcome.confirmRequired {
            mutateSessionState(for: runtime) { $0.currentModel = outcome.value.isEmpty ? choice.id : outcome.value }
        }
        return outcome
    }

    /// Read only the transcript already held for this private thread. Search
    /// must never resume a session, touch the disk cache or change selection.
    internal func cachedPrivateThreadMessages(for key: String) -> [ChatMessage] {
        let displayID = displaySessionID(for: key)
        guard privateThreadSessions.contains(displayID) else { return [] }
        if let sessionID, displaySessionID(for: sessionID) == displayID, isSessionReady { return messages }
        return sessionStates[displayID]?.messages ?? []
    }

    internal func privateThreadActivity(expectedKey: String) -> PrivateThreadActivity? {
        guard let sessionID, displaySessionID(for: sessionID) == expectedKey,
              privateThreadSessions.contains(expectedKey) else { return nil }
        return PrivateThreadActivity(messages: messages, tools: isStreaming ? Array(activeToolCalls.values) : [],
                                     streamingMessageID: isStreaming ? streamingMessageID : nil, live: isStreaming)
    }

    internal var supportsPrivateBusyReplies: Bool { gatewayClient is any PrivateThreadBusyBackend }
    private var privateBusyRequests: Set<String> = []

    internal func submitPrivateBusyReply(_ draft: String, expectedKey: String,
                                         action: PrivateThreadBusyAction) async throws -> PrivateThreadBusyReceipt {
        guard let runtime = sessionID, displaySessionID(for: runtime) == expectedKey,
              let client = gatewayClient as? any PrivateThreadBusyBackend,
              case .connected = client.connectionState, !needsGatewayResume else {
            throw GatewayError.notConnected
        }
        guard isStreaming, !isStopping else {
            throw GatewayError.invalidResponse("The response is no longer running")
        }
        let text = draft.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty, privateBusyRequests.insert(runtime).inserted else {
            throw GatewayError.invalidResponse("No new busy reply to send")
        }
        defer { privateBusyRequests.remove(runtime) }
        // Let the gateway own both operations. A queued turn arrives through
        // message.start/history, not a second optimistic assistant shell.
        return try await client.submitBusyReply(sessionID: runtime, text: text, action: action)
    }

    internal func submitPrivateReply(expectedKey: String, onAccepted: () -> Void = {}) async {
        guard let sessionID, displaySessionID(for: sessionID) == expectedKey,
              let client = gatewayClient, case .connected = client.connectionState else { return }
        privateThreadSessions.insert(expectedKey)
        await submitPrompt(privateThreadKey: expectedKey, onAccepted: onAccepted)
    }

    /// Send the current input text as a prompt.
    internal func submitPrompt() async { await submitPrompt(privateThreadKey: nil) }

    private func submitPrompt(privateThreadKey: String?, onAccepted: () -> Void = {}) async {
        var text = inputText.trimmingCharacters(in: .whitespacesAndNewlines)
        let attachments = pendingAttachments

        // ── /brief: one-message direct-style override ──
        // Strips the command and appends a style note to just this prompt,
        // leaving the session's response style untouched.
        var briefOverride = false
        if privateThreadKey == nil, text.hasPrefix("/brief") {
            briefOverride = true
            text = text.dropFirst("/brief".count).trimmingCharacters(in: .whitespacesAndNewlines)
            guard !text.isEmpty else {
                self.error = "Usage: /brief <your question>"
                return
            }
        }
        // Allow submit if there is text OR pending attachments
        guard (!text.isEmpty || !attachments.isEmpty),
              let client = gatewayClient, let sid = sessionID else { return }
        guard !isStreaming && !isStopping else {
            log.info("ChatViewModel submitPrompt ignored while streaming/stopping")
            return
        }

        // ── Curriculum Detection ──
        // Checked before /quiz so the longer command isn't shadowed by a prefix
        // match, and so the course prompt (not the raw text) reaches the agent.
        if privateThreadKey == nil, text.hasPrefix("/curriculum") {
            let topic = text.dropFirst("/curriculum".count).trimmingCharacters(in: .whitespaces)
            guard !topic.isEmpty else {
                self.error = "Usage: /curriculum <topic>"
                return
            }

            inputText = ""
            pendingAttachments = []
            isStreaming = true

            let userMessage = ChatMessage(role: .user, content: "/curriculum \(topic)")
            messages.append(userMessage)

            if messages.filter({ $0.role == .user }).count == 1 {
                sessionTitle = "Course: \(String(topic.prefix(40)))"
            }

            saveHistory()
            snapshotCurrentSessionState()

            let assistantMessage = ChatMessage(role: .assistant, content: "", isStreaming: true)
            streamingMessageID = assistantMessage.id
            streamStartDate = Date()
            messages.append(assistantMessage)
            snapshotCurrentSessionState()

            do {
                try await client.submitPrompt(sessionID: sid, text: Self.curriculumPrompt(topic: topic))
            } catch {
                log.error("Curriculum prompt submission failed: \(error.localizedDescription)")
                self.error = error.localizedDescription
                finishStreaming(status: "error")
            }
            return
        }

        // ── Quiz Mode Detection ──
        if privateThreadKey == nil, text.hasPrefix("/quiz") {
            let quizParts = text.dropFirst(5).trimmingCharacters(in: .whitespaces)
            guard !quizParts.isEmpty else {
                self.error = "Usage: /quiz <topic> [questionCount]"
                return
            }
            // Parse optional question count: /quiz ML 10
            let components = quizParts.split(separator: " ", omittingEmptySubsequences: true)
            let questionCount: Int
            let topic: String
            if let last = components.last, let count = Int(last), count > 0 {
                questionCount = count
                topic = components.dropLast().joined(separator: " ")
            } else {
                questionCount = 5
                topic = quizParts
            }
            guard !topic.isEmpty else {
                self.error = "Usage: /quiz <topic> [questionCount]"
                return
            }

            inputText = ""
            pendingAttachments = []
            isStreaming = true
            awaitingQuizResponse = true
            quizTopic = topic
            lastQuizPrompt = """
                Generate a \(questionCount)-question multiple choice quiz about \(topic).
                Return ONLY valid JSON: {"questions":[{"q":"...","options":["A) ...","B) ...","C) ...","D) ..."],"correct":"A","explanation":"..."}]}
                """

            // Add user message
            let userMessage = ChatMessage(role: .user, content: "/quiz \(topic)")
            messages.append(userMessage)

            let isFirstMessage = messages.filter({ $0.role == .user }).count == 1
            if isFirstMessage {
                sessionTitle = "Quiz: \(String(topic.prefix(40)))"
            }

            saveHistory()
            snapshotCurrentSessionState()

            // Prepare streaming assistant message
            let assistantMessage = ChatMessage(role: .assistant, content: "", isStreaming: true)
            streamingMessageID = assistantMessage.id
            streamStartDate = Date()
            messages.append(assistantMessage)
            snapshotCurrentSessionState()

            // Send the quiz prompt instead of the raw user text
            do {
                try await client.submitPrompt(sessionID: sid, text: lastQuizPrompt)
            } catch {
                log.error("Quiz prompt submission failed: \(error.localizedDescription)")
                self.error = error.localizedDescription
                finishStreaming(status: "error")
                awaitingQuizResponse = false
            }
            return
        }

        var targetID = sid
        if needsGatewayResume, let sid = sessionID {
            let key = displaySessionID(for: sid)
            log.info("Auto-resume before submit: key=\(key)")
            let generation = beginSwitchToSession(key: key)
            let resumed = await resumeSession(key: key, generation: generation)
            guard generation == sessionSwitchGeneration, gatewayClient === client else { return }
            if resumed, let resumedID = sessionID {
                targetID = resumedID
                needsGatewayResume = false
            } else if privateThreadKey != nil {
                self.error = "Reconnect to this thread before sending a reply."
                return
            } else if case .connected = client.connectionState {
                // The resume failed on a LIVE socket, so "connection lost" is a
                // guess — and a wrong one for a session the gateway can't
                // resume by this key (a fresh session is keyed by its short
                // runtime hex until a `session.title` event resolves the
                // database ID `session.resume` expects). Refusing to send here
                // dropped the prompt and blamed the transport. Send it and let
                // `prompt.submit` report the real failure if there is one.
                log.info("Resume failed but socket is connected — submitting anyway")
                self.error = nil
            } else {
                self.error = "Session connection lost. Please try again."
                return
            }
        }

        guard privateThreadKey == nil || !isStreaming else { return }
        inputText = ""
        pendingAttachments = []
        isStreaming = true
        onAccepted()
        // Agent-loaded skills are per-turn: the previous turn's dynamic loads
        // are already stamped onto its message, and carrying them forward would
        // claim this turn read a skill it hasn't.
        loadedSkills = []

        // Add user message to conversation (with attachments), recording the
        // skills attached when it was sent — the prompt carries their SKILL.md,
        // so this is what the user chose for this turn.
        var userMessage = ChatMessage(
            role: .user,
            content: text,
            userAttachments: attachments
        )
        userMessage.skills = activeSkills.map(TurnSkillRecord.attached)
        messages.append(userMessage)

        // Auto-title from first user message
        let isFirstMessage = messages.filter({ $0.role == .user }).count == 1
        if isFirstMessage {
            sessionTitle = text.isEmpty
                ? "Image chat"
                : String(text.prefix(60))
            CelebrationManager.shared.onFirstMessage(sessionID: sid)
        }

        // Persist user message immediately
        saveHistory()
        snapshotCurrentSessionState()

        // Prepare streaming assistant message
        let assistantMessage = ChatMessage(
            role: .assistant,
            content: "",
            isStreaming: true
        )
        streamingMessageID = assistantMessage.id
        streamStartDate = Date()
        messages.append(assistantMessage)
        snapshotCurrentSessionState()

        do {
            var promptParts: [String] = []

            for attachment in attachments {
                // Each attachment is best-effort: a single failure must never
                // abort the whole message send (it used to throw out of the
                // loop and the prompt was lost). Failures are logged and the
                // attachment is skipped instead.
                if let part = await ingestAttachment(attachment, client: client, sessionID: sid) {
                    promptParts.append(part)
                }
            }

            var promptText: String
            if !promptParts.isEmpty && !text.isEmpty {
                promptText = text + "\n\n" + promptParts.joined(separator: "\n\n")
            } else if !promptParts.isEmpty {
                promptText = promptParts.joined(separator: "\n\n")
            } else {
                promptText = text
            }

            if briefOverride {
                promptText += "\n\n" + ResponseStyle.briefOverridePreamble
            }

            log.info("Submitting prompt with \(attachments.count) attachments, text length: \(promptText.count)")
            let promptWithSkills = skillPreamble() + promptText
            // A spoken back-and-forth is a conversation, not an action request:
            // route conversation-mode turns through the tool-less chat path
            // (plain completion, no tool loop) so replies come back fast. Typed
            // prompts and one-shot dictation keep the full tool-enabled agent.
            // Backends without a chat path fall back to a normal turn.
            try await client.submitPrompt(sessionID: targetID, text: promptWithSkills,
                                          chatMode: privateThreadKey == nil && isConversationActive)
            // The gateway accepted a prompt for this session, so it is live and
            // registered — don't re-run the resume gate on the next turn.
            if gatewayClient === client, sessionID == targetID { needsGatewayResume = false }
        } catch {
            log.error("Submit failed: \(error.localizedDescription)")
            guard gatewayClient === client,
                  sessionStates[displaySessionID(for: targetID)]?.streamingMessageID == assistantMessage.id else { return }
            if sessionID == targetID {
                self.error = error.localizedDescription
                finishStreaming(status: "error")
            } else {
                applySessionEvent(.error(message: "Couldn’t send this reply."), to: targetID)
            }
        }
    }

    // MARK: - Voice Recording

    /// Start VAD-bounded voice recording. The gateway captures audio, runs
    /// STT, and emits a `voice.transcript` event which is auto-submitted.
    internal func startVoiceRecording() async {
        if await startLocalVoiceRecordingIfEnabled() { return }
        guard let client = gatewayClient else { return }
        guard !isVoiceRecording else { return }
        do {
            _ = try await client.voiceToggle(action: "on")
            try await client.voiceRecord(action: "start")
            // voice.status event will set isVoiceRecording = true when the
            // gateway confirms recording state.
        } catch {
            log.error("Voice recording start failed: \(error.localizedDescription)")
            self.error = "Voice recording failed to start"
        }
    }

    /// Route the mic button to on-device transcription when the user enabled it
    /// on a supported build. Returns true when it took over, so the gateway path
    /// is skipped. The final transcript arrives via `onFinalTranscript` and is
    /// submitted exactly like a gateway `voice.transcript`.
    internal func startLocalVoiceRecordingIfEnabled() async -> Bool {
        guard localVoiceService.isEnabledAndAvailable else { return false }
        guard !isVoiceRecording else { return true }
        // A single tap honors the Conversation-mode setting; a deliberate
        // double-tap (see `startVoiceConversation`) forces it on for the session.
        await beginLocalCapture(conversation: localVoiceService.conversationMode)
        return true
    }

    /// Start a hands-free conversation on demand — the double-tap entry point —
    /// regardless of the Conversation-mode setting. Lets the user drop into a
    /// spoken back-and-forth about a response without visiting Settings first.
    internal func startVoiceConversation() async {
        guard localVoiceService.isEnabledAndAvailable else { return }
        guard !isConversationActive else { return }
        // Abandon any one-shot capture already in flight so the double-tap
        // cleanly upgrades it into a conversation.
        if isVoiceRecording {
            await localVoiceService.cancel()
            isVoiceRecording = false
        }
        await beginLocalCapture(conversation: true)
    }

    /// Wire the transcript callbacks and open the mic. Shared by the one-shot
    /// and conversation entry points. A conversation opens a *continuous*
    /// capture (mic stays live across turns) so the exchange is truly hands-free
    /// and the user can talk over a reply; a one-shot capture stops at
    /// end-of-utterance as before.
    private func beginLocalCapture(conversation: Bool) async {
        if conversation {
            isConversationActive = true
            isBargingIn = false
            // A conversation is a *spoken* exchange — make sure replies are read
            // back, otherwise there's nothing to converse with.
            conversationSpeaker.isEnabled = true
        }
        localVoiceService.onFinalTranscript = { [weak self] text in
            Task { @MainActor in await self?.submitLocalVoiceTranscript(text) }
        }
        localVoiceService.onPartialTranscript = { [weak self] text in
            Task { @MainActor in self?.handleLocalVoicePartial(text) }
        }
        localVoiceService.onAudioLevel = { [weak self] level in
            self?.updateVoiceLevel(level)
        }
        inputText = ""
        voiceMeter.reset()
        isVoiceRecording = true
        if conversation {
            await localVoiceService.startConversation()
        } else {
            await localVoiceService.start()
        }
    }

    /// Mirror the live partial into the composer, and — in a conversation —
    /// detect a barge-in: the user talking while a reply is still streaming or
    /// being spoken. That cancels the in-flight turn and stops playback so the
    /// new utterance supersedes it. `isBargingIn` collapses the many partials of
    /// one interruption into a single cancel.
    private func handleLocalVoicePartial(_ text: String) {
        inputText = text
        guard isConversationActive, !isBargingIn else { return }
        guard !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return }
        guard isStreaming || isLocalStreaming || speechStatus.isSpeaking else { return }
        isBargingIn = true
        // In a local discussion there is no gateway turn to interrupt — the things
        // to stop are the on-device generation and the voice reading it. The
        // speaker is stopped explicitly because a finished reply is still being
        // read long after there is any generation left to cancel.
        if localDiscussion != nil {
            cancelLocalReply()
            conversationSpeaker.stop()
        } else {
            Task { await interrupt() }
        }
    }

    /// Fold each raw per-buffer mic level into `voiceLevel`. An exponential
    /// moving average tames the ~10 Hz buffer jitter so the orb pulses smoothly
    /// with the voice instead of strobing.
    private func updateVoiceLevel(_ raw: Float) {
        voiceMeter.fold(raw)
    }

    /// Submit an on-device transcript as the user's prompt, mirroring the
    /// gateway `voice.transcript` handler. In a conversation the mic stays open
    /// (continuous capture), so recording is not stopped and an empty utterance
    /// simply keeps listening; a one-shot dictation stops here.
    internal func submitLocalVoiceTranscript(_ text: String) async {
        isBargingIn = false
        if !isConversationActive { isVoiceRecording = false }
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else {
            inputText = ""
            return
        }
        inputText = trimmed
        // An open local discussion is the sink for spoken input: the whole point
        // is that these turns cost nothing and never touch the session.
        if localDiscussion != nil {
            await handleDiscussionUtterance(trimmed)
            return
        }
        await submitPrompt()
    }

    /// Called when a reply completes (`messageComplete`). With continuous
    /// capture the mic never closed, so the next utterance is already being
    /// listened for — there's nothing to reopen. Just clear the barge-in latch
    /// in case a turn ended without one.
    internal func handleConversationResponseComplete() {
        guard isConversationActive else { return }
        isBargingIn = false
    }

    /// End a hands-free conversation: silence any spoken reply, abandon the
    /// current capture without submitting, and return the mic to idle.
    internal func endConversation() async {
        isConversationActive = false
        isBargingIn = false
        isVoiceRecording = false
        voiceMeter.reset()
        conversationSpeaker.stop()
        // A local discussion only exists as a spoken exchange, so closing the mic
        // closes it too rather than leaving it open with no way to talk. It stays
        // resumable — the mic going away is not the user disowning the exchange.
        if localDiscussion != nil { await setAsideLocalDiscussion() }
        await localVoiceService.cancel()
    }

    // MARK: - Local discussion

    /// Open a spoken side-discussion about one assistant reply, running entirely
    /// on this machine.
    ///
    /// This is the "Reply A, B, or C" case: instead of having the whole answer
    /// read at you, you talk it over — for free, with no gateway turn and nothing
    /// added to the transcript — and then hand the conclusion back to the agent
    /// (`handLocalDiscussionToAgent`). Re-opening on the same message resumes the
    /// exchange; opening on a different one starts fresh.
    ///
    /// Hands-free when on-device transcription is available; otherwise the
    /// discussion surface's text field is the input and the reply is still spoken.
    internal func startLocalDiscussion(about message: ChatMessage) async {
        guard localChatService.isEnabledAndAvailable else { return }
        let anchor = message.contentWithoutAttachments.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !anchor.isEmpty else { return }

        if localDiscussion?.id != message.id {
            if localDiscussion != nil { await setAsideLocalDiscussion() }
            localDiscussion = setAsideDiscussions[message.id]?.resuming() ?? LocalDiscussion(
                anchorID: message.id,
                anchorText: anchor,
                options: LocalDiscussion.detectOptions(in: anchor),
                briefing: currentBriefing()
            )
        }
        await openDiscussionSurface()
    }

    /// Open a discussion with no reply to anchor to — the composer's own discuss
    /// button.
    ///
    /// This is the forward-facing direction: talk through what you are about to
    /// ask for before spending a gateway turn on it. Whatever is in the composer
    /// comes along as the draft, and an empty composer is a perfectly good start —
    /// "what are we working on today?" is answered from the session briefing.
    /// Re-tapping resumes the open discussion instead of restarting it, which also
    /// keeps the engine's KV cache warm.
    internal func startLocalDiscussion() async {
        guard localChatService.isEnabledAndAvailable else { return }
        // An anchored discussion is about something else entirely; don't quietly
        // fold the composer's draft into it.
        if localDiscussion?.isAnchored == true { await setAsideLocalDiscussion() }
        if localDiscussion == nil {
            let draft = inputText.trimmingCharacters(in: .whitespacesAndNewlines)
            localDiscussion = resumableComposerDiscussion(draft: draft) ?? LocalDiscussion(
                anchorID: composerDiscussionID,
                draftText: draft,
                briefing: currentBriefing()
            )
        }
        await openDiscussionSurface()
    }

    /// The set-aside composer discussion, when picking it back up is what the user
    /// means. A composer whose text has changed since is a different ask, so that
    /// starts fresh rather than answering about a draft that's no longer there.
    private func resumableComposerDiscussion(draft: String) -> LocalDiscussion? {
        guard let kept = setAsideDiscussions[composerDiscussionID], !kept.turns.isEmpty else { return nil }
        guard draft.isEmpty || draft == kept.draftText else { return nil }
        return kept.resuming()
    }

    /// Load the model and open the mic. Shared by both entry points.
    private func openDiscussionSurface() async {
        // Start the (possibly multi-gigabyte) load now so the first question isn't
        // also waiting on weights.
        localChatService.prepare()
        conversationSpeaker.isEnabled = true
        if localVoiceService.isEnabledAndAvailable, !isVoiceRecording {
            await beginLocalCapture(conversation: true)
        }
    }

    /// Digest the other sessions for the local model. Read at open time rather
    /// than kept live: the instructions are held constant for the whole exchange
    /// so the engine can reuse one chat session.
    private func currentBriefing() -> LocalDiscussionBriefing {
        LocalDiscussionBriefing.build(
            from: recentSessionsProvider(),
            currentSessionID: currentSessionID
        )
    }

    /// Ask the local model something typed rather than spoken — the fallback path
    /// on builds without on-device transcription, and the way to correct a
    /// mis-transcribed question.
    internal func submitLocalDiscussionInput(_ text: String) async {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, localDiscussion != nil else { return }
        await handleDiscussionUtterance(trimmed)
    }

    /// Route one thing the user said inside an open discussion.
    ///
    /// "Okay, let's submit" is not a question for the local model — it is the end
    /// of the conversation and the start of the real turn. Catching it here is what
    /// lets a hands-free discussion finish hands-free, instead of asking the user to
    /// stop talking and find a button at the exact moment they have decided what
    /// they want. Anything else is another free local turn.
    ///
    /// Only once there is an exchange to hand over: before that, "go" is far more
    /// likely to be the start of a thought than the end of one.
    private func handleDiscussionUtterance(_ trimmed: String) async {
        guard let discussion = localDiscussion else { return }
        // The conversation is over once the write-up starts. Anything the mic hears
        // now — the tail of the user's own sentence, the room — would otherwise
        // start a second generation against the same engine while the prompt is
        // being written, and the handoff would lose the race to it.
        guard !isDraftingHandoff else {
            inputText = ""
            return
        }
        guard discussion.hasExchange, LocalDiscussionCloseOut.isCloseOut(trimmed) else {
            await respondLocally(to: trimmed)
            return
        }
        inputText = ""
        await handLocalDiscussionToAgent()
    }

    /// Generate one local reply, streaming it into the discussion and out through
    /// the synthesizer as it arrives.
    private func respondLocally(to prompt: String) async {
        guard var discussion = localDiscussion else { return }
        cancelLocalReply()
        discussion.turns.append(LocalDiscussionTurn(role: .user, text: prompt))
        let replyID = UUID()
        discussion.turns.append(LocalDiscussionTurn(id: replyID, role: .assistant, text: "", isStreaming: true))
        localDiscussion = discussion
        inputText = ""
        isLocalStreaming = true

        // Instructions are computed once and held constant for the exchange: the
        // engine reuses its chat session (and KV cache) while they match.
        let instructions = discussion.instructions()
        let task = Task { [weak self] in
            guard let self else { return }
            let result = await self.localChatService.respond(instructions: instructions, to: prompt) { [weak self] delta in
                self?.appendLocalDelta(delta, turnID: replyID)
            }
            self.finishLocalReply(result, turnID: replyID)
        }
        localReplyTask = task
        await task.value
        if localReplyTask == task { localReplyTask = nil }
    }

    private func appendLocalDelta(_ delta: String, turnID: UUID) {
        guard var discussion = localDiscussion,
              let index = discussion.turns.firstIndex(where: { $0.id == turnID }) else { return }
        discussion.turns[index].text += delta
        localDiscussion = discussion
        // Sentence-by-sentence while it generates, when the user has that on;
        // otherwise the whole reply is spoken once it lands (`finishLocalReply`).
        if conversationSpeaker.speaksWhileStreaming {
            conversationSpeaker.streamDelta(delta, messageID: turnID)
        }
    }

    private func finishLocalReply(_ result: Result<String, Error>, turnID: UUID) {
        isLocalStreaming = false
        isBargingIn = false
        guard var discussion = localDiscussion,
              let index = discussion.turns.firstIndex(where: { $0.id == turnID }) else { return }
        discussion.turns[index].isStreaming = false
        switch result {
        case .success(let reply):
            // The cleaned full reply is authoritative: a reasoning block split
            // across deltas can only be resolved once the stream has ended.
            discussion.turns[index].text = reply
            if conversationSpeaker.speaksWhileStreaming {
                conversationSpeaker.finishStreaming(messageID: turnID)
            } else {
                conversationSpeaker.speak(reply)
            }
        case .failure:
            // A reply cut off by barge-in keeps what was said; one that produced
            // nothing leaves no empty bubble behind (the service holds the error).
            if discussion.turns[index].text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                discussion.turns.remove(at: index)
            }
        }
        localDiscussion = discussion
    }

    /// Stop an in-flight local reply, keeping the discussion open.
    private func cancelLocalReply() {
        guard localReplyTask != nil || isLocalStreaming else { return }
        localReplyTask?.cancel()
        localReplyTask = nil
        isLocalStreaming = false
        conversationSpeaker.stop()
    }

    /// Take the discussion's conclusion forward: the local model writes up the ask,
    /// and that goes to the agent as a real turn.
    ///
    /// This is the output the conversation exists to produce. Both directions
    /// submit — anchored to a reply and started from the composer alike — because
    /// "okay, let's submit" has to actually continue the session; a prompt parked
    /// in the composer waiting for a keystroke is not a conclusion. The exchange
    /// travels with the ask as its reasoning.
    ///
    /// The hands-free conversation ends here rather than staying open for the
    /// reply, for two reasons that are really one: this turn is *work*, not chat.
    /// A conversation-mode turn is routed through the gateway's tool-less path
    /// (`submitPrompt`), which would have the agent answer the ask instead of
    /// carrying it out; and an open mic during an agentic turn treats the next
    /// cough as a barge-in and interrupts the agent mid-task.
    ///
    /// The discussion is set aside rather than deleted, so the thread is still there
    /// to pick up after the agent has replied.
    internal func handLocalDiscussionToAgent() async {
        guard localDiscussion?.hasExchange == true, !isDraftingHandoff else { return }
        // Whatever the local model was still saying is now beside the point; the
        // next thing to be read aloud is the agent's reply. Read the exchange back
        // after cancelling, so a half-spoken reply is carried as far as it got.
        cancelLocalReply()
        guard let discussion = localDiscussion else { return }

        isDraftingHandoff = true
        let drafting = Task { [weak self] () -> String? in
            guard let self else { return nil }
            return await self.draftHandoffAsk(for: discussion)
        }
        handoffDraftTask = drafting
        let ask = await drafting.value
        handoffDraftTask = nil
        isDraftingHandoff = false
        // The user closed the discussion while the write-up was running, which
        // cancelled it. Their tap wins — nothing is submitted.
        guard localDiscussion?.id == discussion.id else { return }

        let prompt = discussion.handoffPrompt(ask: ask)
        // Closing the conversation sets the discussion aside with it; without a mic
        // there is only the discussion to put away.
        if isConversationActive {
            await endConversation()
        } else {
            await setAsideLocalDiscussion()
        }
        inputText = prompt
        // The surface the user was talking into is gone; the cursor goes back to
        // the composer for whatever comes after the agent's reply.
        refocusInput += 1
        await submitPrompt()
    }

    /// Ask the local model for the instruction the exchange arrived at, or nil when
    /// it declined or the generation failed — in which case the handoff falls back
    /// to the raw transcript rather than losing the conversation.
    ///
    /// Deliberately silent: the deltas go nowhere and no turn is appended. This is
    /// the model writing rather than talking, and hearing the prompt read aloud
    /// while the real turn is being submitted would be noise.
    private func draftHandoffAsk(for discussion: LocalDiscussion) async -> String? {
        let result = await localChatService.respond(
            instructions: discussion.draftingInstructions(),
            to: discussion.draftingPrompt(),
            onDelta: { _ in }
        )
        guard case .success(let raw) = result else { return nil }
        return LocalDiscussion.usableAsk(raw)
    }

    /// Abandon a write-up in progress. Without this, closing the card mid-write-up
    /// would leave a generation running against a discussion nobody is having, and
    /// the surface stuck reading "Writing the prompt…".
    private func cancelHandoffDraft() {
        guard let task = handoffDraftTask else { return }
        handoffDraftTask = nil
        task.cancel()
        isDraftingHandoff = false
    }

    /// Close the discussion and return the mic to the agent. The exchange is kept:
    /// re-opening picks it up where it stopped.
    internal func endLocalDiscussion() async {
        await setAsideLocalDiscussion()
        if isConversationActive { await endConversation() }
    }

    /// Throw the exchange away and start the same discussion over — the only way
    /// out of a conversation that went somewhere the user doesn't want to resume.
    internal func restartLocalDiscussion() async {
        guard let discussion = localDiscussion else { return }
        cancelLocalReply()
        cancelHandoffDraft()
        setAsideDiscussions[discussion.id] = nil
        localDiscussion = LocalDiscussion(
            anchorID: discussion.id,
            anchorText: discussion.anchorText,
            draftText: discussion.draftText,
            options: discussion.options,
            briefing: discussion.briefing
        )
        await localChatService.endSession()
    }

    /// Put the open discussion away without forgetting it — shared by "close", by
    /// re-anchoring onto a different message, and by the handoff.
    ///
    /// Dropping the engine's session here is safe precisely because `resuming()`
    /// re-states the exchange in the prompt: what would otherwise be several
    /// hundred megabytes of KV cache held for a conversation nobody is having.
    private func setAsideLocalDiscussion() async {
        cancelLocalReply()
        cancelHandoffDraft()
        guard let discussion = localDiscussion else { return }
        setAsideDiscussions[discussion.id] = discussion
        localDiscussion = nil
        await localChatService.endSession()
    }

    /// Stop the current voice recording session.
    internal func stopVoiceRecording() async {
        if isConversationActive {
            await endConversation()
            return
        }
        if localVoiceService.isRunning {
            await localVoiceService.stop()
            isVoiceRecording = false
            return
        }
        guard let client = gatewayClient else { return }
        guard isVoiceRecording else { return }
        do {
            try await client.voiceRecord(action: "stop")
            _ = try await client.voiceToggle(action: "off")
            isVoiceRecording = false
        } catch {
            log.error("Voice recording stop failed: \(error.localizedDescription)")
            isVoiceRecording = false
        }
    }

    /// Ingest one attachment and return the prompt fragment representing it, or
    /// nil if the attachment couldn't be ingested (missing/empty/failed upload).
    /// Best-effort by contract: this never throws, so one bad attachment can't
    /// sink the whole message send.
    ///
    /// Routing by type:
    ///   • image    → upload + image.attach (vision analysis on the gateway)
    ///   • document → extract text on-device and embed it inline
    ///   • fallback → upload and reference the server-side path so the agent
    ///                can read it with its own file tools
    private func ingestAttachment(_ attachment: MediaAttachment,
                                  client: any AgentBackend,
                                  sessionID sid: String) async -> String? {
        let path = attachment.path
        let ext = attachment.fileExtension.lowercased()

        // Read off the main actor — attachments can be tens of MB and
        // synchronous file I/O here would beachball the UI.
        let fileData = await Task.detached(priority: .userInitiated) { () -> Data? in
            guard FileManager.default.fileExists(atPath: path) else { return nil }
            return FileManager.default.contents(atPath: path)
        }.value
        guard let fileData, !fileData.isEmpty else {
            log.warning("Attachment file missing or empty, skipping: \(attachment.fileName)")
            return nil
        }

        // Images: existing vision path. image.attach is image-only on the
        // gateway, so only real images go through it.
        if attachment.category == .image {
            let mime = (ext == "jpg" || ext == "jpeg") ? "image/jpeg" : "image/\(ext)"
            do {
                let serverPath = try await client.uploadFile(
                    data: fileData, filename: attachment.fileName, mimeType: mime, sessionID: sid)
                try await client.attachImage(path: serverPath, sessionID: sid)
                return "[Image: \(attachment.fileName)]"
            } catch {
                log.error("Image attach failed for \(attachment.fileName): \(error.localizedDescription)")
                return nil
            }
        }

        // Documents: try on-device text extraction first so the model gets the
        // content directly (no server file-format support required).
        if DocumentTextExtractor.isLikelyExtractable(ext) {
            let extracted = await Task.detached(priority: .userInitiated) { () -> String? in
                DocumentTextExtractor.extractText(path: path, fileExtension: ext)
            }.value
            if let extracted, !extracted.isEmpty {
                log.info("Embedding document inline: \(attachment.fileName), \(extracted.count) chars")
                return "Attached document \"\(attachment.fileName)\":\n\n\(extracted)"
            }
            log.info("On-device extraction yielded nothing for \(attachment.fileName); uploading instead")
        }

        // Fallback: upload the bytes and hand the agent a readable server path.
        let mime = MIMETypeMap[ext] ?? "application/octet-stream"
        do {
            let serverPath = try await client.uploadFile(
                data: fileData, filename: attachment.fileName, mimeType: mime, sessionID: sid)
            return "[The user attached a file \"\(attachment.fileName)\" at \(serverPath) — read it with your file tools if relevant.]"
        } catch {
            log.error("File upload failed for \(attachment.fileName): \(error.localizedDescription)")
            return nil
        }
    }

    /// Interrupt the current agent turn.
    func interrupt() async {
        guard !isStopping else { return }
        // Stop reading an answer the user just cut off.
        TTSService.shared.stop()
        guard let client = gatewayClient, let sid = sessionID else {
            finishStreaming(status: "interrupted")
            await reasoningGraph.finalize()
            return
        }

        let stoppingID = displaySessionID(for: sid)
        stoppingSessions.insert(stoppingID)
        defer { stoppingSessions.remove(stoppingID) }

        // Update the UI immediately. On iOS this avoids the Stop button looking
        // dead while the gateway waits for the in-flight turn to unwind.
        finishStreaming(status: "interrupted")

        do {
            try await client.interrupt(sessionID: sid)
        } catch {
            self.error = error.localizedDescription
        }
        await reasoningGraph.finalize()
    }

    /// - Parameter completedTurn: whether a live turn actually ended here. False
    ///   when the gateway drained a `message.complete` for a turn local state had
    ///   already finished — the settle below still has to run (that is what
    ///   unwedges a desynced session), but a turn the user stopped must not fire
    ///   the completion celebration or read its answer aloud.
    private func finishStreaming(status: String? = nil, completedTurn: Bool = true) {
        if let msgID = streamingMessageID,
           let idx = messages.firstIndex(where: { $0.id == msgID }) {
            messages[idx].isStreaming = false
            if let status {
                messages[idx].status = status
            }
            if messages[idx].content.isEmpty && status == "interrupted" {
                messages[idx].content = "_Interrupted_"
            }
        }
        activeToolCalls = [:]
        isStreaming = false
        isRemoteTurn = false
        streamingMessageID = nil
        let duration = streamStartDate.map { Date().timeIntervalSince($0) } ?? 0
        streamStartDate = nil
        avatarState = .idle
        saveHistory()
        // Keep sessionStates consistent: the late-event drop guard in
        // applySessionEvent reads state.isStreaming from the snapshot, and a
        // remote messageStart is distinguished from late local frames by it.
        snapshotCurrentSessionState()

        guard completedTurn else { return }

        // Positive reinforcement celebration
        if status == nil || status == "complete" {
            CelebrationManager.shared.onResponseComplete(sessionID: currentSessionID ?? "", duration: duration)
        }

        // Text-to-speech summary
        TTSService.shared.speakLastAssistantMessage(messages)
    }

    /// Force-settle a session whose turn is wedged on `isStreaming` with no way
    /// left to receive its terminal `message.complete`. When the socket dies
    /// mid-turn (the resource-timeout boundary, a dropped or half-open socket
    /// that `verifyLivenessOrReconnect` replaces) the live event stream is lost,
    /// and the completion is emitted into a socket that no longer exists — it is
    /// never redelivered. The turn then spins forever: the sidebar live-dot
    /// stays lit, `SessionUsageBadge` stays blocked behind its `guard
    /// !isStreaming` so no usage/model metadata ever refreshes, and
    /// `submitPrompt`'s own `guard !isStreaming` blocks any new prompt on the
    /// session — it is wedged until relaunch. Settling is safe and
    /// self-correcting: if the turn is in fact still running, the next live
    /// frame re-opens the stream via `GatewayEvent.resumesLiveTurn`.
    ///
    /// Operates on the CACHED state for a background session; the visible
    /// session settles through `finishStreaming`, which drives the published
    /// properties. A no-op unless the cached turn is actually streaming.
    private func finalizeStuckStreamingTurn(displayID: String, status: String) {
        guard var state = sessionStates[displayID], state.isStreaming else { return }
        if let msgID = state.streamingMessageID,
           let idx = state.messages.firstIndex(where: { $0.id == msgID }) {
            state.messages[idx].isStreaming = false
            if state.messages[idx].status == nil {
                state.messages[idx].status = status
            }
        }
        state.isStreaming = false
        state.isRemoteTurn = false
        state.streamingMessageID = nil
        state.activeToolCalls = [:]
        state.avatarState = .idle
        sessionStates[displayID] = state
        publishStreamingSessions()
    }

    /// Settle every wedged streaming turn — the visible session and any
    /// background ones — when the connection has terminally failed and no
    /// further events can arrive. See `finalizeStuckStreamingTurn`.
    private func finalizeAllStuckStreamingTurns(status: String) {
        if isStreaming {
            // completedTurn:false — a turn killed by a dead connection did not
            // "complete", so fire no celebration and read nothing aloud.
            finishStreaming(status: status, completedTurn: false)
        }
        let visible = sessionID.map { displaySessionID(for: $0) }
        for displayID in Array(sessionStates.keys) where displayID != visible {
            finalizeStuckStreamingTurn(displayID: displayID, status: status)
        }
    }

    // MARK: - Remote Attachment Downloads

    /// Download one rendered remote attachment, including attachments restored
    /// from history after their original `message.complete` event has passed.
    /// The attachment chip calls this on appear and retry; live completions also
    /// use it through `prefetchRemoteAttachments()` below.
    internal func downloadRemoteAttachment(attachmentID: UUID) async {
        guard let client = gatewayClient,
              let runtimeID = sessionID else { return }
        let displayID = displaySessionID(for: runtimeID)
        guard let attachment = messages.lazy.flatMap(\.attachments).first(where: { $0.id == attachmentID }),
              case .remote(let url) = attachment.source else { return }
        switch attachment.downloadState {
        case .downloading, .ready:
            return
        case .notStarted, .failed:
            break
        }

        updateAttachmentDownloadState(.downloading(progress: 0), attachmentID: attachmentID, displayID: displayID)
        do {
            let data = try await client.downloadFile(from: url, token: client.apiKey)
            attachment.persistToDisk(data: data)
            updateAttachmentDownloadState(.ready(data: data), attachmentID: attachmentID, displayID: displayID)
        } catch {
            log.error("Attachment download failed for \(attachment.fileName): \(error)")
            updateAttachmentDownloadState(
                .failed(error: error.localizedDescription),
                attachmentID: attachmentID,
                displayID: displayID
            )
        }
    }

    private func updateAttachmentDownloadState(
        _ downloadState: FileAttachment.DownloadState,
        attachmentID: UUID,
        displayID: String
    ) {
        if var state = sessionStates[displayID],
           let messageIndex = state.messages.firstIndex(where: { message in
               message.attachments.contains(where: { $0.id == attachmentID })
           }),
           let attachmentIndex = state.messages[messageIndex].attachments.firstIndex(where: { $0.id == attachmentID }) {
            state.messages[messageIndex].attachments[attachmentIndex].downloadState = downloadState
            sessionStates[displayID] = state
        }
        guard let current = sessionID,
              displaySessionID(for: current) == displayID,
              let messageIndex = messages.firstIndex(where: { message in
                  message.attachments.contains(where: { $0.id == attachmentID })
              }),
              let attachmentIndex = messages[messageIndex].attachments.firstIndex(where: { $0.id == attachmentID })
        else { return }
        messages[messageIndex].attachments[attachmentIndex].downloadState = downloadState
    }

    /// Parse MEDIA: attachments, rewriting any loopback host on remote URLs to
    /// the connected backend's reachable host so delivered PDFs/videos open and
    /// download off-device (agents emit `http://localhost:8642/v1/files/…`).
    private func attachments(from text: String) -> [FileAttachment] {
        MediaParser.extractAttachments(from: text) { [gatewayClient] raw in
            gatewayClient?.resolvedMediaURL(raw) ?? raw
        }
    }

    /// Trigger pre-fetch for any remote attachments in the last assistant message.
    /// Called after message.complete to start downloading files so they're ready
    /// by the time the user taps a chip.
    private func prefetchRemoteAttachments() {
        guard gatewayClient != nil,
              let lastIdx = messages.lastIndex(where: { $0.role == .assistant }) else { return }

        let remoteAttachments = messages[lastIdx].attachments.filter { $0.isRemote }

        for attachment in remoteAttachments {
            guard case .notStarted = attachment.downloadState else { continue }
            log.info("Pre-fetching remote attachment: \(attachment.fileName)")
            Task { [weak self] in
                await self?.downloadRemoteAttachment(attachmentID: attachment.id)
            }
        }
    }

    /// Point `approvalQueue` at a new value and re-derive `pendingApproval` from
    /// it. The two must only ever change together — a head that disagrees with
    /// the queue is exactly the "prompt on screen isn't the one the gateway will
    /// resolve" bug this type exists to prevent.
    private func setApprovalQueue(_ queue: ApprovalQueue) {
        approvalQueue = queue
        pendingApproval = queue.head
    }

    /// Respond to the approval currently on screen.
    ///
    /// The gateway resolves its FIFO queue positionally — `approval.respond`
    /// has no request id, so this necessarily answers the OLDEST pending
    /// approval, which is why the UI only ever shows the head. Pass
    /// `applyToAll` for the "answer everything waiting" path, which maps to the
    /// gateway's `resolve_all` and unblocks every queued agent thread at once.
    internal func respondApproval(choice: String, applyToAll: Bool = false) async {
        guard let client = gatewayClient, let sid = sessionID else { return }
        guard !approvalQueue.isEmpty else { return }

        var queue = approvalQueue
        let answered = applyToAll ? nil : queue.head
        if applyToAll {
            queue.removeAll()
        } else {
            queue.removeHead()
        }
        setApprovalQueue(queue)
        // Session-wide scopes ("session"/"always") allowlist the command pattern
        // on the gateway, but that only auto-approves FUTURE matches — threads
        // already blocked in the queue are waiting on their own events and are
        // not retroactively released. So they stay queued and get asked, rather
        // than being optimistically cleared here.
        do {
            try await client.respondApproval(sessionID: sid, choice: choice, all: applyToAll, requestID: answered?.approvalID)
        } catch {
            self.error = error.localizedDescription
        }
    }

    /// Answer the clarify question on screen. An empty answer skips it. A
    /// server→client request is answered one question at a time through
    /// `clarify.lock`; the next open question of the batch takes its place
    /// until the gateway reports none remaining. A legacy prompt goes through
    /// `clarify.respond` as one answer.
    func respondClarify(answer: String) async {
        guard let client = gatewayClient, let clarify = pendingClarify, let owner = sessionID else { return }
        pendingClarify = nil
        snapshotCurrentSessionState()
        do {
            if clarify.isServerRequest {
                guard let questionID = clarify.questionID else { return }
                let remaining = try await client.lockClarifyAnswer(
                    requestID: clarify.requestID, questionID: questionID, answer: answer.isEmpty ? nil : answer
                )
                // The user may have switched sessions during the round trip: the
                // next question belongs to the session that asked, not whatever is
                // on screen now, and never displaces a prompt that arrived meanwhile.
                if let next = clarify.advanced(remaining: remaining) {
                    mutateSessionState(for: owner) { state in
                        if state.pendingClarify == nil {
                            state.pendingClarify = next
                        }
                    }
                }
            } else {
                try await client.respondClarify(requestID: clarify.requestID, answer: answer)
            }
        } catch {
            self.error = error.localizedDescription
        }
    }

    /// Switch the active session's model via config.set. Optimistic: the
    /// badge updates immediately and session.info confirms (or corrects) it.
    /// The choice also becomes the default for new sessions.
    ///
    /// The gateway may veto instead of applying: an expensive model returns
    /// confirm_required, published as `pendingModelConfirmation` for the UI
    /// to show; confirming resends with the confirmation flag.
    func switchModel(_ model: String, provider: String? = nil, confirmed: Bool = false) async {
        // Record the pick as the new-session default BEFORE any early return.
        // If no session is wired yet (picker used from a fresh chat before
        // session.create lands), the guard below bails — the pick must still
        // stick so applyDefaultModel routes the upcoming session to it
        // instead of silently dropping the user's choice.
        AgentModel.storedDefaultID = model
        guard let client = gatewayClient, let sid = sessionID else {
            currentModel = model
            return
        }
        guard confirmed || AgentModel.normalize(model) != AgentModel.normalize(currentModel) else { return }
        let previousModel = currentModel
        currentModel = model
        snapshotCurrentSessionState()
        do {
            let outcome = try await client.switchModel(model, provider: provider, sessionID: sid, confirm: confirmed)
            if outcome.confirmRequired {
                // Not applied — roll the badge back and surface the gate.
                currentModel = previousModel
                snapshotCurrentSessionState()
                pendingModelConfirmation = ModelSwitchConfirmation(
                    model: model,
                    message: outcome.confirmMessage.isEmpty
                        ? "Switching to \(AgentModel.displayName(for: model)) may be expensive. Continue?"
                        : outcome.confirmMessage,
                    provider: provider
                )
                snapshotCurrentSessionState()
            } else if !outcome.warning.isEmpty {
                self.error = outcome.warning
            }
        } catch {
            currentModel = previousModel
            snapshotCurrentSessionState()
            self.error = "Model switch failed: \(error.localizedDescription)"
        }
    }

    /// Dismiss the visible session's expensive-model gate and persist that
    /// decision so switching away and back cannot resurrect the dialog.
    internal func clearPendingModelConfirmation() {
        pendingModelConfirmation = nil
        snapshotCurrentSessionState()
    }

    /// Fetch the live model inventory for the picker. Errors degrade to the
    /// static catalog silently — the menu must never break over inventory.
    ///
    /// The fetch is per SESSION, not per launch: `model.options` reports the
    /// model *this* session resolves to, and that is the only source for a
    /// session whose model is routed per-turn (its `session.info` reports "" —
    /// see the sessionInfo handler). Caching one catalog for the whole app and
    /// returning early on the next session left every session after the first
    /// showing "No model" forever.
    func refreshModelCatalog(force: Bool = false) async {
        guard let client = gatewayClient else { return }
        let isStaleForSession = modelCatalogSessionID != sessionID
        if let catalog = modelCatalog, !force, !isStaleForSession {
            adoptCatalogModelIfBadgeEmpty(catalog)
            return
        }
        guard !isFetchingModelCatalog else { return }
        isFetchingModelCatalog = true
        defer { isFetchingModelCatalog = false }
        let fetchedFor = sessionID
        do {
            if let catalog = try await client.modelOptions(sessionID: sessionID, refresh: force) {
                // A switch mid-flight makes this answer describe the wrong
                // session — keep the catalog (the inventory is session-agnostic)
                // but don't let its `model` fill another session's badge.
                let stillCurrent = fetchedFor == sessionID
                modelCatalog = catalog
                modelCatalogSessionID = stillCurrent ? fetchedFor : nil
                if stillCurrent {
                    adoptCatalogModelIfBadgeEmpty(catalog)
                }
            }
        } catch {
            log.info("model.options fetch failed (static catalog fallback): \(error.localizedDescription)")
        }
    }

    /// `model.options` names the actual current model (the session's pinned
    /// override or the gateway default). Fill the badge when `session.info`
    /// hasn't — and snapshot it, or the fill is lost on the next switch away.
    private func adoptCatalogModelIfBadgeEmpty(_ catalog: ModelCatalog) {
        guard currentModel.isEmpty, !catalog.currentModel.isEmpty else { return }
        currentModel = catalog.currentModel
        snapshotCurrentSessionState()
    }

    /// Ask the gateway what model the just-selected session is on whenever the
    /// switch left the badge empty. Session switching is the path that empties
    /// it: a routed session reports no model over `session.info`, so without
    /// this the badge only ever filled for the session that happened to be open
    /// when the picker first appeared.
    private func fillModelBadgeIfEmpty() {
        guard currentModel.isEmpty,
              gatewayClient != nil else { return }
        Task { await refreshModelCatalog() }
    }

    // MARK: - Local Persistence

    private var saveHistoryTask: Task<Void, Never>?

    /// Save current messages to disk immediately.
    func saveHistory() {
        guard let sid = sessionID, !messages.isEmpty else { return }
        ChatHistoryStore.shared.saveMessages(messages, forSession: sid)
        let displayID = displaySessionID(for: sid)
        if displayID != sid {
            ChatHistoryStore.shared.saveMessages(messages, forSession: displayID)
        }
    }

    /// Debounced save — coalesces rapid calls during streaming into at most one save per second.
    func saveHistoryDebounced() {
        saveHistoryTask?.cancel()
        saveHistoryTask = Task { [weak self] in
            try? await Task.sleep(nanoseconds: 1_000_000_000)
            guard !Task.isCancelled else { return }
            self?.saveHistory()
        }
    }

    /// Delete local history for a session.
    func deleteLocalHistory(sessionID: String) {
        cancelPendingFlush()
        ChatHistoryStore.shared.deleteMessages(forSession: sessionID)
        sessionStates.removeValue(forKey: sessionID)
        gatewayIDByStableSession.removeValue(forKey: sessionID)
        for (gatewayID, displayID) in stableSessionByGatewayID where displayID == sessionID {
            stableSessionByGatewayID.removeValue(forKey: gatewayID)
        }
    }

#if DEBUG
    @discardableResult
    func createLocalTestSession(id: String) -> String {
        snapshotCurrentSessionState()
        sessionID = id
        messages = []
        isStreaming = false
        isSessionReady = true
        setApprovalQueue(ApprovalQueue())
        pendingClarify = nil
        activeToolCalls = [:]
        error = nil
        avatarState = .idle
        sessionTitle = "New Chat"
        streamingMessageID = nil
        snapshotCurrentSessionState()
        return id
    }

    func switchToLocalTestSession(id: String) {
        snapshotCurrentSessionState()
        _ = restoreSessionState(displayID: id, runtimeID: runtimeSessionID(for: id))
    }

    var testCachedMessageCount: Int {
        guard let sessionID else { return 0 }
        return sessionStates[displaySessionID(for: sessionID)]?.messages.count ?? 0
    }

    func simulateTestResumeResult(displayID: String, runtimeID: String, history: [ChatMessage]) {
        stableSessionByGatewayID[runtimeID] = displayID
        gatewayIDByStableSession[displayID] = runtimeID
        if var liveState = sessionStates[displayID], liveState.isStreaming {
            if liveState.messages.isEmpty {
                liveState.messages = history
            }
            liveState.isSessionReady = true
            sessionStates[displayID] = liveState
        } else {
            let cached = sessionStates[displayID]
            sessionStates[displayID] = SessionRuntimeState(
                messages: history,
                pendingAttachments: cached?.pendingAttachments ?? [],
                isStreaming: false,
                isSessionReady: true,
                sessionTitle: cached?.sessionTitle ?? "New Chat",
                responseStyle: cached?.responseStyle ?? .storedDefault,
                currentModel: cached?.currentModel ?? "",
                activeSkills: cached?.activeSkills ?? []
            )
        }
        _ = restoreSessionState(displayID: displayID, runtimeID: runtimeID)
    }

    func applyTestEvent(_ event: GatewayEvent, sessionID: String) {
        applySessionEvent(event, to: sessionID)
    }

    /// Drain the coalesced delta buffers synchronously, as the 500ms timer
    /// would. Tests use this to assert WHERE buffered tokens land across a
    /// session switch without waiting on the real cadence.
    internal func flushDeltaBuffersForTesting() {
        flushPendingVisibleEventDeltas()
    }

    /// Messages cached for a session that isn't necessarily on screen.
    internal func testCachedMessages(displayID: String) -> [ChatMessage] {
        sessionStates[displayID]?.messages ?? []
    }
#endif


    /// Show a short-lived status line ("aggregating via …"); auto-clears.
    /// Internal so the app shell can post a one-line status too (a session
    /// switch that found nothing to switch to) instead of a modal error banner.
    internal func showTransientStatus(_ text: String) {
        guard !text.isEmpty else { return }
        transientStatus = text
        transientStatusClearTask?.cancel()
        transientStatusClearTask = Task { [weak self] in
            try? await Task.sleep(nanoseconds: 4_000_000_000)
            guard !Task.isCancelled else { return }
            self?.transientStatus = nil
        }
    }

    // MARK: - Context Compaction (thought-graph folds)

    /// A live `status.update kind="compressing"` for the displayed session —
    /// the precise moment a `/compress` folded the context. Record a MANUAL
    /// fold now; the counter delta at message-complete will subtract these so
    /// the same event isn't also counted as automatic. Caller guards that this
    /// is the displayed session.
    private func recordManualCompaction() {
        currentTurnCompactions.append(CompactionMarker(
            id: "manual-\(UUID().uuidString)",
            at: Date(),
            trigger: .manual,
            detail: "context compacted"
        ))
        manualCompactionsThisTurn += 1
    }

    /// Seed a session's compaction counter WITHOUT emitting a fold — used on
    /// session.info (connect/resume) so a session that already compacted before
    /// we were watching doesn't fabricate a fold on its next turn. Idempotent;
    /// only the first observation of a session sets the baseline.
    private func seedCompactionBaseline(displayID: String, usage: UsageInfo?) {
        guard let usage, compactionCounterBaseline[displayID] == nil else { return }
        compactionCounterBaseline[displayID] = usage.compressions
    }

    /// Reconcile the cumulative `usage.compressions` counter at message-complete.
    /// The delta since the last turn is how AUTOMATIC compaction is detected —
    /// it emits no live event, only ticks this counter. Manual folds already
    /// recorded live this turn are subtracted so they aren't double-counted.
    /// The baseline is always advanced (so cross-session counts stay accurate),
    /// but a fold is only appended for the displayed turn — automatic folds
    /// carry no timestamp, so they're stamped at the turn's end.
    private func noteCompactionCounter(displayID: String, usage: UsageInfo?, isDisplayed: Bool) {
        guard let usage else { return }
        let newCount = usage.compressions
        guard let baseline = compactionCounterBaseline[displayID] else {
            compactionCounterBaseline[displayID] = newCount   // first sight — seed, don't emit
            return
        }
        compactionCounterBaseline[displayID] = newCount
        let delta = newCount - baseline
        guard delta > 0, isDisplayed else { return }
        // Manual folds already drawn live this turn also ticked the counter.
        let autoCount = max(0, delta - manualCompactionsThisTurn)
        guard autoCount >= 1 else { return }
        let detail = autoCount == 1 ? "context compacted" : "context compacted ×\(autoCount)"
        currentTurnCompactions.append(CompactionMarker(
            id: "auto-\(displayID)-\(newCount)",
            at: Date(),
            trigger: .automatic,
            detail: detail
        ))
    }

    /// Land a whole MoA reference answer as a labelled discrete thinking
    /// block on the streaming assistant message.
    private func appendMoAReference(label: String, text: String, to messages: inout [ChatMessage]) {
        guard !text.isEmpty,
              let idx = messages.lastIndex(where: { $0.role == .assistant && $0.isStreaming }) else { return }
        if messages[idx].thinkingTrace == nil {
            messages[idx].thinkingTrace = ThinkingTrace(isStreaming: true)
        }
        let header = label.isEmpty ? "reference" : label
        messages[idx].thinkingTrace?.appendDiscreteBlock(text, kind: .moaReference, label: header)
    }

    /// Attach an output-risk verdict to the matching tool record. The scanner
    /// is async, so the verdict may land while the tool is active or after
    /// the turn completed (record already merged into a message).
    private func applyToolRisk(
        _ payload: ToolOutputRiskPayload,
        activeToolCalls: inout [String: ToolCallRecord],
        messages: inout [ChatMessage]
    ) {
        guard !payload.toolID.isEmpty else { return }
        if var record = activeToolCalls[payload.toolID] {
            record.applyRisk(payload)
            activeToolCalls[payload.toolID] = record
            return
        }
        for msgIdx in messages.indices.reversed() {
            if let toolIdx = messages[msgIdx].toolCalls.firstIndex(where: { $0.id == payload.toolID }) {
                messages[msgIdx].toolCalls[toolIdx].applyRisk(payload)
                return
            }
        }
    }

    /// Affection-detection reaction → celebration. Unknown kinds stay safe.
    private func handleReaction(kind: String) {
        switch kind {
        case "hearts":
            CelebrationManager.shared.onReaction(occasion: "Hearts received!")
        case "":
            break
        default:
            // Unknown kinds are benign — celebrate generically rather than
            // dropping the gateway's affection signal.
            CelebrationManager.shared.onReaction(occasion: "Reaction: \(kind)")
        }
    }

    private func appendThinkingTrace(_ text: String, kind: ThinkingBlock.Kind, to message: inout ChatMessage) {
        if message.thinkingTrace == nil {
            message.thinkingTrace = ThinkingTrace(isStreaming: message.isStreaming)
        }
        message.thinkingTrace?.append(text, kind: kind)
    }

    internal func finishThinkingTrace(on message: inout ChatMessage, finalReasoning: String?) {
        if let finalReasoning, !finalReasoning.isEmpty {
            if message.thinkingTrace == nil {
                message.thinkingTrace = ThinkingTrace(
                    blocks: [ThinkingBlock(kind: .reasoning, text: finalReasoning)],
                    isStreaming: false
                )
            } else if message.thinkingTrace?.blocks.contains(where: { $0.kind == .reasoning }) == false {
                // Trace already exists mid-stream (MoA reference blocks) —
                // the final reasoning must still land or it's lost.
                message.thinkingTrace?.append(finalReasoning, kind: .reasoning)
            }
        } else if message.thinkingTrace == nil,
                  let streamed = message.reasoning, !streamed.isEmpty {
            // No structured trace was built (the gateway sent raw thinking/
            // reasoning deltas) and the completion payload carried no final
            // reasoning. Promote the streamed text into a trace so the
            // collapsible ThinkingTraceSection survives the turn — this is
            // what keeps "expand thinking after the turn" possible. An empty
            // finalReasoning used to fall through to `finalReasoning ?? …`
            // below and WIPE the streamed reasoning to "" (#audit).
            message.thinkingTrace = ThinkingTrace(
                blocks: [ThinkingBlock(kind: .reasoning, text: streamed)],
                isStreaming: false
            )
        }
        message.thinkingTrace?.finish()
        // Keep the legacy reasoning field populated for persistence/search and
        // backward-compatible views, but the UI prefers the structured trace.
        // Guard: an EMPTY finalReasoning must never overwrite streamed text.
        if let traceText = message.thinkingTrace?.fullText, !traceText.isEmpty {
            message.reasoning = traceText
        } else if let finalReasoning, !finalReasoning.isEmpty {
            message.reasoning = finalReasoning
        }
        // else: keep whatever reasoning was streamed (may be nil/empty — fine).
    }

    // MARK: - Event Handling

    private func shouldApplyGlobalEvent(_ event: GatewayEvent) -> Bool {
        switch event {
        case .gatewayReady, .backgroundComplete, .skinChanged, .voiceTranscript, .voiceStatus:
            return true
        case .sessionInfo:
            // The gateway emits a session-less session.info on connect that
            // describes its current default model. It must populate the model
            // badge even before any session exists — dropping it leaves the
            // picker showing "No model" with nothing checked. Session-scoped
            // session.info never reaches this path (it routes through
            // applySessionEvent by session_id).
            return true
        default:
            return false
        }
    }

    private func recordPerfEvent(_ name: String, bytes: Int = 0) {
        guard perfLoggingEnabled else { return }
        perfEventCounts[name, default: 0] += 1
        if bytes > 0 { perfEventCounts["\(name).bytes", default: 0] += bytes }
        let now = Date()
        guard now.timeIntervalSince(perfLastLog) >= 5 else { return }
        perfLastLog = now
        let counts = perfEventCounts.sorted { $0.key < $1.key }.map { "\($0.key)=\($0.value)" }.joined(separator: " ")
        let fields = [
            "visible",
            "session=\(sessionID ?? "nil")",
            "messages=\(messages.count)",
            "streaming=\(isStreaming)",
            "content=\(messages.last?.content.count ?? 0)",
            "reasoning=\(messages.last?.reasoning?.count ?? 0)",
            "activeTools=\(activeToolCalls.count)",
            "flushes=\(perfFlushCount)",
            counts,
        ]
        writePerfLog("[PortalPerf] \(fields.joined(separator: " "))")
    }

    /// Claim the delta buffers for `displayID`, flushing anything another
    /// session left behind first. Deltas are coalesced across a 500ms window,
    /// so without this a session switch mid-window would splice one session's
    /// tokens into the other's transcript.
    private func claimDeltaBuffers(for displayID: String) {
        guard pendingVisibleDeltaOwner != displayID else { return }
        if pendingVisibleDeltaOwner != nil {
            flushPendingVisibleEventDeltas()
        }
        pendingVisibleDeltaOwner = displayID
    }

    private func appendPendingVisibleMessageDelta(_ text: String, owner: String) {
        recordPerfEvent("messageDelta", bytes: text.count)
        claimDeltaBuffers(for: owner)
        pendingVisibleMessageDelta += text
        scheduleVisibleEventFlush()
    }

    private func appendPendingVisibleReasoningDelta(_ text: String, owner: String, separator: String = "") {
        recordPerfEvent("reasoningDelta", bytes: text.count)
        claimDeltaBuffers(for: owner)
        if !pendingVisibleReasoningDelta.isEmpty || !pendingVisibleThinkingDelta.isEmpty {
            pendingVisibleReasoningDelta += separator
        }
        pendingVisibleReasoningDelta += text
        scheduleVisibleEventFlush()
    }

    private func appendPendingVisibleThinkingDelta(_ text: String, owner: String, separator: String = "") {
        recordPerfEvent("thinkingDelta", bytes: text.count)
        claimDeltaBuffers(for: owner)
        if !pendingVisibleThinkingDelta.isEmpty || !pendingVisibleReasoningDelta.isEmpty {
            pendingVisibleThinkingDelta += separator
        }
        pendingVisibleThinkingDelta += text
        scheduleVisibleEventFlush()
    }

    private func cancelPendingFlush() {
        pendingVisibleEventFlush?.cancel()
        pendingVisibleEventFlush = nil
        pendingVisibleMessageDelta = ""
        pendingVisibleReasoningDelta = ""
        pendingVisibleThinkingDelta = ""
        pendingVisibleDeltaOwner = nil
    }

    private func scheduleVisibleEventFlush() {
        guard pendingVisibleEventFlush == nil else { return }
        pendingVisibleEventFlush = Task {
            do {
                try await Task.sleep(nanoseconds: 500_000_000)
            } catch {
                if error is CancellationError { return }
            }
            guard !Task.isCancelled else { return }
            flushPendingVisibleEventDeltas()
        }
    }

    private func flushPendingVisibleEventDeltas() {
        pendingVisibleEventFlush = nil
        let messageDelta = pendingVisibleMessageDelta
        let reasoningDelta = pendingVisibleReasoningDelta
        let thinkingDelta = pendingVisibleThinkingDelta
        let owner = pendingVisibleDeltaOwner
        pendingVisibleMessageDelta = ""
        pendingVisibleReasoningDelta = ""
        pendingVisibleThinkingDelta = ""
        pendingVisibleDeltaOwner = nil

        guard !messageDelta.isEmpty || !reasoningDelta.isEmpty || !thinkingDelta.isEmpty else { return }
        // The buffers only ever hold the visible session's tokens, but the user
        // may have switched away during the 500ms coalescing window. Those
        // tokens belong to the session that produced them: fold them into its
        // cached state and leave the published arrays (now showing a different
        // session) alone.
        if let owner, displaySessionID(for: sessionID ?? "") != owner {
            applyDeltasToCachedState(
                displayID: owner,
                message: messageDelta,
                reasoning: reasoningDelta,
                thinking: thinkingDelta
            )
            return
        }
        perfFlushCount += 1
        recordPerfEvent("visibleFlush")
        if perfLoggingEnabled {
            perfVisibleFlushLogCount += 1
            if perfVisibleFlushLogCount <= 20 || perfVisibleFlushLogCount.isMultiple(of: 20) {
                writePerfLog("[PortalPerf] flush=\(perfVisibleFlushLogCount) " +
                    "messageBytes=\(messageDelta.count) " +
                    "reasoningBytes=\(reasoningDelta.count) " +
                    "thinkingBytes=\(thinkingDelta.count) " +
                    "pendingMessages=\(messages.count)")
            }
        }

        // Update the streaming message in-place instead of replacing the
        // entire messages array.  This avoids a full SwiftUI re-render of
        // every message view on each 500ms flush tick.
        //
        // Applied SYNCHRONOUSLY: we are already on the main actor, and the old
        // DispatchQueue.main.async hop deferred the append past any session
        // switch queued behind it — so tokens were appended to whichever chat
        // the user had clicked to by the time the block ran. The hop bought
        // nothing (same thread, same runloop turn's end) and cost correctness.
        if !messageDelta.isEmpty {
            var spokenMessageID: UUID?
            if let msgID = streamingMessageID,
               let idx = messages.firstIndex(where: { $0.id == msgID }) {
                messages[idx].content += messageDelta
                spokenMessageID = msgID
            } else if isStreaming, let idx = messages.lastIndex(where: { $0.role == .assistant && $0.isStreaming }) {
                messages[idx].content += messageDelta
                spokenMessageID = messages[idx].id
            }
            // Speak sentences as they close, from the same coalesced buffer the
            // transcript renders — one place, so the voice can't run ahead of or
            // double up on what's on screen. A no-op unless speech is on.
            if let spokenMessageID {
                TTSService.shared.streamDelta(messageDelta, messageID: spokenMessageID)
            }
        }
        let thoughtDelta = reasoningDelta + thinkingDelta
        if !thoughtDelta.isEmpty,
           let idx = messages.lastIndex(where: { $0.role == .assistant && $0.isStreaming }) {
            messages[idx].reasoning = (messages[idx].reasoning ?? "") + thoughtDelta
        }
        snapshotCurrentSessionState()
    }

    /// Fold coalesced deltas into a session's CACHED state, for tokens whose
    /// session left the screen before the buffer flushed. Mirrors the published
    /// path above so switching back shows the tokens rather than dropping them.
    private func applyDeltasToCachedState(
        displayID: String,
        message: String,
        reasoning: String,
        thinking: String
    ) {
        guard var state = sessionStates[displayID] else { return }
        // Slim (evicted) background state has no messages array to append to;
        // its transcript is recovered from disk/session.resume on switch-back.
        guard !state.messages.isEmpty else { return }
        if !message.isEmpty {
            if let msgID = state.streamingMessageID,
               let idx = state.messages.firstIndex(where: { $0.id == msgID }) {
                state.messages[idx].content += message
            }
        }
        let thoughts = reasoning + thinking
        if !thoughts.isEmpty,
           let idx = state.messages.lastIndex(where: { $0.role == .assistant && $0.isStreaming }) {
            state.messages[idx].reasoning = (state.messages[idx].reasoning ?? "") + thoughts
        }
        sessionStates[displayID] = state
    }

    /// Retain a background session's streamed text instead of dropping it.
    ///
    /// Written through the dictionary's `_modify` subscript accessor: routing it
    /// via a local `var` copy would leave the buffer at refcount 2 and re-copy
    /// every retained character on each token, which is exactly the cost the
    /// background-delta skip exists to avoid.
    private func retainBackgroundDelta(displayID: String, content: String, thoughts: String) {
        if !content.isEmpty {
            backgroundTurnBuffers[displayID, default: BackgroundTurnBuffer()].content.append(
                content,
                cap: Self.backgroundTurnTextCap,
                lowWater: Self.backgroundTurnTextLowWater
            )
        }
        if !thoughts.isEmpty {
            backgroundTurnBuffers[displayID, default: BackgroundTurnBuffer()].thoughts.append(
                thoughts,
                cap: Self.backgroundTurnTextCap,
                lowWater: Self.backgroundTurnTextLowWater
            )
        }
    }

    /// Splice what a session streamed off screen into its cached transcript, so
    /// a switch-back mid-turn shows the live answer and thinking as they stand.
    ///
    /// APPENDS, never replaces: the user may have watched the turn start, left
    /// mid-answer and come back, in which case the shell already holds the text
    /// that streamed while it was visible and only the gap belongs to the buffer.
    ///
    /// Idempotent, and only consumes the buffer when it can actually apply it —
    /// both switch-back paths call it (`beginSwitchToSession` publishes from
    /// cache, `resumeSession` lands later with the gateway's history), and a
    /// session whose shell isn't in state yet must keep its text for the retry.
    @discardableResult
    private func adoptBackgroundTurnBuffer(for displayID: String) -> Bool {
        guard let buffer = backgroundTurnBuffers[displayID] else { return false }
        guard var state = sessionStates[displayID],
              let msgID = state.streamingMessageID,
              let idx = state.messages.firstIndex(where: { $0.id == msgID }) else { return false }
        backgroundTurnBuffers.removeValue(forKey: displayID)
        if !buffer.content.text.isEmpty {
            state.messages[idx].content += elisionMark(buffer.content.didElide) + buffer.content.text
        }
        if !buffer.thoughts.text.isEmpty {
            let existing = state.messages[idx].reasoning ?? ""
            state.messages[idx].reasoning = existing + elisionMark(buffer.thoughts.didElide) + buffer.thoughts.text
        }
        sessionStates[displayID] = state
        return true
    }

    /// Marks a trimmed head so the spliced text doesn't read as continuous.
    private func elisionMark(_ didElide: Bool) -> String {
        didElide ? "…\n" : ""
    }

    private func applySessionEvent(_ event: GatewayEvent, to eventSessionID: String) {
        let displayID = displaySessionID(for: eventSessionID)
        /// Whether we have ANY local record of this session. Absence is not
        /// evidence that a turn ended here — see the drop guard below.
        let isKnownSession = sessionStates[displayID] != nil
        var state = sessionStates[displayID] ?? SessionRuntimeState()
        /// Whether this session had a live turn BEFORE this event was applied.
        /// Distinguishes a turn genuinely finishing here from the gateway
        /// draining a turn the user already stopped — the two need the same
        /// state settling but only the first is a completion to celebrate.
        let wasStreaming = state.isStreaming

        // Drop live-turn frames that arrive after the turn ended locally — the
        // gateway can drain one in-flight turn after the UI has stopped it.
        //
        // `resumesLiveTurn` is the escape hatch, and it is load-bearing: local
        // `isStreaming` and the gateway's view of the turn CAN desync (a
        // reconnect mid-turn, an `error` frame for a turn the agent then keeps
        // running, a resume whose persisted history lags the live turn). Without
        // it the guard was one-way — the terminal `messageComplete` is itself a
        // live-turn event, so it was dropped along with everything else and the
        // turn could never finish locally. The avatar sat on "Thinking…", the
        // thought graph paused on the last operation it had applied, and no
        // subsequent event could clear it; only a relaunch or an explicit Stop
        // recovered it. Honouring the turn-ending frames lets the desync
        // self-heal on the next event.
        //
        // `isKnownSession` narrows it further: with no cached state at all, the
        // freshly-defaulted `isStreaming == false` above is a default, not an
        // observation, so it is no evidence the turn ended. Dropping on it
        // silently discarded every frame of a session this client had not
        // cached yet — another client's turn on a shared session, or one whose
        // state was cleared by a gateway switch.
        if event.isLiveTurnEvent {
            // Recorded before the drop guard: even a frame judged late proves
            // the gateway still has this turn open, which is what the reconnect
            // reconcile needs to know before it force-settles anything.
            lastLiveEventAt[displayID] = Date()
        }
        if event.isLiveTurnEvent && isKnownSession && !state.isStreaming && !event.resumesLiveTurn {
            let reason = "late live-turn event after stream ended"
            log.info("ChatViewModel ignored late live event after stream ended: \(event.debugName)")
            gatewayClient?.recordDroppedEvent(event, sessionID: eventSessionID, reason: reason)
            return
        }

        // Skip high-frequency delta events for background (non-visible)
        // sessions.  Every delta triggers a copy-on-write clone of the full
        // messages array — for long sessions this saturates the main thread
        // and causes the spinning wheel.
        //
        // The text is RETAINED in a side buffer first, though. `session.resume`
        // returns the gateway's PERSISTED history, which by definition excludes
        // the turn still running, so "re-synced on switch-back" only ever
        // recovered whatever had already been committed: clicking back into a
        // live session showed an empty bubble with no thinking, and the running
        // turn's answer arrived only at `message.complete`. Thinking text was
        // worse than stale — the gateway accumulates assistant message deltas
        // for its in-flight snapshot but not reasoning, so a dropped thinking
        // token was gone for good.
        switch event {
        case .messageDelta(let text, _):
            if displaySessionID(for: sessionID ?? "") != displayID {
                retainBackgroundDelta(displayID: displayID, content: text, thoughts: "")
                return
            }
        case .reasoningDelta(let text), .thinkingDelta(let text):
            if displaySessionID(for: sessionID ?? "") != displayID {
                retainBackgroundDelta(displayID: displayID, content: "", thoughts: text)
                return
            }
        case .subagentSpawnRequested, .subagentStart, .subagentComplete,
             .subagentTool, .subagentThinking, .subagentProgress:
            let isVisible = displaySessionID(for: sessionID ?? "") == displayID
            if isVisible {
                applySubagentEvent(event, toolCalls: state.activeToolCalls)
            }
            // Only scoped worker lifecycle/tool frames can update the owning
            // assistant shell; the high-frequency thinking/progress events
            // stay off the transcript publish path.
            if event.updatesAttachedRun, runtimeSessionID(for: displayID) == eventSessionID,
               let index = applyAttachedWorkerEvent(event, runtimeID: eventSessionID, state: &state) {
                let message = state.messages[index]
                sessionStates[displayID] = state
                if isVisible, let visibleIndex = messages.lastIndex(where: { $0.id == message.id }) {
                    messages[visibleIndex].attachedRuns = message.attachedRuns
                    if !message.isStreaming { saveHistoryDebounced() }
                } else if !state.isStreaming, case .subagentComplete = event {
                    ChatHistoryStore.shared.saveMessages(state.messages, forSession: displayID)
                }
            }
            return
        default:
            break
        }

        switch event {
        case .artifactChanged, .artifactQueryChanged, .artifactCommentChanged, .learningChanged,
             .architectureChanged, .serviceLog, .forumChanged, .unknown:
            // Store-level concerns; ArtifactStore/LearningStore subscribe
            // directly. .unknown never reaches consumers (GatewayClient
            // drops it).
            break

        case .sessionTitle:
            // Sidebar concern; SessionListViewModel subscribes directly.
            break

        case .sessionInfo(let info):
            // Adopt the model only when the event names one. `session.info`
            // fires for many reasons (usage updates at turn boundaries,
            // workspace moves, …) and a session whose model is ROUTED per-turn
            // reports "" — the field means "no pinned override", not "no
            // model". Adopting it blindly wiped the badge to "No model" on the
            // user's next turn while the backend routed fine. The harness's
            // own `_session_info` documents the identical trap for
            // `reasoning_effort` ("Reporting '' here made the desktop adopt
            // the empty value after the first turn").
            if !info.model.isEmpty {
                state.currentModel = info.model
                if displaySessionID(for: sessionID ?? "") == displayID {
                    currentModel = info.model
                }
            }
            // Seed the compaction counter (without emitting) so compactions
            // that happened before we connected don't fabricate a fold later.
            seedCompactionBaseline(displayID: displayID, usage: info.usage)
            state.isSessionReady = true

        case .messageStart:
            // A turn we didn't submit locally — another device/client started
            // it on this shared session. Mirror it: the local user prompt is
            // missing, so pull history (which includes the just-submitted
            // user message) before streaming content arrives.
            let isRemoteStart = !state.isStreaming && !stoppingSessions.contains(displayID)
            if isRemoteStart {
                state.isRemoteTurn = true
                if displaySessionID(for: sessionID ?? "") == displayID {
                    Task { await loadSessionHistoryPreservingStream() }
                }
            }
            state.isStreaming = true
            state.avatarState = .speaking
            if state.streamingMessageID == nil {
                let assistantMessage = ChatMessage(role: .assistant, content: "", isStreaming: true)
                state.streamingMessageID = assistantMessage.id
                state.messages.append(assistantMessage)
                // A fresh shell owns no retained text. Anything left over
                // belongs to a turn that ended without being adopted (an error,
                // a stop), and splicing it here would graft the previous
                // answer's tail onto this one.
                backgroundTurnBuffers.removeValue(forKey: displayID)
            }
            if displaySessionID(for: sessionID ?? "") == displayID {
                streamingMessageID = state.streamingMessageID
                reasoningGraph.reset()
                subagentGraph.reset()
                currentTurnCompactions = []
                manualCompactionsThisTurn = 0
            }
            // Attribute the run to the session the EVENT belongs to, not to
            // whichever session happens to be on screen — a background turn
            // starting while another session is visible used to file its run
            // (and, at message-complete, its token usage) under the visible one.
            SessionRunHistoryStore.shared.recordRunStart(sessionID: displayID)

        case .messageDelta(let text, _):
            // Existence check only. The text reaches the transcript through the
            // pending-delta buffers and the 500 ms flush; `state` is never
            // written back for a delta (see the persist switch below), so
            // appending here too only copy-on-wrote the whole messages array
            // per token and then threw the copy away.
            if let msgID = state.streamingMessageID,
               state.messages.contains(where: { $0.id == msgID }) {
                if displaySessionID(for: sessionID ?? "") == displayID {
                    recordPerfEvent("sessionMessageDelta", bytes: text.count)
                    claimDeltaBuffers(for: displayID)
                    pendingVisibleMessageDelta += text
                    scheduleVisibleEventFlush()
                }
            }

        case .messageComplete(payload: let payload):
            // `payload.text` and the finished thinking trace below are the
            // authoritative full turn, so any retained background text is now
            // redundant — and must not survive into the next turn.
            backgroundTurnBuffers.removeValue(forKey: displayID)
            if displaySessionID(for: sessionID ?? "") == displayID {
                flushPendingVisibleEventDeltas()
                // Reload state to pick up flushed reasoning from snapshot
                state = sessionStates[displayID] ?? state
                Task { await reasoningGraph.finalize() }
            }
            guard let msgID = state.streamingMessageID,
                  let idx = state.messages.firstIndex(where: { $0.id == msgID }) else {
                // No message to stamp — but the turn IS over on the gateway, so
                // settle the flags anyway. This `break` used to leave
                // `isStreaming` true forever, which is the second way a session
                // wedged on "Thinking…": a background turn whose transcript was
                // dropped (message eviction, or a slim state that outlived its
                // shell) can't find its shell here, and the stuck flag then
                // blocked `submitPrompt`'s `guard !isStreaming` too — so the
                // session could neither finish nor accept a new prompt until
                // Stop (which calls finishStreaming) or a relaunch cleared it.
                state.activeToolCalls = [:]
                state.isStreaming = false
                state.streamingMessageID = nil
                state.avatarState = .idle
                state.isRemoteTurn = false
                break
            }
            state.messages[idx].content = payload.text
            state.messages[idx].isStreaming = false
            if state.messages[idx].sentAt == nil { state.messages[idx].sentAt = Date() }
            state.messages[idx].usage = payload.usage
            state.messages[idx].status = payload.status
            state.messages[idx].attachments = attachments(from: payload.text)
            finishThinkingTrace(on: &state.messages[idx], finalReasoning: payload.reasoning)
            state.messages[idx].toolCalls = Array(state.activeToolCalls.values)
            // Reconcile the compaction counter BEFORE snapshotting so an
            // automatic fold detected at turn-end persists on this turn. Only
            // the displayed turn owns the live `currentTurnCompactions` the
            // snapshot reads; the baseline advances for every session.
            let isDisplayedTurn = displaySessionID(for: sessionID ?? "") == displayID
            noteCompactionCounter(displayID: displayID, usage: payload.usage, isDisplayed: isDisplayedTurn)
            // The integrators are turn-scoped to the DISPLAYED session, so a
            // background turn completing must not snapshot them — that grafted
            // the visible session's thinking/subagent tree onto this message.
            if isDisplayedTurn {
                state.messages[idx].graphSnapshot = captureGraphSnapshot()
            }
            // Stamp what shaped this turn while the record is still in hand —
            // both are per-session state, so a background turn attributes its own
            // skills rather than the visible session's.
            var turnSkills = state.activeSkills.map(TurnSkillRecord.attached)
            for loaded in state.pendingLoadedSkills {
                turnSkills.appendSkillRecord(loaded)
            }
            state.messages[idx].skills = turnSkills
            state.pendingLoadedSkills = []
            state.activeToolCalls = [:]
            state.isStreaming = false
            state.streamingMessageID = nil
            state.avatarState = .idle
            state.isRemoteTurn = false
            if privateThreadSessions.contains(displayID) {
                privateThreadReplies[displayID] = PrivateChatThreads.replyCount(in: state.messages)
                if payload.status == "error" { privateThreadFailures.insert(displayID) }
                else if privateThreadFailures.contains(displayID) { privateThreadFailures.remove(displayID) }
            }
            let runStatus: SessionRunEvent.RunStatus = payload.status == "error" ? .failed : .completed
            SessionRunHistoryStore.shared.recordRunEnd(
                sessionID: displayID,
                inputTokens: payload.usage?.inputTokens,
                outputTokens: payload.usage?.outputTokens,
                totalTokens: payload.usage?.totalTokens,
                apiCalls: 1,
                status: runStatus
            )

            // ── Curriculum Response Handling ──
            // Checked before the quiz parser: a course carries `questions`
            // arrays inside its steps, so `QuizResponse.extract` would claim it
            // first and reduce a whole course to one loose quiz.
            //
            // A course is PERSISTED for any session (it's a Learning artifact,
            // not chat UI), but the quiz/flashcard sheets and the Learning
            // navigation only fire for the session on screen: a background turn
            // used to yank the user out of the chat they were watching, and its
            // [[QUIZ:…]] marker submitted a follow-up prompt into the VISIBLE
            // session (autoGenerateQuiz uses `sessionID`).
            if let course = CurriculumResponse.extract(from: payload.text) {
                log.info("Curriculum parsed: \(course.modules.count) modules, \(course.totalSteps) steps")
                LearningStore.shared.saveCourse(course)
                if isDisplayedTurn {
                    curriculumReady = course
                }
            } else if isDisplayedTurn {
                applyLearningArtifacts(from: payload.text, sessionID: eventSessionID)
            }

        case .toolStart(payload: let payload):
            state.avatarState = .toolUse
            state.activeToolCalls[payload.toolID] = ToolCallRecord(
                id: payload.toolID,
                name: payload.name,
                context: payload.context,
                startedAt: Date()
            )
            if let record = skillRecord(forToolNamed: payload.name, context: payload.context) {
                state.pendingLoadedSkills.appendSkillRecord(record)
            }

        case .toolComplete(payload: let payload):
            if var record = state.activeToolCalls[payload.toolID] {
                record.summary = payload.summary
                record.durationSeconds = payload.durationSeconds
                record.inlineDiff = payload.inlineDiff
                record.isComplete = true
                record.completedAt = Date()
                state.activeToolCalls[payload.toolID] = record
            }

        case .toolProgress(let name, let preview):
            for (key, var record) in state.activeToolCalls where record.name == name && !record.isComplete {
                record.context = preview
                state.activeToolCalls[key] = record
            }

        case .toolOutputRisk(let payload):
            applyToolRisk(payload, activeToolCalls: &state.activeToolCalls, messages: &state.messages)
            // Non-lifecycle events don't republish messages below — apply to
            // the published copies too so a post-turn verdict shows at once.
            if displaySessionID(for: sessionID ?? "") == displayID {
                applyToolRisk(payload, activeToolCalls: &activeToolCalls, messages: &messages)
            }

        case .moaReference(let label, let text, _):
            appendMoAReference(label: label, text: text, to: &state.messages)
            if displaySessionID(for: sessionID ?? "") == displayID {
                appendMoAReference(label: label, text: text, to: &messages)
            }

        case .moaAggregating(let aggregator):
            if displaySessionID(for: sessionID ?? "") == displayID {
                showTransientStatus(aggregator.isEmpty ? "aggregating" : "aggregating via \(aggregator)")
            }

        case .reaction(let kind):
            if displaySessionID(for: sessionID ?? "") == displayID {
                handleReaction(kind: kind)
            }

        case .reasoningDelta(let text):
            // Same as `.messageDelta`: only the pending buffer carries the text.
            // Rebuilding `existing + text` here copied the whole accumulated
            // reasoning string per token into a discarded state.
            if state.messages.last(where: { $0.role == .assistant && $0.isStreaming }) != nil {
                if displaySessionID(for: sessionID ?? "") == displayID {
                    claimDeltaBuffers(for: displayID)
                    pendingVisibleReasoningDelta += text
                    scheduleVisibleEventFlush()
                    reasoningGraph.feed(delta: text)
                }
            }

        case .thinkingDelta(let text):
            if state.messages.last(where: { $0.role == .assistant && $0.isStreaming }) != nil {
                if displaySessionID(for: sessionID ?? "") == displayID {
                    appendPendingVisibleThinkingDelta(text, owner: displayID, separator: "\n")
                    reasoningGraph.feed(delta: text)
                }
            }

        case .approvalRequest(payload: let payload):
            state.approvalQueue.enqueue(payload)

        case .clarifyRequest(payload: let payload):
            state.pendingClarify = payload

        case .requestCancelled(let id, _, _):
            if state.pendingClarify?.requestID == id {
                state.pendingClarify = nil
            }
            state.approvalQueue.remove(requestID: id)

        case .error(let message):
            state.error = message
            if privateThreadSessions.contains(displayID) { privateThreadFailures.insert(displayID) }
            state.isStreaming = false
            state.isRemoteTurn = false
            state.avatarState = .error
            // Finalize the last streaming assistant message so it doesn't appear stuck
            if let msgID = state.streamingMessageID,
               let idx = state.messages.firstIndex(where: { $0.id == msgID }) {
                state.messages[idx].isStreaming = false
                state.messages[idx].status = "error"
                state.streamingMessageID = nil
            }
            state.activeToolCalls = [:]

        case .subagentSpawnRequested, .subagentStart, .subagentComplete,
             .subagentTool, .subagentProgress, .subagentThinking:
            // Already fed to the thought graph by the early-exit above;
            // unreachable here, kept only for switch exhaustiveness.
            break

        case .statusUpdate(let kind, let text):
            // Includes browser.progress / preview.restart.* (folded into
            // statusUpdate at decode) — transient line, no transcript entry.
            if displaySessionID(for: sessionID ?? "") == displayID {
                // A live `/compress` — the precise moment of a manual fold. Draw
                // it on the graph as well as flashing the transient line.
                if kind == "compressing" {
                    recordManualCompaction()
                }
                showTransientStatus(text)
            }

        case .toolGenerating, .reasoningAvailable,
             .gatewayReady, .skinChanged, .backgroundComplete,
             .sudoRequest, .secretRequest,
             .activityCreated, .activityUpdated,
              .reviewSummary:
            break

        case .voiceTranscript(let text, let noSpeechLimit):
            // Walkie-talkie mode: auto-submit transcribed speech as a prompt.
            // Only for the session on screen: `isVoiceRecording` and
            // `submitPrompt` are both bound to the VISIBLE session, so acting on
            // another session's transcript would type its speech into this chat.
            guard displaySessionID(for: sessionID ?? "") == displayID else { break }
            guard !isStopping, let client = gatewayClient, sessionID != nil else { break }
            // If gateway says no_speech or text is empty, just stop recording.
            guard !noSpeechLimit, !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
                isVoiceRecording = false
                break
            }
            isVoiceRecording = false
            // Stop recording first, then submit the transcript as the user's prompt.
            Task {
                do {
                    try await client.voiceRecord(action: "stop")
                } catch {
                    log.warning("Voice recording cleanup failed: \(error.localizedDescription)")
                }
                do {
                    _ = try await client.voiceToggle(action: "off")
                } catch {
                    log.warning("Voice mode cleanup failed: \(error.localizedDescription)")
                }
                inputText = text
                await submitPrompt()
            }

        case .voiceStatus(let voiceState):
            // Same reason as voiceTranscript: the mic indicator describes the
            // visible chat's composer.
            if displaySessionID(for: sessionID ?? "") == displayID {
                isVoiceRecording = (voiceState == "recording")
            }
        }

        // Persist state for lifecycle events, but use slim metadata for
        // background (non-visible) sessions. The full [ChatMessage] array
        // is a COW clone on every write — for sessions with 1,000+ messages
        // running in the background this saturates the main thread.
        // Background session messages are persisted to ChatHistoryStore on
        // messageComplete so the session.resume RPC can reload them later.
        let isVisibleSession = displaySessionID(for: sessionID ?? "") == displayID
        switch event {
        case .messageDelta, .reasoningDelta, .thinkingDelta:
            break
        default:
            if isVisibleSession {
                sessionStates[displayID] = state  // full clone
            } else {
                // Persist messages to disk BEFORE discarding from state
                if case .messageComplete = event {
                    ChatHistoryStore.shared.saveMessages(state.messages, forSession: displayID)
                }
                var slimState = sessionStates[displayID] ?? SessionRuntimeState()
                // Keep the in-flight assistant shell across sparse lifecycle
                // events. Dropping it after message.start meant the following
                // tool.start/message.complete could no longer find the message
                // to stamp or persist. Once complete, the transcript is on disk
                // and can normally be released again. Exceptions are a completion
                // under an as-yet-unmapped runtime id while resume establishes its
                // stable id, and a fresh private thread whose async disk save may
                // still be pending when the user immediately opens it. Retain both
                // until resume can transfer completion-only metadata such as sentAt.
                // A delegated worker can also outlive its parent response.
                let awaitsRuntimeBinding = pendingResumeKey != nil
                    && stableSessionByGatewayID[eventSessionID] == nil
                let awaitsFreshThreadOpen = freshThreadRuntimes.contains(eventSessionID)
                let retainsWorker = hasPendingWorker(in: state.messages, runtimeID: eventSessionID)
                let retainMessages = state.isStreaming || awaitsRuntimeBinding || awaitsFreshThreadOpen || retainsWorker
                slimState.messages = retainMessages ? state.messages : []
                slimState.isStreaming = state.isStreaming
                slimState.isSessionReady = state.isSessionReady
                slimState.approvalQueue = state.approvalQueue
                slimState.pendingClarify = state.pendingClarify
                slimState.activeToolCalls = state.activeToolCalls
                slimState.error = state.error
                slimState.avatarState = state.avatarState
                slimState.sessionTitle = state.sessionTitle
                slimState.streamingMessageID = state.streamingMessageID
                slimState.currentModel = state.currentModel
                slimState.activeSkills = state.activeSkills
                // Carried like the other in-flight turn state: these accumulate
                // across a background turn's tool calls and are consumed when it
                // completes, so dropping them here would lose every skill the
                // agent loaded in a session the user wasn't watching. (Messages
                // are deliberately NOT carried — they were just persisted to
                // disk — but this is turn state, not transcript.)
                slimState.pendingLoadedSkills = state.pendingLoadedSkills
                sessionStates[displayID] = slimState
            }
            // Lifecycle events only (the delta cases broke out above), so this
            // runs at turn boundaries — a BACKGROUND session's start/finish
            // reaches the sidebar's live dot without the user clicking in.
            publishStreamingSessions()
        }
        let isVisibleCoalescedDelta: Bool
        switch event {
        case .messageDelta, .reasoningDelta, .thinkingDelta:
            isVisibleCoalescedDelta = displaySessionID(for: sessionID ?? "") == displayID
        default:
            isVisibleCoalescedDelta = false
        }
        if displaySessionID(for: sessionID ?? "") == displayID {
            if isVisibleCoalescedDelta {
                // Coalesced delta events are published on a 500ms cadence via
                // scheduleVisibleEventFlush() — do NOT publish immediately here
                // or every token triggers a full SwiftUI re-render cycle.
            } else {
                // Only replace the entire messages array for lifecycle events
                // that create or finalize a message.  Tool and thinking events
                // update tool records and reasoning text in-place — replacing
                // the array on every event causes SwiftUI to re-render every
                // WKWebView in the tree, saturating IPC with WebContent processes.
                switch event {
                case .messageStart, .messageComplete, .error:
                    _ = restoreSessionState(displayID: displayID, runtimeID: eventSessionID)
                default:
                    isStreaming = state.isStreaming
                    isSessionReady = state.isSessionReady
                    setApprovalQueue(state.approvalQueue)
                    pendingClarify = state.pendingClarify
                    activeToolCalls = state.activeToolCalls
                    avatarState = state.avatarState
                    streamingMessageID = state.streamingMessageID
                    loadedSkills = state.pendingLoadedSkills
                }
            }
            if case .messageComplete(let payload) = event {
                // `completedTurn: wasStreaming` — a completion the guard above
                // now lets through for a session that was NOT streaming is
                // either a post-Stop drain or a desync heal. Both need the
                // settle; neither is a turn the user waited for, so suppress
                // the celebration and the spoken summary.
                finishStreaming(status: payload.status, completedTurn: wasStreaming)
                // Extract attachments and pre-fetch remote ones
                if let msgID = state.streamingMessageID ?? streamingMessageID,
                   let idx = messages.firstIndex(where: { $0.id == msgID }) {
                    messages[idx].attachments = attachments(from: payload.text)
                }
                prefetchRemoteAttachments()
            }
        }

        if case .messageComplete(let payload) = event {
            saveHistoryDebounced()
            // Turn-completion notification. NotificationService suppresses it
            // when the app is foregrounded AND this is the active session, so
            // it only surfaces for backgrounded or non-active sessions. Was
            // previously compiled out of DEBUG builds entirely, which meant no
            // completion notification ever fired while backgrounded.
            // Same reason as `completedTurn` above: only notify for a turn that
            // was actually live here, or a drained post-Stop completion would
            // push "your turn finished" for a turn the user cancelled.
            if payload.status == "complete", wasStreaming {
                NotificationService.shared.notifyTurnComplete(
                    sessionTitle: state.sessionTitle,
                    preview: payload.text.truncated(to: 80),
                    sessionID: eventSessionID
                )
            }
        }
    }

    private func hasPendingWorker(in messages: [ChatMessage], runtimeID: String) -> Bool {
        messages.contains { message in
            message.attachedRuns.contains { $0.ownerSessionID == runtimeID && $0.status.isLive }
        }
    }

    /// Look up existing ownership before looking at the streaming shell. Only
    /// spawn/start can establish an attachment, never a tool or completion.
    private func applyAttachedWorkerEvent(_ event: GatewayEvent, runtimeID: String,
                                          state: inout SessionRuntimeState) -> Int? {
        let workerID: String?
        let admitsWorker: Bool
        switch event {
        case .subagentSpawnRequested(let payload), .subagentStart(let payload):
            workerID = payload.subagentID
            admitsWorker = true
        case .subagentTool(let payload):
            workerID = payload.subagentID
            admitsWorker = false
        case .subagentComplete(let payload):
            workerID = payload.subagentID
            admitsWorker = false
        default:
            return nil
        }
        guard let workerID, !workerID.isEmpty else { return nil }
        if let index = state.messages.lastIndex(where: { message in
            message.attachedRuns.contains { $0.id == workerID && $0.ownerSessionID == runtimeID }
        }) {
            return AttachedRun.apply(event, to: &state.messages[index].attachedRuns) ? index : nil
        }
        guard admitsWorker, state.isStreaming, let messageID = state.streamingMessageID,
              let index = state.messages.lastIndex(where: { $0.id == messageID }),
              !state.messages[index].attachedRuns.contains(where: { $0.id == workerID }) else { return nil }
        let dispatchID = delegatingToolID(in: state.activeToolCalls, requireDispatch: true)
        guard AttachedRun.apply(event, to: &state.messages[index].attachedRuns, dispatchToolID: dispatchID),
              let runIndex = state.messages[index].attachedRuns.indices.last else { return nil }
        state.messages[index].attachedRuns[runIndex].ownerSessionID = runtimeID
        return index
    }

    /// The main-chain tool call a subagent spawn should attach to: the
    /// currently-running delegate/dispatch tool, falling back to the most
    /// recently started running tool (spawns only ever occur inside one).
    private func delegatingToolID(in toolCalls: [String: ToolCallRecord], requireDispatch: Bool = false) -> String? {
        let running = toolCalls.values.filter { !$0.isComplete }
        let delegates = running.filter {
            ThoughtGraphLayoutEngine.ToolCategory.classify(name: $0.name) == .agent
        }
        let pool = delegates.isEmpty && !requireDispatch ? running : delegates
        return pool.max(by: {
            ($0.startedAt ?? .distantPast) < ($1.startedAt ?? .distantPast)
        })?.id
    }

    internal func attachedRunTail(messageID: UUID, run: AttachedRun) async throws -> String? {
        guard let client = gatewayClient as? GatewayClient,
              let owner = run.ownerSessionID, canReadAttachedRun(messageID: messageID, run: run) else { return nil }
        let text = try await client.attachedRunTail(sessionID: owner, workerID: run.id)
        guard gatewayClient === client, canReadAttachedRun(messageID: messageID, run: run) else { return nil }
        return text
    }

    private func canReadAttachedRun(messageID: UUID, run: AttachedRun) -> Bool {
        guard let sessionID, runtimeSessionID(for: displaySessionID(for: sessionID)) == run.ownerSessionID,
              streamingMessageID == messageID,
              let message = messages.last(where: { $0.id == messageID }), message.isStreaming else { return false }
        return message.attachedRuns.contains {
            $0.id == run.id && $0.ownerSessionID == run.ownerSessionID && $0.status == .running
        }
    }

    /// Feed a subagent.* event into the thought-graph integrator.
    /// Only the visible session's turn is tracked (the graph is turn-scoped).
    private func applySubagentEvent(_ event: GatewayEvent, toolCalls: [String: ToolCallRecord]) {
        switch event {
        case .subagentSpawnRequested(let payload):
            subagentGraph.upsertAgent(
                payload: payload,
                running: false,
                delegatingToolID: delegatingToolID(in: toolCalls)
            )
        case .subagentStart(let payload):
            subagentGraph.upsertAgent(
                payload: payload,
                running: true,
                delegatingToolID: delegatingToolID(in: toolCalls)
            )
        case .subagentComplete(let payload):
            subagentGraph.completeAgent(payload: payload)
        case .subagentTool(let payload):
            subagentGraph.recordTool(payload: payload)
        case .subagentThinking(let text, let subagentID),
             .subagentProgress(let text, let subagentID):
            subagentGraph.appendThinking(text, subagentID: subagentID)
        default:
            break
        }
    }

    private func handleEvent(_ event: GatewayEvent, eventSessionID: String?) {
        if let eventSessionID, !eventSessionID.isEmpty {
            applySessionEvent(event, to: eventSessionID)
            return
        }

        if let sessionID, privateThreadSessions.contains(displaySessionID(for: sessionID)) {
            // Legacy unscoped tool events do not establish private-thread ownership.
            switch event {
            case .toolStart, .toolComplete, .toolProgress, .toolOutputRisk: return
            default: break
            }
        }

        guard shouldApplyGlobalEvent(event) || sessionID != nil else {
            log.info("ChatViewModel ignored global event current=\(self.sessionID ?? "nil") event=\(event.debugName)")
            gatewayClient?.recordDroppedEvent(event, sessionID: eventSessionID, reason: "no active session")
            return
        }

        switch event {
        case .gatewayReady, .activityCreated, .activityUpdated, .reviewSummary, .artifactChanged,
             .artifactQueryChanged, .artifactCommentChanged, .learningChanged, .architectureChanged,
             .serviceLog, .forumChanged, .sessionTitle, .unknown:
            break

        case .sessionInfo(let info):
            // Same empty-model guard as the session-scoped handler: "" means
            // "routed per-turn / no pinned override", and adopting it wiped a
            // badge that was correct a moment earlier.
            if !info.model.isEmpty {
                currentModel = info.model
            }
            // A session-less session.info (gateway default announcement on
            // connect) must not mark a nonexistent session ready — that would
            // unlock the composer/picker before session.create succeeds.
            if sessionID != nil {
                isSessionReady = true
            }
            // Seed the compaction counter (without emitting) so a session that
            // already compacted before connect doesn't fabricate a fold later.
            if let sid = sessionID {
                seedCompactionBaseline(displayID: displaySessionID(for: sid), usage: info.usage)
            }

        case .messageStart:
            // Streaming begins — avatar is speaking
            guard isStreaming else { break }
            avatarState = .speaking
            reasoningGraph.reset()
            subagentGraph.reset()
            currentTurnCompactions = []
            manualCompactionsThisTurn = 0

        case .messageDelta(let text, _):
            recordPerfEvent("messageDelta", bytes: text.count)
            // Append streaming text to the current assistant message. Ignore
            // late deltas after an interrupt; the gateway can still drain one
            // in-flight turn after the UI has already stopped it locally.
            guard isStreaming else { break }
            appendPendingVisibleMessageDelta(text, owner: displaySessionID(for: sessionID ?? ""))

        case .messageComplete(payload: let payload):
            flushPendingVisibleEventDeltas()
            // Finalize the assistant message. If the user already hit Stop,
            // `streamingMessageID` is nil; ignore the late completion so it
            // doesn't resurrect an interrupted turn in the UI.
            guard let msgID = streamingMessageID,
                  let idx = messages.firstIndex(where: { $0.id == msgID }) else {
                // Nothing to stamp, but the turn ended — settle the flags rather
                // than leaving `isStreaming` latched on. See the same guard on
                // the session-scoped path: a stuck flag both holds the avatar on
                // "Thinking…" and blocks the next submit.
                activeToolCalls = [:]
                isStreaming = false
                avatarState = .idle
                isRemoteTurn = false
                Task { await reasoningGraph.finalize() }
                return
            }

            messages[idx].content = payload.text
            messages[idx].isStreaming = false
            if messages[idx].sentAt == nil { messages[idx].sentAt = Date() }
            messages[idx].usage = payload.usage
            messages[idx].status = payload.status
            finishThinkingTrace(on: &messages[idx], finalReasoning: payload.reasoning)
            // Merge any accumulated tool calls into the message
            messages[idx].toolCalls = Array(activeToolCalls.values)
            // Detect an automatic compaction from the counter delta BEFORE
            // snapshotting so the fold persists on this turn (foreground path is
            // always the displayed session). Keyed by the same displayID as the
            // background path so both reconcile against one baseline.
            noteCompactionCounter(
                displayID: displaySessionID(for: sessionID ?? ""),
                usage: payload.usage,
                isDisplayed: true
            )
            messages[idx].graphSnapshot = captureGraphSnapshot()
            // Record the skills that shaped this turn — attached up front plus
            // whatever the agent read via `skill_view` — so the turn stays
            // attributable after the attachment set moves on.
            messages[idx].skills = currentTurnSkills
            loadedSkills = []

            activeToolCalls = [:]
            isStreaming = false
            streamingMessageID = nil
            streamStartDate = nil
            avatarState = .idle

            // Extract attachments and pre-fetch remote ones
            messages[idx].attachments = attachments(from: payload.text)
            prefetchRemoteAttachments()

            writePerfSnapshot("messageComplete")

            // Persist to local storage after each completed response
            saveHistory()

            // Positive reinforcement celebration
            CelebrationManager.shared.onResponseComplete(sessionID: sessionID ?? "", duration: 0)

            // Text-to-speech summary
            TTSService.shared.speakLastAssistantMessage(messages)

            // Hands-free conversation: reopen the mic once the spoken reply ends.
            handleConversationResponseComplete()

            // Notify if app is backgrounded or this isn't the active session
            let preview = payload.text.truncated(to: 80)
            if let sid = sessionID {
                NotificationService.shared.notifyResponseComplete(
                    sessionTitle: sessionTitle,
                    preview: preview,
                    sessionID: sid
                )
            }

            Task { await reasoningGraph.finalize() }

            // ── Curriculum / Quiz Response Handling ──
            // Curriculum first, for the same reason as the session-routed
            // path (2610): a course carries `questions` arrays inside its
            // steps, so the quiz parser would claim it and reduce a whole
            // course to one loose quiz. This path previously skipped the
            // curriculum check entirely — a course arriving via the legacy
            // no-session-id event was never persisted.
            if let course = CurriculumResponse.extract(from: payload.text) {
                log.info("Curriculum parsed (legacy path): \(course.modules.count) modules")
                LearningStore.shared.saveCourse(course)
                curriculumReady = course
            } else {
                applyLearningArtifacts(from: payload.text, sessionID: eventSessionID)
            }

        case .toolStart(payload: let payload):
            recordPerfEvent("toolStart")
            guard isStreaming else { break }
            avatarState = .toolUse
            activeToolCalls[payload.toolID] = ToolCallRecord(
                id: payload.toolID,
                name: payload.name,
                context: payload.context,
                startedAt: Date()
            )
            if let record = skillRecord(forToolNamed: payload.name, context: payload.context) {
                loadedSkills.appendSkillRecord(record)
            }

        case .toolComplete(payload: let payload):
            recordPerfEvent("toolComplete")
            guard isStreaming else { break }
            if var record = activeToolCalls[payload.toolID] {
                record.summary = payload.summary
                record.durationSeconds = payload.durationSeconds
                record.inlineDiff = payload.inlineDiff
                record.isComplete = true
                record.completedAt = Date()
                activeToolCalls[payload.toolID] = record
            }

        case .toolProgress(let name, let preview):
            recordPerfEvent("toolProgress", bytes: preview.count)
            guard isStreaming else { break }
            // Update matching tool call's progress display
            for (key, var record) in activeToolCalls where record.name == name && !record.isComplete {
                record.context = preview
                activeToolCalls[key] = record
            }

        case .toolGenerating:
            break

        case .toolOutputRisk(let payload):
            // No isStreaming gate: the scanner's verdict can trail the turn.
            applyToolRisk(payload, activeToolCalls: &activeToolCalls, messages: &messages)

        case .moaReference(let label, let text, _):
            guard isStreaming else { break }
            appendMoAReference(label: label, text: text, to: &messages)

        case .moaAggregating(let aggregator):
            guard isStreaming else { break }
            showTransientStatus(aggregator.isEmpty ? "aggregating" : "aggregating via \(aggregator)")

        case .reaction(let kind):
            handleReaction(kind: kind)

        case .reasoningDelta(let text):
            // Thinking/reasoning — avatar thinks
            guard isStreaming else { break }
            if avatarState != .toolUse && avatarState != .thinking { avatarState = .thinking }
            appendPendingVisibleReasoningDelta(text, owner: displaySessionID(for: sessionID ?? ""))
            reasoningGraph.feed(delta: text)

        case .thinkingDelta(let text):
            guard isStreaming else { break }
            if avatarState != .toolUse && avatarState != .thinking { avatarState = .thinking }
            // Append to last assistant message's reasoning (thinking IS reasoning
            // from the model's perspective — e.g. GLM-5.1 fires thinking.delta
            // not reasoning.delta).  Show it live so the user sees progress.
            let separator: String
            if let idx = messages.lastIndex(where: { $0.role == .assistant && $0.isStreaming }),
               messages[idx].reasoning?.isEmpty == false {
                separator = "\n"
            } else {
                separator = ""
            }
            appendPendingVisibleThinkingDelta(
                text,
                owner: displaySessionID(for: sessionID ?? ""),
                separator: separator
            )

        case .reasoningAvailable:
            break

        case .approvalRequest(payload: let payload):
            // Append, never replace: a concurrent subagent's request arriving
            // here used to overwrite the visible one while its agent thread
            // stayed blocked until the gateway timed it out.
            var queue = approvalQueue
            queue.enqueue(payload)
            setApprovalQueue(queue)

        case .statusUpdate(let kind, let text):
            // Includes browser.progress / preview.restart.* (folded into
            // statusUpdate at decode) — transient line, no transcript entry.
            // A live `/compress` (kind="compressing") is the precise moment of a
            // manual fold — draw it on the graph as well as flashing the line.
            if kind == "compressing" {
                recordManualCompaction()
            }
            showTransientStatus(text)

        case .error(let message):
            self.error = message
            isStreaming = false
            avatarState = .error
            finishStreaming(status: "error")
            writePerfSnapshot("error")

        case .skinChanged:
            break

        case .subagentSpawnRequested, .subagentStart, .subagentComplete, .subagentTool, .subagentProgress, .subagentThinking:
            // Spawn-tree bookkeeping lives in SpawnTreeStore; feed the
            // thought graph's agent subtrees here.
            applySubagentEvent(event, toolCalls: activeToolCalls)

        case .backgroundComplete:
            break

        case .clarifyRequest(payload: let payload):
            pendingClarify = payload

        case .sudoRequest:
            // TODO: Present sudo password dialog
            break

        case .secretRequest:
            // TODO: Present secret input dialog
            break

        case .requestCancelled(let id, _, _):
            if pendingClarify?.requestID == id {
                pendingClarify = nil
            }
            var queue = approvalQueue
            queue.remove(requestID: id)
            setApprovalQueue(queue)

        case .voiceTranscript, .voiceStatus:
            break
        }
    }

    private func notifyResponseCompleteIfNeeded(payload: MessageCompletePayload, eventSessionID: String?) {
        guard payload.status == "complete" else { return }
        let sid = eventSessionID ?? sessionID
        guard let sid, !sid.isEmpty else { return }

        let title: String
        if sid == sessionID {
            title = sessionTitle.isEmpty ? "Response complete" : sessionTitle
        } else {
            title = "Session \(sid.prefix(8))"
        }

        let preview = payload.text.isEmpty ? "Response complete" : payload.text.truncated(to: 80)
        NotificationService.shared.notifyResponseComplete(
            sessionTitle: title,
            preview: preview,
            sessionID: sid
        )
    }
}
