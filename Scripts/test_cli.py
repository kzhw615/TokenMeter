"""End-to-end CLI regression tests for macOS. Only synthetic files in a temporary HOME."""
import argparse
import csv
from datetime import datetime, timedelta, timezone
import io
import json
import os
from pathlib import Path
import subprocess
import sys
import tempfile
import time
import unittest


def line(value):
    return json.dumps(value, separators=(",", ":")) + "\n"


def usage(at, amount, cached=0):
    record = {"input_tokens": amount, "cached_input_tokens": cached, "output_tokens": 0}
    return line({
        "timestamp": at.astimezone(timezone.utc).isoformat(timespec="seconds").replace("+00:00", "Z"),
        "type": "event_msg",
        "payload": {"type": "token_count", "info": {"last_token_usage": record}},
    })


class CLITests(unittest.TestCase):
    def call(self, *args, status=0):
        p = subprocess.run([binary, *args], env=self.env, capture_output=True, text=True, timeout=30)
        self.assertEqual(p.returncode, status, p.stderr)
        return p.stdout

    def result(self, *args):
        return json.loads(self.call(*args, "--json"))

    def setUp(self):
        folder = tempfile.TemporaryDirectory(prefix="tokenmeter-cli-")
        self.addCleanup(folder.cleanup)
        self.home = Path(folder.name).resolve()
        self.env = {k: v for k, v in os.environ.items() if not k.startswith("TOKENMETER_")}
        self.env.pop("COPILOT_CLI_PATH", None)
        self.env.update(HOME=str(self.home), CFFIXED_USER_HOME=str(self.home),
                        TOKENMETER_CODEX_DIR=str(self.home / ".codex"))
        self.assertEqual(self.result("report", "-r", "all", "--no-cache")["requests"], 0)
        self.cache = self.home / "Library/Caches/TokenMeter/scan-v1.json"
        self.delta = self.cache.with_suffix(".json.changes")
        pricing = self.home / "Library/Application Support/TokenMeter/pricing.json"
        pricing.parent.mkdir(parents=True, exist_ok=True)
        pricing.write_text(line({"prices": [
            {"pattern": "qwen", "input": 0.4, "output": 0},
            {"pattern": "qwen-new", "input": 9, "output": 0, "cacheRead": 1},
        ]}))
        self.now = datetime.now().astimezone()
        self.quiet = time.time() - 300

    def codex(self, name, project, amount, cached=0, days=0):
        folder = self.home / ".codex/sessions"
        folder.mkdir(parents=True, exist_ok=True)
        path = folder / f"rollout-{name}.jsonl"
        # cwd 用普通项目路径：/tmp 下的目录按未归属处理（临时目录不算项目）
        meta = {"model": "qwen-new", "id": f"test-secret-{name}", "cwd": f"/Users/x/{project}"}
        path.write_text(line({"type": "session_meta", "payload": meta}) +
                        usage(self.now - timedelta(days=days), amount, cached))
        t = self.quiet - days * 86400
        os.utime(path, (t, t))
        return path

    def quota_tools(self):
        # Every provider lookup stays inside the temporary HOME.
        for path, body in [
            (".local/bin/agy", "exit 1"),
            (".opencode/bin/opencode", """cat <<'JSON'
{"data":{"workspace":{"id":"secret-workspace"},"go":{
  "rolling":{"percent":10,"limited":false,"resetsAt":1893456000000},
  "weekly":{"percent":20,"limited":false,"resetsAt":1894060800000},
  "monthly":{"percent":32,"limited":false,"resetsAt":1896134400000}}}}
JSON"""),
            (".local/bin/copilot", "exit 1"),
        ]:
            program = self.home / path
            program.parent.mkdir(parents=True, exist_ok=True)
            program.write_text("#!/bin/sh\n" + body + "\n")
            program.chmod(0o700)

    def test_quota_opencode_go(self):
        self.quota_tools()
        quotas = self.result("quota")
        self.assertEqual([p["providerID"] for p in quotas],
                         ["codex", "antigravity", "opencode-go", "claude-code", "copilot-cli"])
        windows = quotas[2]["groups"][0]["windows"]
        self.assertEqual([w["remainingPercent"] for w in windows], [90, 80, 68])
        self.assertEqual(windows[-1]["kind"], "monthly")
        self.assertEqual(windows[-1]["resetAt"], "2030-02-01T00:00:00Z")
        self.assertNotIn("secret-workspace", json.dumps(quotas))
        output = self.call("quota")
        for label in ["OpenCode Go", "5 小时额度", "每周额度", "每月额度", "剩余 68%"]:
            self.assertIn(label, output)
        self.assertNotIn("secret-workspace", output)

    def test_claude_statusline_capture_and_forwarding(self):
        self.quota_tools()
        reset = int(time.time()) + 600
        source = line({"cwd": "private-path", "session_id": "private-id",
                       "rate_limits": {"five_hour": {"used_percentage": 23, "resets_at": reset},
                                       "seven_day": {"used_percentage": 94, "resets_at": reset + 86400}}})
        def send(data, *args):
            p = subprocess.run([binary, "claude-statusline", *args], env=self.env, input=data,
                               text=True, capture_output=True, timeout=5, check=True)
            self.assertEqual(p.stderr, "")
            return p.stdout
        self.assertEqual(send(source), "")
        self.assertEqual(send(source, "--forward"), source)
        self.assertEqual(send("malformed\n", "--forward"), "malformed\n")
        large = "x" * 1_100_000
        self.assertEqual(send(large, "--forward"), large)
        quota = self.result("quota")[3]
        self.assertEqual(quota["status"], "ok")
        self.assertEqual([w["remainingPercent"] for w in quota["groups"][0]["windows"]], [77, 6])
        cache = self.home / "Library/Caches/TokenMeter/claude-quota-v1.json"
        self.assertNotIn("private-", cache.read_text())
        self.assertNotIn("private-", json.dumps(quota))
        self.assertEqual(send("{}"), "")
        self.assertFalse(cache.exists())
        self.assertEqual(self.result("quota")[3]["status"], "unavailable")

    def test_claude_statusline_captures_even_if_prior_command_closes_pipe(self):
        reader, writer = os.pipe()
        os.close(reader)
        with os.fdopen(writer, "wb") as output:
            subprocess.run([binary, "claude-statusline", "--forward"], env=self.env, stdout=output,
                           input=b'{"rate_limits":{"five_hour":{"used_percentage":23}}}', timeout=5, check=True)
        cache = self.home / "Library/Caches/TokenMeter/claude-quota-v1.json"
        self.assertEqual(json.loads(cache.read_text())["limits"]["five_hour"]["used_percentage"], 23)

    def test_copilot_quota_rpc_only_and_interleaved_notification(self):
        self.quota_tools()
        program = self.home / ".local/bin/copilot"
        program.write_text("#!" + sys.executable + "\n" + r'''
import json, sys
assert {"--headless", "--stdio", "--no-auto-update"} <= set(sys.argv)
def read():
    n = int(sys.stdin.buffer.readline().split(b":")[1])
    assert sys.stdin.buffer.readline() == b"\r\n"
    return json.loads(sys.stdin.buffer.read(n))
def frame(message):
    data = json.dumps(dict(jsonrpc="2.0", **message)).encode()
    return b"Content-Length: %d\r\n\r\n" % len(data) + data
def emit(data):
    sys.stdout.buffer.write(data)
    sys.stdout.buffer.flush()
hello = read()
assert hello["method"] == "connect"
packet = frame({"id": hello["id"], "result": {"protocolVersion": 4, "ok": True}})
emit(packet[:12])
emit(packet[12:])
request = read()
assert request["method"] == "account.getQuota" and request["params"] == {}
emit(frame({"method": "account.authChanged", "params": {}}) +
     frame({"id": request["id"], "result": {"account": "private-user", "meters": [
            {"id": "premium_interactions", "unlimited": False, "windowDuration": "PT5H",
             "percentRemaining": 24.5, "resetsAt": "2090-01-02T05:00:00Z"}]}}))
assert sys.stdin.buffer.read() == b""
''')
        quota = self.result("quota")[4]
        self.assertEqual(quota["status"], "ok")
        self.assertNotIn("private-user", json.dumps(quota))
        window = quota["groups"][0]["windows"][0]
        self.assertEqual(window["remainingPercent"], 24.5)
        self.assertEqual(window["kind"], "fiveHour")

    def test_t3_history_goes_to_the_native_tool_once(self):
        agy = self.home / ".t3/userdata/providers/antigravity/instance/antigravity-acp"
        logs = agy / "brain/fake-thread/.system_generated/logs"
        logs.mkdir(parents=True)
        old = (self.now - timedelta(days=10)).isoformat(timespec="seconds")
        entry = line(dict(type="PLANNER_RESPONSE", model="claude-opus", created_at=old,
                          input_tokens=80, cache_read_tokens=10, output_tokens=5))
        for name in ["transcript.jsonl", "transcript_full.jsonl"]:
            (logs / name).write_text(entry)
        self.codex("t3", "Demo", 200)
        samples = self.home / ".t3/userdata/usage/codex-samples/profile/thread.jsonl"
        samples.parent.mkdir(parents=True)
        record = line(dict(type="token_usage_record", timestamp=old, payload=dict(
            response_id="sample", usage=dict(input_tokens=50, cached_input_tokens=20, output_tokens=2))))
        samples.write_text(line(dict(type="session_meta", payload=dict(id="test-secret-t3")))
                           + line(dict(type="turn_context", payload=dict(model="qwen-new"))) + record * 2)
        report = self.result("report", "-r", "all")
        self.assertEqual({t["tool"] for t in report["tools"]}, {"Codex", "Antigravity"})
        self.assertEqual(report["requests"], 3)
        self.assertEqual(self.result("report", "-r", "today")["requests"], 1)
        for tool, total in [("Codex", 252), ("Antigravity", 95)]:
            ranking = self.result("sessions", "--tool", tool, "-r", "all")
            self.assertEqual(ranking["sessionCount"], 1)
            self.assertEqual(ranking["attributedTokens"], total)
        self.assertEqual(report["counts"], self.result("report", "-r", "all", "--no-cache")["counts"])
        with (logs / "transcript_full.jsonl").open("a") as fp:
            fp.write(entry.replace(old, self.now.isoformat(timespec="seconds")))
        self.assertEqual(self.result("report", "-r", "today", "--tool", "Antigravity")["requests"], 1)

    def test_t3_codex_samples_respect_overridden_codex_home(self):
        samples = self.home / ".t3/userdata/usage/codex-samples/profile/thread.jsonl"
        samples.parent.mkdir(parents=True)
        samples.write_text(line(dict(type="session_meta", payload=dict(id="thread")))
                           + line(dict(type="turn_context", payload=dict(model="qwen")))
                           + line(dict(type="token_usage_record", timestamp=self.now.isoformat(), payload=dict(
                               response_id="id", usage=dict(input_tokens=40, cached_input_tokens=0, output_tokens=1)))))
        self.assertEqual(self.result("report", "-r", "all")["requests"], 1)
        self.env["TOKENMETER_CODEX_DIR"] = str(self.home / "isolated")
        self.assertEqual(self.result("report", "-r", "all")["requests"], 0)

    def test_reports_and_filters(self):
        self.codex("one", "alpha", 100, cached=35)
        self.codex("two", "private-project", 200)
        self.codex("history", "alpha", 700, days=8)
        wb = self.home / ".workbuddy/projects/alpha/sample.jsonl"
        wb.parent.mkdir(parents=True)
        wb.write_text(line({"timestamp": int(self.now.timestamp() * 1000),
                            "providerData": {"model": "qwen-new", "usage": {"inputTokens": 400}}}))
        flags = ["-r", "7d", "--tool", "Codex", "--project", "alpha", "--exclude-cache"]
        selected = self.result("report", *flags)
        changes = self.result("insights", *flags, "-n", "1")
        ranking = self.result("sessions", *flags, "--by-tokens", "-n", "1")
        self.assertEqual(selected["counts"]["input"], 65)
        self.assertAlmostEqual(selected["cost"], 0.000620)
        self.assertAlmostEqual(changes["total"]["cost"], selected["cost"])
        self.assertAlmostEqual(changes["cache"]["netSaving"], 0.000280)
        self.assertAlmostEqual(changes["comparison"]["delta"], selected["cost"] - 0.006300)
        self.assertEqual(changes["projects"][0]["name"], "alpha")
        self.assertEqual(changes["total"]["tokens"], 65)
        self.assertEqual(ranking["sessionCount"], 1)
        self.assertFalse(ranking["byCost"])
        self.assertEqual(ranking["sessions"][0]["usage"]["tokens"], 65)
        self.assertEqual(ranking["attributedTokens"], ranking["totalTokens"])
        self.assertEqual(self.result("sessions", "-r", "all")["totalTokens"], 1400)
        for result in (selected, changes, ranking):
            text = json.dumps(result)
            for hidden in ("test-secret", str(self.home), "private-project"):
                self.assertNotIn(hidden, text)
        csv_data = self.call("export", *flags)
        rows = list(csv.reader(io.StringIO(csv_data.lstrip("\ufeff"))))
        self.assertEqual(len(rows), 2)
        self.assertEqual(rows[1][1:9], ["Codex", "qwen-new", "alpha", "65", "0", "35", "0", "65"])
        self.assertAlmostEqual(float(rows[1][9]), selected["cost"])
        self.assertNotIn("private-project", self.call("top", *flags))

    def test_verify_detects_equal_total_different_components_without_writing(self):
        path = self.codex("one", "alpha", 100)
        self.assertEqual(self.result("report", "-r", "all")["requests"], 1)
        with path.open("a") as output:
            output.write(usage(self.now, 200))
        os.utime(path, (self.quiet, self.quiet))
        self.assertEqual(self.result("report", "-r", "all")["counts"]["input"], 300)
        deep = ("verify", "--deep", "-n", "1")
        self.assertEqual(self.result(*deep)["verification"]["checked"], 1)
        patch = json.loads(self.delta.read_bytes())
        counts = next(iter(patch["entries"].values()))["buckets"][0]["counts"]
        counts["input"] -= 1
        counts["output"] += 1
        self.delta.write_text(json.dumps(patch))

        def snapshot():
            return [(p.read_bytes(), p.stat().st_mtime_ns) for p in (self.cache, self.delta)]

        before = snapshot()
        result = self.result(*deep)
        diff = result["verification"]["differences"]
        self.assertEqual(len(diff), 1)
        self.assertEqual(diff[0]["cached"]["counts"]["input"], 299)
        self.assertEqual(diff[0]["recomputed"]["counts"]["input"], 300)
        self.assertNotIn(str(self.home), json.dumps(result))
        self.assertEqual(before, snapshot())
        self.call("verify", "--deep", "--no-cache", status=2)

    def test_unknown_command_fails_before_scanning(self):
        self.codex("one", "alpha", 90)

        def snapshot():
            return {p.name: (p.read_bytes(), p.stat().st_mtime_ns)
                    for p in self.cache.parent.glob("*") if p.is_file()}

        def check_unknown(*args):
            before = snapshot()
            p = subprocess.run([binary, *args], env=self.env, capture_output=True, text=True, timeout=10)
            self.assertEqual(p.returncode, 2)
            self.assertEqual(p.stdout, "")
            self.assertEqual(p.stderr, "无法识别命令 repotr，请查看 tokenmeter --help\n")
            self.assertEqual(snapshot(), before)

        check_unknown("repotr")
        check_unknown("--timing", "repotr")
        self.assertFalse(self.cache.exists())
        self.assertEqual(self.result("-r", "all")["requests"], 1)
        self.codex("two", "beta", 110)
        check_unknown("repotr", "--json")
        self.assertEqual(self.call("repotr", "--help"), self.call("--help"))
        self.assertEqual(self.result("report", "-r", "all")["requests"], 2)

    def test_activity_counts_subagents_but_skips_workbuddy_tool_results(self):
        day = self.now.strftime("%Y/%m/%d")
        for name in [f".codex/sessions/{day}/rollout-one.jsonl",
                     ".claude/projects/sample/subagents/only.jsonl",
                     ".dsh/sessions/sample/other.jsonl",
                     ".workbuddy/projects/sample/tool-results/ignored.jsonl"]:
            p = self.home / name
            p.parent.mkdir(parents=True, exist_ok=True)
            p.write_text(line({"thread_source": "subagent"}))
        active = self.result("activity")["sources"]
        for agent in ["Codex", "Claude Code", "DSH"]:
            self.assertIn(agent, active)
        self.assertNotIn("WorkBuddy", active)
        (self.home / ".workbuddy/projects/sample/actual.jsonl").write_text("{}\n")
        self.assertIn("WorkBuddy", self.result("activity")["sources"])

    def test_watch_keeps_old_files_between_iterations(self):
        self.codex("recent", "alpha", 100)
        self.codex("older", "alpha", 700, days=8)
        with subprocess.Popen([binary, "watch", "-r", "all", "--interval", "0.15"],
                              env=self.env, stdout=subprocess.PIPE, stderr=subprocess.PIPE, text=True) as p:
            try:
                p.communicate(timeout=1.5)
                self.fail("watch exited early")
            except subprocess.TimeoutExpired:
                p.terminate()
                out, _ = p.communicate(timeout=5)
        totals = [s for s in out.splitlines() if "总用量" in s]
        self.assertGreaterEqual(len(totals), 2)
        self.assertTrue(all("800 tokens" in s for s in totals), totals)

    def test_incomplete_export_does_not_overwrite_existing_file(self):
        self.codex("first", "alpha", 100)
        broken = self.home / ".dsh/sessions/example/one/session.jsonl.zstd"
        broken.parent.mkdir(parents=True)
        broken.write_bytes(b"invalid-frame")
        target = self.home / "result.csv"
        target.write_text("original")
        self.call("export", "-r", "all", "--out", target, status=1)
        self.assertEqual(target.read_text(), "original")
        self.call("export", "-r", "all", "--tool", "Codex", "--out", target)
        self.assertIn(",alpha,100,", target.read_text())

    def test_invalid_filter_cannot_silently_expand_export(self):
        self.codex("first", "alpha", 100)
        output = self.home / "must-not-exist.csv"
        for options in (["--projects", "alpha"], ["--project"], ["-r", "typo"], ["--tool", "-r", "7d"]):
            self.call("export", "--out", output, *options, status=2)
            self.assertFalse(output.exists())

    def test_future_log_is_diagnosed_but_not_billed_today(self):
        self.codex("today", "alpha", 100)
        self.codex("later", "tomorrow", 700, days=-1)
        self.assertEqual(self.result("report")["counts"]["input"], 100)
        self.assertEqual(self.result("insights")["total"]["tokens"], 100)
        self.assertEqual(self.result("sessions")["totalTokens"], 100)
        self.assertNotIn("tomorrow", self.call("export"))
        self.assertIn("未来日期", self.call("verify"))


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--binary", type=Path, default=Path(__file__).resolve().parents[1] / ".build/release/tokenmeter")
    binary = parser.parse_args().binary.resolve(strict=True)
    unittest.main(argv=[__file__], verbosity=2)
