# Enabling APNs Remote Push

The app ships with APNs plumbing wired but **dormant**: at launch it asks the
OS for a device token; without the push entitlement the request fails silently
and local (in-app) notifications continue as before. To turn on real remote
push — notifications that arrive with the app closed, the Mac asleep, or on
another device — do the following once:

## 1. Apple Developer portal

- Enable **Push Notifications** on both app IDs
  (`com.ethenotethan.Portal.macOS`, `com.ethenotethan.Portal.iOS`)
  under Certificates, Identifiers & Profiles → Identifiers.
- Create an **APNs Auth Key** (.p8) under Keys. Note the Key ID and Team ID.
- Regenerate/refresh provisioning profiles so they include the push capability
  (Xcode's automatic signing does this once the entitlement is present).

## 2. App entitlements

Add to `Portal.entitlements` (macOS):

```xml
<key>com.apple.developer.aps-environment</key>
<string>development</string>   <!-- "production" for notarized/TestFlight -->
```

And to `Portal-iOS.entitlements`:

```xml
<key>aps-environment</key>
<string>development</string>
```

> These are deliberately not committed: with automatic signing but no push
> capability on the team/app ID, the entitlement breaks local code-signing
> for everyone else. Add them alongside the portal setup.

## 3. Gateway credentials

Configure the hermes-agent gateway (see its `docs/api/apns-push.md`):

```bash
APNS_KEY_PATH=~/.hermes/AuthKey_ABC123.p8
APNS_KEY_ID=ABC123DEFG
APNS_TEAM_ID=TEAM456789
APNS_BUNDLE_ID=com.ethenotethan.Portal.macOS
APNS_ENV=sandbox   # for Xcode debug builds; unset for production
```

and install the HTTP/2 extra: `pip install 'hermes-agent[apns]'`.

## How it works after that

- On launch the OS grants a device token → `PushRegistrationService` stores it.
- Portal negotiates `push.private_commitments.v2` on the authenticated `/v1/ws`
  connection before sending `push.register`. It sends the token, platform,
  bundle ID, an installation UUID, the `gateway_scope` used for taps, and a
  persisted registration generation.
  It does not fall back to registering a token on the legacy broadcast path.
- The verified owner profile's `private_push.sqlite3` is distinct from legacy
  `push_tokens.json`. One binding per installation survives reconnect/restart;
  a fresh generation replaces the token and route together. Portal revokes the
  installation and exact scope with a fresh generation before forgetting a
  harness it attempted to register. If it cannot verify revocation, it keeps
  the harness and asks you to reconnect to the original address and retry. A registration
  acknowledgement reports whether credentials are configured, not whether a
  notification can be delivered.
  Legacy payloads carrying `session_id` use the existing in-process session
  navigation path on tap.


## Private-thread notification tap contract

Portal accepts a separate, navigation-only APNs payload alongside `aps`:

```json
{
  "aps": {"alert": {"title": "Portal", "body": "A followed commitment was updated."}},
  "portal_route": "private_thread_v1",
  "gateway_scope": "1ab63ea40d0969009e47b852891a1fdb8b26316700f474ba5b07db5f41bbe7fe",
  "source_session_id": "stable-source-id"
}
```

`gateway_scope` is an opaque token computed on the receiving device from its
saved gateway UUID and current address. It is not a credential or an address.
`source_session_id` must be the durable source key, not a
runtime ID or a commitment ID. Portal consumes only the latest valid tap within
30 seconds, once the matching connection and local private-thread index are
ready. It opens a unique local root or does nothing; it never switches gateways,
searches the session list, or follows a payload URL for this route.

The isolated gateway test registers synthetic devices over authenticated `/v1/ws`,
restarts the registry, and inspects single-recipient requests at a fake APNs
provider. No private alert uses `notify_all`. No production producer is wired
in this slice: it still needs durable occurrence admission and deduplication,
an alert mute independent of Follow, and safe lifecycle handling for dead
bindings. Real APNs delivery and opening the matched thread with Portal
terminated still require a signed-device test.
