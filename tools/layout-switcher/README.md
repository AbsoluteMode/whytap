# Layout switcher research

Standalone tools for Whytap's layout switcher and spelling models. The
Swift package shares the app's correction engine. The local `data/` folder
is excluded from Git. The initial corpus takes about 10 GB to rebuild.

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

`Sources/LayoutSwitcherCore` uses Foundation to turn key presses into
edits and layout changes. The layout scores use word frequencies and a
character 4-gram model per language. The optional [spelling ranker](#spelling-ranker)
uses a small neural network for English and Russian typos. `Sources/lsw`
builds models and replays the cases key by key.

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

### Additional spelling dictionaries and word pairs

The English and Russian spelling passes use `en.modern`, `ru.modern` and
two compressed word-pair tables. Add `--spelling-dir ../../Resources/Switch`
to `lsw eval` to load these as well. Pass `--russian-forms` for a Russian
pair. The optional spelling resources do not alter the layout probabilities.

To regenerate from the repository root with Python 3.11 or newer, put
these files in a local input folder outside Git.

- [RusSpell 1.0.9](https://github.com/Goudron/ru-spelling-dictionary/releases/tag/v1.0.9)
  supplies `ru_RU.txt.gz`.
- [English Speller Database](https://github.com/en-wl/wordlist-diff/tree/fb126c0b3666c73ee6e2e76a0302c3725cca0ac7)
  supplies `en_US-large.txt` and `en_GB-large.txt`.
- For the optional pair counts use the CC0 exports
  [rus_sentences_CC0.tsv.bz2](https://downloads.tatoeba.org/exports/per_language/rus/rus_sentences_CC0.tsv.bz2)
  and [eng_sentences_CC0.tsv.bz2](https://downloads.tatoeba.org/exports/per_language/eng/eng_sentences_CC0.tsv.bz2).
  The checked-in tables used the 2026-12-26 exports. The live links change over time.

```bash
python3 tools/layout-switcher/build_spelling.py "$INPUTS" Resources/Switch --sets tools/layout-switcher/data/sets
```

Omitting `--sets` rebuilds just the dictionaries. For pairs, the script
uses the Wikipedia part of the original English and Russian training
splits and the two CC0 files. It excludes held-out lines and keeps up to
80,000 pairs per language with at least four observations. Pairs with at
least two CC0 observations are retained first. Counts stay unweighted.
See the [resource licenses](../../THIRD_PARTY_LICENSES.md#type-helper-spelling-resources).

### Phrase context

`--spelling-dir` also reads optional `ru.context` and `en.context` beside
the spelling dictionaries. They contain 50,376 Russian and 251,318
English records. Each 64-bit record holds two or three 17-bit word IDs
and 13 bits for peak frequency, terminal frequency and corroboration.
A leading zero marks an adjacent pair and all ones mark a comma pair.
The header binds the file to its language and the ordered vocabulary
in `*.tsv.deflate`.

Use the original Switcher splits under `data/sets` from `build_sets.py`
and `build_reddit.py`. The compiler needs the held-out files for both
languages and the Russian `train.pikabu.txt` split. The latter comes
from [Pikabu](https://huggingface.co/datasets/teamsleeping/Pikabu/tree/065f8567cbd4f992457c54849dbe93873ac4f952).
Put these additional files in a local input folder outside Git.

| Local file | Source |
| --- | --- |
| `eng_sentences.tsv.bz2`, `rus_sentences.tsv.bz2` | Full Tatoeba [English](https://downloads.tatoeba.org/exports/per_language/eng/eng_sentences.tsv.bz2) and [Russian](https://downloads.tatoeba.org/exports/per_language/rus/rus_sentences.tsv.bz2) exports used on 2026-12-27 UTC. The live links change. |
| `oasst2.parquet` | [OpenAssistant train](https://huggingface.co/datasets/OpenAssistant/oasst2/resolve/179dd21fc55192153d94adb0e0ce8f69e222bf75/data/train-00000-of-00001-88ba0162028a73fc.parquet) |
| `civil_comments.parquet` | [First Civil Comments train shard](https://huggingface.co/datasets/google/civil_comments/resolve/f2970eb3a55777454c94069077cc8d9b5866312d/data/train-00000-of-00002.parquet) |
| `Tiny-Russian-Dialogs.csv` | [GlayAI dialogues](https://huggingface.co/datasets/GlayAI/Tiny-Russian-Dialogs/resolve/8ceef3fe594c112d5518c06709d2ce4fe9e5f441/Tiny-Russian-Dialogs.csv) |
| `tabis-train.jsonl` | [TABIS train](https://huggingface.co/datasets/tabisai/tabis-sakha-dialogues-7500/resolve/7bf4b2b684ddd57266ebfb25029c0b5abdfb55af/train.jsonl), Russian source messages |

Run from the repository root. Use `--output` to compare the results
before replacing bundled files.

```bash
uv run --no-project --python 3.13 --with numpy==2.5.5 --with pyarrow==26.0.1 \
  python -B tools/layout-switcher/build_context.py "$INPUTS" Resources/Switch \
  --sets tools/layout-switcher/data/sets --output "$OUT"
cmp "$OUT/en.context" Resources/Switch/en.context
cmp "$OUT/ru.context" Resources/Switch/ru.context
```

The compiler checks the SHA-256 of each input, removes duplicate and
held-out lines, and counts each span once per line per source. It keeps
counts of at least six. A single source needs at least 40 lines (16 for
Tatoeba) or a repeated line ending. Synthetic dialogues only corroborate
phrases already found in the other sources. They never raise counts.
These tables are independent of character frequencies and layout scoring.

### Spelling ranker

Whytap runs one small network per language under **Fix typos**. The
[decision](../../docs/decisions/2026-12-27-type-helper-measured-rules.md)
describes which candidates may replace a word. The two files contain
18,604 bytes each. A language and version tag (`WRR1` or `WRE1`) and a
little-endian FNV-1a checksum precede 32-bit floats. The payload stores
44 means, 44 scales, then output-major weights and biases for layers of
48, 48 and 1 units. The hidden units use tanh.

Use the [phrase context](#phrase-context) inputs and existing bundled
dictionaries. The ranker needs the two Tatoeba exports, OASST2, Civil
Comments and the original splits, including Pikabu. The generator checks
the pinned files, removes duplicates and held-out lines, samples both
unmodified and artificially mistyped words, and sometimes supplies a word
to the right. Swift produces the same choices and features as the app.
Training compares all candidates for each input, including a choice to
keep it. If the intended word is absent, keep the input at reduced weight.

Run on macOS from the repository root. Set `INPUTS` to the folder above.
Keep the examples, training matrices and raw sources outside Git.

```bash
set -e
umask 077
OUT=$(mktemp -d)
TOOLS=tools/layout-switcher
export OPENBLAS_NUM_THREADS=1 VECLIB_MAXIMUM_THREADS=1 OMP_NUM_THREADS=1
uv run --no-project --python 3.13 --with numpy==2.5.5 --with pyarrow==26.0.1 \
  python -B "$TOOLS/ranker_samples.py" "$INPUTS" "$TOOLS/data/sets" Resources/Switch "$OUT"
swiftc -O -whole-module-optimization Sources/Sidekey/Switch/Core/*.swift \
  "$TOOLS/ranker/main.swift" -o "$OUT/features"
for lang in ru en; do
  "$OUT/features" Resources/Switch "$lang" < "$OUT/$lang.examples" > "$OUT/$lang.bin"
  uv run --no-project --python 3.13 --with numpy==2.5.5 \
    python -B "$TOOLS/train_ranker.py" "$OUT" "$lang"
  cmp "$OUT/$lang.ranker" "Resources/Switch/$lang.ranker"
done
```

The reference run trained on 178,863 Russian and 182,254 English candidate
groups. Identical tools and inputs produced identical bytes on the same
Mac. Floating-point results can vary with the math library.

To compare the current rules with and without ranking, provide a UTF-8
TSV file with three columns per line (language, typed phrase, expected
phrase). Use identical phrases for controls. For example, run these
commands from the repository root.

```bash
TOOLS=tools/layout-switcher
OUT=$(mktemp -d)
swift "$TOOLS/dump_layouts.swift" > "$OUT/layouts.json"
swift build --package-path "$TOOLS" -c release
printf 'ru\tкак идту дела\tкак идут дела\nru\tчерез девять минут\tчерез девять минут\n' > "$OUT/cases.tsv"
printf 'en\tplease review ghis change\tplease review this change\nen\tI fund myself\tI fund myself\n' >> "$OUT/cases.tsv"
for lang in ru en; do
  for mode in off on; do
    "$TOOLS/.build/release/lsw" typos --language "$lang" --resources Resources/Switch \
      --layouts "$OUT/layouts.json" --cases "$OUT/cases.tsv" --ranker "$mode"
  done
done
```

The tool simulates ABC and Russian Apple key presses through a final
space with layout correction and spelling enabled. It reports whole
phrases, changed controls, untypeable cases and timing at spaces. The
word metric requires one changed position in the reference and equal
word counts in all three strings. The whole-phrase score also covers
changes in spacing. The tool never posts events to an editor.

### Evaluation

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
