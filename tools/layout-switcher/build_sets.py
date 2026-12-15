#!/usr/bin/env python3
"""Phase 1: turn the raw corpora into training text and evaluation cases.

Run: uv run --no-project --with pyarrow python -I build_sets.py [lang ...]

Output, per language, in data/sets/<lang>/:
  train.txt        one sentence per line, for the language model
  held.txt         every native line used in dev or test; the model builder
                   skips these so the cases never leak into the model
  dev.jsonl        cases for tuning (subtitles + Wikipedia bucket 1)
  test.jsonl       cases never tuned on (Tatoeba + Wikipedia bucket 0)
and in data/sets/en/: train.*.txt and held-<lang>.txt for the English model.

A case simulates typing, key by key:
  pair      [English layout, native layout] the person has installed
  typing    runs of key presses: {"layout": active layout, "keys": [[keycode,
            shift], ...]}. Several runs mean the person switched by hand.
  observed  what appears on screen with no switcher
  expected  what a perfect switcher leaves behind
  kind      clean  right layout all along: nothing may change
            wrong  whole line in the other layout: all of it must be converted
            mixed  a two-script line typed without switching: only the foreign
                   words must be converted (the "туче пут" -> "next gen" case)
  origin    where the line comes from: subtitles, tatoeba, wikipedia, or
            synthetic (a lowercase English fragment put into a native line)
"""
import hashlib
import json
import random
import re
import sys
import unicodedata
from pathlib import Path

import pyarrow.parquet as pq

HERE = Path(__file__).resolve().parent
RAW = HERE / "data" / "raw"
SETS = HERE / "data" / "sets"
LAYOUTS = json.loads((HERE / "data" / "layouts.json").read_text())

ENGLISH = "en-US"
# Layouts evaluated for each language.
LANG_LAYOUTS = {
    "ru": ["ru-Apple", "ru-PC"],
    "uk": ["uk-PC", "uk-Legacy"],
    "bg": ["bg-Standard", "bg-Phonetic"],
    "el": ["el"],
    "he": ["he"],
    "ar": ["ar", "ar-PC"],
    "be": ["be"],
    "kk": ["kk"],
    "sr": ["sr"],
    "mk": ["mk"],
    "ka": ["ka-QWERTY"],
    "hy": ["hy-HMQWERTY", "hy-Western"],
    "fa": ["fa", "fa-ISIRI"],
    "th": ["th"],
    "hi": ["hi", "hi-QWERTY"],
    "es": ["es-ISO"],  # control: Latin script, a switcher must not touch it
}
TRAIN_CAP = 1_500_000  # sentences per source
CASES_PER_KIND = 5_000
MIN_LEN, MAX_LEN = 2, 160
LATIN_WORD = re.compile(r"[A-Za-z]{2,}(?:[ '-][A-Za-z]{2,})*")
ENGLISH_WORD = re.compile(r"[a-z]+(?:'[a-z]+)?")
SENTENCE_END = re.compile(r"(?<=[.!?…])\s+")
STATES = ("plain", "shift")
# Letters that mark a Russian line inside the Ukrainian corpora.
NOT_UKRAINIAN = re.compile(r"[ыэъёЫЭЪЁ]")
ISO_KEY = "10"  # the extra key of ISO keyboards; absent on ANSI ones


