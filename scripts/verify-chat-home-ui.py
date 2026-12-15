#!/usr/bin/env python3
"""Run native Chat home acceptance against a loopback-only gateway fixture.

Requires Python websockets >= 13. Usage: python3 scripts/verify-chat-home-ui.py SIMULATOR_UDID
"""

import argparse
import asyncio
import json
import os
from pathlib import Path
import subprocess
import tempfile
import time
import uuid

from websockets.asyncio.server import serve
from websockets.exceptions import ConnectionClosed
from websockets.http11 import Response
from websockets.datastructures import Headers

ROOT = Path(__file__).resolve().parents[1]
MESSAGE = "Portal first message fixture"
REPLY = "Fixture received your message"
FOLLOW_UP = "Portal follow-up fixture"
FOLLOW_UP_REPLY = "Fixture received your follow-up"


class ChatFixture:
    message, reply = MESSAGE, REPLY
    follow_up, follow_up_reply = FOLLOW_UP, FOLLOW_UP_REPLY
    include_workers = True

    def __init__(self):
        self.key = "20260101_000000_" + uuid.uuid4().hex[:8]
        self.runtime = uuid.uuid4().hex[:12]
        self.child_key = "20260101_000001_" + uuid.uuid4().hex[:8]
        self.child_runtime = uuid.uuid4().hex[:12]
        self.child_history = [{"role": "assistant", "text": "Transcript from the real child"}]
        self.creates = 0
        self.prompts = []
        self.resumes = []
        self.history = []

    async def handle(self, ws):
        try:
            async for raw in ws:
                request = json.loads(raw)
                if not isinstance(request.get("id"), int):
                    continue
                method = request.get("method")
                params = request.get("params", {})
                result = {}
                error = None
                if method == "session.list":
                    result = {"sessions": [{"id": self.key, "title": self.message, "source": "tui",
                                            "message_count": len(self.history)}] if self.history else []}
                elif method == "session.create":
                    self.creates += 1
                    result = {"session_id": self.runtime, "session_key": self.key}
                elif method == "session.title":
                    result = {"title": self.message, "session_key": self.key}
                elif method == "session.resume":
                    self.resumes.append(params.get("session_id"))
                    if params.get("session_id") == self.key:
                        result = {"session_id": self.runtime, "messages": self.history, "running": False}
                    elif params.get("session_id") == self.child_key:
                        result = {"session_id": self.child_runtime, "messages": self.child_history, "running": False}
                    else:
                        error = "Unknown stable conversation ID"
                elif method == "session.history":
                    result = {"messages": self.history}
                elif method == "prompt.submit":
                    received = (params.get("session_id"), params.get("text"))
                    self.prompts.append(received)
                    if received == (self.runtime, self.message):
                        answer = self.reply
                    elif received == (self.runtime, self.follow_up):
                        answer = self.follow_up_reply
                    else:
                        error = "Wrong prompt or conversation"
                    if not error:
                        self.history.append({"role": "user", "text": received[1]})
                        if received[1] == self.message:
                            self.history.append({"role": "tool", "name": "read_file"})
                        self.history.append({"role": "assistant", "text": answer})
                envelope = {"jsonrpc": "2.0", "id": request["id"]}
                if error:
                    envelope["error"] = {"code": -32000, "message": error}
                else:
                    envelope["result"] = result
                await ws.send(json.dumps(envelope))
                if method == "prompt.submit" and not error:
                    tools = (
                        ("tool.start", {"tool_id": "fixture-read", "name": "read_file"}),
                        ("tool.complete", {"tool_id": "fixture-read", "summary": "Read fixture notes",
                                           "duration_seconds": 0.2}),
                    ) if received[1] == self.message else ()
                    workers = (
                        ("subagent.spawn_requested", {"subagent_id": "unlinked-worker", "goal": "Unlinked fixture run"}),
                        ("subagent.complete", {"subagent_id": "unlinked-worker", "summary": "Unlinked fixture result"}),
                        ("subagent.start", {"subagent_id": "linked-worker", "goal": "Linked fixture run"}),
                        ("subagent.complete", {"subagent_id": "linked-worker", "child_session_id": self.child_key}),
                    ) if self.include_workers and received[1] == self.message else ()
                    events = (("message.start", {}), *tools, *workers, ("message.complete", {"text": answer, "status": "complete"}))
                    for event, payload in events:
                        await ws.send(json.dumps({"jsonrpc": "2.0", "method": "event", "params": {
                            "type": event, "session_id": self.runtime, "payload": payload}}))
        except ConnectionClosed:
            # XCTest terminates the app between the send and resume assertions.
            pass


