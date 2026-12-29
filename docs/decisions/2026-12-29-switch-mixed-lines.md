# Read units, codes and short words in a line of mixed layouts

The owner typed `4pm pst это сколько`, changing the layout by hand halfway.
Switch left `4зь зые 'nj сколько`. Four rules each did what they were
written to do.

- A token with a digit in both layouts counted as a number, so «4зь» said
  nothing about the language and nothing turned it.
- «зые» leaned to `pst` by 1.8. Initialisms need 2.2.
- Right after a change by hand a three-letter word was turned only when the
  screen showed no known word. `'nj` contains `nj`, a word of English text.
- Switch did turn `'nj` when the next word arrived. A Backspace six seconds
  later took it back, because undo lasted ten seconds.

## Decision

- `GluedUnits` reads digits followed by a listed unit and returns one of
  three levels of evidence.
  - Certain: a unit there and none on screen («4зь»). It turns alone.
  - Neighbours: a single letter that could also be a label («5у»). It turns
    when a word next to it turns.
  - Ambiguous: a unit both ways (`5in` and «5шт», `100h` and «100р»), a
    capital letter (`1Q`), or «2пи», which is 2π. It turns only after a word
    that turns, so «100р iphone» keeps its price.
- Name the lowercase codes (`Config.codes`) instead of lowering the bar for
  every initialism. The screen must still show no word.
- After a change by hand, turn a three-letter Russian word when it is far
  more likely (`chosenThreshold`) and the screen shows a letter printed as a
  mark, or an everyday word stands against no established one.
- Two letters after a change by hand still stay until the next word. This is
  the owner's earlier choice.
- Undo lasts four seconds. Of 30 undos in the owner's local journal, 28 came
  within three seconds and two at six. One of those two was this accident.
- Return turns a certain unit as well, since a message often ends with one.

## Measured

Against the code of PR 819, on development lines of mixed Russian and
English, 2026-12-29.

| Set | Lines | Before | After |
|---|---|---|---|
| Whole lines with a unit, typed in the wrong layout, exact | 360 | 88.6% | 91.7% |
| One three-letter Russian word after a change by hand, exact | 1,390 | 70.1% | 92.9% |
| One two-letter Russian word after a change by hand, exact | 1,286 | 5.5% | 5.5% |
| Clean lines with a word broken by Switch | 11,731 | no change | no change |

Another 47,096 fragments of correct text, typed right after a change by
hand, are unchanged too. The lines come from the development sets. The held-out test
sets were not used. Lines that shaped the rules were kept apart from the
lines counted here, except the lines with units, which are too few to split.

## Rejected

- Turn an ambiguous unit with any neighbour. It repairs 95% of the lines with
  units, and turns the price in «100р iphone» into `100h`.
- Treat every letter after a number as a word. `mp3`, `2fa` and model names
  need a list of their own, and «2,» became «2б» in the first draft.
- Turn two-letter words after a change by hand. It repairs 33% instead of 6%
  of them alone, against the owner's choice.

## Not covered

`3d`, `4k`, `mp3` and `2fa` typed in the Russian layout, and rereading the
whole line after a change by hand.
