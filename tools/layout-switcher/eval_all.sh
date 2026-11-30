#!/bin/zsh
# Builds a model for every language and replays its dev cases.
# Run from this folder after build_sets.py: ./eval_all.sh [lang ...]
set -e
cd "$(dirname "$0")"
L=.build/release/lsw
swift build -c release > /dev/null
mkdir -p data/models
langs=("$@")
(( $# )) || langs=(uk bg el he ar be kk sr mk ka hy fa th hi es)
cat data/sets/en/held-*.txt > data/sets/en/held.all.txt
extra=()
for f in data/sets/en/train.reddit.txt data/sets/en/train.hackernews.txt; do [[ -f $f ]] && extra+=($f); done
$L build-model --script latin --out data/models/en.tsv --held data/sets/en/held.all.txt \
  data/sets/en/train.wikipedia.txt data/sets/en/train.subtitles-ru.txt $extra
for lang in $langs; do
  echo "=== $lang"
  script=native
  [[ $lang == es ]] && script=latin
  $L build-model --script $script --out data/models/$lang.tsv --held data/sets/$lang/held.txt data/sets/$lang/train.txt
  $L eval --layouts data/layouts.json --english data/models/en.tsv --native data/models/$lang.tsv \
    --cases data/sets/$lang/dev.jsonl
done
