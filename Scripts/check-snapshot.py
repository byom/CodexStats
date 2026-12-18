"""Cross-check the app index at its exact read boundaries. No text or identifiers are printed."""
import collections
import concurrent.futures
import json
import os
import pathlib
import plistlib
import sqlite3
import subprocess
import sys

home = pathlib.Path.home()
root = pathlib.Path(os.environ.get("CODEX_HOME") or home / ".codex")
cache = pathlib.Path(os.environ.get("CODEXSTATS_CHECK_DB") or
                     home / "Library/Application Support/Codex Stats/usage-v1.sqlite")
db = sqlite3.connect(cache.resolve().as_uri() + "?mode=ro", uri=True)
files = db.execute("SELECT file,size,summary FROM log_index").fetchall()
db.close()


def check(row):
    relative, size, data = row
    summary = plistlib.loads(data)
    filename = str(root) + relative
    proc = (subprocess.Popen(["zstd", "-dcq", filename], stdout=subprocess.PIPE)
            if filename.endswith(".zst") else None)
    totals = collections.Counter()
    turns = {}
    seen = set()
    remaining = size
    with (proc.stdout if proc else open(filename, "rb")) as source:
        for line in source:
            if not proc:
                remaining -= len(line)
                if remaining < 0:
                    break
            prefix = line[:240]
            if b'"type":"token_usage_record"' in prefix:
                event = json.loads(line)["payload"]
                if event.get("thread_id", summary["id"]) != summary["id"]:
                    continue
                totals[event["turn_id"]] += event["usage"]["total_tokens"]
            if b'"type":"task_started"' in prefix:
                seen.add(json.loads(line)["payload"]["turn_id"])
            if b'"type":"task_complete"' in prefix or b'"type":"turn_aborted"' in prefix:
                event = json.loads(line)["payload"]
                if event.get("turn_id") in seen and event.get("duration_ms") is not None:
                    turns[event["turn_id"]] = event["duration_ms"]
    if proc:
        assert proc.wait() == 0
    result = collections.Counter(files=1)
    if not totals and any(t["isFallback"] for t in summary["turns"]):
        result["legacy_files"] += 1
    for t in summary["turns"]:
        result["turns"] += 1
        key = t["id"]
        if key in turns:
            result["timed"] += 1
            if t.get("duration") != turns[key]:
                result["duration_mismatch"] += 1
        if key in totals:
            result["measured"] += 1
            if sum(b["tokens"]["total"] for b in t["buckets"]) != totals[key]:
                result["usage_mismatch"] += 1
    result["turn_mismatch"] += len(seen.symmetric_difference(t["id"] for t in summary["turns"]))
    return result


if __name__ == "__main__":
    total = collections.Counter()
    with concurrent.futures.ThreadPoolExecutor(max_workers=3) as pool:
        for counts in pool.map(check,files):
            total.update(counts)
    print(dict(total))
    sys.exit(int(any(total[key] for key in ["usage_mismatch","duration_mismatch","turn_mismatch"])))
