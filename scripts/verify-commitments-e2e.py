#!/usr/bin/env python3
"""Real Swift client → production gateway WS → SQLite, including process restart.

Usage: python3 scripts/verify-commitments-e2e.py --gateway-root /path/to/harness
       --python /path/to/hermes/venv/bin/python --evidence-dir /path/to/evidence
The gateway fixture is loopback-only and has no reachable model or delivery adapter.
"""
import argparse
import json
import os
from pathlib import Path
import socket
import subprocess
import tempfile
import time


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--gateway-root", type=Path, required=True)
    parser.add_argument("--python", required=True)
    parser.add_argument("--evidence-dir", type=Path, required=True)
    mode = parser.add_mutually_exclusive_group()
    mode.add_argument("--simulator-udid", help="Run the mounted private chat test instead of SwiftPM replay")
    mode.add_argument("--follow-simulator-udid", help="Tap Follow, Mute, Unmute and Unfollow on the Portal adapter")
    mode.add_argument("--serve-ui", action="store_true", help="Serve the same synthetic ledger for a local macOS capture")
    parser.add_argument("--derived-data", type=Path, help="Optional isolated Xcode build cache for the UI test")
    parser.add_argument("--scratch-path", type=Path, help="Optional isolated SwiftPM build directory for restart replay")
    args = parser.parse_args()
    evidence = args.evidence_dir.resolve()
    evidence.mkdir(parents=True, exist_ok=True)
    home = Path(tempfile.mkdtemp(prefix="commitment-e2e-", dir=evidence))
    portal = Path(__file__).resolve().parents[1]
    with socket.socket() as available:
        available.bind(("127.0.0.1", 0))
        port = available.getsockname()[1]
    server = None
    log = None

    def stop():
        nonlocal server, log
        if server is not None:
            server.terminate()
            try:
                server.wait(timeout=10)
            except subprocess.TimeoutExpired:
                server.kill()
                server.wait(timeout=10)
            print(f"Intentional fixture teardown pid={server.pid} status={server.returncode}", flush=True)
            server = None
        if log is not None:
            log.close()
            log = None

    def start(name, *flags):
        nonlocal server, log
        log = (evidence / f"gateway-{name}.log").open("w", encoding="utf-8")
        server = subprocess.Popen([
            args.python, str(args.gateway_root / "scripts/commitments_e2e_gateway.py"),
            "--home", str(home), "--port", str(port), *flags
        ], cwd=args.gateway_root, stdout=log, stderr=subprocess.STDOUT)
        for _ in range(150):
            if server.poll() is not None:
                raise RuntimeError(f"Fixture exited; inspect gateway-{name}.log")
            with socket.socket() as probe:
                if probe.connect_ex(("127.0.0.1", port)) == 0:
                    return server
            time.sleep(0.1)
        raise RuntimeError("Fixture failed to bind within 15 seconds")

    try:
        if args.follow_simulator_udid:
            endpoint = f"ws://127.0.0.1:{port}/v1/ws"
            for phase, before, after in (
                ("opt-in", (0, False), (1, False)),
                ("mute", (1, False), (1, True)),
                ("unmute", (1, True), (1, False)),
                ("revoke", (1, False), (2, False)),
                ("read-back", (2, False), (2, False)),
            ):
                flags = ["--portal-auth", "--seed-ui"] if phase == "opt-in" else ["--portal-auth"]
                start(phase, *flags)
                follow_readback(args, endpoint, *before, seed_reminder=phase == "unmute")
                command = ["xcodebuild", "-project", "Portal.xcodeproj", "-scheme", "Portal-iOS",
                           "-destination", f"platform=iOS Simulator,id={args.follow_simulator_udid}",
                           "-derivedDataPath", str(args.derived_data or evidence / "DerivedData"),
                           "-disableAutomaticPackageResolution", "-skipPackageUpdates",
                           "-resultBundlePath", str(evidence / f"Follow-{phase}.xcresult"),
                           "-parallel-testing-enabled", "NO", "-collect-test-diagnostics", "never",
                           "-only-testing:PortalUITests/PortalOfflineSmokeUITests/testCommitmentFollowPersistsInItsPrivateThread",
                           "CODE_SIGNING_ALLOWED=NO", "test" if phase == "opt-in" else "test-without-building"]
                env = {**os.environ, "TEST_RUNNER_PORTAL_FOLLOW_FIXTURE_URL": endpoint,
                       "TEST_RUNNER_PORTAL_FOLLOW_PHASE": phase}
                with (evidence / f"xcodebuild-{phase}.log").open("w", encoding="utf-8") as output:
                    subprocess.run(command, cwd=portal, env=env, stdout=output, stderr=subprocess.STDOUT,
                                   timeout=900, check=True)
                follow_readback(args, endpoint, *after)
                print(f"Mounted Follow UI {phase}: PASS", flush=True)
                stop()
            return
        if args.simulator_udid or args.serve_ui:
            fixture = start("ui", "--portal-auth")
            # The real list handler sweeps the due revisit into the ledger.
            subprocess.run([args.python, "-c", """
import json, sys, time
from tui_gateway.commitments import CommitmentStore
from websockets.sync.client import connect
store = CommitmentStore(sys.argv[1])
item = store.capture('commitment-source-a', 'Build a verified synthetic timer')
with connect(sys.argv[2], additional_headers={'Authorization': 'Bearer synthetic-portal-key'},
             open_timeout=10, close_timeout=3) as ws:
    params = {'commitment_id': item['commitment_id'], 'source_session_id': 'commitment-source-a',
              'update_id': 'timer-tests-passed', 'text': 'The synthetic timer tests passed.'}
    ws.send(json.dumps({'jsonrpc': '2.0', 'id': 1, 'method': 'commitments.publish_progress', 'params': params}))
    while (reply := json.loads(ws.recv(timeout=10))).get('id') != 1:
        pass
    assert reply['result']['progress_update']['text'] == params['text']
store.update(item['commitment_id'], item['revision'], {
    'status': 'waiting', 'next_actor': 'user', 'next_action': 'Review the timer tests', 'revisit_at': time.time() - 1,
    'completion_criteria': 'Timer tests and CI both pass',
    'completion_evidence': 'Pending review: https://example.com/project/pull/93 and https://example.com/project/pull/97',
})
control = store.capture('commitment-source-b', 'Review a separate synthetic task')
store.update(control['commitment_id'], control['revision'], {
    'status': 'needs_you', 'next_actor': 'user', 'next_action': 'Review the separate task', 'revisit_at': None,
})
""", str(home), f"ws://127.0.0.1:{port}/v1/ws"], cwd=args.gateway_root, check=True, timeout=30)
            endpoint = f"ws://127.0.0.1:{port}/v1/ws"
            if args.serve_ui:
                print(endpoint, flush=True)
                try:
                    status = fixture.wait()
                except KeyboardInterrupt:
                    return
                raise RuntimeError(f"Fixture exited ({status}); inspect gateway-ui.log")
            command = ["xcodebuild", "-project", "Portal.xcodeproj", "-scheme", "Portal-iOS",
                       "-destination", f"platform=iOS Simulator,id={args.simulator_udid}",
                       "-derivedDataPath", str(args.derived_data or evidence / "DerivedData"),
                       "-resultBundlePath", str(evidence / "ReminderUI.xcresult"), "-parallel-testing-enabled", "NO",
                       "-collect-test-diagnostics", "never",
                       "-only-testing:PortalUITests/PortalOfflineSmokeUITests/testCommitmentReminderMountsOnlyOnItsSourceAcrossRelaunch",
                       "CODE_SIGNING_ALLOWED=NO", "test"]
            if args.derived_data:
                command[1:1] = ["-disableAutomaticPackageResolution", "-skipPackageUpdates"]
            env = {**os.environ, "TEST_RUNNER_PORTAL_REMINDER_FIXTURE_URL": endpoint}
            with (evidence / "xcodebuild-ui.log").open("w", encoding="utf-8") as output:
                subprocess.run(command, cwd=portal, env=env, stdout=output, stderr=subprocess.STDOUT,
                               timeout=900, check=True)
            print(f"Mounted private chat UI: PASS; evidence: {evidence}", flush=True)
            return
        for phase in ("prepare", "verify"):
            start(phase, "--portal-auth")
            env = {**os.environ, "COMMITMENT_E2E_PHASE": phase,
                   "COMMITMENT_E2E_SNAPSHOT": str(evidence / "before-restart.json"),
                   "COMMITMENT_E2E_URL": f"ws://127.0.0.1:{port}/v1/ws",
                   "COMMITMENT_E2E_API_KEY": "synthetic-portal-key"}
            command = ["swift", "test", "--disable-sandbox", "--disable-xctest",
                       "--filter", "CommitmentLiveIntegrationTests/durableContractAcrossBackendRestart"]
            if args.scratch_path:
                command.extend(["--scratch-path", str(args.scratch_path), "--disable-automatic-resolution"])
            if phase == "verify":
                command.append("--skip-build")
            with (evidence / f"swift-{phase}.log").open("w", encoding="utf-8") as output:
                result = subprocess.run(command, cwd=portal, env=env, stdout=output,
                                        stderr=subprocess.STDOUT, timeout=900)
            if result.returncode:
                raise RuntimeError(f"Swift {phase} failed ({result.returncode}); inspect swift-{phase}.log")
            print(f"Swift {phase}: PASS", flush=True)
            stop()
        summary = {"passed": True, "home": str(home), "port": port,
                   "backend_head": subprocess.check_output(["git", "rev-parse", "HEAD"], cwd=args.gateway_root, text=True).strip(),
                   "portal_head": subprocess.check_output(["git", "rev-parse", "HEAD"], cwd=portal, text=True).strip(),
                   "scope": "Real native GatewayClient and production WS/RPC with process restart; no LLM success or outbound notification claim"}
        (evidence / "summary.json").write_text(json.dumps(summary, indent=2) + "\n", encoding="utf-8")
        print(json.dumps(summary, indent=2))
    finally:
        stop()