class DesktopChatFixture(ChatFixture):
    message, reply = "Plan a quiet weekend.\nInclude a walk and a picnic.", "Start with the park."
    follow_up, follow_up_reply = "Bring a blanket.\nAnd some fruit.", "The picnic is packed."
    include_workers = False


class BusyThreadFixture(ChatFixture):
    root, steer, follow_up = "Plan a weekend trip", "Keep the trip car-free", "Make a packing list next"
    first_answer, next_answer = "The trip is car-free.", "Packing list ready."

    def __init__(self):
        super().__init__()
        self.actions = []
        self.running = False

    async def handle(self, ws):
        async def event(kind, payload=None):
            await ws.send(json.dumps({"jsonrpc": "2.0", "method": "event", "params": {
                "type": kind, "session_id": self.runtime, "payload": payload or {}}}))

        try:
            async for raw in ws:
                request = json.loads(raw)
                if not isinstance(request.get("id"), int):
                    continue
                method, params = request.get("method"), request.get("params", {})
                result, error, transition = {}, None, None
                if method == "session.create":
                    self.creates += 1
                    result = {"session_id": self.runtime, "session_key": self.key}
                elif method == "session.title":
                    result = {"title": self.root, "session_key": self.key}
                elif method == "session.resume" and params.get("session_id") == self.key:
                    result = {"session_id": self.runtime, "messages": self.history, "running": self.running}
                    if self.running:
                        result["inflight"] = {"streaming": True, "assistant": ""}
                elif method == "session.history":
                    result = {"messages": self.history}
                elif method in {"prompt.submit", "session.steer", "session.interrupt"}:
                    action = (method, params.get("session_id"), params.get("text"), params.get("queued"))
                    self.actions.append(action)
                    if action == self.expected_actions[0] and not self.running:
                        self.running = True
                        self.history = [{"role": "user", "text": self.root}]
                        result, transition = {"status": "streaming"}, "start"
                    elif action == self.expected_actions[1] and self.running:
                        result = {"status": "queued", "text": self.steer}
                    elif action == self.expected_actions[2] and self.running and self.actions == self.expected_actions:
                        result, transition = {"status": "queued"}, "drain"
                    else:
                        error = {"code": -32602, "message": "Unexpected busy-thread action"}
                await ws.send(json.dumps({"jsonrpc": "2.0", "id": request["id"],
                                          **({"error": error} if error else {"result": result})}))
                if transition == "start":
                    await event("message.start")
                elif transition == "drain":
                    self.history.extend([{"role": "user", "display_kind": "steer", "text": self.steer},
                                         {"role": "assistant", "text": self.first_answer}])
                    await event("message.complete", {"text": self.first_answer, "status": "complete"})
                    self.history.append({"role": "user", "text": self.follow_up})
                    await event("message.start")
                    self.history.append({"role": "assistant", "text": self.next_answer})
                    await event("message.complete", {"text": self.next_answer, "status": "complete"})
                    self.running = False
        except ConnectionClosed:
            pass

    @property
    def expected_actions(self):
        return [("prompt.submit", self.runtime, self.root, None),
                ("session.steer", self.runtime, self.steer, None),
                ("prompt.submit", self.runtime, self.follow_up, True)]


