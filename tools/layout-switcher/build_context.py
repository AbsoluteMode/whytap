"""Build the optional Type Helper context indexes from pinned corpus files.

Reads local inputs only. See README.md for sources, versions and licenses.
"""
import argparse
import array
import bz2
import csv
import hashlib
import json
import math
from pathlib import Path
import re
import struct
import unicodedata
import zlib

import numpy as np
import pyarrow.parquet as pq

MASK = (1 << 17) - 1
SOURCES = {
    "en": ("en-tatoeba", "oasst", "civil"),
    "ru": ("ru-tatoeba", "oasst", "pikabu"),
}
CONFIRMATION_ONLY = {"ru": ("tiny", "tabis")}
FILES = {
    "oasst": ("oasst2.parquet", "9638227b41b0a4fb69afa5d5c4b52e3fb6abfd56c9870d81bae32c9981e769b1"),
    "civil": ("civil_comments.parquet", "c20f01c3aecbdd942886cacb0ee67e995df33bc712a622fde75927ed3d6ccefe"),
    "tiny": ("Tiny-Russian-Dialogs.csv", "15aea2ae3ceb98c23082731fda3e389e7bcd09c5fbcc9c50b728b4b7b20fce36"),
    "tabis": ("tabis-train.jsonl", "33248051cf15b774b161459047f725e708460c12d1d114b2477cc842dd5a529c"),
    "ru-tatoeba": ("rus_sentences.tsv.bz2", "9cc6f191921d070eabb2b8d3f72d34bee9f20d7a63652c60d37597c83dad376b"),
    "en-tatoeba": ("eng_sentences.tsv.bz2", "97eeb4cdb9ea60c4c90501fbf50b39896e2effa99bf44690da876e5b74f83ebf"),
    "pikabu": ("ru/train.pikabu.txt", "ea9e0a8cca49ff2f3a7ee93a341e24cfa7162dc61d49d40f6b94a37c4adeee70"),
}
HELD = {
    "ru": {
        "held.txt": "6e330b96c1e5c76f19777c2e3a659ce22d7f9f9e4be1ccc7d998217b46c893ab",
        "held.reddit.txt": "4481c4605e0b2b2de42f2144fda934aa617c13846155eb126cd94ab744d9c40d",
    },
    "en": {
        "held.all.txt": "7d0a6ae37350bd0dc0cf424aac4fed9bd981477103d9f8d313196a8424f81696",
        "held-reddit.txt": "4481c4605e0b2b2de42f2144fda934aa617c13846155eb126cd94ab744d9c40d",
    },
}
FREQ = {
    "ru": "90c3caea799b718edf7b719f56e23a43a08b8b7b3220cd89eba3ae9b209db546",
    "en": "c35e485e8fa7a673d8c8db57adecf76995db5d9110201464917e34a3e8375ec0",
}
RULES = {"en": r"[a-z]+(?:'[a-z]+)*", "ru": "[а-яё]+"}
# Allow only intact lexical tokens. Numbers, punctuation, unknown or other-script
# words break the chain. A quote cannot be used to merge unrelated words.
TOKENIZER = re.compile(r"\w+(?:'\w+)*|[^\w\s]")
REJECT = re.compile(
    r"(?i)https?[:/]|www\.|\w+@\w|@\w|\.com\b|\.ru\b|t\.me/|\d{4}|<[^<>]{1,100}>|\[removed\]|\[deleted\]|[#\x60{}]|(?:^|\s)[ru]/[a-z_]+|\b(?:имя|адрес|телефон)\s*:"
)


def normalize(s):
    return " ".join(
        unicodedata.normalize("NFC", s)
        .lower()
        .replace("’", "'")
        .replace("ʼ", "'")
        .split()
    )


def checked(path, checksum):
    with path.open("rb") as data:
        if hashlib.file_digest(data, "sha256").hexdigest() != checksum:
            raise ValueError(f"Unexpected input revision {path.name}")
    return path


def vocabulary(path):
    words = {}
    signature = 2166136261
    for line in zlib.decompress(path.read_bytes(), -15).splitlines():
        if line.startswith(b"W\t"):
            word = line.split(b"\t")[1]
            for byte in word + b"\0":
                signature = ((signature ^ byte) * 16777619) & 0xFFFFFFFF
            text = word.decode()
            if text in words or len(words) >= MASK - 1:
                raise ValueError("Invalid or oversized vocabulary")
            words[text] = len(words) + 1
    return words, signature


def lines(path, source, language):
    if source.endswith("tatoeba"):
        with bz2.open(path, "rt", encoding="utf-8") as stream:
            for row in stream:
                _, code, text = row.split("\t", 2)
                if code != ("rus" if language == "ru" else "eng"):
                    raise ValueError("Unexpected sentence language")
                yield text
    elif source == "pikabu":
        with path.open(encoding="utf-8") as stream:
            yield from stream
    elif source == "tiny":
        with path.open(encoding="utf-8", newline="") as stream:
            for row in csv.DictReader(stream):
                for column in ("q", "a"):
                    yield from row[column].splitlines()
    elif source == "tabis":
        with path.open(encoding="utf-8") as stream:
            for row in stream:
                for turn in json.loads(row)["source_messages"]:
                    yield from turn["content"].splitlines()
    elif source == "civil":
        columns = ["text", "toxicity", "obscene", "insult", "identity_attack", "threat", "sexual_explicit"]
        for batch in pq.ParquetFile(path).iter_batches(columns=columns, batch_size=4096, use_threads=False):
            data = batch.to_pydict()
            for text, *scores in zip(*(data[key] for key in columns)):
                if all(score is not None and score <= 0 for score in scores):
                    yield from text.splitlines()
    elif source == "oasst":
        columns = ["role", "lang", "review_result", "deleted", "synthetic", "labels", "text"]
        reject = {"pii", "spam", "hate_speech", "sexual_content", "not_appropriate", "lang_mismatch"}
        for batch in pq.ParquetFile(path).iter_batches(columns=columns, batch_size=2048, use_threads=False):
            for row in batch.to_pylist():
                if (row["role"] != "prompter" or row["lang"] != language or not row["review_result"]
                        or row["deleted"] or row["synthetic"]):
                    continue
                labels = row["labels"] or {}
                scores = dict(zip(labels.get("name") or [], labels.get("value") or []))
                if all((scores.get(key) or 0) <= 0 for key in reject):
                    yield from row["text"].splitlines()
    else:
        raise ValueError("Unknown corpus")


