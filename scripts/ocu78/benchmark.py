#!/usr/bin/env python3
"""Compare real macOS MCP requests and fixture-observed clicks on two OCU builds."""

import argparse
import base64
from collections import Counter, defaultdict
from contextlib import ExitStack
import json
import math
import os
from pathlib import Path
import plistlib
from queue import Empty, Queue
import re
import struct
import subprocess
import sys
import tempfile
from threading import Thread
import time
from uuid import uuid4


HERE = Path(__file__).resolve().parent
SETTINGS = "com.apple.systempreferences"
SCENARIOS = {
    "system_settings": (),
    "dynamic_list": ("Rotate Rows", "Choose Cedar"),
    "same_title": ("Record First", "Record Second"),
    "sparse_canvas": ("canvas-green", "canvas-blue"),
}


class BenchmarkError(Exception):
    pass


def require(condition, message):
    if not condition:
        raise BenchmarkError(message)


class JsonProcess:
    def __init__(self, argv, env):
        self.timings = tempfile.TemporaryFile()
        self.offset = 0
        self.process = subprocess.Popen(
            argv, env=env, stdin=subprocess.PIPE, stdout=subprocess.PIPE, stderr=self.timings,
        )
        self.queue = Queue()
        self.next_id = 0
        Thread(target=self._receive, daemon=True).start()

    def _receive(self):
        for line in self.process.stdout:
            self.queue.put(line)
        self.queue.put(None)

    def receive(self, expected, timeout=15):
        deadline = time.monotonic() + timeout
        while True:
            try:
                line = self.queue.get(timeout=max(0, deadline - time.monotonic()))
            except Empty as exc:
                raise BenchmarkError(f"response timeout for request {expected}") from exc
            require(line is not None, f"process exited before request {expected} completed")
            message = json.loads(line)
            if message.get("id") == expected:
                return message, len(line)

    def send(self, message):
        require(self.process.poll() is None, "process is no longer running")
        data = json.dumps(message, separators=(",", ":")).encode() + b"\n"
        self.process.stdin.write(data)
        self.process.stdin.flush()
        return len(data)

    def request(self, message):
        self.next_id += 1
        started = time.perf_counter()
        sent = self.send({"id": self.next_id, **message})
        reply, received = self.receive(self.next_id)
        raw = os.pread(self.timings.fileno(), 131072, self.offset)
        self.offset += len(raw)
        stages = re.findall(r"timing ([a-zA-Z0-9_.]+) ([0-9.]+)ms", raw.decode(errors="replace"))
        return reply, {
            "stages_ms": [(key, float(value)) for key, value in stages],
            "ms": (time.perf_counter() - started) * 1000,
            "request_bytes": sent,
            "response_bytes": received,
        }

    def __enter__(self):
        return self

    def __exit__(self, *_):
        try:
            self.process.stdin.close()
        except BrokenPipeError:
            pass
        try:
            self.process.wait(timeout=3)
        except subprocess.TimeoutExpired:
            self.process.terminate()
            try:
                self.process.wait(timeout=3)
            except subprocess.TimeoutExpired:
                self.process.kill()
                self.process.wait()
        self.timings.close()


def text_content(result):
    return "\n".join(block["text"] for block in result["content"] if block["type"] == "text")


def images(result):
    return [base64.b64decode(block["data"], validate=True)
            for block in result["content"] if block["type"] == "image"]


class MCP(JsonProcess):
    def rpc(self, method, params):
        reply, stats = self.request({"jsonrpc": "2.0", "method": method, "params": params})
        require("result" in reply, f"{method} JSON-RPC error: {reply.get('error', {}).get('message')}")
        return reply["result"], stats

    def ready(self):
        self.rpc("initialize", {
            "protocolVersion": "2024-11-05", "capabilities": {},
            "clientInfo": {"name": "ocu78-benchmark", "version": "1"},
        })
        self.send({"jsonrpc": "2.0", "method": "notifications/initialized"})
        tools, _ = self.rpc("tools/list", {})
        return {tool["name"] for tool in tools["tools"]}

    def call(self, observation_log, tool, **arguments):
        result, stats = self.rpc("tools/call", {"name": tool, "arguments": arguments})
        require(isinstance(result.get("content"), list), f"{tool} result lacks content")
        image_payload = images(result)
        stats.update(tool=tool, images=len(image_payload), image_bytes=sum(map(len, image_payload)),
                     tool_error=result.get("isError") is True)
        observation_log.append(stats)
        if tool == "get_app_state" and not stats["tool_error"]:
            require(len(image_payload) == int(arguments.get("include_screenshot", self.default_images)),
                    "unexpected screenshot count")
        if stats["tool_error"]:
            if tool == "batch":
                details = json.loads(result["content"][0]["text"])
                raise BenchmarkError(f"batch failed at step {details.get('failed_step')}: {details.get('reason')}")
            raise BenchmarkError(f"{tool}: {text_content(result)[:280]}")
        return result