class Layout:
    """Key presses <-> characters for one layout, dead keys included."""

    def __init__(self, name):
        self.name = name
        self.keys = LAYOUTS[name]["keys"]
        self.compose = {}  # (dead key, dead state, key, state) -> character
        self.dead = set()
        self.presses = {}  # character -> key presses that type it
        order = sorted(self.keys, key=lambda k: (k == ISO_KEY, int(k)))
        for char, presses in LAYOUTS[name].get("dead", {}).items():
            (dk, ds), (k, s) = presses
            self.compose[(dk, ds, k, s)] = char
            self.dead.add((dk, ds))
        for key in order:
            for state in STATES:
                char = self.keys[key][state]
                if len(char) == 1 and (key, state) not in self.dead:
                    self.presses.setdefault(char, [(key, state)])
        for char, presses in LAYOUTS[name].get("dead", {}).items():
            self.presses.setdefault(char, [tuple(p) for p in presses])

    def to_keys(self, text):
        """Key presses that type `text`, or None if a character is missing."""
        out = []
        for char in text:
            presses = self.presses.get(char)
            if presses is None:
                return None
            out.extend(presses)
        return out

    def render(self, presses):
        """What the presses put on screen, as macOS composes dead keys."""
        out, pending = [], None
        for press in presses:
            key, state = press
            if pending is not None:
                composed = self.compose.get((*pending, key, state))
                if composed is not None:
                    out.append(composed)
                    pending = None
                    continue
                out.append(self.keys[pending[0]][pending[1]])
                pending = None
            if press in self.dead:
                pending = press
            else:
                out.append(self.keys[key][state])
        if pending is not None:
            out.append(self.keys[pending[0]][pending[1]])
        return "".join(out)


LAYOUT = {name: Layout(name) for name in LAYOUTS}


def clean_line(text):
    text = unicodedata.normalize("NFC", text).strip()
    text = re.sub(r"^[-–—]\s*", "", text)
    text = re.sub(r"\s+", " ", text)
    for a, b in (("«", '"'), ("»", '"'), ("“", '"'), ("”", '"'), ("„", '"'),
                 ("’", "'"), ("‘", "'"), ("ʼ", "'"), ("–", "-"), ("—", "-"), ("…", "...")):
        text = text.replace(a, b)
    return text


def usable(text):
    return MIN_LEN <= len(text) <= MAX_LEN and "\n" not in text


def right_language(text, lang):
    return not (lang == "uk" and NOT_UKRAINIAN.search(text))


def column(path, name):
    for batch in pq.ParquetFile(path).iter_batches(batch_size=20_000, columns=[name]):
        for value in batch.column(0).to_pylist():
            if value:
                yield value


def bucket(text, buckets=50):
    return int(hashlib.sha1(text.encode()).hexdigest()[:8], 16) % buckets


def parallel_lines(repo, lang):
    for path in sorted((RAW / repo / f"en-{lang}").glob("*.parquet")):
        for english, native in zip(column(path, "english"), column(path, "non_english")):
            yield clean_line(english), clean_line(native)


def subtitle_lines(lang):
    return parallel_lines("parallel-sentences-opensubtitles", lang)


def tatoeba_lines(lang):
    return parallel_lines("parallel-sentences-tatoeba", lang)


def wiki_sentences(lang):
    """(bucket, sentence): the bucket is per article so an article never
    straddles train, dev and test."""
    for path in sorted((RAW / "wikipedia" / f"20231101.{lang}").glob("*.parquet")):
        for article in column(path, "text"):
            which = bucket(article[:200])
            for paragraph in article.split("\n"):
                for sentence in SENTENCE_END.split(paragraph):
                    sentence = clean_line(sentence)
                    if usable(sentence):
                        yield which, sentence


def has_native(text, lang):
    if lang == "es":
        return True
    table = LAYOUT[LANG_LAYOUTS[lang][0]].presses
    need = 4 if len(text) >= 12 else 2
    return sum(1 for c in text if c.isalpha() and not c.isascii() and c in table) >= need


def make_case(kind, origin, native_layout, segments, stuck=None, forgot_back=False):
    """segments: (text, layout it belongs to). stuck: the one layout that stayed
    active for the whole line. forgot_back: the person switched to English for
    the first English part and never switched back. Neither: switched correctly."""
    typing, observed = [], []
    in_english = False
    for text, layout in segments:
        presses = LAYOUT[layout].to_keys(text)
        if presses is None:
            return None
        in_english = in_english or layout == ENGLISH
        active = stuck or (ENGLISH if forgot_back and in_english else layout)
        observed.append(LAYOUT[active].render(presses))
        keys = [[int(k), int(s == "shift")] for k, s in presses]
        if typing and typing[-1]["layout"] == active:
            typing[-1]["keys"].extend(keys)
        else:
            typing.append({"layout": active, "keys": keys})
    observed, expected = "".join(observed), "".join(t for t, _ in segments)
    if (kind == "clean") != (observed == expected):
        return None
    return {"kind": kind, "origin": origin, "pair": [ENGLISH, native_layout],
            "typing": typing, "observed": observed, "expected": expected}


