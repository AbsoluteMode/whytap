"""Offline integrity, provenance and optional Swift replay for the Whytap research snapshot."""

from __future__ import annotations

import argparse
import gzip
import hashlib
import json
import os
from pathlib import Path
import subprocess
import sys

ROOT = Path(__file__).resolve().parent
ASTRA9 = ROOT / "Whytap-Smart-Astra9"


def check_files() -> None:
    files = json.loads((ROOT / "inventory.json").read_text(encoding="utf-8"))
    for name, digest in files.items():
        path = ROOT / name
        if not path.resolve().is_relative_to(ROOT) or path.is_symlink():
            raise ValueError(f"Unexpected path: {name}")
        if hashlib.sha256(path.read_bytes()).hexdigest() != digest:
            raise ValueError(f"Checksum mismatch: {name}")
        if name.endswith(".gz"):
            with gzip.open(path, "rt", encoding="utf-8") as handle:
                if name.endswith(".jsonl.gz"):
                    for line in handle:
                        json.loads(line)
                else:
                    json.load(handle)
        elif name.endswith(".jsonl"):
            with path.open(encoding="utf-8") as handle:
                for line in handle:
                    if line.strip():
                        json.loads(line)
        elif name.endswith(".json"):
            json.loads(path.read_text(encoding="utf-8"))
    print(f"Checked {len(files)} archived files and parsed JSON, JSONL and gzip payloads.", flush=True)


def check_astra9() -> None:
    # The authoring scripts look for src/ and review/ in their working directory.
    sys.path.insert(0, str(ASTRA9 / "tools"))
    from assemble import batches, partition, sources, stats
    from core import read, rows

    previous = Path.cwd()
    try:
        os.chdir(ASTRA9)
        groups, audit = sources(final=True)
        assert audit["sources"] == read("audit/source.json")
        assert audit["review"] == list(rows("audit/review.jsonl"))
        assert audit["curation"] == list(rows("audit/adjudication.jsonl"))
        assert audit["dropped"] == read("audit/exclusions.json")
        assert audit["history"] == read("audit/history.json")
        summary = read("audit/summary.json")
        splits = partition(groups)
        for name in ("train", "dev", "test"):
            assert splits[name] == list(rows(f"data/smart/{name}.jsonl")), name
            assert stats(splits[name]) == summary["smart"][name], name
        subsets, sizes = batches(splits["train"])
        assert {str(n): ids for n, ids in subsets.items()} == read("data/smart/train.subsets.json")
        assert {str(n): item for n, item in sizes.items()} == summary["subsets"]
        print(f"Rebuilt {len(groups)} families from drafts and {len(audit['review'])} reviews. "
              f"Compared with {audit['history']['distinct_prior_texts']} previous texts.", flush=True)
    finally:
        os.chdir(previous)
        sys.path.pop(0)


def main() -> None:
    if not __debug__:
        raise SystemExit("Run without Python optimization so all checks are enabled.")
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--swift", action="store_true", help="Replay stored prompts and outputs on macOS")
    args = parser.parse_args()
    check_files()
    check_astra9()
    if args.swift:
        for script in (
            "base4b/replay_synthetic.py",
            "Whytap-Qwen-4B-Corpus-v4/verify.py",
            "smart-realistic-ru/verify.py",
            "Whytap-Astra8/verify.py",
            "Whytap-Smart-Astra9/verify.py",
        ):
            print(script, flush=True)
            subprocess.run([sys.executable, "-B", ROOT / script], check=True, cwd=ROOT / Path(script).parent)


if __name__ == "__main__":
    main()
