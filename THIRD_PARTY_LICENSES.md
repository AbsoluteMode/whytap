# Whytap third-party notices

Each component retains its own terms. See [LICENSE](LICENSE) and [NOTICE](NOTICE)
for Whytap's Apache License 2.0 and the [original MIT terms](docs/licenses/Whytap-through-2.3.0.txt)
for material carried forward from Whytap through 2.3.0.

In Finder, choose **Show Package Contents** on Whytap.app and open
`Contents/Resources/Licenses`. The relative paths below also work in that folder.

## Native libraries

This build uses [FluidAudio 0.18.8](https://github.com/FluidInference/FluidAudio/tree/7e73ea3099706a21cf06e478c4440d1e9cdd0830)
for Parakeet speech recognition and Silero voice activity detection
([Apache-2.0](Resources/ThirdPartyLicenses/FluidAudio.txt)). The 0.14.6
entry below preserves the notices for earlier builds with diarization.

| Component and source | License files |
| --- | --- |
| [Sparkle 2.9.1](https://github.com/sparkle-project/Sparkle/tree/066e75a8b3e99962685d6a90cdd5293ebffd9261) for updates, including its helpers | [MIT and external notices for bsdiff/bspatch, sais-lite, Ed25519 and SUSignatureVerifier](Resources/ThirdPartyLicenses/Sparkle.txt) |
| [FluidAudio 0.14.6](https://github.com/FluidInference/FluidAudio/tree/364d83931187ebc3c95f352d1ae4baf52c5491f3) for speech and voice activity detection | [Apache-2.0](Resources/ThirdPartyLicenses/FluidAudio.txt), [fastcluster BSD-2-Clause](Resources/ThirdPartyLicenses/fastcluster.txt) and [VBx Apache-2.0](Resources/ThirdPartyLicenses/VBx.txt) |

FluidAudio also identifies algorithms ported from [NVIDIA NeMo](https://github.com/NVIDIA/NeMo),
including CTC keyword spotting. Copyright (c) 2019-2026 NVIDIA CORPORATION & AFFILIATES.
All rights reserved. [Apache-2.0 license text](LICENSE).

## Meeting Notes editor and source code

The editor contains BlockNote 0.51.1 under the
[Mozilla Public License 2.0](Resources/ThirdPartyLicenses/BlockNote-MPL-2.0.txt).
You can obtain the corresponding source free of charge. Download and unpack
each linked package and open its `package/src` directory.

- [@blocknote/core 0.51.1](https://registry.npmjs.org/@blocknote/core/-/core-0.51.1.tgz)
- [@blocknote/react 0.51.1](https://registry.npmjs.org/@blocknote/react/-/react-0.51.1.tgz)
- [@blocknote/mantine 0.51.1](https://registry.npmjs.org/@blocknote/mantine/-/mantine-0.51.1.tgz)

Whytap bundles these packages without changes to their source. You can also
[browse BlockNote upstream](https://github.com/TypeCellOS/BlockNote/tree/v0.51.1/packages).
The Whytap repository includes the integration and dependency lock in
`scripts/blocknote-src/` and the generated output in `Resources/blocknote/`.

[Editor library notices](Resources/ThirdPartyLicenses/Editor.txt) cover React,
ReactDOM, Mantine, TipTap, ProseMirror, Yjs, emoji-mart and the other libraries
and runtime helpers included in the editor. [Icon notices](Resources/ThirdPartyLicenses/Icons.txt)
cover the SVG components from Ant Design Icons, Heroicons, Material Design
icons, Remix Icon and Tabler Icons used via react-icons.

## Fonts, artwork and maps

- [Instrument Serif](Resources/Fonts/OFL.txt) and
  [Playfair Display](Resources/Fonts/PlayfairDisplay-OFL.txt) use the
  SIL Open Font License 1.1.
- The onboarding globe uses simplified country outlines derived from
  world-atlas 2.0.2 and Natural Earth. See the [ISC notice and sources](Resources/OnboardingGlobe/LICENSE.md).
- [Material Design Icons by Pictogrammers](Resources/ThirdPartyLicenses/Icons.txt)
  include the web and Slack designs in `UsefulLinkIcons`.
- Third-party names, logos and app icons identify the corresponding products.
  Their owners retain their rights. Whytap does not grant rights to these
  marks or claim endorsement. The project's software license does not
  establish separate permissions for third-party artwork or flag illustrations.

## Russian spelling dictionary

`Resources/Switch/ru.forms` is a separate word index adapted from the Russian
morphological dictionary by [OpenCorpora](https://opencorpora.org/dict.php)
contributors, revision 417150, via
[pymorphy3-dicts-ru 2.4.417150.4580142](https://pypi.org/project/pymorphy3-dicts-ru/2.4.417150.4580142/).
The dictionary and this adapted index are licensed under
[Creative Commons Attribution-ShareAlike 3.0 Unported](https://creativecommons.org/licenses/by-sa/3.0/).
Whytap selected Cyrillic forms of 4 to 17 letters, treated ё as е for
lookup, merged duplicate spellings, marked forms eligible for suggestions
and packed the resulting list into a compact word graph.

## Type Helper spelling resources

- `Resources/Switch/ru.modern` contains a separately packed index of Russian
  words from [RusSpell 1.0.9](https://github.com/Goudron/ru-spelling-dictionary/releases/tag/v1.0.9),
  copyright 2026 Valery Ledovskoy, under the
  [Mozilla Public License 2.0](Resources/ThirdPartyLicenses/RusSpell.txt).
  The [source word list](https://github.com/Goudron/ru-spelling-dictionary/releases/download/v1.0.9/ru_RU.txt.gz)
  and the conversion script in `tools/layout-switcher/build_spelling.py`
  reproduce this index. Whytap filtered Cyrillic spellings, folded case and
  ё, marked names and packed the results. This index remains under MPL 2.0.
- `Resources/Switch/en.modern` contains American and British spellings from
  [the English Speller Database](https://github.com/en-wl/wordlist-diff/tree/fb126c0b3666c73ee6e2e76a0302c3725cca0ac7),
  copyright 2000–2026 Kevin Atkinson. Whytap combined the large US and GB
  word lists, selected ASCII words, marked names and packed the results.
  See the [English Speller notice](Resources/ThirdPartyLicenses/EnglishSpeller.txt).
- `Resources/Switch/en.pairs.deflate` and `ru.pairs.deflate` contain selected
  adjacent-word counts derived from the English and Russian
  [Wikipedia 20231101 snapshot](https://huggingface.co/datasets/wikimedia/wikipedia)
  by Wikipedia contributors and the [Tatoeba CC0 sentence exports](https://tatoeba.org/en/downloads).
  The pair tables are provided under [CC BY-SA 3.0](https://creativecommons.org/licenses/by-sa/3.0/).
  The tables retain only repeated pairs of words in the existing vocabulary.

`Resources/Switch/ru.context` and `en.context` store statistics for short
phrases. Whytap filtered, normalized and deduplicated lines, counted
adjacent words, comma pairs and line endings, then quantized the counts.
The source tree documents the input revisions in `tools/layout-switcher/README.md`
and the transformations in `tools/layout-switcher/build_context.py`.

Whytap trained the spelling models in `Resources/Switch/ru.ranker` and
`en.ranker` using these dictionaries and statistics. Training examples
come from Tatoeba and OASST2 in both languages, Pikabu in Russian and
Civil Comments in English. Whytap sampled words, introduced synthetic
typos and compared dictionary candidates with the original spelling.
The training tools described in `tools/layout-switcher/README.md`
export only numeric weights and normalization values.
The following credits apply to the source data.

- English and Russian sentences by [Tatoeba](https://tatoeba.org/) contributors,
  from the [full exports](https://tatoeba.org/en/downloads), under
  [CC BY 2.0 FR](https://creativecommons.org/licenses/by/2.0/fr/).
- Reviewed prompts by [OpenAssistant contributors, OASST2](https://huggingface.co/datasets/OpenAssistant/oasst2)
  and posts in [Sleeping AI's Pikabu dataset](https://huggingface.co/datasets/teamsleeping/Pikabu)
  under [Apache 2.0](https://www.apache.org/licenses/LICENSE-2.0).
- [Civil Comments](https://www.tensorflow.org/datasets/catalog/civil_comments)
  from Jigsaw, released under [CC0](https://creativecommons.org/publicdomain/zero/1.0/).
- Additional checks for existing Russian phrases use
  [Tiny-Russian-Dialogs by GlayAI](https://huggingface.co/datasets/GlayAI/Tiny-Russian-Dialogs)
  under [CC BY 4.0](https://creativecommons.org/licenses/by/4.0/) and
  the Russian source turns of [TABIS Sakha Dialogues 7,500 by TABIS AI](https://huggingface.co/datasets/tabisai/tabis-sakha-dialogues-7500)
  under [Apache 2.0](https://www.apache.org/licenses/LICENSE-2.0).

## Switch frequency tables

`Resources/Switch/*.tsv.deflate` contains word frequencies and character
sequence counts for 14 languages. The files store statistics, without the
original sentences. The [data preparation tools](https://github.com/AbsoluteMode/whytap/tree/v2.3.0/tools/layout-switcher)
describe these sources and how the counts were derived.

- [Wikipedia, 20231101 snapshot](https://huggingface.co/datasets/wikimedia/wikipedia)
  by Wikipedia contributors. The dataset lists [CC BY-SA 3.0](https://creativecommons.org/licenses/by-sa/3.0/)
  and [GFDL](https://www.gnu.org/licenses/fdl-1.3.html).
- [OpenSubtitles](https://huggingface.co/datasets/sentence-transformers/parallel-sentences-opensubtitles)
  supplied conversational text. The linked dataset does not specify a license.
- Additional Russian and English training inputs include
  [Russian Reddit comments](https://huggingface.co/datasets/Hieuman/ru_reddit_dump),
  [English Reddit comments](https://huggingface.co/datasets/HuggingFaceGECLM/REDDIT_comments),
  Hacker News comments from 2024 and [Pikabu posts](https://huggingface.co/datasets/teamsleeping/Pikabu).
  The Pikabu dataset lists Apache-2.0. The Reddit dataset cards do not
  specify a license.
- The tools use [Tatoeba](https://huggingface.co/datasets/sentence-transformers/parallel-sentences-tatoeba)
  for test cases and exclusions from training.

These references describe inputs. The underlying contributions may have
separate terms. Whytap does not grant rights to the source collections or
assert that the same license applies to every input.

## Integrations and separate downloads

- Monitor supports the passive dashboard format of
  [easy-monitoring](https://github.com/AbsoluteMode/easy-monitoring).
  [MIT notice](docs/licenses/ez-monitor-MIT.txt), copyright (c) 2026 AbsoluteMode.
- The application ships without the speech model weights.
  [Moondream's Parakeet Ultra](https://huggingface.co/moondream/parakeet-ultra)
  is a post-trained version of [NVIDIA Parakeet TDT v3](https://huggingface.co/nvidia/parakeet-tdt-0.6b-v3).
  FluidInference converted it to [Core ML](https://huggingface.co/FluidInference/parakeet-ultra-coreml).
  Whytap downloads those weights unchanged under [CC BY 4.0](https://creativecommons.org/licenses/by/4.0/).
  See also the [Parakeet v3 Core ML download](https://huggingface.co/FluidInference/parakeet-tdt-0.6b-v3-coreml)
  and [Silero VAD Core ML download](https://huggingface.co/FluidInference/silero-vad-coreml).
- Claude Code, Codex and OpenCode are separate tools. Whytap can locate local
  installations and offers an optional installation of OpenCode from its
  official npm packages. The tools and any connected services have their
  own terms.
