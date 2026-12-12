"""Real MCP verification against only the owned Electron fixture, no pointer fallback."""
import argparse
import json
import os
import plistlib
import re
import tempfile
import time
from pathlib import Path

from benchmark import Fixture, HERE, MCP, check_snapshot, query, require, run_sample, text_content


def main():
    parser = argparse.ArgumentParser()
    for option in ("electron", "candidate", "output"):
        parser.add_argument("--" + option, type=Path, required=True)
    parser.add_argument("--samples", type=int, default=10)
    opts = parser.parse_args()
    app = plistlib.loads((opts.electron.parent.parent / "Info.plist").read_bytes())["CFBundleIdentifier"]
    report = {}
    with tempfile.TemporaryDirectory() as root:
        config = Path(root) / "config.json"
        config.write_text("{}")
        env = {k: v for k, v in os.environ.items() if not k.startswith("OPEN_COMPUTER_USE_")}
        env.update(OPEN_COMPUTER_USE_DISABLE_APP_AGENT_PROXY="1", OPEN_COMPUTER_USE_CONFIG_FILE=str(config),
                   OPEN_COMPUTER_USE_VISUAL_CURSOR="0", OPEN_COMPUTER_USE_ALLOW_GLOBAL_POINTER_FALLBACKS="0")
        try:
            with Fixture([opts.electron, HERE / "fixture.cjs", "--user-data-dir=" + root], env) as f, MCP([opts.candidate, "mcp"], env) as m:
                require(f.receive(0)[0]["ready"] and "ocr" in m.ready(), "startup")
                m.default_images = False

                def call(tool, **args):
                    return m.call([], tool, **args)

                def start(scenario):
                    f.command("start", scenario=scenario, token="Probe")
                    f.focused("A")
                    return check_snapshot(call("get_app_state", app=app), app, "Probe-A", f.process.pid)

                def events():
                    time.sleep(.35)
                    return f.command("read")["events"]

                def batch(steps):
                    result, _ = m.rpc("tools/call", {"name": "batch", "arguments": {"app": app, "steps":
                        [{"tool": "click", "arguments": item} for item in steps]}})
                    return json.loads(result["content"][0]["text"])

                def button(label):
                    return {"element_index": str(query(call, app, label, role="button")["matches"][0]["index"])}

                report["canvas"] = [run_sample(m, f, app, n, "sparse_canvas", "candidate_batch")
                                    for n in range(1, opts.samples + 1)]
                report["reorder"] = run_sample(m, f, app, 1, "dynamic_list", "candidate_batch")
                for mode in ("tree", "query"):
                    tree = start("reused_row")
                    def index(label):
                        if mode == "query":
                            return button(label)
                        match = re.search(r"^\s*(\d+)\s+button.*" + label, tree, re.M)
                        require(match, tree)
                        return {"element_index": match[1]}
                    receipt = batch([index("Replace Row"), index("Choose Cedar")])
                    observed = events()
                    report[mode] = [receipt, observed]
                    require(receipt.get("failed_step") == 2 and [e["label"] for e in observed] == ["Replace Row"], str(report[mode]))

                start("recycled_id")
                receipt = batch([button("Recycle"), button("Choose")])
                observed = events()
                report["recycled_id"] = [receipt, observed]
                require(receipt.get("failed_step") == 2 and [e["label"] for e in observed] == ["Recycle"], str(report["recycled_id"]))

                start("toggle")
                target = query(call, app, "Verify change")["matches"][0]
                result = call("click", app=app, element_index=str(target["index"]))
                report["toggle"] = [text_content(result), events()]
                require("click_observation=value_changed" in text_content(result), text_content(result))

                tree = start("ocr_canvas")
                require("BLUE" not in tree and "确定" not in tree, tree)
                info = json.loads(text_content(call("query", app=app, text="BLUE")))
                require(not info["matches"], "AX exposed Canvas text")
                pin = info["window_id"]
                bad, _ = m.rpc("tools/call", {"name": "ocr", "arguments": {"app": app, "window_id": 1}})
                require(bad.get("isError"), "wrong window accepted")
                log = []
                data = json.loads(text_content(m.call(log, "ocr", app=app, window_id=pin)))
                report["ocr"] = dict(ax=info, invalid=text_content(bad), response=data, timings=log)
                require(data["window_id"] == pin, "wrong OCR window")
                steps = []
                for word in ["确定", "BLUE"]:
                    hits = [item for item in data["matches"] if item["text"].replace(" ", "") == word]
                    require(len(hits) == 1, str(data))
                    steps.append(dict(hits[0]["center"], click_method="sky_click"))
                report["ocr"]["batch"] = batch(steps)
                observed = events()
                report["ocr"]["events"] = observed
                require([(e["label"], e["trusted"]) for e in observed] ==
                        [("canvas-green", True), ("canvas-blue", True)], str(observed))
                require(opts.samples > 0 and all(r["passed"] for r in report["canvas"] + [report["reorder"]]), "benchmark failed")
        finally:
            opts.output.write_text(json.dumps(report, ensure_ascii=False, indent=2))


if __name__ == "__main__":
    main()
