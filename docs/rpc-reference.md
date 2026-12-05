# Gateway RPC & Event Reference

The complete catalog of WebSocket JSON-RPC methods Portal calls on a **Harness** gateway
([`ethenotethan/harness`](https://github.com/ethenotethan/harness), the opinionated Hermes
Agent fork Portal is the client for), the server events it handles, and the connection
lifecycle. Generated from the `GatewayClient` sources — keep it in sync when adding
methods. Almost everything here is Harness-only: stock hermes-agent has no `/v1/ws`. The
server side of each surface is documented in Harness under `docs/api/`, and the full
fork diff is at [ethenotethan.github.io/harness](https://ethenotethan.github.io/harness/).

- **Outbound RPCs** are dispatched through `GatewayClient.call(_ method:params:)`.
- **Inbound events** arrive as `method: "event"` notifications and are decoded into the
  `GatewayEvent` enum (`Models/GatewayEvent.swift`).
- Source files: `Services/GatewayClient.swift`, `GatewayClient+Wiki.swift`,
  `GatewayClient+Feed.swift`, `Models/GatewayEvent.swift`.

## Transport & Wire Format

JSON-RPC 2.0 over a single WebSocket (`/v1/ws`). Requests carry an incrementing `id`;
responses echo it; events are id-less notifications.

```jsonc
// Request (client → server)
{"jsonrpc":"2.0","id":1,"method":"session.create","params":{"cols":120}}
// Response (server → client)
{"jsonrpc":"2.0","id":1,"result":{"session_id":"abc123","session_key":"20260501_112429_d91274"}}
// Event (server → client, no id)
{"jsonrpc":"2.0","method":"event","params":{"type":"message.delta","session_id":"abc123","payload":{"text":"Hi"}}}
// Error
{"jsonrpc":"2.0","id":1,"error":{"code":4001,"message":"session not found"}}
```

Responses are routed back to awaiting callers via `pendingRequests[id]` (an
`NSLock`-protected map of `CheckedContinuation`). Inbound parsing runs off the main
actor (`Task.detached`) while preserving per-connection ordering.

## Connection Lifecycle

| Step | Detail |
|------|--------|
| HTTP health probe | `HEAD <scheme>://<host>/health` (5s timeout) before the WS handshake |
| CF Access verify | If a `CF_Authorization` cookie is set: `GET /health` — 200 ok; 302/401/403 → clear cookie + fail |
| WS handshake | `Authorization: Bearer <key>` header (+ CF cookie); ping/pong every 15s |
| Auto-reconnect | Exponential backoff 1s → 2s → 4s → … → max 30s, up to 10 attempts |
| Session resume | On reconnect, resume via `lastSessionKey` (database-format session key) |
| Intentional close | `isIntentionalDisconnect = true` bypasses auto-reconnect |

**Session ID formats:** short hex `session_id` (current connection, used in most RPCs)
vs. database-format `session_key` (e.g. `20260501_112429_d91274`, used to resume).

## Outbound RPC Methods

### session.*

| Method | Params | Description |
|--------|--------|-------------|
| `session.create` | `cols` (int, default 120) | Create a session; returns `session_id` (hex) + `session_key` (db) |
| `session.list` | — | List sessions: `id`, `title`, `preview`, `started_at`, `message_count`, `source`, run state |
| `session.resume` | `session_id` (db key) | Resume a session; returns new hex `session_id` + `messages` history |
| `session.history` | `session_id` | Conversation history messages |
| `session.title` | `session_id` (hex) | Resolve title + `session_key` from a hex ID |
| `session.set_prompt` | `session_id`, `prompt` | Set an ephemeral system prompt (not persisted) |
| `session.attach_skills` | `session_id`, `skills` (`[String]`) | Activate skills for a session |
| `session.usage` | `session_id` | Token usage: `prompt_tokens`, `completion_tokens`, `total_tokens` |
| `session.timeline` | `session_id` | All session events for playback visualization |
| `session.prompt_breakdown` | `session_id` | Prompt assembly breakdown + token allocation |
| `session.interrupt` | `session_id` | Interrupt the current turn |
| `session.close` | `session_id` | Close / finalize a session |

### prompt.* / approval.*

| Method | Params | Description |
|--------|--------|-------------|
| `prompt.submit` | `session_id`, `text` | Submit a user message; triggers a turn (async) |
| `approval.respond` | `session_id`, `choice`, `all` (bool), `request_id?` | Respond to an approval request; `request_id` resolves that one, `all` every pending one, neither the oldest |
| `client.capabilities` | `server_requests` (bool) | Sent once per socket after it opens: this connection answers server→client requests |
| `clarify.lock` | `request_id`, `question_id`, `answer` (null = skipped) | Lock one answer of a server→client `clarify` request; returns `remaining` question ids |
| `clarify.respond` | `request_id`, `answer` | Legacy answer to a `clarify.request` event (gateways predating server→client requests) |

### delegation.* / subagent.* / spawn_tree.*

| Method | Params | Description |
|--------|--------|-------------|
| `delegation.status` | — | Active subagent counts + depth/capacity limits |
| `subagent.interrupt` | `subagent_id`, `session_id?` | Interrupt a running subagent |
| `spawn_tree.list` | `session_id?`, `cross_session` (bool), `limit` | List spawn-tree snapshots |
| `spawn_tree.load` | `path` | Load a specific spawn-tree snapshot |

### skills.* / commands.* / slash.*

| Method | Params | Description |
|--------|--------|-------------|
| `skills.manage` (list) | `action:"list"` | Skills grouped by category |
| `skills.manage` (inspect) | `action:"inspect"`, `query` | Skill metadata |
| `skills.get` | `skill_id`, `file_path?` | Full `SKILL.md` content (or one file in the skill dir) with `read_only` |
| `skills.update` | `skill_id`, `content` | Overwrite `SKILL.md`; returns the updated `skill` |
| `skills.manage` (search) | `action:"search"`, `query` | Search skills; returns `results` |
| `skills.manage` (install) | `action:"install"`, `query` | Install a skill |
| `skills.manage` (uninstall) | `action:"uninstall"`, `query` | Uninstall; on code 4017, falls back to `slash.exec` |
| `skills.reload` | — | Reload skills; returns `added`/`removed`/`total` + `output` |
| `commands.catalog` | — | Slash-command catalog (`[name, description]` pairs) |
| `slash.exec` | `command`, `session_id` | Execute a slash command |

### activity.*

| Method | Params | Description |
|--------|--------|-------------|
| `activity.list` | `limit`, `include_read`, `include_dismissed` | Inbox items + `total` |
| `activity.mark_read` | `activity_id`, `read` (bool) | Mark read/unread |
| `activity.dismiss` | `activity_id` | Dismiss an item |
| `activity.artifacts.get` | `artifact_id` | Fetch artifact content |

### artifact.categorize

| Method | Params | Description |
|--------|--------|-------------|
| `artifact.categorize` | `id`, `category` (`""` = unfiled) | File an artifact under a folder → `{artifact}` (summary, no content). Metadata only: no revision, `rev` and `updated_at` unchanged. The gateway may respell `category` to match an existing folder. Gated on the `artifact.categorize` capability (`supportsArtifactCategories`); `artifact.set` also accepts `category` |

### artifact.query.*

The read side of artifact intents: an HTML artifact's page asks for data
through inert `data-hermes-query` / `data-hermes-params` attributes; the
client validates the parameters against the artifact's `queries` manifest and
calls these. The caller never names a handler or sends query text — see the
gateway contract in `harness/docs/api/artifact-queries.md`.

| Method | Params | Description |
|--------|--------|-------------|
| `artifact.query.invoke` | `artifact_id`, `artifact_rev`, `query_id`, `params?` (object), `cursor?` | Run a declared query → `{status: ok|failed|conflict|unsupported, data, etag, params, next_cursor?}`. **-32601** on gateways without the surface (client shows `unsupported`) |
| `artifact.query.subscribe` | `artifact_id`, `artifact_rev`, `query_id`, `params?` | Same result plus `subscription` (handle) and `interval_s`; the gateway re-runs the slot and emits `artifact.query.changed` only when the etag differs |
| `artifact.query.unsubscribe` | `subscription` | Drop a handle; the slot stops being polled with its last subscriber |
| `artifact.query.handlers` | — | Registered read handlers and their parameter schemas (what a manifest may declare against) |

### artifact.share

Everything is private unless its owner shares it. `artifact.share {id,
shared}` shares one artifact with everyone invited to the gateway, or makes it
private again; the gateway also shares by folder (`artifact.share_folder`),
which Portal does not expose yet. `artifact.list` marks each artifact `shared`,
which is what `ArtifactSharingStore` reads. Owner or admin only; the Share
control appears when the gateway advertises `artifact.share`.

Connected as a member, Portal shows the forum and a "Shared artifacts" list:
`artifact.list` answers a member with the shared artifacts only, and a private
one reads as not found. A member can edit a shared artifact; its buttons and
live queries do nothing for them, since those run on the gateway.

### artifact.comment.*

Comments the reader pins to a spot on a rendered HTML artifact. The page
reports only where the reader clicked (`hermes-artifact-comment://`, nonce'd,
trusted clicks only); the note is typed in native chrome and stored by the
gateway beside the artifact, where the agent reads it. Server-side gateway
contract in `harness/website/docs/developer-guide/api/artifact-comments.md`.

| Method | Params | Purpose |
|--------|--------|---------|
| `artifact.comment.list` | `artifact_id` | Every comment on the artifact, oldest first → `{comments: [{id, artifact_id, rev, anchor: {selector, x, y, text}, author, body, created_at, resolved, resolved_by?}]}`. **-32601** on gateways without the surface (no comment controls shown) |
| `artifact.comment.add` | `artifact_id`, `artifact_rev`, `body`, `author`, `anchor?` | Pin a comment written against `artifact_rev` → `{comment}`. Appends no revision |
| `artifact.comment.resolve` | `artifact_id`, `comment_id`, `resolved`, `resolved_by` | Mark addressed or reopen → `{comment}` |
| `artifact.comment.delete` | `artifact_id`, `comment_id` | Remove one comment; **4004** (already gone) is treated as success |

### forum.*

Channels the people on one gateway share, where a message that mentions
`@portal` is answered by an agent session in its thread. The caller is the
socket's identity: the owner (connected with the API key) or a person the owner
invited (connected with their own token in the same field). A `member` token
reaches `forum.*` only, and Portal then shows the forum and nothing else; an
`admin` token reaches everything. Server-side gateway contract in
`harness/website/docs/developer-guide/api/forum.md`.

| Method | Params | Purpose |
|--------|--------|---------|
| `forum.whoami` | — | `{me: {id, name, role}, agent: {id, name, mention}}`. **-32601** on gateways without a forum (no Forum surface shown) |
| `forum.member.list` | — | The owner and every member who can still connect |
| `forum.member.create` | `username`, `name`, `password`, `role` | Add a person who signs in with a username and a password → `{member}`. Owner or admin |
| `forum.member.set_password` | `current_password`, `password`, `token` (own); `member_id`, `password` (reset another's) | Change a password. A reset signs that person out everywhere |
| `forum.logout` | `token` | Sign this device out of its account |
| `forum.member.revoke` | `member_id` | Stop a member's token working. Owner or admin |
| `forum.channel.list` | — | Channels by name, each with `last_seq` |
| `forum.channel.create` | `name`, `topic` | Open a channel → `{channel}` |
| `forum.channel.update` | `channel_id`, `context?`, `agent_profile?` | Change the brief every agent session in the channel starts with, or (owner or admin) the profile its agent runs as → `{channel}` |
| `forum.channel.archive` | `channel_id` | Hide a channel and close it to new messages. Owner or admin |
| `forum.member.rename` | `name` | Change the caller's own display name → `{member}` |
| `forum.agent.status` | `profile` | Whether that profile may answer in the forum → `{profile, ready, problem?}` |
| `forum.agent.setup` | `profile`, `folders: [{path, write}]` | Make a profile a forum agent: a clone of the owner's, sandboxed to those folders → `{created, folders, keys, removed, docker_available, problem?}`. Owner or admin |
| `forum.message.list` | `channel_id`, `before_seq?` | A page of messages, oldest first → `{messages, has_more}` |
| `forum.message.post` | `channel_id`, `body`, `thread_id?` | Post as the caller → `{message, reply?}`; `reply` is the agent's placeholder when it was mentioned |
| `forum.thread.session` | `message_id` | What the agent did to write that reply → `{messages: [{role, text} \| {role: "tool", name, context}]}`. Read-only; the session is the channel agent's, which this client's own session list does not hold |

Events `forum.message.posted`, `forum.message.updated` (the agent's reply was
written or failed), `forum.channel.changed` and `forum.member.changed` are
pushed to every connected client and applied by `ForumStore`.

Signing in is HTTP, before there is a socket: `POST /v1/forum/login {username,
password}` → `{member, token}` (`ForumSignIn`). Portal saves the gateway with
that token as its API key and connects as usual; the password is not kept.
Whoever holds the gateway's key is prompted to create an `admin` account in
their own name and is switched to it.

The agent that answers in a channel is never the gateway owner's own: it is
the channel's `agent_profile`, a separate profile with its own memory and
artifacts whose sandbox mounts only the folders the owner chose. An invitation
is handed over as a sign-in link, `hermesnative://forum-join?gateway=…&token=…&name=…`,
which Portal acts on only after the reader confirms the gateway it names.

### cron.*

| Method | Params | Description |
|--------|--------|-------------|
| `cron.manage` | `action:"list"` | Cron jobs: `job_id`, `name`, `schedule`, `next_run_at`, `last_run_at`, `last_status`, `enabled`, `prompt_preview` (100 chars + `...`), `source_files?`, … |
| `cron.manage` | `action:"describe"`, `name` (job id) | One job with the **full** `prompt`, its `inputs`/`outputs`/`side_effects`/`source_files`/`context_from`, and `source_files_resolved` (same shape as the graph node's `source_files`). **4404** unknown job |
| `cron.manage` | `action:"update"`, `name` (job id), any of `prompt`, `job_name` (new name), `schedule`, `deliver`, `inputs`, `outputs`, `side_effects`, `source_files`, `script`, `monitor_script`, `monitor_url`, `context_from`, `workdir`, `skills`, `enabled_toolsets`, `repeat` | Edit a job. `name` is already the identifier, so the new name travels as `job_name`. **4017** when the harness refuses the edit; **4016** on a harness too old to have `update` |
| `cron.manage` | `action:"history"`, `name`, `limit?` | Execution ledger, newest first: `runs[]` (`status`, `claimed_at`, `started_at`, `finished_at`, `error`) + `job_name`, `count` |
| `cron.manage` | `action:"pause"` / `"resume"` / `"remove"` / `"add"`, `name` | Lifecycle; `add` also takes `schedule`, `prompt` |
| `cron.graph` | — | Dataflow graph: `nodes` (kind `cron` / `source` / `artifact` / `sink` / `service` / `object`) + typed `edges`. A `cron` node carries `source_files[]`: `{path, declared, role: script|monitor|declared, root?, rel?, exists}` — the job's code, each resolved onto a `files.read` root when it lives under one. Not part of the commitment digest (see `CronGraphDigest`) |

### architecture.*

Per-service architecture models: a service declared by a manifest on the gateway
(`~/.hermes/services/architecture/<id>.json`, a local checkout or a GitHub
repository) has a compiler-emitted model the gateway reads, snapshots per
revision and checks on demand. Portal opens it from the service node on the
dataflow graph (`ArchitectureSurfaceView`), rendering the model natively, one
tab per contract section (system map, extraction map, CI gates, inventory). Contract:
`harness/docs/api/architecture.md`.

| Method | Params | Description |
|--------|--------|-------------|
| `architecture.describe` | `service` (graph id `arch:<id>`), `revision?` | `{service, revision, source, stored_at, summary, check, contract, model}` — the current model, read now and snapshotted, or a stored revision; `contract` is `{name, version, major, minor, schema_digest}` of the hermes.architecture contract the gateway validated the model against (vendored in Portal at `architecture/contract/`). **4029** missing service, **4030** unknown, **4032** model missing/invalid, **4033** model does not conform to the contract (message lists the problems), **4404** no such revision |
| `architecture.check` | `service` | Runs the manifest's `check` in the service root (local only) → `{service, check: {status: passed\|failed\|unavailable, exit_code?, output?, reason?, revision, checked_at, duration_s}}` |
| `architecture.list` | — | Every manifest service with its `status` (the node annotation, which now also carries `conforming`, `contract` and the resolved `logs` sinks) — not called by Portal yet |
| `architecture.history` | `service` | `{service, latest, revisions: [{revision, stored_at, source, summary, contract?, check?, commit?: {sha, author, date, subject}, commits_since_previous?: [...], deployed?, deployed_at?}], runtime?: {graph_id, provider, started_at?, pid?, revision?}}` — every stored revision with the git commit behind it and the commits since the previous stored one (local checkouts); `deployed` marks the revision the checkout is at now. Drives the Revisions tab |
| `architecture.diff` | `service`, `from?`, `to?` | `{service, from, to, nodes: {added, removed}, edges: {added, removed}, invariants: {added, removed, changed: [{id, from, to}]}, files: {added, removed, changed: [{path, lines_from, lines_to}]}, gates: {jobs_added, jobs_removed, ratchets_added, ratchets_removed}, summary: {from, to}, git?: {commits, stat: [{path, additions, deletions}], truncated}}` — a structural diff between two stored revisions by stable identity (`history_key`); `to` defaults to the latest, `from` to the one before. **4404** unknown revision |

`cron.graph` service nodes declared by a manifest carry an `architecture`
annotation `{ref, source, revision, model, snapshots, check?: {status, checked_at}, summary?, conforming?, contract?}`
and their `source_files`, resolved onto the `arch-<id>` browse root the gateway
exposes for the checkout. `architecture.describe`'s `service` entry carries the
manifest's resolved `logs` sinks (`{id, kind: file|directory|launchd_stdout|launchd_stderr,
label, path, exists, size_bytes, modified_at}`; local services must declare at
least one or they are non-conforming) and the envelope carries `is_latest` so a
described older snapshot can say so.

### service.*

Log capture for a service node on the dataflow graph. Sinks are a runtime
property declared in the service's architecture manifest (a local service must
declare at least one or it is non-conforming), so the methods take the graph
service id rather than a model, and only declared sinks are ever read. Drives the
Logs tab of `ArchitectureSurfaceView`.

| Method | Params | Description |
|--------|--------|-------------|
| `service.logs` | `service`, `sink?`, `lines?` (default 200, max 2000), `cursor?` | `{service, sink, sinks, lines, cursor, truncated, rotated?, encoding}` — the last `lines` lines of a declared log sink, or every complete line appended since `cursor`; only sinks the manifest declares are readable. `service` is the graph service id (`arch:<id>`; `launchd:<label>` nodes later). **4042** log capture not implemented for this provider (docker/nomad/process) — shown verbatim in the Logs tab, **4040** unknown sink, **4041** sink missing, **4030** unknown service, **4001** bad params |
| `service.logs.follow` | `service`, `sink?`, `enabled` | `{following, sink, cursor}` — start or stop following a sink; new lines then arrive as `service.log` events (one follower per sink, stopped after ten idle minutes) |

### wiki.*

| Method | Params | Description |
|--------|--------|-------------|
| `wiki.list` | — | Available wikis (`name`, `path`) |
| `wiki.scan` | `wiki?` | Full graph: `pages` + `links` (source/target/type) |
| `wiki.page` | `path`, `wiki?` | Single page: `frontmatter` + `body` |
| `wiki.update` | `path`, `body`, `frontmatter?`, `if_match?`, `force?`, `wiki?` | Write a page (full replace) → stored page + fresh `updated`. **409** on stale `if_match` |
| `wiki.taxonomy` | `wiki?` | Hierarchical taxonomy `flat_paths` |
| `wiki.expand_links` | `slug`, `wiki?` | Expand integration links → `{type, status, title, url}` |
| `wiki.changesets` | `wiki?`, `page?`, `action?`, `trigger?`, `since?`, `until?`, `limit`, `offset` | Edit-history timeline (newest first) + `total` for pagination |

#### `wiki.update` semantics

The one write method on the surface. The wiki is agent-maintained, so the
contract is built around **optimistic concurrency**: the client reads a page,
edits locally, and writes back with the `updated` it read as a precondition.

- `path` (string, required): page path relative to the wiki root. Must resolve
  INSIDE the root — traversal (`..`, absolute paths) → `-32602` (invalid params).
- `body` (string, required): the FULL markdown body. Wholesale replacement;
  there is no patch/diff mode.
- `frontmatter` (object, optional): when present, REPLACES the entire
  frontmatter block (keys absent from the object are dropped). When omitted,
  the existing frontmatter is preserved untouched.
- `updated` is always set by the server (authoritative timestamp) and returned
  in the result — clients must not trust their own clock for it.
- `if_match` (string, optional): optimistic-concurrency precondition — the
  `updated` value the client read at load time. When present and ≠ the
  server's current `updated`, the write is rejected (the page changed under
  the editor, typically an agent write).
- `force` (bool, default `false`): bypasses the `if_match` precondition — the
  "save anyway" path after the user reviews a conflict.
- **Success result**: `{ "frontmatter": {...}, "body": "...", "path": "...",
  "updated": "..." }` — the stored page (the `wiki.page` shape + `updated`).
- **Conflict**: error code **409** (mirrors HTTP), message beginning
  `conflict:`, with `data.latest` carrying the current stored page (same
  shape) so the client can offer reload/merge/force without a re-fetch.
- **Side effects**: the file is written, a changeset is recorded
  (`trigger: manual`, `action: update` — `create` when the page is new), and
  the git commit is captured as usual, so the edit shows up in
  `wiki.changesets` and `wiki.changeset_diff` like any other change.
- A non-existent `path` CREATES the page (`action: create`); clients editing
  existing pages should always send `if_match` so an unexpected create can't
  silently clobber a concurrent create.

Centaur sessions browse the same wiki UI through `CentaurWikiClient`
(`Services/CentaurWikiClient.swift` + `+Timeline.swift`) — plain HTTP GETs
against Darkbloom's wiki-api instead of these RPCs: `/wiki/graph`,
`/wiki/page/{id}`, `/wiki/search`, plus two Centaur-only timeline surfaces
gated by `WikiEventTimelineProviding` conformance (GatewayClient does not
conform, so Hermes wikis never show the Events button):

| Endpoint | Params | Description |
|----------|--------|-------------|
| `GET /wiki/timeline` | `days?`, `since?`, `until?` | Raw ingestion events on an event-time axis: `events` (kind, label, url, `occurred_at`/`ingested_at`, `event_time_estimated`, directive enrichment) + `events_by_kind` counts |
| `GET /wiki/revisions-timeline` | `days?`, `since?`, `until?` | Page-edit volume bucketed hour/day/week/month (`unit`, `buckets`) + pre-window cumulative `baseline` for the "knowledge accrued" curve |

### feed.*

| Method | Params | Description |
|--------|--------|-------------|
| `feed.get` | `sources?`, `since?`, `limit`, `offset` | Articles + `total` + `has_more` |
| `feed.sources` | — | Source name → article count |

### learning.*

Gateway-synced courses, decks, and progress. Every `set` returns `{id, rev}`;
a gateway that predates the surface answers `method not found`, which the
client's runtime probe maps to nil (local-only mode) rather than an error.

| Method | Params | Description |
|--------|--------|-------------|
| `learning.course.list` | — | Course summaries (id, title, rev, …) |
| `learning.course.get` | `id` | Full course: modules, steps, progress |
| `learning.course.set` | `id?`, `title`, `summary`, `source_session_id?` | Create/update a course → `{id, rev}` |
| `learning.course.delete` | `id` | Delete a course |
| `learning.module.set` | `course_id`, `id?`, `title?`, `overview?`, `position?` | Create/update a module → `{id, rev}` |
| `learning.step.set` | `course_id`, `module_id`, `id?`, `title?`, `type?`, `markdown?`, … | Create/update a step → `{id, rev}` |
| `learning.deck.list` | — | Flashcard deck summaries |
| `learning.deck.get` | `id` | Full deck with cards |
| `learning.deck.set` | `id?`, `topic` | Create/update a deck → `{id, rev}` |
| `learning.deck.delete` | `id` | Delete a deck |
| `learning.card.set` | `deck_id`, card fields | Create/update a flashcard |
| `learning.progress.record` | course/step identifiers + state | Record step progress |
| `learning.review.record` | deck/card identifiers + grade | Record an SRS review |
| `learning.attempt.record` | quiz identifiers + answers | Record a quiz attempt |

### config.* / image.* / capabilities

| Method | Params | Description |
|--------|--------|-------------|
| `config.set` | `key`, `value`, `session_id?` | Set a config value |
| `config.get` | `key` | Get config value(s) |
| `image.attach` | `path`, `session_id?` | Attach an image to a session |
| `gateway.capabilities` → `hermes.capabilities` → `hermes.version` | — | Capability probe, tried in order (fallback chain) |

## HTTP (non-WS) Endpoints

| Operation | Endpoint | Notes |
|-----------|----------|-------|
| Download file | `GET <gateway>/v1/files/...` | Bearer token + CF cookie; 120s timeout |
| Upload file | `POST <gateway>/v1/upload?filename=…&session_id=…` | multipart/form-data; returns `{path}` |
| Media URL resolve | client-side | `resolvedMediaURL` rewrites loopback hosts (localhost/127.0.0.1/::1) in `video_url`/`thumbnail_url`/`image_url` to the current gateway host |

## Inbound Events (`GatewayEvent`)

Events carry `type`, optional `session_id`, and a `payload`. `isLiveTurnEvent` marks
streaming-turn events.

### Connection / session
| Wire type | Enum case | Description |
|-----------|-----------|-------------|
| `gateway.ready` | `gatewayReady(skin)` | Server ready; includes theme skin |
| `session.info` | `sessionInfo(SessionInfo)` | model, reasoning effort, fast flag, tools, skills, cwd, version, usage, MCP servers |

### Chat streaming (live turn)
| Wire type | Enum case | Description |
|-----------|-----------|-------------|
| `message.start` | `messageStart` | Turn begins |
| `message.delta` | `messageDelta(text, rendered?)` | Incremental text |
| `message.complete` | `messageComplete(payload)` | `text`, `status`, optional `usage`/`reasoning`/`rendered`/`warning` |

### Tool calls (live turn)
| Wire type | Enum case | Description |
|-----------|-----------|-------------|
| `tool.start` | `toolStart(payload)` | `tool_id`, `name`, `context` |
| `tool.complete` | `toolComplete(payload)` | optional `summary`, `duration_seconds`, `inline_diff`, `todos` |
| `tool.progress` | `toolProgress(name, preview)` | In-progress preview |
| `tool.generating` | `toolGenerating(name)` | Model generating for a tool |
| `tool.output_risk` | `toolOutputRisk(payload)` | Output-security scanner verdict: `tool_id`, `name`, `risk` (low/medium/high), `findings`, `redacted` — badges the matching tool row |

### Reasoning / thinking (live turn)
| Wire type | Enum case | Description |
|-----------|-----------|-------------|
| `reasoning.delta` | `reasoningDelta(text)` | Incremental reasoning |
| `reasoning.available` | `reasoningAvailable(text)` | Complete reasoning available |
| `thinking.delta` | `thinkingDelta(text)` | Extended-thinking stream |

### Mixture-of-Agents (live turn)
| Wire type | Enum case | Description |
|-----------|-----------|-------------|
| `moa.reference` | `moaReference(label, text, count?)` | Discrete labelled reference answer from one MoA slot — rendered as a labelled thinking block ("Reference — \<label\>") |
| `moa.aggregating` | `moaAggregating(aggregator)` | Aggregation started — transient status line ("aggregating via \<name\>") |

### Subagent delegation
| Wire type | Enum case | Description |
|-----------|-----------|-------------|
| `subagent.spawn_requested` | `subagentSpawnRequested(payload)` | Spawn queued (goal, task idx, ids, depth, model) |
| `subagent.start` | `subagentStart(payload)` | Subagent started |
| `subagent.complete` | `subagentComplete(payload)` | Token counts, api_calls, cost_usd, files read/written |
| `subagent.tool` | `subagentTool(payload)` | Subagent tool call (tool_name, preview) |
| `subagent.progress` | `subagentProgress(text)` | Progress text |
| `subagent.thinking` | `subagentThinking(text)` | Thinking text |
| `background.complete` | `backgroundComplete(taskID, text)` | Background task finished |

### Blocking requests (session-scoped)

Current gateways send blocking prompts as JSON-RPC **requests** (string `srq-…` id, `method` = `clarify` / `approval` / `sudo` / `secret` / Desktop bridges, `params.session_id`). `ServerRequest` decodes the frame and replays it as the matching event below; Portal answers with a bare response frame (`JSONRPCServerResponse`): `approval` through `approval.respond`, `clarify` one question at a time through `clarify.lock`, `sudo`/`secret` as skipped (`{"value": ""}`), anything else with error `-32601`. Unanswered requests come back in `session.resume`'s `open_requests`.

| Wire type | Enum case | Description |
|-----------|-----------|-------------|
| `approval.request` | `approvalRequest(payload)` | `command`, `session_key`, optional `tool_name`/`raw_args`, `request_id` (legacy event; the `approval` request maps here) |
| `clarify.request` | `clarifyRequest(payload)` | Agent needs clarification; the `clarify` request maps here with its `questions` batch |
| `sudo.request` | `sudoRequest` | Privilege escalation request |
| `secret.request` | `secretRequest(prompt, envVar)` | Request for a secret/env var |
| `request.cancel` | `requestCancelled(id, method, reason)` | The gateway withdrew an open request (answered elsewhere, timed out, interrupted); the prompt closes |

### Status / UI / voice / activity
| Wire type | Enum case | Description |
|-----------|-----------|-------------|
| `status.update` | `statusUpdate(kind, text)` | Generic status message |
| `browser.progress` | `statusUpdate(kind: "browser", text)` | Browser automation progress (`message`, `level`) — folded into statusUpdate at decode |
| `preview.restart.progress` | `statusUpdate(kind: "preview", text)` | Preview restart progress (`task_id`, `level`, `text`) — folded into statusUpdate at decode |
| `preview.restart.complete` | `statusUpdate(kind: "preview", text)` | Preview restart finished — folded into statusUpdate at decode |
| `reaction` | `reaction(kind)` | Affection detection (e.g. `hearts`) — triggers a celebration; unknown kinds are safe |
| `error` | `error(message)` | Server error |
| `skin.changed` | `skinChanged(skin?)` | Theme changed |
| `voice.transcript` | `voiceTranscript(text, noSpeechLimit)` | Voice transcription |
| `voice.status` | `voiceStatus(state)` | Voice state change |
| `activity.created` | `activityCreated(ActivityItem)` | New inbox item |
| `activity.updated` / `activity.read` / `activity.dismissed` | `activityUpdated(ActivityItem)` | Inbox item modified (all three wire types decode to the same case) |
| `artifact.changed` | `artifactChanged(id, deleted)` | Living-artifact store mutation — id + summary fields (incl. `category`); clients refetch via `artifact.get`. Filing an artifact (`artifact.categorize`) emits it without moving `rev`, so the store adopts `category` from an equal-rev record |
| `artifact.query.changed` | `artifactQueryChanged(artifactID, queryID, status, reason)` | A subscribed query's result changed (`status: "ok"` — re-fetch via `artifact.query.invoke`) or its slot was dropped server-side (`"unsupported"` + `reason`). Etag-diffed: identical data emits nothing |
| `artifact.comment.changed` | `artifactCommentChanged(artifactID, commentID, change, open)` | A comment on an artifact was `added`, `resolved`, `reopened` or `deleted` (by this device, another, or the agent); `open` is the count left open. Clients refetch via `artifact.comment.list` |
| `learning.changed` | `learningChanged(entity, id, rev, deleted)` | Learning store mutation (course/deck) — id + rev only; clients refetch via `learning.course.get` / `learning.deck.get` |
| `architecture.changed` | `architectureChanged(service, revision, reason, status)` | A service's architecture model moved: a newly stored revision (`reason: "snapshot"`) or a finished check (`reason: "check"` + `status`). Clients refetch via `architecture.describe` |
| `service.log` | `serviceLog(ArchitectureLogEvent)` | New complete lines on a followed log sink (`service.logs.follow`): `{service, sink, lines, cursor, rotated?, stopped?}` — `rotated` when the file shrank and the tail restarted, `stopped: "idle-timeout"` when the gateway ended the follow. Max 500 lines per event |
| `review.summary` | `reviewSummary(text)` | Summary / review content |

## Errors

`GatewayError`: `.notConnected`, `.disconnected`, `.invalidResponse(String)`,
`.rpcError(JSONRPCError{code, message})`. Every `call()` checks `response.error` first
and throws `.rpcError`; a missing `result` throws `.invalidResponse`. Parsing uses
`AnyCodable` accessors (`stringValue`/`intValue`/`arrayValue`/`dictionaryValue`/…) with
nil-coalescing defaults — no force unwraps.
