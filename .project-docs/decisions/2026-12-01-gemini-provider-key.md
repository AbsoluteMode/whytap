---
id: gemini-provider-key-2026-12-01
type: decision
title: Gemini is a key-only provider for Voice translation, checked with the key in a header
summary: Keys & models gains a Gemini (Google AI Studio) key tile. The key lives in the Keychain as byok.google.api_key, is checked with a free GET of the Gemini models list that carries the key only in x-goog-api-key, and is backed up with the other provider keys. Gemini is offered for no feature route, model picker, proposal or onboarding step; its one consumer is Voice translation, built separately.
status: proposed
tags: [settings, keys, gemini, google, routing, privacy, backup, translation]
canonical_for: [gemini-provider-key]
verified_at: 2026-12-01
sources:
  - type: repository
    reference: Sources/Sidekey/AIRouting/ProviderAccount.swift
    confirmed_at: 2026-12-01
  - type: repository
    reference: Sources/Sidekey/AIRouting/AIFeature.swift
    confirmed_at: 2026-12-01
  - type: repository
    reference: Sources/Sidekey/AIRouting/ProviderKeyChecker.swift
    confirmed_at: 2026-12-01
  - type: repository
    reference: Sources/Sidekey/AIRouting/ProviderKeyStore.swift
    confirmed_at: 2026-12-01
  - type: repository
    reference: Sources/Sidekey/Settings/APIAndModels/ProviderKeyTiles.swift
    confirmed_at: 2026-12-01
  - type: repository
    reference: Sources/Sidekey/Backup/ConfigBackupRegistry.swift
    confirmed_at: 2026-12-01
  - type: repository
    reference: Tests/SidekeyTests/AIRouting/GeminiProviderKeyTests.swift
    confirmed_at: 2026-12-01
related: [2026-10-19-api-and-models.md, 2026-10-21-provider-key-tiles.md, 2026-11-27-compact-key-tiles.md, 2026-11-22-openai-speech-provider.md, 2026-11-28-subtitle-engine-choice.md, 2026-11-28-backup-keys-unknown-to-the-writer.md]
---

# Gemini is a key-only provider for Voice translation

## Context

Voice translation, a feature built separately, streams the user's
microphone to Google's `gemini-4-live-translate` over the Gemini
Live API and plays the translated speech into a call. It needs the user's
Google AI Studio key. Every other provider key in Keys & models feeds feature
routes and model pickers (`AIFeature.modelUse`, `ModelStatusResolver`), and
the rule since [API & Models](2026-10-19-api-and-models.md) is that a key
never moves or offers a route by itself. Tavily already showed the other
shape: a key with its own tile and no model routing.

## Decision

- **Identity.** `ProviderAccount.google` (stored as `"google"`) and
  `AIProviderKind.google`, shown everywhere as **Gemini** (the name people
  know the models and the key by; "Google" alone already names Google
  search in the island). The tile uses the bundled Gemini mark the Agent
  shows for Google's models.
- **Key only.** `AIFeature.modelUse(on: .google)` is nil for every feature,
  cell by cell, so no picker section, shared Speech/LLM row, "Use … for"
  proposal, missing-provider hint, onboarding step or app-control
  `set_model` offers it. `ModelRegistry` recommends nothing for it, the
  catalog fetcher lists nothing and sends nothing, the probe and adapters
  refuse it, and `FeatureRouteResolver` throws `notSet` for a route that
  names it (a hand-edited or newer routing document): nothing runs on it and
  nothing goes to another provider instead. The Agent (OpenCode provider),
  vocabulary transport, recorded meetings and batch recovery treat it as
  "no such provider". A Gemini key alone does not raise the "features have no
  model" banner, as a Tavily key does not.
- **Keychain.** `byok.google.api_key` under `BuildConfig.keychainService`,
  through `ProviderAccount.googleKeychainAccount` /
  `keychainAccount(in:)`, like `byok.anthropic.api_key`. New, so nothing
  migrates. The key is never logged, put in argv, a URL or a file.
