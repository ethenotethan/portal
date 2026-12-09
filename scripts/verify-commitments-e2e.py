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

    def start(name):
        nonlocal server, log
        log = (evidence / f"gateway-{name}.log").open("w", encoding="utf-8")
        server = subprocess.Popen([
            args.python, str(args.gateway_root / "scripts/commitments_e2e_gateway.py"),
            "--home", str(home), "--port", str(port)
        ], cwd=args.gateway_root, stdout=log, stderr=subprocess.STDOUT)
        for _ in range(150):
            if server.poll() is not None:
                raise RuntimeError(f"Fixture exited; inspect gateway-{name}.log")
            with socket.socket() as probe:
                if probe.connect_ex(("127.0.0.1", port)) == 0:
                    return
            time.sleep(0.1)
        raise RuntimeError("Fixture failed to bind within 15 seconds")

    try:
        for phase in ("prepare", "verify"):
            start(phase)
            if phase == "verify":
                time.sleep(3.2)  # pass the scheduled due time after an actual backend restart
            env = {**os.environ, "COMMITMENT_E2E_PHASE": phase,
                   "COMMITMENT_E2E_URL": f"ws://127.0.0.1:{port}/v1/ws"}
            command = ["swift", "test", "--disable-sandbox", "--disable-xctest",
                       "--filter", "CommitmentLiveIntegrationTests"]
            if phase == "verify":
                command.append("--skip-build")
            with (evidence / f"swift-{phase}.log").open("w", encoding="utf-8") as output:
                result = subprocess.run(command, cwd=portal, env=env, stdout=output,
                                        stderr=subprocess.STDOUT, timeout=180)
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


if __name__ == "__main__":
    main()
