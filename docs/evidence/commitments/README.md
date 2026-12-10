# Commitment qualification

These are native app captures, not an HTML proxy or fabricated server replies.
Both qualification targets compile the shipping `Sources/Portal` tree and use
its `CommitmentInboxView` and real GatewayClient against an isolated loopback
backend seeded with synthetic source conversations. The host never constructs
normal settings or reads/writes the user's gateway credentials.

- `ios-inbox.png`: actual running iOS Simulator screenshot via `simctl io`.
- `macos-inbox.png`: actual running macOS window's NSView bitmap capture. External
  computer-use and screen-recording automation were unavailable; the dedicated
  AppKit host exports its own content view. Window-server chrome is not included.

Pixels were inspected: status labels and synthetic next action are readable,
with no clipping or overlap. These demonstrate the production inbox in dedicated
native hosts, **not** a claimed full-app interactive UI-test traversal.

## Reproduce

1. In the companion backend run `scripts/commitments_e2e_gateway.py --home
   <new scratch path containing commitment-e2e> --port 18783 --seed-ui` using its
   project Python. It rejects the live Hermes home and has no reachable model or
   outbound delivery adapters.
2. Run `xcodegen generate`. Build/run `PortalCommitmentQualificationMac` and
   `PortalCommitmentQualificationIOS`. Both default to loopback port 18783; the
   `COMMITMENT_QUALIFICATION_URL` override only permits localhost/127.0.0.1.
3. macOS accepts `COMMITMENT_QUALIFICATION_SCREENSHOT_PATH` to capture the native
   window's content after connection. Capture iOS with `xcrun simctl io <device>
   screenshot <absolute path>`.
4. For transport/durability qualification, run
   `python3 scripts/verify-commitments-e2e.py --gateway-root <backend worktree>
   --python <backend Python> --evidence-dir <new scratch directory>`.
   This opts in the separate `PortalCommitmentIntegrationTests` package target
   under `Integration/Commitments`; the default test target contains no disabled
   live tests, and the skipped-test ratchet remains at zero.

## Scope and remaining qualification

The editor exposes the inferred contract, attention state, revisit scheduling,
one-day snooze, drop, evidence-gated close and durable source resume. Historical
snapshots are available over the backend RPC, not a new history-browser UI.
Older gateways return an unavailable explanation instead of breaking chat.
The visible inbox polls every 15 seconds and supports manual refresh; it does
not add push registration, a daily digest, or background client polling.

Shipping macOS and arm64 iOS Simulator builds, both qualification builds, focused
Swift tests, lint and real restart E2E are separate gates. Generic dual-architecture
iOS Simulator qualification cannot build the existing FluidAudio/ONNX dependency
for x86_64; arm64 builds succeed. A full Swift Testing run was bounded at 180s
and timed out after unrelated existing Keychain/default-settings tests started;
this is **not** claimed as a full-suite pass or proven base regression. Default
XCTest execution previously stalled as well. Focused tests and live E2E run with
`--disable-xctest`; the full XCTest suite remains unqualified.
