"""Build the optional RU and EN spelling resources. See README.md for inputs."""
import argparse
import bz2
from collections import Counter
import gzip
import hashlib
from itertools import islice
from pathlib import Path
import re
import zlib

from build_forms import encode


def dictionary(sources, language):
    """Keep names as protection only. Never merge the two Russian licenses."""
    paths = {
        "ru": [("ru_RU.txt.gz", "8ac7fbc26204d437d3e8be8609ba6a6e2a0afae17548cdfa0ff01c13de55e3fa")],
        "en": [("en_US-large.txt", "8bd2f5b9fdb7af57e9ede78c03591f5e8f4918ceac531564f41c950e2a5660b6"),
               ("en_GB-large.txt", "d669fe7da3703fcc434fdff05aac5dc614d4f086aabd5eb575178ffde71af83f")],
    }
    accept = re.compile("[а-я]{4,17}" if language == "ru" else "[a-z]{3,17}").fullmatch
    words = {}
    for name, checksum in paths[language]:
        path = sources / name
        if hashlib.sha256(path.read_bytes()).hexdigest() != checksum:
            raise ValueError(f"unexpected input {name}")
        reader = gzip.open if name.endswith(".gz") else open
        with reader(path, "rt", encoding="utf-8") as stream:
            for line in stream:
                original = line.strip()
                word = original.lower().replace("ё", "е")
                if accept(word):
                    words[word] = max(words.get(word, 0), 2 if original.islower() else 1)
    return words


def pairs(root, sources, language, model):
    """Only consecutive words, never across punctuation or sentence boundaries."""
    directory = root / language
    with (directory / ("held.txt" if language == "ru" else "held.all.txt")).open(encoding="utf-8") as stream:
        held = {line.strip() for line in stream}
    text = zlib.decompress(model.read_bytes(), -15).decode("utf-8")
    ids = {line.split("\t")[1]: i for i, line in enumerate(text.splitlines()) if line.startswith("W\t")}
    tokens = re.compile(r"[а-яё]+|\S" if language == "ru" else r"[a-z]+|\S").findall
    counts = Counter()

    def add(line, table):
        if line.strip() in held:
            return
        prev = None
        for token in tokens(line.lower()):
            current = ids.get(token)
            if prev is not None and current is not None:
                table[(prev << 32) | current] += 1
            prev = current

    # build_sets.py writes subtitles first, then Wikipedia. Use just Wikipedia.
    if language == "ru":
        with (directory / "train.txt").open(encoding="utf-8") as stream:
            for line in islice(stream, 1_500_000, None):
                add(line, counts)
    else:
        with (directory / "train.wikipedia.txt").open(encoding="utf-8") as stream:
            for line in stream:
                add(line, counts)
    examples = Counter()
    tag = "rus" if language == "ru" else "eng"
    with bz2.open(sources / f"{tag}_sentences_CC0.tsv.bz2", "rt", encoding="utf-8") as stream:
        for line in stream:
            _, code, sentence = line.split("\t", 2)
            if code != tag:
                raise ValueError(f"expected {tag} sentences")
            add(sentence, examples)

    words = {i: word for word, i in ids.items()}
    counts.update(examples)
    # Preserve dialogue from the smaller collection without inflating its counts.
    selected = sorted((k for k, n in counts.items() if n >= 4),
                      key=lambda k: (examples[k] >= 2, counts[k], k))[-80_000:]
    lines = sorted(f"{words[k >> 32]} {words[k & 0xffffffff]}\t{min(counts[k], 65535)}\n" for k in selected)
    data = (f"WP1\t{language}\t{len(lines)}\n" + "".join(lines)).encode("utf-8")
    return zlib.compress(data, level=9, wbits=-15)


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("sources", type=Path)
    parser.add_argument("output", type=Path)
    parser.add_argument("--sets", type=Path, help="also build pair counts using the original training split")
    args = parser.parse_args()
    for lang in ("en", "ru"):
        forms = dictionary(args.sources, lang)
        print(lang, "forms", len(forms), flush=True)
        (args.output / f"{lang}.modern").write_bytes(encode(forms, latin=lang == "en"))
        del forms
        if args.sets:
            data = pairs(args.sets, args.sources, lang, args.output / f"{lang}.tsv.deflate")
            print(lang, "pair table bytes", len(data), flush=True)
            (args.output / f"{lang}.pairs.deflate").write_bytes(data)