class Fixture(JsonProcess):
    def command(self, command, **arguments):
        result, _ = self.request({"command": command, **arguments})
        require("error" not in result, f"fixture {command}: {result.get('error')}")
        return result

    def focused(self, side):
        deadline = time.monotonic() + 2
        while self.command("read").get("focusedSide") != side:
            require(time.monotonic() < deadline, f"fixture window {side} failed to focus")
            time.sleep(0.05)


def check_snapshot(result, app, marker=None, pid=None):
    snapshot = text_content(result)
    require(snapshot.startswith(f"App={app} (pid "), "snapshot resolved to an unexpected app")
    require(re.search(r"^\s*\d+\s+\S", snapshot, re.MULTILINE), "missing accessibility tree")
    if pid is not None:
        require(snapshot.startswith(f"App={app} (pid {pid})"), "snapshot did not resolve to the owned Electron PID")
    if marker is not None:
        require(marker in snapshot, f"snapshot did not contain fixture marker {marker}")
    return snapshot


def query(call, app, label, **arguments):
    result = call("query", app=app, text=label, exact=True, **arguments)
    info = json.loads(text_content(result))
    require(info.get("window_id", 0) > 0, "query did not return a CGWindowID")
    require(info.get("matches"), f"query did not find {label}")
    return info


def pixel_targets(result):
    captures = images(result)
    require(len(captures) == 1, "canvas requires one screenshot")
    png = captures[0]
    require(len(png) >= 24 and png[:8] == b"\x89PNG\r\n\x1a\n", "canvas screenshot must be PNG")
    width, height = struct.unpack(">II", png[16:24])
    require(width > 0 and height > 0 and abs(width / height - 1.25) < 0.04,
            f"canvas capture has unexpected size {width}x{height}")
    return [{"x": width * x, "y": height * y, "click_method": "sky_click"} for x, y in ((0.30, 0.30), (0.70, 0.65))]


