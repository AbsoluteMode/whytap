#!/usr/bin/env python3
"""Phase 1: download the raw corpora for the layout-switcher research.

Everything comes from Hugging Face dataset repositories and lands in
data/raw/ (ignored by Git). Run: python3 -I fetch_data.py [lang ...]
"""
import sys
from pathlib import Path

from huggingface_hub import HfApi, hf_hub_download
from huggingface_hub.errors import EntryNotFoundError

# Languages paired with English. "es" is a control: a Latin layout that a
# switcher must leave alone.
LANGS = ["ru", "uk", "bg", "el", "he", "ar", "es",
         "be", "kk", "sr", "mk", "ka", "hy", "fa", "th", "hi"]
RAW = Path(__file__).resolve().parent / "data" / "raw"

SUBTITLES = "sentence-transformers/parallel-sentences-opensubtitles"
TATOEBA = "sentence-transformers/parallel-sentences-tatoeba"
WIKIPEDIA = "wikimedia/wikipedia"
WIKI_SNAPSHOT = "20231101"


def first_shard(api, repo, folder):
    names = sorted(
        f.path for f in api.list_repo_tree(repo, path_in_repo=folder, repo_type="dataset")
        if f.path.endswith(".parquet") and "/train-" in f.path
    )
    return names[0]


def get(repo, name):
    target = RAW / repo.split("/")[-1]
    try:
        path = hf_hub_download(repo, name, repo_type="dataset", local_dir=target)
    except EntryNotFoundError:
        print(f"   missing  {repo}  {name}", flush=True)
        return
    print(f"{Path(path).stat().st_size / 1e6:8.1f} MB  {repo}  {name}", flush=True)


def main():
    langs = sys.argv[1:] or LANGS
    api = HfApi()
    for lang in langs:
        # Conversational text, both sides (English and the other language).
        # Smaller languages lack subtitles or Tatoeba: Wikipedia alone then.
        try:
            get(SUBTITLES, first_shard(api, SUBTITLES, f"en-{lang}"))
        except EntryNotFoundError:
            print(f"   missing  {SUBTITLES}  en-{lang}", flush=True)
        # A different source, kept only for the held-out test sets.
        get(TATOEBA, f"en-{lang}/train-00000-of-00001.parquet")
        get(TATOEBA, f"en-{lang}/dev-00000-of-00001.parquet")
    for lang in ["en", *langs]:
        # Formal text with embedded foreign terms.
        get(WIKIPEDIA, first_shard(api, WIKIPEDIA, f"{WIKI_SNAPSHOT}.{lang}"))


if __name__ == "__main__":
    main()
