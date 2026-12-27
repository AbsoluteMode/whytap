#!/usr/bin/env python3
"""Offline check of synthetic Edit targets through Whytap 2018 on macOS.

Run python3 -B score_swift.py raw.jsonl out.jsonl alongside check_edit.py
and edit.py. Use WHYTAP_CHECKOUT for a local clone outside the default path.
Plain text, no output-language hint or custom filler words. The Swift
correctionOnly classifier runs on every speech value without a language gate. The score is a
format and exact-text check. It cannot certify the intended meaning.
"""
import argparse
import json
from pathlib import Path
import subprocess
import sys
import tempfile

sys.dont_write_bytecode = True
import check_edit

# Reuse the pinned source loader, compiler and stubs. Replace only the test
# driver in memory. An invalid target must not terminate the batch.
DRIVER = r'''
struct Sample: Decodable {
    let line: Int
    let previous: String
    let speech: String
    let mode: TranscriptionMode
    let target: String
}
struct Result: Encodable {
    let line: Int
    let correction: Bool
    var actual: String?
    var action: String?
    var reason: String?
}
@main struct Score {
    static func main() async throws {
        let stdin = FileHandle.standardInput.readDataToEndOfFile()
        let samples = try JSONDecoder().decode([Sample].self, from: stdin)
        let encoder = JSONEncoder()
        for item in samples {
            let req = DropEditRequest(previous: item.previous, speech: item.speech,
                                      mode: item.mode, outputLanguage: nil, formatting: .plain)
            var out = Result(line: item.line, correction: req.correctionOnly)
            do {
                let v = try await req.decode(item.target, fillerTerms: [])
                out.actual = v.text
                out.action = v.action.rawValue
            } catch {
                out.reason = "rejected_target"
            }
            print(String(decoding: try encoder.encode(out), as: UTF8.self))
        }
    }
}
'''

def compile_score(folder):
    old = check_edit.HARNESS
    stubs, marker, _ = old.partition("struct Fixture: Decodable")
    if not marker:
        raise RuntimeError("Unexpected check_edit.py harness")
    try:
        check_edit.HARNESS = stubs + DRIVER
        return check_edit.compile_replay(folder)
    finally:
        check_edit.HARNESS = old


def valid_string(value):
    if not isinstance(value, str):
        return False
    try:
        value.encode("utf-8")
    except UnicodeError:
        return False
    return True


def sample(line, row):
    reason = None
    if not isinstance(row, dict):
        row, reason = {}, "invalid_record"
    mode = row.get("mode")
    if mode not in ("smart", "fast"):
        mode, reason = "fast", reason or "invalid_mode"
    request = dict(line=line, mode=mode)
    for name in ("previous", "speech"):
        s = row.get(name)
        if not valid_string(s):
            s = ""
        if not s.strip() or "\0" in s or len(s.encode("utf-16-le")) > 64_000:
            reason = reason or "invalid_" + name
        request[name] = s
    target = row.get("target")
    try:
        # Pass one string to the Swift driver so malformed tuples are local
        # decoder failures rather than failures decoding the entire batch.
        if not isinstance(target, list):
            raise ValueError()
        request["target"] = json.dumps(target, ensure_ascii=False, separators=(",", ":"), allow_nan=False)
        request["target"].encode("utf-8")
    except (ValueError, TypeError, RecursionError):
        request["target"] = "null"
        reason = reason or "invalid_target"
    if not valid_string(row.get("expected")):
        reason = reason or "invalid_expected"
    if not valid_string(row.get("kind")) or not row["kind"].strip():
        reason = reason or "invalid_kind"
    return request, row, reason


def read_cases(path):
    with path.open("rb") as f:
        for line, raw in enumerate(f, 1):
            if not raw.strip():
                continue
            try:
                obj = json.loads(raw.decode("utf-8"))
            except (ValueError, RecursionError):
                yield sample(line, None)
                continue
            if isinstance(obj, dict) and obj.get("task") == "smart":
                continue
            request, row, error = sample(line, obj)
            if row.get("task") != "edit":
                error = "invalid_task" if obj is not None else "invalid_record"
            yield request, row, error


def judge(batch, exe):
    data = json.dumps([req for req, _, _ in batch], ensure_ascii=False).encode("utf-8")
    lines = subprocess.check_output([exe], input=data).splitlines()
    if len(lines) != len(batch):
        raise RuntimeError("Incomplete Swift output")
    for raw, (request, row, error) in zip(lines, batch):
        reply = json.loads(raw)
        if reply["line"] != request["line"]:
            raise RuntimeError("Unexpected Swift response order")
        correction = reply["correction"]
        actual = reply.get("actual")
        kind = row.get("kind")
        reason = error or reply.get("reason")
        if not reason:
            action = reply["action"]
            requested = {"correct":"edit", "edit":"edit",
                         "append":"append", "both":"both"}.get(kind, row["target"][0])
            if correction != (kind == "correct"):
                reason = "wrong_correction"
            elif action != row["target"][0] or action != requested:
                reason = "wrong_action"
            elif actual != row["expected"]:
                reason = "wrong_text"
        yield dict(line=reply["line"], passed=reason is None, actual=actual, reason=reason,
                   correction=correction)


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("raw", type=Path)
    parser.add_argument("out", type=Path)
    args = parser.parse_args()
    if args.out.exists() and args.raw.samefile(args.out):
        parser.error("input and output must be different files")
    check_edit.BUILD.mkdir(exist_ok=True, mode=0o700)
    with tempfile.TemporaryDirectory(dir=check_edit.BUILD) as folder:
        exe = compile_score(Path(folder))
        batch = []
        results = []
        for record in read_cases(args.raw):
            batch.append(record)
            if len(batch) == 128:
                results.extend(judge(batch, exe))
                batch.clear()
        if batch:
            results.extend(judge(batch, exe))
    with args.out.open("w", encoding="utf-8") as f:
        for obj in results:
            f.write(json.dumps(obj, ensure_ascii=False) + "\n")
    print(f"{sum(r['passed'] for r in results)}/{len(results)} Edit targets passed", file=sys.stderr)


if __name__ == "__main__":
    main()
