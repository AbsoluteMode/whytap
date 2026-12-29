"""Generate local RU/EN typo examples from the pinned Type Helper inputs."""
import argparse
import random
import re
from pathlib import Path

from build_context import (FILES, FREQ, HELD, REJECT, SOURCES, checked, line_id, lines,
                           normalize, vocabulary)

KEYS = {"en": ["qwertyuiop", "asdfghjkl", "zxcvbnm"], "ru": ["йцукенгшщзхъ", "фывапролджэ", "ячсмитьбю"]}
LETTERS = {"en": "[a-z]+", "ru": "[а-яё]+"}
SLIPS = {
    "en": "ie/ei ei/ie a/e e/a i/e e/i a/i o/u ence/ance ance/ence ible/able able/ible tion/sion "
          "s/c c/s y/i i/y ph/f gh/ e/ u/ ea/e ou/u ll/l l/ll ss/s s/ss cc/c mm/m tt/t t/tt rr/r r/rr pp/p ff/f ck/k wh/w kn/n",
    "ru": "о/а а/о и/е е/и ться/тся тся/ться стн/сн здн/зн ь/ сч/щ щ/ш ё/о э/е ы/и д/т т/д з/с с/з б/п в/ф г/в "
          "нн/н н/нн сс/с лл/л пре/при при/пре чт/шт жи/жы ч/чь",
}


def corruptor(language, rng):
    rows = KEYS[language]
    near = {
        c: [k for yy, keys in enumerate(rows) for xx, k in enumerate(keys)
            if abs(yy - y) <= 1 and abs(xx - x) <= 1 and c != k]
        for y, row in enumerate(rows) for x, c in enumerate(row)
    }
    patterns = [s.split("/") for s in SLIPS[language].split()]

    def slip(word):
        if rng.random() < 0.18:
            matches = [(a, b) for a, b in patterns if a in word]
            if matches:
                a, b = rng.choice(matches)
                i = rng.choice([j for j in range(len(word)) if word.startswith(a, j)])
                return word[:i] + b + word[i + len(a):]
        i = int(rng.random() ** 0.8 * len(word))
        if i == 0 and len(word) > 3 and rng.random() < 0.7:
            i = rng.randrange(1, len(word))
        k = rng.randrange(100)
        if k < 20 and len(word) > 1:
            i = rng.randrange(len(word) - 1)
            return word[:i] + word[i + 1] + word[i] + word[i + 2:]
        if k < 42:
            return word[:i] + word[i + 1:]
        if k < 52:
            return word[:i] + word[i] + word[i:]
        if word[i] not in near:
            return word
        if k < 65:
            i2 = i + rng.randrange(2)
            return word[:i2] + rng.choice(near[word[i]]) + word[i2:]
        return word[:i] + rng.choice(near[word[i]]) + word[i + 1:]

    return slip


def sentences(language, inputs, sets):
    """Reject held-out lines and duplicates before sampling or counting."""
    seen = set()
    for name, sha in HELD[language].items():
        with checked(sets / language / name, sha).open(encoding="utf-8") as stream:
            seen.update(line_id(normalize(line)) for line in stream if line.strip())
    tokenize = re.compile(LETTERS[language] + r"|[.!?]+|[^\s,«»\"()]+").findall
    for source in SOURCES[language]:
        name, sha = FILES[source]
        path = checked((sets if source == "pikabu" else inputs) / name, sha)
        for raw in lines(path, source, language):
            if len(raw) > 700:
                continue
            text = normalize(raw)
            if len(text) < 3 or text.startswith(">") or REJECT.search(text):
                continue
            digest = line_id(text)
            if digest in seen:
                continue
            seen.add(digest)
            yield tokenize(text), digest


def sample(language, inputs, sets, resources, output, limit):
    rng = random.Random(11)
    slip = corruptor(language, rng)
    words, _ = vocabulary(checked(resources / f"{language}.tsv.deflate", FREQ[language]))
    valid = re.compile(LETTERS[language]).fullmatch
    examples = []
    total = 0
    for tokens, digest in sentences(language, inputs, sets):
        if digest[0] >= 64:
            continue
        eligible = [i for i, w in enumerate(tokens) if 3 <= len(w) <= 16 and valid(w)]
        if not eligible:
            continue
        i = rng.choice(eligible)
        intended = tokens[i]
        typed = intended
        if intended in words and rng.random() < 0.62:
            typed = slip(typed)
            if rng.random() < 0.08:
                typed = slip(typed)
        if not 3 <= len(typed) <= 16:
            continue
        def neighbor(j):
            return tokens[j] if 0 <= j < len(tokens) and tokens[j] in words else "."
        right = neighbor(i + 1) if rng.random() < 0.45 else "-"
        row = (neighbor(i - 2), neighbor(i - 1), typed, right, intended)
        total += 1
        slot = len(examples) if len(examples) < limit else rng.randrange(total)
        if slot == len(examples) and slot < limit:
            examples.append(row)
        elif slot < limit:
            examples[slot] = row
    rng.shuffle(examples)
    with (output / f"{language}.examples").open("w", encoding="utf-8") as stream:
        for row in examples:
            print(*row, sep="\t", file=stream)
    print(language, len(examples), "examples", flush=True)


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("inputs", type=Path)
    parser.add_argument("sets", type=Path)
    parser.add_argument("resources", type=Path)
    parser.add_argument("output", type=Path)
    parser.add_argument("--limit", type=int, default=200_000)
    args = parser.parse_args()
    args.output.mkdir(parents=True, exist_ok=True)
    for lang in ("ru", "en"):
        sample(lang, args.inputs, args.sets, args.resources, args.output, args.limit)
