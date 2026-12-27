"""Build Whytap's deterministic Russian word-form index from OpenCorpora.

uv run --no-project --with pymorphy3==2.0.6 --with pymorphy3-dicts-ru==2.4.417150.4580142 python tools/layout-switcher/build_forms.py Resources/Switch/ru.forms

The index is CC BY-SA 3.0. See THIRD_PARTY_LICENSES.md for attribution.
"""
import argparse
import functools
import struct
from pathlib import Path

# Names and abbreviations protect a user's spelling. The broad search cannot
# suggest them. The existing frequency model can still repair common names.
PROTECT_ONLY = frozenset("Name Surn Patr Geox Orgn Trad Abbr Init Erro Dist Arch Infr Slng".split())


def vocabulary():
    from pymorphy3 import MorphAnalyzer

    dictionary = MorphAnalyzer().dictionary
    if str(dictionary.meta["source_revision"]) != "417150":
        raise ValueError("expected OpenCorpora revision 417150")

    @functools.lru_cache(maxsize=None)
    def terminal(paradigm, index):
        tag = dictionary.build_tag_info(paradigm, index)
        return 2 if tag.grammemes.isdisjoint(PROTECT_ONLY) else 1

    forms = {}
    for word, analysis in dictionary.words.iteritems():
        if not 4 <= len(word) <= 17:
            continue
        word = word.replace("ё", "е")
        if not all("а" <= c <= "я" for c in word):
            continue
        forms[word] = max(forms.get(word, 0), terminal(*analysis))
    return forms


def encode(forms, *, latin=False):
    # Edges with the same remaining suffixes share their destination.
    # Sorted words let us finish a subtree as soon as its prefix changes.
    offsets = {(): 0}
    packed = bytearray((b"WEF1" if latin else b"WRF1") + bytes(8))
    first = ord("a" if latin else "а")
    previous = ""
    stack = [[]]

    def close():
        edges = tuple(stack.pop())
        if edges not in offsets:
            offsets[edges] = len(packed) // 4
            for index, edge in enumerate(edges):
                packed.extend(struct.pack("<I", edge | (0x80 if index == len(edges) - 1 else 0)))
        return offsets[edges]

    def finish(length):
        while len(stack) > length + 1:
            offset = close()
            stack[-1][-1] |= offset << 8

    for word in sorted(forms):
        shared = 0
        for left, right in zip(word, previous):
            if left != right:
                break
            shared += 1
        finish(shared)
        for char in word[shared:]:
            stack[-1].append(ord(char) - first)
            stack.append([])
        stack[-2][-1] |= forms[word] << 5
        previous = word
    finish(0)
    root = close()
    struct.pack_into("<II", packed, 4, root, len(forms))
    return packed


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("output", type=Path)
    args = parser.parse_args()
    words = vocabulary()
    print("forms", len(words), "eligible", sum(v == 2 for v in words.values()), flush=True)
    data = encode(words)
    args.output.write_bytes(data)
    print("bytes", len(data), flush=True)
