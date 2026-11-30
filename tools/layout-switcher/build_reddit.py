#!/usr/bin/env python3
"""Reddit comments as an independent check: informal text the models never saw.

Run: uv run --no-project --with pyarrow python -I build_reddit.py [train]
Reads data/raw/reddit/ (Hieuman/ru_reddit_dump, HuggingFaceGECLM/REDDIT_comments,
one file each) and writes data/sets/ru/reddit.jsonl in the format of
build_sets.py. Lines are comment lines as people wrote them; only quotes and
dashes are normalised.
"""
import ast
import html
import json
import random
import re
import sys
from pathlib import Path

sys.path.insert(0, str(Path(__file__).resolve().parent))
import build_sets as b

REDDIT = b.RAW / "reddit"
LAYOUTS = b.LANG_LAYOUTS["ru"]
PER_KIND = 20_000


PLACEHOLDER = re.compile(r"<[A-Z_]+>|_URL_\d+_|https?://|www\.")


def comment_lines(path, field):
    """Comment lines without the dataset's own markup: anonymisation
    placeholders, links, HTML entities and the ">" of quoted replies."""
    for body in b.column(path, field):
        for line in html.unescape(body).split("\n"):
            line = b.clean_line(line.lstrip("> "))
            if b.usable(line) and line not in ("[deleted]", "[removed]") and not PLACEHOLDER.search(line):
                yield line


def main():
    rng = random.Random("layout-switcher-reddit")
    russian = b.shuffled(comment_lines(REDDIT / "ru_reddit_dump/data/ru-00000-of-00007.parquet", "fullText"), rng)
    english_path = next((REDDIT / "REDDIT_comments/data").glob("technology-00000-*.parquet"))
    english = []
    for line in comment_lines(english_path, "body"):
        if b.english_ok(line):
            english.append(line)
        if len(english) >= 400_000:
            break
    english = b.shuffled(english, rng)

    out = []

    def add(kind, origin, layout, segments, **how):
        made = b.make_case(kind, origin, layout, segments, **how)
        if made:
            out.append(made)

    plain = [t for t in russian if not b.LATIN_WORD.search(t) and b.has_native(t, "ru")]
    mixed = [t for t in russian if b.LATIN_WORD.search(t) and b.has_native(t, "ru")]
    for i, text in enumerate(plain[:PER_KIND]):
        layout = LAYOUTS[i % 2]
        add("clean", "reddit-ru", layout, [(text, layout)])
        add("wrong", "reddit-ru", layout, [(text, layout)], stuck=b.ENGLISH)
    for i, text in enumerate(english[:PER_KIND]):
        layout = LAYOUTS[i % 2]
        add("clean", "reddit-en", layout, [(text, b.ENGLISH)])
        add("wrong", "reddit-en", layout, [(text, b.ENGLISH)], stuck=layout)
    for i, text in enumerate(mixed[:PER_KIND]):
        layout = LAYOUTS[i % 2]
        segments = b.split_scripts(text, layout)
        add("clean", "reddit-mixed", layout, segments)
        add("mixed", "reddit", layout, segments, stuck=layout)
        add("mixed", "reddit", layout, segments, forgot_back=True)
    rng.shuffle(out)
    b.write_jsonl(b.SETS / "ru" / "reddit.jsonl", out)
    kinds = {}
    for row in out:
        key = f'{row["kind"]}/{row["origin"]}'
        kinds[key] = kinds.get(key, 0) + 1
    print(len(russian), "ru lines,", len(plain), "plain,", len(mixed), "mixed;", len(english), "en lines")
    print(dict(sorted(kinds.items())))


TAG = re.compile(r"<[^>]+>")


def training_sentences(path, field):
    """Sentences of any length: training text is not typed, so the length
    limit of the cases does not apply."""
    for body in b.column(path, field):
        text = html.unescape(TAG.sub("\n", html.unescape(body)))
        for line in text.split("\n"):
            for sentence in b.SENTENCE_END.split(line.lstrip("> ")):
                sentence = b.clean_line(sentence)
                if len(sentence) >= 2 and not PLACEHOLDER.search(sentence):
                    yield sentence


def train():
    """Training text from other files of the same dumps. The lines of the
    check set are written to held files so the model builder skips them."""
    cases = [json.loads(line) for line in (b.SETS / "ru" / "reddit.jsonl").open()]
    held = sorted({case["expected"] for case in cases})
    (b.SETS / "ru" / "held.reddit.txt").write_text("\n".join(held) + "\n")
    (b.SETS / "en" / "held-reddit.txt").write_text("\n".join(held) + "\n")
    counts = {}
    sources = (
        ("ru", "reddit", REDDIT / "ru_reddit_dump/data/ru-00002-of-00007.parquet", "fullText"),
        ("en", "reddit", next((REDDIT / "REDDIT_comments/data").glob("technology-00010-*.parquet")), "body"),
        # Hacker News comments of 2024: current technical vocabulary ("llm").
        ("en", "hackernews", b.RAW / "hackernews/data/train-00038-of-00039.parquet", "text"),
    )
    for name, source, path, field in sources:
        seen = set()
        with (b.SETS / name / f"train.{source}.txt").open("w") as out:
            for sentence in training_sentences(path, field):
                if sentence not in seen and len(seen) < b.TRAIN_CAP:
                    seen.add(sentence)
                    out.write(sentence + "\n")
        counts[f"{name}/{source}"] = len(seen)
    # Pikabu posts (teamsleeping/Pikabu): everyday Russian with abbreviations.
    seen = set()
    with (b.RAW / "pikabu" / "community_posts.jsonl").open() as posts, \
            (b.SETS / "ru" / "train.pikabu.txt").open("w") as out:
        for row in posts:
            post = json.loads(row)
            try:
                blocks = ast.literal_eval(post.get("text_preview") or "[]")
            except (ValueError, SyntaxError):
                blocks = []
            for block in [post.get("title") or "", *[x for x in blocks if isinstance(x, str)]]:
                for line in block.split("\n"):
                    for sentence in b.SENTENCE_END.split(line):
                        sentence = b.clean_line(sentence)
                        if len(sentence) >= 2 and sentence not in seen and not PLACEHOLDER.search(sentence):
                            seen.add(sentence)
                            out.write(sentence + "\n")
    counts["ru/pikabu"] = len(seen)
    print(counts)


if __name__ == "__main__":
    train() if sys.argv[1:] == ["train"] else main()
