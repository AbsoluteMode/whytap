# Whytap Second Editorial Revision Report

- Source `raw.jsonl` SHA-256 (unchanged): `35e6b4e54e99465e3a78f6a0f9b507c97cd985416f08727c366ed99c179368c2`
- Output `revised.jsonl` SHA-256: `e39c844cd9288e55337623cb424e9764d55e7d1c45a91b9ff59008aa96541824`
- Total records: **3000** (order, `task`, `lang`, `family`, `kind`, `mode` preserved)
- Changed lines: **36** (37 edit operations)
- Breakdown: `{'editorial_fidelity': 6, 'fr_decoder_space': 15, 'ru_correct_comma': 1, 'ru_correct_speech': 15}`

## Feedback Review Disposition (446 rows in `feedback.jsonl`)

- `wrong_correction` (**15** `ru` `correct`): исправлены все 15 (`speech` содержит «сообщение»); на строке `2361` дополнительно добавлена запятая перед вводным словом «пожалуйста».
- `wrong_text` (**15** `fr`): у всех 15 `target` сохранён с корректной французской типографикой, а `expected` приведён к `swift.actual` (без пробела перед `? ; : !`).
- `noop` (**48** `impossible`): проверены — пустой список правок и неизменный `expected` корректны для невозможных замен.
- `compressed` (**6**), `added_digits` (**265**), `removed_digits` (**65**), `check_negation` (**52**), `novel_words` (**80**): просмотрены; допустимые преобразования слов в цифры и удаление отозванных вариантов оставлены без изменений, найдены и исправлены 6 содержательных правок точности (см. ниже).

## Detailed Line Changes (1-based)

| Line | Lang | Family | Category | Note |
|---:|---|---|---|---|
| 42 | `ru` | `ru_ed_correct_bare` | `ru_correct_speech` | добавлено слово «сообщение» для классификатора |
| 271 | `ru` | `ru_ed_correct_bare` | `ru_correct_speech` | добавлено слово «сообщение» для классификатора |
| 459 | `ru` | `ru_ed_correct_bare` | `ru_correct_speech` | добавлено слово «сообщение» для классификатора |
| 674 | `ru` | `ru_ed_correct_bare` | `ru_correct_speech` | добавлено слово «сообщение» для классификатора |
| 1181 | `ru` | `ru_ed_correct_bare` | `ru_correct_speech` | добавлено слово «сообщение» для классификатора |
| 1534 | `ru` | `ru_ed_correct_bare` | `ru_correct_speech` | добавлено слово «сообщение» для классификатора |
| 1568 | `ru` | `ru_ed_correct_bare` | `ru_correct_speech` | добавлено слово «сообщение» для классификатора |
| 1573 | `ru` | `ru_ed_correct_bare` | `ru_correct_speech` | добавлено слово «сообщение» для классификатора |
| 1691 | `ru` | `ru_ed_correct_bare` | `ru_correct_speech` | добавлено слово «сообщение» для классификатора |
| 2051 | `ru` | `ru_ed_correct_bare` | `ru_correct_speech` | добавлено слово «сообщение» для классификатора |
| 2357 | `ru` | `ru_ed_correct_bare` | `ru_correct_speech` | добавлено слово «сообщение» для классификатора |
| 2361 | `ru` | `ru_ed_correct_bare` | `ru_correct_speech` | добавлено слово «сообщение» для классификатора |
| 2362 | `ru` | `ru_ed_correct_bare` | `ru_correct_speech` | добавлено слово «сообщение» для классификатора |
| 2566 | `ru` | `ru_ed_correct_bare` | `ru_correct_speech` | добавлено слово «сообщение» для классификатора |
| 2623 | `ru` | `ru_ed_correct_bare` | `ru_correct_speech` | добавлено слово «сообщение» для классификатора |
| 2361 | `ru` | `ru_ed_correct_bare` | `ru_correct_comma` | добавлена недостающая запятая перед вводным словом «пожалуйста» |
| 279 | `fr` | `fr_ap_fast_q_tech` | `fr_decoder_space` | target сохранён с французской типографикой, expected приведён к swift.actual |
| 290 | `fr` | `fr_ap_fast_q_tech` | `fr_decoder_space` | target сохранён с французской типографикой, expected приведён к swift.actual |
| 437 | `fr` | `fr_ap_smart_nuance` | `fr_decoder_space` | target сохранён с французской типографикой, expected приведён к swift.actual |
| 486 | `fr` | `fr_ap_smart_clean` | `fr_decoder_space` | target сохранён с французской типографикой, expected приведён к swift.actual |
| 843 | `fr` | `fr_ap_fast_q_tech` | `fr_decoder_space` | target сохранён с французской типографикой, expected приведён к swift.actual |
| 887 | `fr` | `fr_ap_fast_q_tech` | `fr_decoder_space` | target сохранён с французской типографикой, expected приведён к swift.actual |
| 1327 | `fr` | `fr_ap_smart_clean` | `fr_decoder_space` | target сохранён с французской типографикой, expected приведён к swift.actual |
| 1357 | `fr` | `fr_ap_smart_nuance` | `fr_decoder_space` | target сохранён с французской типографикой, expected приведён к swift.actual |
| 1551 | `fr` | `fr_ap_fast_q_tech` | `fr_decoder_space` | target сохранён с французской типографикой, expected приведён к swift.actual |
| 1577 | `fr` | `fr_ap_fast_q_tech` | `fr_decoder_space` | target сохранён с французской типографикой, expected приведён к swift.actual |
| 1786 | `fr` | `fr_ap_fast_q_tech` | `fr_decoder_space` | target сохранён с французской типографикой, expected приведён к swift.actual |
| 2157 | `fr` | `fr_bt_smart_fix_ask` | `fr_decoder_space` | target сохранён с французской типографикой, expected приведён к swift.actual |
| 2318 | `fr` | `fr_ap_fast_work_life` | `fr_decoder_space` | target сохранён с французской типографикой, expected приведён к swift.actual |
| 2500 | `fr` | `fr_ap_smart_nuance` | `fr_decoder_space` | target сохранён с французской типографикой, expected приведён к swift.actual |
| 2669 | `fr` | `fr_bt_smart_fix_caveat` | `fr_decoder_space` | target сохранён с французской типографикой, expected приведён к swift.actual |
| 1076 | `ru` | `ru_sm_restart_long_question` | `editorial_fidelity` | сохранено авторское слово «бухов» вместо замены на «бухгалтерии» |
| 2189 | `ru` | `ru_sm_niche_mix` | `editorial_fidelity` | сохранено авторское слово «перекинул» вместо синонима «выставил» |
| 2620 | `de` | `de_sm_restart_long_question` | `editorial_fidelity` | возвращена пропущенная деталь автора «Flüge und» |
| 1558 | `de` | `de_sm_restart_long_question` | `editorial_fidelity` | удалено непроизнесённое автором слово «selbst» |
| 2643 | `de` | `de_sm_repair_schedule` | `editorial_fidelity` | сохранён авторский глагол «geschoben» вместо «verschoben» |
| 354 | `en` | `en_sm_restart_long_question` | `editorial_fidelity` | сохранено авторское слово «honestly» |