def run_sample(mcp, fixture, app, sample_number, scenario, mode):
    labels = SCENARIOS[scenario]
    log = []
    record = {"sample": sample_number, "scenario": scenario, "mode": mode, "calls": log}
    token = f"Harness-{uuid4().hex[:10]}"
    expected = [("A", label) for label in labels]
    observed = []

    def call(tool, **arguments):
        return mcp.call(log, tool, **arguments)

    started = None
    phase_ready = False
    try:
        if scenario == "system_settings":
            started = time.perf_counter()
            check_snapshot(call("get_app_state", app=SETTINGS), SETTINGS)
        else:
            fixture.command("start", scenario=scenario, token=token)
            fixture.focused("A")
            phase_ready = True
            started = time.perf_counter()
            if scenario == "same_title":
                fixture.command("focus", side="B")
                fixture.focused("B")
                twin = call("get_app_state", app=app)
                require('Window: "OCU Harness Twin"' in check_snapshot(twin, app, f"{token}-B", fixture.process.pid),
                        "window B title is not the expected duplicate title")
                twin_id = query(call, app, labels[0], role="button")["window_id"]
                fixture.command("focus", side="A")
                fixture.focused("A")
            state = call("get_app_state", app=app)
            snapshot = check_snapshot(state, app, f"{token}-A", fixture.process.pid)
            if scenario == "sparse_canvas":
                require(not re.search(r"^\s*\d+\s+button\b", snapshot, re.MULTILINE), "canvas exposed native buttons")
                capture = state if images(state) else call("get_app_state", app=app, include_ax=False, include_screenshot=True)
                steps = pixel_targets(capture)
            else:
                matched = [query(call, app, label, role="button") for label in labels]
                window_id = matched[0]["window_id"]
                require(all(info["window_id"] == window_id for info in matched), "query window changed mid-sample")
                require(all(len(info["matches"]) == 1 for info in matched), "a button query was ambiguous")
                if scenario == "same_title":
                    require('Window: "OCU Harness Twin"' in snapshot, "window A title is not the expected duplicate title")
                    require(twin_id != window_id, "twin windows reported the same CGWindowID")
                    record["window_ids"] = {"A": window_id, "B": twin_id}
                steps = [{"element_index": str(info["matches"][0]["index"])} for info in matched]
            require(fixture.process.poll() is None, "fixture exited before click dispatch")
            if mode == "candidate_batch":
                result = call("batch", app=app, steps=[{"tool": "click", "arguments": step} for step in steps])
                summary = json.loads(result["content"][0]["text"])
                require(summary.get("completed_steps") == len(steps), "batch did not report both clicks completed")
            else:
                for i, step in enumerate(steps):
                    if i and scenario == "sparse_canvas" and mode == "candidate_atomic":
                        step = pixel_targets(call("get_app_state", app=app, include_ax=False, include_screenshot=True))[i]
                    require(fixture.process.poll() is None, "fixture exited before click dispatch")
                    call("click", app=app, **step)
    except (BenchmarkError, KeyError, ValueError, OSError) as exc:
        record["error"] = str(exc)
    finally:
        record["wall_ms"] = (time.perf_counter() - started) * 1000 if started is not None else None
        if phase_ready:
            try:
                # Allow already-dispatched renderer events to arrive, including extras after an error.
                time.sleep(0.4)
                ground_truth = fixture.command("read")
                require(ground_truth.get("phase") == token, "fixture evidence belongs to a different sample")
                observed = ground_truth["events"]
            except (BenchmarkError, KeyError, ValueError, OSError) as exc:
                record["evidence_error"] = str(exc)

    trusted = [(event["side"], event["label"]) for event in observed if event["trusted"]]
    want = Counter(expected)
    got = Counter(trusted)
    record.update(
        events=observed,
        missing=sum((want - got).values()),
        duplicate=sum(max(0, got[key] - want[key]) for key in want),
        wrong=sum(amount for key, amount in got.items() if key not in want) + len(observed) - len(trusted),
        passed="error" not in record and "evidence_error" not in record and trusted == expected
        and len(observed) == len(trusted),
    )
    return record


def latency(values):
    ordered = sorted(values)
    return {f"p{percentile}_ms": round(ordered[math.ceil(len(ordered) * percentile / 100) - 1], 2)
            for percentile in (50, 95)} if ordered else {}


def summarize(records):
    groups = defaultdict(list)
    for record in records:
        groups[record["scenario"], record["mode"]].append(record)
    summary = []
    for (scenario, mode), group in groups.items():
        successes = [sample for sample in group if sample["passed"]]
        calls = [call for sample in group for call in sample["calls"]]
        by_tool = defaultdict(list)
        for call in calls:
            by_tool[call["tool"]].append(call)
        summary.append({
            "scenario": scenario, "mode": mode, "samples": len(group), "passed": len(successes),
            "successful_wall_latency": latency([sample["wall_ms"] for sample in successes]),
            "sum_missing": sum(sample["missing"] for sample in group),
            "sum_duplicate": sum(sample["duplicate"] for sample in group),
            "sum_wrong": sum(sample["wrong"] for sample in group),
            "tools": {tool: {"calls": len(stats), **latency([item["ms"] for item in stats]),
                             **{key: sum(item[key] for item in stats) for key in
                                ("request_bytes", "response_bytes", "images", "image_bytes", "tool_error")}}
                      for tool, stats in by_tool.items()},
        })
    return summary