- **Check.** A free `GET https://generativelanguage.googleapis.com/v1beta/models`
  with the key only in the `x-goog-api-key` header, never as `?key=`: a
  query string ends up in proxies, URL logs and error descriptions, a header
  does not. 2xx is a working key; 400 whose `error.details[].reason` (or
  `error.status`) is `API_KEY_INVALID`, 401 and 403 turn the key away; any
  other 400, 429 (`RESOURCE_EXHAUSTED`, usually a per-minute limit) and 5xx
  or no answer are "Couldn't check", which keeps the previous key, as for
  every provider. The body is parsed for that one field and never logged.
  The check runs when the key is saved and when Keys & models opens and the
  last result is a day old.
- **Tile.** API keys shows a Google tile (use line "Voice translation"; it
  was titled "Gemini" until the user's review on 2026-12-07: tiles name the
  company, as OpenAI and Anthropic do, and models keep their own names) among
  the built-in providers, with the Save/Remove-only form of
  [provider key tiles](2026-10-21-provider-key-tiles.md): the owner asked for
  no extra text there, so the tile's use line is the only explanation. An `AIza…` key is
  recognised as Gemini by the onboarding's prefix table, which only keeps it
  from naming another provider; no onboarding step offers Gemini.
- **Backup and sync.** `byok.google.api_key` is in
  `ConfigBackupRegistry.credentialAccounts`, so encrypted backups and
  Settings sync carry it with the other provider keys. Restore writes the
  accounts an archive holds and deletes none, so restoring an archive made
  before this change keeps this Mac's Gemini key (the credential analogue of
  [keys unknown to the writer](2026-11-28-backup-keys-unknown-to-the-writer.md)).
  As when the Anthropic, OpenAI and Tavily accounts were added, an older app
  refuses the provider-keys section of a new archive that contains the Gemini
  key.
- **Costs.** `GeminiLiveTranslatePrice` keeps Google's published Live API
  prices for the translate model: $3.50 per 1M input audio tokens and $21.00
  per 1M output audio tokens at 25 audio tokens per second each way, about
  $0.0053 + $0.0315 = $0.0368 per session minute. `AIUsageEvent.speech`
  prices a session recorded on the Gemini account with that model as an
  estimate (≈); any other Gemini model has no price, never zero. Voice
  records each session's open seconds (Google bills open time both ways)
  under the Translation feature, since Voice has no feature route of its
  own.

## Why

- Voice translation needs a key and nothing else from Keys & models; offering
  Gemini in pickers would promise features the app cannot run on it and
  break the rule that a key never sets up routes on its own.
- Exhaustive switches decide Gemini in every cell instead of a default, so a
  later provider kind still has to decide each cell, and a reviewer sees each
  "not supported" choice.
- Header, not query: the key must never sit in a URL.

## What we tested

`GeminiProviderKeyTests`: the storage ID and JSON round trip; the Keychain
account; the key-check request (GET, exact URL with no query, the key only in
`x-goog-api-key`, no `Authorization`) and its status table (200, 400 with and
without `API_KEY_INVALID`, 401, 403, 429, 500, 503, offline, no key); no
feature use or recommended model; no catalog request; a Gemini route never
resolving, stored or not; saving a key through the view model (checked first,
tile "Key works", no proposal, no banner, no route, no picker or shared-row
section, no hint, a hand-picked Gemini model refused, Remove forgets it); a
rejected key not saved; the tile's use line, purpose and link; onboarding
never offering Gemini; the backup allow-list; the prices.
`APIKeysFitTests` now includes the Gemini tile with the longest status;
`AIFeatureTests` and `APIAndModelsViewModelTests` count Gemini in the
provider table and the Add key menu. The Mac these were written on had only
the Command Line Tools (no XCTest), so the new suite and 30 related ones ran
through a stand-in runner, with the same results as the unchanged code apart
from the new tests. Not checked: a full `swift test` under Xcode, the tile
rendered in the running app and a live Google request.

## Rejected

- Gemini as a full LLM or speech provider: nothing asked for it, and each
  feature would need its own adapter, probe and decision.
- A `?key=` query parameter (Google's other documented form): it leaks into
  URL logs.
- Folding the key into Voice translation's own settings: every provider key
  lives in Keys & models, is checked the same way and is backed up the same
  way.
- Naming the provider "Google": the island already uses Google for search.

2026-12-01 · Gemini key for Voice translation
