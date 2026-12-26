# Layout switcher research

Standalone research for a smart keyboard-layout switcher (pairs "language ↔
English"). Nothing here is part of the Whytap app yet. `data/` is not in Git:
rebuild it with the three commands below (about 10 GB in total).

```bash
python3 -I fetch_data.py                                             # corpora from Hugging Face
swift dump_layouts.swift > data/layouts.json                         # layout tables from macOS
uv run --no-project --with pyarrow python -I build_sets.py           # training text and cases
```

## Data

| Source (Hugging Face) | Used for | Licence |
|---|---|---|
| `sentence-transformers/parallel-sentences-opensubtitles` | conversational training text, dev cases | not stated by the repository |
| `wikimedia/wikipedia` (20231101) | formal training text, two-script cases | CC BY-SA |
| `sentence-transformers/parallel-sentences-tatoeba` | test cases only | not stated (Tatoeba itself: CC BY 2.0 FR) |

Languages: ru, uk, bg, el, he, ar, be, kk, sr, mk, ka, hy, fa, th, hi; es is a
control (a Latin layout the switcher must leave alone). One shard per language
and source. be and kk have no subtitles or Tatoeba, and sr, hy, fa, hi, ka have
few subtitles: their text is mostly Wikipedia and their English cases are
borrowed from the Russian pair.

The subtitles licence is unclear: fine for experiments, but a model shipped
inside Whytap must be trained on sources whose licence allows it.

## Sets

`data/sets/<lang>/train.txt` is text for the language model. `dev.jsonl` is
for tuning, `test.jsonl` is never tuned on (another source and other Wikipedia
articles). Each case has `observed` (what appeared on screen) and `expected`
(what a perfect switcher leaves): `clean` must stay as is, `wrong` is a whole
line in the other layout, `mixed` is a two-script line typed without
switching. Field details are in the header of `build_sets.py`.

## Core (Swift)

`Sources/LayoutSwitcherCore` is the decision core, Foundation only: key presses
in, "replace the last N characters with this text and switch layout" out. No
neural network: word frequencies plus a character 4-gram model per language.
`Sources/lsw` builds models and replays the cases key by key.

The app also uses a local Russian spelling index. The checked-in
`Resources/Switch/ru.forms` is a packed word graph with shared suffixes.
It stores which forms are eligible for broader spelling suggestions.
The frequency table still supplies layout probabilities. See
[the dictionary attribution](../../THIRD_PARTY_LICENSES.md#russian-spelling-dictionary).
To regenerate it from the repository root, run

```bash
uv run --no-project --with pymorphy3==2.0.6 --with pymorphy3-dicts-ru==2.4.417150.4580142 \
  python tools/layout-switcher/build_forms.py Resources/Switch/ru.forms
```

The app needs neither Python nor a dictionary download. From
`tools/layout-switcher`, add `--russian-forms ../../Resources/Switch/ru.forms`
and `--writing typos` to the Russian eval command to exercise the index.
Use `--writing punctuation` or `--writing all` to check punctuation alone or
both writing options. The default `--writing no` evaluates layout changes
alone. Score spelling on cases whose expected text includes the intended
correction. A layout-only corpus may expect the original typos verbatim.

From this directory, run

```bash
swift build -c release && swift test
L=.build/release/lsw
$L build-model --script native --out data/models/ru.tsv --held data/sets/ru/held.txt data/sets/ru/train.txt
$L build-model --script latin --out data/models/en.tsv --held data/sets/en/held-ru.txt \
  data/sets/en/train.wikipedia.txt data/sets/en/train.subtitles-ru.txt
$L eval --layouts data/layouts.json --english data/models/en.tsv --native data/models/ru.tsv \
  --cases data/sets/ru/dev.jsonl --show 10 --show-kind mixed/synthetic
```

`eval` columns: `exact` lines that end up exactly as wanted; `broken/10k`
words that were right as typed and are wrong after the switcher, per 10,000;
`fixed` share of wrongly typed words that were repaired.

Russian, 2026-11-29, default thresholds (the test set has not been run).
Models: subtitles + Wikipedia + Reddit + Pikabu (ru), + Hacker News 2024 (en).

| set | lines | exact | broken/10k | fixed |
|---|---|---|---|---|
| dev clean | 18902 | 100.0% | 0.5 | - |
| dev wrong | 9829 | 98.8% | 0.0 | 99.7% |
| dev mixed/synthetic | 8639 | 95.8% | 20.9 | 98.6% |
| dev mixed/wikipedia | 8121 | 51.5% | 82.0 | 84.1% |
| Reddit clean, Russian | 7351 | 99.8% | 1.7 | - |
| Reddit clean, English | 20000 | 100.0% | 0.3 | - |
| Reddit wrong, Russian | 7351 | 97.2% | 0.0 | 99.7% |
| Reddit wrong, English | 20000 | 97.3% | 0.0 | 99.8% |
| Reddit mixed | 533 | 47.3% | 46.8 | 88.7% |

The Reddit check (`build_reddit.py`, `data/sets/ru/reddit.jsonl`) is comment
lines from files the models were not built from. `build_reddit.py train`
writes the extra training text (other Reddit files, Hacker News, Pikabu).
`data/owner.jsonl` holds the owner's own examples ("туче пут" -> "next gen",
"ддь" -> "llm"); all pass.

Thresholds barely move these numbers (each was swept alone); the gains came
from rules found by reading mistakes and from informal training text.

Known gaps: capitals that are a word in both layouts (ТПС / NGC), rare proper
names, initials ("М.С."), and punctuation typed in the wrong layout right
after a correctly typed word ("II?" for "II,").

## Other languages

`./eval_all.sh` builds a model per language and replays its dev cases; the
last output is `data/eval_all.log`. 2026-11-29, default thresholds, clean text
(broken words per 10,000) and whole lines in the wrong layout (words fixed):

| lang | broken/10k | fixed | | lang | broken/10k | fixed |
|---|---|---|---|---|---|---|
| ru | 0.5 | 99.7% | | he | 5.0 | 99.1% |
| kk | 1.2 | 99.7% | | ar | 5.2 | 99.1% |
| uk | 1.5 | 99.8% | | fa | 5.8 | 96.5% |
| be | 1.8 | 99.8% | | mk | 8.7 | 98.1% |
| th | 2.0 | 99.5% | | sr | 13.0 | 97.8% |
| el | 2.6 | 99.0% | | ka | 13.6 | 98.4% |
| hy | 3.0 | 99.0% | | hi | 13.9 | 98.7% |
| | | | | bg | 15.9 | 98.0% |

The weak ones share a cause: phonetic layouts (Bulgarian Phonetic, Serbian,
Macedonian, Georgian QWERTY, Devanagari QWERTY) put each letter on the Latin
key that sounds like it, so a name typed correctly also reads as plausible
Latin text ("Портофино" / "Portofino"). The Spanish control pair breaks 15.4
words per 10,000 ("último" -> "'ultimo"): two Latin layouts must not be
offered as a pair at all.