def executable(value):
    path = Path(value).resolve()
    if not path.is_file() or not os.access(path, os.X_OK):
        raise argparse.ArgumentTypeError(f"not an executable file: {path}")
    return path


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--baseline", type=executable, required=True)
    parser.add_argument("--candidate", type=executable, required=True)
    parser.add_argument("--electron", type=executable, required=True, help="standalone Electron.app binary")
    parser.add_argument("--samples", type=int, default=3)
    parser.add_argument("--scenarios", nargs="+", choices=SCENARIOS, default=list(SCENARIOS))
    parser.add_argument("--app-agent", action="store_true", help="leave app-agent proxy enabled")
    parser.add_argument("--output", type=Path, required=True)
    options = parser.parse_args()
    if sys.platform != "darwin" or options.samples < 1:
        parser.error("requires macOS and a positive sample count")

    electron_plist = options.electron.parent.parent / "Info.plist"
    app = plistlib.loads(electron_plist.read_bytes())["CFBundleIdentifier"]
    records = []
    ping = {}
    setup_error = None
    with ExitStack() as stack:
        try:
            temp = Path(stack.enter_context(tempfile.TemporaryDirectory(prefix="ocu78-")))
            config = temp / "config.json"
            config.write_text("{}", encoding="utf-8")
            # Exclude inherited OCU tuning and force safe non-global click delivery.
            env = {key: value for key, value in os.environ.items() if not key.startswith("OPEN_COMPUTER_USE_")}
            env.update(OPEN_COMPUTER_USE_DEBUG_TIMING="1", OPEN_COMPUTER_USE_VISUAL_CURSOR="0", OPEN_COMPUTER_USE_ALLOW_GLOBAL_POINTER_FALLBACKS="0",
                       OPEN_COMPUTER_USE_CONFIG_FILE=str(config))
            if not options.app_agent:
                env["OPEN_COMPUTER_USE_DISABLE_APP_AGENT_PROXY"] = "1"
            else:
                env["OPEN_COMPUTER_USE_AGENT_SOCKET_NAMESPACE"] = f"ocu78-{uuid4().hex}"

            fixture = stack.enter_context(Fixture(
                [options.electron, HERE / "fixture.cjs", f"--user-data-dir={temp / 'electron-profile'}"], os.environ,
            ))
            require(fixture.receive(0)[0].get("ready") is True, "Electron fixture failed to become ready")
            baseline = stack.enter_context(MCP([options.baseline, "mcp"], env))
            if options.app_agent:
                env["OPEN_COMPUTER_USE_AGENT_SOCKET_NAMESPACE"] = f"ocu78-{uuid4().hex}"
            candidate = stack.enter_context(MCP([options.candidate, "mcp"], env))
            baseline.default_images = True
            candidate.default_images = False
            core_tools = {"get_app_state", "query", "click"}
            require(core_tools <= baseline.ready(), "baseline is missing core MCP tools")
            require(core_tools <= candidate.ready(), "candidate is missing core MCP tools")
            ping = {name: latency([peer.rpc("ping", {})[1]["ms"] for _ in range(20)])
                    for name, peer in (("baseline", baseline), ("candidate", candidate))}
            candidate_tools, _ = candidate.rpc("tools/list", {})
            require(any(tool["name"] == "batch" for tool in candidate_tools["tools"]), "candidate is missing batch MCP tool")
            for sample in range(1, options.samples + 1):
                for scenario in options.scenarios:
                    engines = [("baseline_atomic", baseline), ("candidate_atomic", candidate)]
                    if SCENARIOS[scenario]:
                        engines.append(("candidate_batch", candidate))
                    for mode, engine in (engines if sample % 2 else reversed(engines)):
                        result = run_sample(engine, fixture, app, sample, scenario, mode)
                        records.append(result)
                        status = "PASS" if result["passed"] else f"FAIL {result.get('error', result['events'])}"
                        print(f"{scenario} {mode} {sample}: {status}", flush=True)
        except (BenchmarkError, KeyError, ValueError, OSError) as exc:
            setup_error = str(exc)

    report = {"ping": ping, "baseline": str(options.baseline), "candidate": str(options.candidate),
              "samples_requested": options.samples, "app_agent": options.app_agent,
              "setup_error": setup_error, "summary": summarize(records), "samples": records}
    options.output.write_text(json.dumps(report, indent=2) + "\n", encoding="utf-8")
    if setup_error:
        print(f"Benchmark setup failed: {setup_error}", file=sys.stderr)
    return 0 if records and not setup_error and all(result["passed"] for result in records) else 1


if __name__ == "__main__":
    sys.exit(main())