class PrivateUXFixture:
    """Interactive, in-memory fixture for the native Mac recording route."""
    models = ("fixture-fast", "fixture-deliberate")

    def __init__(self):
        self.sessions = {}
        self.tasks = set()

    async def finish(self, ws, runtime, session):
        await asyncio.sleep(8)
        text = "Here are two ideas: take a morning ferry, then spend the afternoon at a waterfront café."
        session["messages"].append({"role": "assistant", "text": text, "timestamp": time.time()})
        session["running"] = False
        try:
            await ws.send(json.dumps({"jsonrpc": "2.0", "method": "event", "params": {
                "type": "message.complete", "session_id": runtime, "payload": {"text": text, "status": "complete"}}}))
        except ConnectionClosed:
            pass

    async def handle(self, ws):
        async for raw in ws:
            request = json.loads(raw)
            if not isinstance(request.get("id"), int):
                continue
            method, params = request.get("method"), request.get("params", {})
            sid = params.get("session_id")
            runtime = next((r for r, s in self.sessions.items() if r == sid or s["key"] == sid), None)
            session = self.sessions.get(runtime)
            response = {"jsonrpc": "2.0", "id": request["id"], "result": {}}
            start = False
            if method == "session.create":
                runtime = uuid.uuid4().hex[:12]
                key = "20260101_000000_" + uuid.uuid4().hex[:8]
                self.sessions[runtime] = {"key": key, "messages": [], "running": False, "model": self.models[0]}
                response["result"] = {"session_id": runtime, "session_key": key}
            elif method == "session.list":
                response["result"] = {"sessions": []}
            elif method == "model.options":
                response["result"] = {"model": session["model"] if session else self.models[0], "provider": "fixture",
                                      "providers": [{"slug": "fixture", "name": "Local Fixture", "is_current": True,
                                                     "models": self.models}]}
            elif method == "config.set" and params.get("key") == "model":
                flags = params.get("value", "").split()
                model = flags[0] if flags else ""
                if session is not None and model in self.models and flags[1:] == ["--provider", "fixture", "--session"]:
                    session["model"] = model
                    response["result"] = {"value": model}
                    print(f"model {runtime}: {model}", flush=True)
                else:
                    del response["result"]
                    response["error"] = {"code": -32602, "message": "Expected a fixture model and explicit session scope"}
            elif session is not None and method in ("session.resume", "session.history", "session.title"):
                response["result"] = {"session_id": runtime, "session_key": session["key"], "title": "Private UX fixture",
                                      "messages": session["messages"], "running": session["running"]}
                if session["running"]:
                    response["result"]["inflight"] = {"streaming": True, "assistant": ""}
            elif session is not None and method == "prompt.submit" and not session["running"]:
                text = params.get("text", "")
                session["messages"].append({"role": "user", "text": text, "timestamp": time.time()})
                session["running"] = start = True
                print(f"prompt {runtime} on {session['model']}: {text!r}", flush=True)
            await ws.send(json.dumps(response))
            if start:
                task = asyncio.create_task(self.finish(ws, runtime, session))
                self.tasks.add(task)
                task.add_done_callback(self.tasks.discard)


def require_upgrade(_connection, request):
    if request.headers.get("Upgrade", "").lower() != "websocket":
        return Response(404, "Not Found", Headers(), b"")
    return None