def follow_readback(args, endpoint, revision, muted, *, seed_reminder=False):
    subprocess.run([args.python, "-c", """
import json, sys
from websockets.sync.client import connect

with connect(sys.argv[1], additional_headers={'Authorization': 'Bearer synthetic-portal-key'}, open_timeout=5) as ws:
    def call(number, method, params=None):
        ws.send(json.dumps({'jsonrpc': '2.0', 'id': number, 'method': method, 'params': params or {}}))
        while (reply := json.loads(ws.recv(timeout=5))).get('id') != number:
            pass
        return reply['result']

    a, = call(1, 'commitments.list')['commitments']
    key = {'source_session_id': 'commitment-source-a', 'commitment_id': a['commitment_id']}
    current = call(2, 'commitments.follow.get', key)['follow']
    revision = int(sys.argv[2])
    assert current == {**key, 'revision': revision, 'enabled': revision == 1,
                       'updated_at': current['updated_at']}, current
    assert (current['updated_at'] is None) == (revision == 0), current
    assert call(3, 'commitments.push.get_mute', key) == {'muted': sys.argv[3] == 'True'}
    if sys.argv[4] == 'True':
        call(4, 'commitments.update', {'commitment_id': a['commitment_id'], 'revision': a['revision'],
                                       'changes': {'revisit_at': 1.0, 'next_actor': 'user'}})
        reminders = call(5, 'commitments.list')['reminders']
        assert [(row['commitment_id'], row['due']) for row in reminders] == [(a['commitment_id'], 1.0)]
    print(f"Authenticated readback: enabled={current['enabled']} revision={revision} muted={sys.argv[3]}", flush=True)
""", endpoint, str(revision), str(muted), str(seed_reminder)], cwd=args.gateway_root, check=True, timeout=20)


if __name__ == "__main__":
    main()