def split_scripts(sentence, native):
    """Segments of a line that mixes the native script with Latin words."""
    segments, pos = [], 0
    for match in LATIN_WORD.finditer(sentence):
        if match.start() > pos:
            segments.append((sentence[pos:match.start()], native))
        segments.append((match.group(), ENGLISH))
        pos = match.end()
    if pos < len(sentence):
        segments.append((sentence[pos:], native))
    return segments


def insert_english(native_line, english_line, layout, rng):
    """A native line with one to three lowercase English words put inside."""
    words = ENGLISH_WORD.findall(english_line.lower())
    if not words:
        return None
    size = min(len(words), rng.choice((1, 1, 2, 2, 3)))
    start = rng.randrange(len(words) - size + 1)
    fragment = " ".join(words[start:start + size])
    parts = native_line.split(" ")
    at = rng.randrange(len(parts) + 1)
    segments = []
    if at:
        segments.append((" ".join(parts[:at]) + " ", layout))
    segments.append((fragment, ENGLISH))
    if at < len(parts):
        segments.append((" " + " ".join(parts[at:]), layout))
    return segments


def make_cases(lang, native_lines, english_lines, wiki_mixed, rng):
    layouts = LANG_LAYOUTS[lang]
    out = []

    def add(kind, origin, layout, segments, stuck=None, forgot_back=False):
        made = make_case(kind, origin, layout, segments, stuck, forgot_back)
        if made:
            out.append(made)

    for i, (origin, text) in enumerate(native_lines[:CASES_PER_KIND]):
        layout = layouts[i % len(layouts)]
        add("clean", origin, layout, [(text, layout)])
        if lang != "es":
            add("wrong", origin, layout, [(text, layout)], stuck=ENGLISH)
    if lang == "es":
        return out
    for i, (origin, text) in enumerate(english_lines[:CASES_PER_KIND]):
        layout = layouts[i % len(layouts)]
        add("clean", origin, layout, [(text, ENGLISH)])
        add("wrong", origin, layout, [(text, ENGLISH)], stuck=layout)

    def add_mixed(origin, layout, segments):
        add("clean", origin, layout, segments)                 # switched correctly
        add("mixed", origin, layout, segments, stuck=layout)   # forgot to switch to English
        add("mixed", origin, layout, segments, forgot_back=True)  # forgot to switch back

    for i, text in enumerate(wiki_mixed[:CASES_PER_KIND]):
        layout = layouts[i % len(layouts)]
        add_mixed("wikipedia", layout, split_scripts(text, layout))
    conversational = [t for o, t in native_lines if o != "wikipedia"] or [t for _, t in native_lines]
    english_pool = [t for _, t in english_lines]
    for i in range(min(CASES_PER_KIND, len(conversational)) if english_pool else 0):
        layout = layouts[i % len(layouts)]
        segments = insert_english(conversational[i], rng.choice(english_pool), layout, rng)
        if segments:
            add_mixed("synthetic", layout, segments)
    rng.shuffle(out)
    return out


def write_jsonl(path, rows):
    with path.open("w") as handle:
        for row in rows:
            handle.write(json.dumps(row, ensure_ascii=False) + "\n")


def shuffled(lines, rng):
    lines = sorted(set(lines))
    rng.shuffle(lines)
    return lines


def english_ok(text):
    return usable(text) and text.isascii() and any(c.isalpha() for c in text)