async def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("simulator_udid", nargs="?")
    parser.add_argument("--serve-private-ux", action="store_true", help="Serve the interactive loopback-only fixture")
    parser.add_argument("--derived-data", type=Path)
    parser.add_argument("--busy-only", action="store_true", help="Run the mid-turn steer/queue scenario")
    parser.add_argument("--macos", action="store_true", help="Run desktop chat on an unlocked Mac")
    args = parser.parse_args()
    if args.serve_private_ux:
        async with serve(PrivateUXFixture().handle, "127.0.0.1", 0, process_request=require_upgrade) as server:
            port = next(iter(server.sockets)).getsockname()[1]
            print(f"ws://127.0.0.1:{port}/v1/ws", flush=True)
            await asyncio.Future()
        return
    if args.macos:
        if args.busy_only or args.simulator_udid:
            parser.error("--macos does not use the simulator or busy-thread scenario")
        await desktop_main(args.derived_data)
        return
    if not args.simulator_udid:
        parser.error("simulator_udid is required unless --macos or --serve-private-ux is used")
    fixture = BusyThreadFixture() if args.busy_only else ChatFixture()
    output = Path(tempfile.mkdtemp(prefix="portal-chat-home-"))
    async with serve(fixture.handle, "127.0.0.1", 0, process_request=require_upgrade) as server:
        port = next(iter(server.sockets)).getsockname()[1]
        env_key = "PORTAL_BUSY_THREAD_FIXTURE_URL" if args.busy_only else "PORTAL_CHAT_FIXTURE_URL"
        env = {**os.environ, "TEST_RUNNER_" + env_key: f"ws://127.0.0.1:{port}/v1/ws"}
        test = "PortalUITests/PortalOfflineSmokeUITests"
        method = ("testRunningThreadSteersAndQueuesThroughItsComposer" if args.busy_only
                  else "testConnectedHomeComposerSendsAndResumes")
        print(f"Results: {output}", flush=True)
        proc = await asyncio.create_subprocess_exec(
            "xcodebuild", "-project", "Portal.xcodeproj", "-scheme", "Portal-iOS",
            "-destination", f"platform=iOS Simulator,id={args.simulator_udid}",
            "-derivedDataPath", str(args.derived_data or output / "DerivedData"),
            "-resultBundlePath", str(output / "ChatHome.xcresult"),
            "-parallel-testing-enabled", "NO",
            f"-only-testing:{test}/{method}",
            *([] if args.busy_only else [f"-only-testing:{test}/testConfiguredLaunchOpensChatWithOptionalNavigation"]),
            "CODE_SIGNING_ALLOWED=NO", "test", cwd=ROOT, env=env,
        )
        status = await proc.wait()
    if isinstance(fixture, BusyThreadFixture):
        if status or fixture.creates != 1 or fixture.actions != fixture.expected_actions or fixture.running:
            raise SystemExit(f"Busy thread acceptance failed: xcodebuild={status}, actions={fixture.actions}")
        print("One private thread: steer accepted, original completed, queued follow-up completed")
        return
    parent_resumes = fixture.resumes.count(fixture.key)
    child_resumes = fixture.resumes.count(fixture.child_key)
    print(f"Creates: {fixture.creates}; prompts: {len(fixture.prompts)}; "
          f"stable parent resumes: {parent_resumes}; stable child resumes: {child_resumes}")
    expected_prompts = [(fixture.runtime, MESSAGE), (fixture.runtime, FOLLOW_UP)]
    if status or fixture.creates != 1 or fixture.prompts != expected_prompts or not parent_resumes:
        raise SystemExit("Chat home acceptance failed")
    if child_resumes != 1 or set(fixture.resumes) != {fixture.key, fixture.child_key}:
        raise SystemExit("Attached run must resume the stable child key, never a worker or runtime ID")


async def desktop_main(derived_data):
    # XCUITest drives real mouse and keyboard events. Do not try to unlock or
    # take over an active user's regular Portal process.
    console = subprocess.check_output(["ioreg", "-n", "Root", "-d", "1"], text=True)
    if 'CGSSessionScreenIsLocked"=Yes' in console:
        raise SystemExit("Desktop UI replay requires an unlocked macOS console")
    fixture = DesktopChatFixture()
    output = Path(tempfile.mkdtemp(prefix="portal-desktop-chat-"))
    print(f"Results: {output}", flush=True)
    async with serve(fixture.handle, "127.0.0.1", 0, process_request=require_upgrade) as server:
        port = next(iter(server.sockets)).getsockname()[1]
        env = {**os.environ, "TEST_RUNNER_PORTAL_DESKTOP_CHAT_FIXTURE_URL": f"ws://127.0.0.1:{port}/v1/ws"}
        proc = await asyncio.create_subprocess_exec(
            "xcodebuild", "-project", "Portal.xcodeproj", "-scheme", "Portal",
            "-destination", "platform=macOS", "-parallel-testing-enabled", "NO",
            "-derivedDataPath", str(derived_data or output / "DerivedData"),
            "-resultBundlePath", str(output / "DesktopChat.xcresult"),
            "-only-testing:PortalMacUITests/PrivateDesktopChatUITests/testSentBlockOpensThreadAndLayoutKeepsBothDrafts",
            "PORTAL_MAC_BUNDLE_ID=com.ethenotethan.Portal.macOS.desktopchatreplay",
            "DEVELOPMENT_TEAM=", "CODE_SIGN_IDENTITY=-", "test", cwd=ROOT, env=env,
        )
        status = await proc.wait()
    expected = [(fixture.runtime, fixture.message), (fixture.runtime, fixture.follow_up)]
    if status or fixture.creates != 1 or fixture.prompts != expected or set(fixture.resumes) != {fixture.key}:
        raise SystemExit(f"Desktop acceptance failed: xcodebuild={status}, creates={fixture.creates}, "
                         f"submissions={len(fixture.prompts)}, resumes={len(fixture.resumes)}")
    print("Desktop acceptance: two multiline submissions to one runtime, opened by stable session key")


if __name__ == "__main__":
    asyncio.run(main())