def line_id(text):
    return hashlib.blake2b(text.encode(), digest_size=16).digest()


def occurrences(text, vocabulary):
    """Use 17-bit word IDs. The temporary low bit distinguishes line ends."""
    tokens = TOKENIZER.findall(text)
    while tokens and tokens[-1] in {".", "!", "?", "…"}:
        tokens.pop()
    a = b = c = comma = 0
    found = set()
    for token in tokens:
        word = vocabulary.get(token, 0)
        if word and comma:
            found.add(((MASK << 34) | (comma << 17) | word) << 1)
        comma = c if token == "," else 0
        a, b, c = b, c, word
        if b and c:
            pair = (b << 17) | c
            found.add(pair << 1)
            if a:
                found.add(((a << 34) | pair) << 1)
    if b and c:
        found.add((pair << 1) | 1)
        if a:
            found.add((((a << 34) | pair) << 1) | 1)
    return found


def counts(rows, vocabulary, held):
    # Count each span only once per distinct normalized line. Partition
    # numeric IDs to bound the scratch space needed for sorting.
    buckets = [array.array("Q") for _ in range(32)]
    seen = set()
    for raw in rows:
        if len(raw) > 700:
            continue
        text = normalize(raw)
        if len(text) < 3 or text.startswith(">") or REJECT.search(text):
            continue
        digest = line_id(text)
        if digest in seen or digest in held:
            continue
        seen.add(digest)
        for key in occurrences(text, vocabulary):
            buckets[((key >> 1) ^ (key >> 18)) & 31].append(key)
    del seen
    while buckets:
        keys, values = np.unique(np.frombuffer(buckets.pop(), dtype=np.uint64), return_counts=True)
        keep = values >= 6
        for key, count in zip(keys[keep].tolist(), values[keep].tolist()):
            yield key, count


def compile_context(inputs, sets, resources, language):
    words, signature = vocabulary(checked(resources / f"{language}.tsv.deflate", FREQ[language]))
    valid = re.compile(RULES[language]).fullmatch
    ids = {word: i for word, i in words.items() if len(word) <= 24 and valid(word)}
    if language == "ru":
        # Pool ё and е only for context lookup, preserving the spelling graph.
        ids = {word: ids.get(word.replace("ё", "е"), i) for word, i in ids.items()}
    held = set()
    for name, checksum in HELD[language].items():
        with checked(sets / language / name, checksum).open(encoding="utf-8") as stream:
            held.update(line_id(normalize(line)) for line in stream if line.strip())

    # Counts from overlapping corpora are never added. Store the largest
    # line and end counts, and whether a second source corroborates a span.
    spans = {}
    synthetic = CONFIRMATION_ONLY.get(language, ())
    for source in SOURCES[language] + synthetic:
        print("Reading", language, source, flush=True)
        name, checksum = FILES[source]
        path = checked((sets if source == "pikabu" else inputs) / name, checksum)
        for tagged, count in counts(lines(path, source, language), ids, held):
            key = tagged >> 1
            # Repeated synthetic prompts can attest an existing span.
            # They cannot add spans, votes to counts, or terminal weights.
            if source in synthetic:
                if key in spans and not (tagged & 1):
                    peak, tail, _, threshold = spans[key]
                    spans[key] = peak, tail, True, threshold
                continue
            peak, tail, multiple, threshold = spans.get(key, (0, 0, False, 16 if source.endswith("tatoeba") else 40))
            if tagged & 1:
                if count > peak:
                    raise ValueError("End count exceeds span count")
                spans[key] = peak, max(tail, count), multiple, threshold
            else:
                spans[key] = max(peak, count), tail, peak > 0, threshold

    records = []
    for key, (peak, tail, multiple, threshold) in spans.items():
        if not multiple and not tail and peak < threshold:
            continue
        support = min(255, round(12 * math.log2(peak)))
        terminal = min(15, int(math.log2(tail))) if tail else 0
        records.append((key << 13) | (multiple << 12) | (terminal << 8) | support)
    records.sort()
    if not 0 < len(records) <= 500_000:
        raise ValueError("Unexpected table size")
    magic = b"WCE1" if language == "en" else b"WCR1"
    header = struct.pack("<4sIII", magic, len(words), signature, len(records))
    return header + struct.pack(f"<{len(records)}Q", *records)


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("inputs", type=Path)
    parser.add_argument("resources", type=Path)
    parser.add_argument("--sets", type=Path, required=True)
    parser.add_argument("--output", type=Path)
    args = parser.parse_args()
    output = args.output or args.resources
    output.mkdir(parents=True, exist_ok=True)
    for lang in SOURCES:
        data = compile_context(args.inputs, args.sets, args.resources, lang)
        print(lang, (len(data) - 16) // 8, "records", len(data), "bytes", flush=True)
        (output / f"{lang}.context").write_bytes(data)