def build(lang):
    rng = random.Random(f"layout-switcher-{lang}")
    target = SETS / lang
    target.mkdir(parents=True, exist_ok=True)
    stats = {"lang": lang}
    dev = {"native": [], "english": [], "mixed": []}
    test = {"native": [], "english": [], "mixed": []}

    train_count = 0
    seen = set()
    with (target / "train.txt").open("w") as train, \
            (SETS / "en" / f"train.subtitles-{lang}.txt").open("w") as train_en:
        for i, (english, native) in enumerate(subtitle_lines(lang)):
            if not right_language(native, lang):
                continue
            if i % 200 == 0:
                if usable(native) and has_native(native, lang):
                    dev["native"].append(("subtitles", native))
                if english_ok(english):
                    dev["english"].append(("subtitles", english))
                continue
            if train_count < TRAIN_CAP and usable(native) and native not in seen:
                seen.add(native)
                train.write(native + "\n")
                train_en.write(english + "\n")
                train_count += 1
        stats["train_subtitles"] = train_count
        seen.clear()
        wiki_count = 0
        dev_wiki_native = []
        for which, sentence in wiki_sentences(lang):
            if not right_language(sentence, lang):
                continue
            latin = LATIN_WORD.search(sentence)
            if which in (0, 1):
                bag = test if which == 0 else dev
                if latin and has_native(sentence, lang) and lang != "es":
                    bag["mixed"].append(sentence)
                elif not latin and has_native(sentence, lang) and len(sentence) >= 12:
                    (bag["native"] if which == 0 else dev_wiki_native).append(("wikipedia", sentence))
                continue
            if wiki_count < TRAIN_CAP:
                train.write(sentence + "\n")
                wiki_count += 1
        stats["train_wikipedia"] = wiki_count

    # Languages with few or no subtitles or Tatoeba: native dev lines are topped
    # up from Wikipedia, English lines are borrowed from the Russian pair.
    if len(dev["native"]) < CASES_PER_KIND:
        dev["native"] += dev_wiki_native
    if len(dev["english"]) < CASES_PER_KIND:
        dev["english"] += [("subtitles", e) for i, (e, _) in enumerate(subtitle_lines("ru"))
                           if i % 200 == 0 and english_ok(e)]
    borrow = not any(True for _ in tatoeba_lines(lang))
    for english, native in tatoeba_lines("ru" if borrow else lang):
        if not borrow and usable(native) and has_native(native, lang) and right_language(native, lang):
            test["native"].append(("tatoeba", native))
        if english_ok(english):
            test["english"].append(("tatoeba", english))

    held_native, held_english = set(), set()
    for name, bag in (("dev", dev), ("test", test)):
        native = shuffled(bag["native"], rng)
        english = shuffled(bag["english"], rng)
        mixed = shuffled(bag["mixed"], rng)
        cases = make_cases(lang, native, english, mixed, rng)
        write_jsonl(target / f"{name}.jsonl", cases)
        held_native.update(t for _, t in native)
        held_native.update(mixed)
        held_english.update(t for _, t in english)
        kinds = {}
        for row in cases:
            label = row["kind"] + ("/" + row["origin"] if row["kind"] == "mixed" else "")
            kinds[label] = kinds.get(label, 0) + 1
        stats[name] = dict(sorted(kinds.items()))
    (target / "held.txt").write_text("\n".join(sorted(held_native)) + "\n")
    (SETS / "en" / f"held-{lang}.txt").write_text("\n".join(sorted(held_english)) + "\n")
    print(json.dumps(stats, ensure_ascii=False), flush=True)


def build_english():
    """English Wikipedia as extra training text for the English model."""
    count = 0
    with (SETS / "en" / "train.wikipedia.txt").open("w") as out:
        for which, sentence in wiki_sentences("en"):
            if which > 1 and sentence.isascii():
                out.write(sentence + "\n")
                count += 1
                if count >= TRAIN_CAP:
                    break
    print(json.dumps({"lang": "en", "train_wikipedia": count}), flush=True)


def main():
    (SETS / "en").mkdir(parents=True, exist_ok=True)
    langs = sys.argv[1:] or [*LANG_LAYOUTS, "en"]
    for lang in langs:
        if lang == "en":
            build_english()
        else:
            build(lang)


if __name__ == "__main__":
    main()
