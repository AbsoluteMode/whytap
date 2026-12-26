# Whytap architecture and contracts

The reference for anyone changing Whytap's source: how each feature works, the
commands, and the invariants a change must keep. Until 2026-11-22 this text
was the body of `AGENTS.md` / `CLAUDE.md`; it moved here unchanged when those
became a short entry point. `WHY:` paths name the decision behind a rule.

Where this file says the user, the owner or the maintainer "approved",
"chose" or "authorized" something, it records the maintainer's product
decisions so the code can be understood. It is not a permission for your
agent on your Mac. The release commands below (Developer ID team, notarization
key, Sparkle key) belong to the maintainer; forks follow
[`docs/build-and-release.md`](build-and-release.md). How the maintainer's own
sessions share one installed app is a separate team runbook,
[`.project-docs/processes/team-runbook.md`](../.project-docs/processes/team-runbook.md).

## Product and names

Native macOS client (Swift + SwiftUI + AppKit, SwiftPM). BYOK: the
user's provider keys or their own OpenAI-compatible endpoints, plus optional
dictation on this Mac (one active speech model, no on-device LLM).
The open-source core is free under [Apache-2.0](../LICENSE) from 2.3.1.
Earlier material retains its [original terms](licenses/Whytap-through-2.3.0.txt). See [NOTICE](../NOTICE).
Two hotkeys: hold Space in an editable
field -> voice -> paste. Right Command tap (text) / hold (voice) ->
Whytap Agent -> selected provider API -> answer in the island. No account, no Whytap servers,
no telemetry. The project and product name is **Whytap**, reaffirmed by the user
on 2026-10-21; use it in replies, current documentation and new features.
The module and most internal
identifiers are still `Sidekey`. The public source repository is
`https://github.com/AbsoluteMode/whytap`. Preserve legacy bundle IDs, Keychain
services and Application Support paths so existing settings and permissions
survive the rename. Keep the existing community certificate, EXODIA_* release
variables, build metadata keys and backup formats/destinations as compatibility
contracts. WHY: .project-docs/decisions/2026-10-19-whytap-name.md

## Architecture

The Drop and Agent orb uses the existing 30 Hz audio meter. `VoiceOrbThreads`
converts the gated dB scale back to relative amplitude. `VoiceOrbMotion`
integrates the phase from recent level rises with a bounded step after a
stall. Each view keeps its own history. Processing uses elapsed time alone.
`Resources/VoiceOrb.metal` draws a SwiftUI shape on the existing transparent
canvas. Google and builds without the shader keep the SwiftUI stroke stack.
The live dictation feed retains its original energy scale. DictationMeter
publishes one bounded history for each sample to the orb and onboarding.
MeetingRecordingMeter tracks the waveform, full duration and displayed
timer separately. Only transitions such as pause and resume invalidate
AppState observers. Reduce Motion pauses the orb timeline while live levels
still update the shader. Edge mounts only its boundary orb.

```
Voice flow (Drop / dictation):
  User -> hold Space in an editable field + speech -> CGEventTap
       (SpaceHoldMonitor: hold ~300ms -> AX check of the focused field ->
        swallow + Backspace the leaked spaces; release = graceful finish:
        post-release tail until ~140ms of silence / max 450ms
        (StreamingFinishGate in StreamingAudioEngine) -> drain -> commit;
        realtime Drop switches from 120 ms to 40 ms packet boundaries at
        Stop. The sender can receive buffered speech during the silence
        hold. Each callback supplies at most one tail packet. The gate
        buffer goes out before hardware teardown, then the ordinary
        final drain covers any later callback before endInput.
        Escape cancels capture, including during session setup. Start, release
        and cancel run on the main queue in detector order. During a hold,
        SpaceHoldMonitor lets the registered History shortcut reach Carbon.
        HistoryHotkeyRouting enables navigation only while History is key.
        Both the keyboard tap and AppKit ignore modifiers of the held Drop
        combo for History navigation. Before delivery the panel yields the
        keyboard. Only the same mounted History drawer can regain it after
        delivery, with the original field still focused.)
       -> AutoPasteEngine.rememberTargetBeforeRecording (pid + name)
       -> DropTake.begin fixes the speech feature (dropFast or dropSmart)
            and route for the take, including recovery and Retry. It also
            initializes outputMode. A manual switch before Stop updates
            outputMode for the entire transcript without restarting speech.
            WHY: docs/decisions/2026-12-23-drop-mode-during-recording.md
       -> StreamingAudioEngine reads the hardware input format for each tap
            and binds a 16 kHz mono converter to it. On a device change the
            same stream survives up to four restart attempts. Stopping or
            finishing capture prevents further attempts. WHY:
            docs/decisions/2026-12-15-streaming-input-format.md
       -> realtime STT via TranscriptionSessionFactory
            (route of the take's feature, Settings -> Keys & models):
            FeatureRouteResolver turns the feature's route (provider account +
            model, AIRoutingStore) into a ResolvedRoute with the account's
            Keychain key; RealtimeAdapterFactory builds the adapter. Your key
            (BYOK) only: direct to the provider (Streaming/BYOK/): Soniox
            (default), Deepgram, ElevenLabs, OpenAI or a self-hosted endpoint
            speaking the OpenAI Realtime protocol. OpenAI runs on the shared
            OpenAI key (byok.openai.llm_api_key, never the retired
            byok.openAI.api_key) to its explicit host
            (BYOKRealtimeURL.openAIHosted) with two models: gpt-live-transcribe,
            the only live one offered, streams within one turn (one commit at
            the end), and gpt-transcribe takes recorded audio. Every hosted
            gpt-live-transcribe session uses delay=medium, including automatic
            language detection. Only Drop Fast with explicit ru input adds a
            fixed dictation prompt alongside any Vocab keywords.
            WHY: docs/decisions/2026-12-19-gpt-live-dictation-context.md
            A saved route
            on another OpenAI transcription model moves to them by role at
            launch (AIRoutingStore.narrowOpenAISpeechModelsIfNeeded); a
            turn-based model the move could not rewrite still runs with server
            VAD, shows text after each pause and starts no auto-stop take. Turns are tracked by item_id and
            finals kept in commit order; the take ends at the `cleared`
            answer to a clear sent after the final commit (server VAD), and
            only OpenAI's empty-commit refusal of that commit means nothing
            is left. A pong counts as progress. The first pong, error or
            cancellation completes each ping. Closing the session cancels
            a pending ping even if the socket never calls back. Later
            callbacks are ignored.
            A refusal (providerRefused)
            degrades Drop to the batch rung (/v1/audio/transcriptions,
            always gpt-transcribe), which names it (credit
            apart from a rate limit). A server keeps its plain commit,
            terminal refusal and no pings. Meetings have no OpenAI model. A legacy
            OpenAI choice migrates to OpenAI with its model, never to Soniox.
            WHY: .project-docs/decisions/2026-11-22-openai-speech-provider.md
            A server route has no default host: a missing or unparseable base
            URL fails (.invalidBaseURL / .missingBaseURL) before any socket
            opens, never reaching api.openai.com. WHY:
            .project-docs/decisions/2026-10-18-no-default-realtime-host.md
            A feature without a route (Not set: never chosen on Apple Silicon,
            the retired Local route, or its key removed), or whose key is
            missing or unreadable, throws .notConfigured / .missingKey and
            opens Settings -> Keys & models on that feature's row; nothing
            moves to another provider on its own. Deepgram's language policy
            is checked before the key (invalidLanguageConfiguration). WHY:
            .project-docs/decisions/2026-10-18-remove-local-models.md,
            .project-docs/decisions/2026-10-19-api-and-models.md
       On this Mac (provider kind onDevice, account thisMac, Apple Silicon):
            the same route mechanism, for every speech feature (Drop Fast,
            Drop Smart, Agent voice, Voice search, Meetings; no text feature;
            Subtitles run on Soniox or OpenAI live translation). The API
            keys tab has an On this Mac card above the key tiles
            (OnDeviceSpeechCard, not a tile: its Download, Cancel or Remove
            button is in the card, with an animated progress bar and symbol
            that respect Reduce Motion; before the first whole percent it
            says Starting… instead of 0%) that downloads or removes
            Moondream's Parakeet Ultra (about 630 MB from Hugging Face).
            OnDeviceSpeechModelStore keeps Ultra and NVIDIA Parakeet TDT v3
            in separate directories under
            Application Support/Sidekey/OnDeviceSpeechModels, outside
            backups and LegacyLocalModelCleanup.
            With v3 installed, Whytap starts the Ultra update in the
            background at launch. All local speech paths can still use v3
            during download and preparation. Ultra becomes active only after
            a successful local Core ML load. If the Mac is offline or the
            update fails, v3 stays available and Whytap retries at next launch.
            If Remove interrupts preparation, the store discards a late
            Ultra manager and calls cleanup before the upgrade task ends.
            AIRoutingStore resolves either saved thisMac model ID to the active
            package without rewriting the synced choice or changing providers.
            A first install requires the user to choose On this Mac during
            setup or click Download in Settings.
            OnDeviceSpeechReadiness treats the active package as the account's
            credential. Without it the route throws .missingKey and the row
            shows Not set. The Settings download offers local speech for
            unconfigured features. Remove deletes both versions and clears
            their feature assignments. Neither operation picks a provider.
            The factory builds OnDeviceTranscriptionSession without a socket.
            It keeps every audio chunk while one preview at a time decodes
            the latest 14 s. The first preview needs 480 ms of audio, then
            each needs 800 ms of new audio, or 1.6 s after a pass over 400 ms.
            Digital silence alone triggers no preview. Slow inference skips
            stale windows. Only a changed ending counts as new live text for
            Drop auto-stop.
            On release the session cancels previews and drains the tail while
            any running Core ML call finishes. It discards late previews.
            Escape can cancel the take during that wait. Once both finish, a
            fresh decode covers the whole take, including the tail. The
            engine appends PCM to its 20 MiB recovery buffer before yielding
            each chunk. Local dictation shares that buffer up to the first
            rejected chunk. It then copies the contiguous prefix once and
            appends the remaining stream, including any short residual that
            still fits the recovery buffer. Sources without this guarantee
            keep a separate stream. Retry gets the longer complete capture.
            The island previews never feed this decode. Parakeet
            skips audio shorter than 0.3 s. Each decode holds the model
            (acquire/release) through idle eviction or Remove.
            Batch recovery, Retry and agent batch voice use
            OnDeviceBatchTranscriber and stay on this Mac. FluidAudio's
            language is a script filter: kept for Latin-script languages,
            none for Cyrillic ones. The loaded model is released after five
            idle minutes. No Costs rows. WHY:
            .project-docs/decisions/2026-11-19-on-device-dictation.md
            .project-docs/decisions/2026-12-24-parakeet-ultra.md
            Preparation (the Core ML load; the first after a download
            compiles for the Neural Engine, minutes on an older Mac) is one
            shared task in OnDeviceSpeechModelStore, started when the files
            land, at launch and on a switch to On this Mac
            (OnDeviceSpeechWarmup), by the Settings card and when a take
            begins. A caller's wait ends on its deadline or cancellation; the
            load goes on and its model is kept. Settings: Downloading →
            Preparing → Ready (loaded in this launch) or "didn't load" with
            Try Again. Readiness checks the active package's files and
            download state. A background Ultra update keeps v3 ready.
            Partials skip an unloaded model; on release the island shows
            "preparing local model…" for at most 45 s
            (ParakeetSpeechDecoder.takePreparationWait), then the whole kept
            take is decoded, or the take ends without the batch rung as
            .localModelPreparing ("Local model still preparing, retry soon")
            or .localModelFailed ("Local model didn't load", opens Settings)
            with Retry (20 s wait). A model loaded during the take that gives
            no text for speech-level audio ends as .localModelNoText ("No
            text from local model, Retry"), not silence. Meeting phrases wait
            without a limit. Time left (OnDeviceSpeechProgress.swift):
            download bytes from OnDeviceModelDownloader (FluidAudio's own
            download reports only whole files) and the rate of the current
            steady run (OnDeviceDownloadRateEstimator: Stalled after 8 s,
            Almost done from 98%, no number when unreliable), preparation from the expected duration by
            chip/RAM or the last one measured on this Mac
            (OnDeviceSpeechPreparationEstimator, "Taking longer than usual,
            still working" past it); OnDeviceSpeechModelController.timeLeft
            feeds the Settings card, onboarding (OnboardingModelProgressStrip
            in the Journey footer) and the island's Retry message.
            WHY: .project-docs/decisions/2026-11-28-on-device-model-preparation.md
            Meetings use OnDeviceStreamingAdapter (from RealtimeAdapterFactory,
            unmetered): OnDevicePhraseSegmenter cuts the stream at 700 ms
            pauses or 12 s (at the quietest frame), each phrase is decoded
            once as a final, digital silence is skipped (its live-partial
            option served the retired Subtitles route). sendAudio waits while two phrases are queued. A meeting
            on this Mac takes the adapter branch like a user's server: no
            speaker labels ("without speakers" in the picker). WHY:
            .project-docs/decisions/2026-11-21-on-device-everywhere.md
       Soniox Stop: drain all captured audio -> 200ms PCM silence -> explicit
       finalize + text EOF. A final <fin> acknowledgement completes the take;
       finished=true also completes it. The 10s watchdog remains the backstop.
       -> cleanup (PostProcessor, route of dropSmartCleanup):
            OpenRouter, OpenAI or Anthropic with the user's key / a custom OpenAI-compatible
            server (Ollama, LM Studio, vLLM) through DirectLLMRouteResolver.
            Processing and Retry use the last mode selected before Stop.
            Outside an Edit repeat, Fast bypasses AI text processing.
            Ordinary Smart makes one request to the
            selected cleanup model: a reserved whole-response pass marker keeps
            the transcript verbatim with plain delivery; otherwise use the edited
            message. Only text with nothing to remove, repair or structure
            should pass; fillers, repeats, errors and wrong names still edit.
            For ordinary Smart dictation on a custom server with model ID
            `Qwen4-35B-A3B` (case-insensitive), PostProcessor adds guidance on
            exact model names, literal quotes and self-corrections. It selects
            the prompt using the resolved request route. Output-language
            translation and Edit repeats keep their existing instructions.
            Translation cannot pass. Failed, empty, malformed or cancelled
            responses retain strict Retry behavior. The separate Jev/OpenAI
            Decision stage and settings row are removed; migration4 retires only
            that route, preserving all other model/provider choices and keys.
            The old feature ID remains for historical usage decoding only;
            Decision-only catalog entries stay excluded from text/agent pickers.
            WHY: .project-docs/decisions/2026-10-22-smart-editor-pass.md
            Smart failures retain the transcript in memory and show Retry with
            the original mode and target; configuration errors open Keys & models on
            the Drop Smart cleanup row.
            Full, batch-recovered and partial transcripts use the same rule.
            In both modes DropPunctuationSpacing then removes an ordinary
            space a provider left before closing punctuation ("word ?"),
            also right after inline code, never inside Markdown code and
            never attaching a mark to a link the system detector finds (it
            would change the address) and never editing an explicit Markdown
            destination; a result that changes any detected destination is
            discarded.
            A new take discards the old retry. The island observes persisted
            mode changes from every control. The cleanup provider mark appears
            only during Smart processing. Insertion hides the Drop wing in the
            notch and Edge. The take keeps hover priority until delivery ends. WHY:
            .project-docs/decisions/2026-10-19-strict-drop-modes.md
       Smart's editor returns a ready text: it removes fillers, stumbles and
       repeats, keeps the final version of a self-correction, rewrites heavy
       spoken sentences and lays long text out in paragraphs and plain lists,
       in the author's voice. Every fact, condition, number and degree of
       certainty stays and nothing is added; it is not a summary. Nested
       requests stay requests; known names are always corrected. The prompt
       does not change selected routes. WHY:
       .project-docs/decisions/2026-11-20-smart-ready-text.md
       The ordinary cleanup request carries Whytap's instructions, the target app's
       name, the language and mode hints and the transcript; no text of the
       target window is read or sent, with no setting to add it. WHY:
       .project-docs/decisions/2026-11-22-smart-no-window-context.md
       PostProcessor includes the user's Vocab list as spelling hints in
       Smart cleanup and both DropEditRequest prompts (general and
       correction-only), including Edit in Fast. It omits empty lists.
       The selected text model receives these hints independently of the
       speech provider's vocabulary limits.
       SmartFormattingProfile selects destination syntax from app identity and
       the focused element's AX role and document URL, read on this Mac by
       SmartFormattingMetadataReader (1.5s deadline) and never sent.
       Markdown editors/recognized web composers use a fixed syntax subset;
       IDEs require a real Markdown file, and single-line/unknown fields stay plain.
       Slack/Telegram use local RTF + semantic HTML + plain clipboard fallback;
       code/URLs survive filler stripping and every flavor is restored after
       paste. Fast and clean-Decision editor bypass stay unchanged. WHY:
       .project-docs/decisions/2026-10-21-smart-destination-formatting.md
       Smart uses the lowest supported OpenRouter reasoning effort (or off
       when optional), discovered from the cached model catalog, and asks
       OpenRouter to sort providers of the selected model by throughput. Meeting
       summaries and custom endpoints retain their own defaults. The
       formatting metadata read has a 1.5s caller deadline. Diagnostics stay in local os_log and contain
       timings/counts/IDs only. WHY: docs/decisions/2026-09-07-smart-latency.md
       On the direct Anthropic and OpenAI routes Smart (client profile .smart)
       sends the least reasoning the chosen model accepts (SmartDirectReasoning:
       Anthropic output_config.effort low, plus thinking between_tools on
       Claude Sonnet 5.5 or disabled on Haiku 5.5 and Sonnet 5; OpenAI
       reasoning_effort none, minimal or low by model). A model outside the
       tables gets no field; when a request with a field is refused with HTTP
       400 (or 422 on Anthropic), it is repeated once without the field, and
       only if that repeat returns a valid answer is the model left without
       the field until relaunch.
       Translation, meetings, OpenRouter and custom servers are unchanged. The
       cleanup timing lines (category cleanup-llm, "drop processing ok",
       "drop turn ... completed") are logged at the default level so the system
       log keeps them; each Smart or translation request that got an HTTP
       response writes one cleanup line from one structure
       (CleanupDiagnostics). The saved model name
       itself is never logged (CleanupDiagnosticModel): Anthropic and OpenAI lines carry one of a
       fixed list of published family names, OpenRouter lines an ID its own
       catalog lists; any other saved name is "other" and a user's own server
       "custom". WHY:
       .project-docs/decisions/2026-11-24-smart-minimal-reasoning.md
       -> AutoPasteEngine.paste: before reading bytes, check the board and
            every item for com.apple.is-remote-clipboard. For a remote copy,
            keep the clipboard intact and insert plain text in the original
            app. ChatGPT (com.openai.codex) and Dia (company.thebrowser.dia)
            receive Unicode events addressed to their PID. For Dia, bind
            the focused editor and check it before every chunk so switching
            tabs stops delivery. Other editors use AXSelectedText. Choose one method
            before insertion. If no text was posted, a refusal can offer Retry.
            After a partial Unicode post, save the full take in History → Drop
            and report partial delivery without replaying text or audio.
            A remote copy arriving during restore ends Drop's claim. Agent
            selection fallback, Shot text copy and History multi-paste share
            the same snapshot guard and leave remote copies untouched.
            docs/decisions/2026-12-16-drop-remote-clipboard.md
            docs/decisions/2026-12-17-clipboard-and-drop-retry.md
       -> Local clipboard: snapshot the clipboard -> pasteboard write
            (promised data + org.nspasteboard.TransientType marker,
            PromisedPasteboardPayload) -> Post Event preflight -> wait for
            modifiers released -> restore target focus -> settle ->
            CGEvent Cmd+V (4-event sequence) -> return. For ordinary Drop,
            two consecutive checks that the live target is already frontmost
            let AutoPasteEngine skip the 80 ms activation delay. The separate
            80 ms wait for the pasteboard remains. Drop owns only the
            generation its write produced (a clipboard claim): newer content
            before Cmd+V stops the paste (false) and is never restored over;
            a remembered target (fixed when the paste starts) that loses
            focus during the non-blocking settle stops it too. Realtime
            Drop can shorten the 80 ms publication wait to 40 ms for
            plain text advertised on the owned generation, with the live
            target already in front and no modifier wait. Edit and rich
            text retain 80 ms. In both paths,
            ownership plus the frontmost recipient are rechecked between
            Command-down and V-down in a fixed order, recipient last (V is
            never sent otherwise; the remaining microsecond window is an
            accepted residual, see the decision). A live
            target that is not in front (lost focus or refused activation)
            or a clipboard change stops the take as a retryable refusal:
            "Couldn't paste — app not in front / clipboard changed" with
            Retry pasting the kept text to the take's own target
            (DropPasteRetry, also for a refused Fast raw partial); only a missing or
            quit target pastes where focus is. Quit stops
            every Drop paste that began before it. The clipboard comes back
            asynchronously 150 ms after the last read of the dictation after
            Cmd+V, or after 2 s without one. Drop pastes run one at a time;
            a newer take waits for the previous target's read (or its
            fallback) and inherits the snapshot. A Whytap round trip
            (selection capture, failed Shot text copy) that writes the
            dictation back is recognised by content and adopted; Whytap's
            own snapshot reads are not counted as the target's. Quitting
            restores at once, before or after Cmd+V. A fixed 120 ms delay
            lost the race against busy Chromium/Electron renderers. WHY:
            .project-docs/decisions/2026-11-27-drop-paste-restore-on-read.md
       A take that starts with the keyboard in one of Whytap's own native text
            editors (the floating Translate input, Settings fields) remembers
            that editor (AutoPasteEngine.rememberDropTarget, DropLocalEditor)
            and inserts the final text into its selection: no clipboard, no
            Cmd+V, and Smart stays plain without Accessibility context from the
            frontmost app. Delivery, batch recovery, the raw partial and Retry
            share it. An active take keeps its original hover editor mounted.
            If the editor loses focus, Drop saves the result or recovered
            partial in History and shows the delivery status. WHY:
            .project-docs/decisions/2026-11-18-drop-into-whytap-editors.md
       If opening the provider connection fails after the microphone starts,
            Drop keeps capturing through release and the last audio chunk.
            If the connection breaks during speech, DirectProviderStreamingSession
            stops forwarding audio and waits for StreamingAudioEngine.captureEnd.
            The engine flushes the release tail and final partial chunk once
            before closing that stream, even if a WebSocket send is stuck.
            After a stream failure, Drop tries batch recovery over the retained
            PCM through `BatchTranscribing` (BatchRecoveryDeadline, 30s).
            The fallback recorder's WAV uses the same batch recovery path.
            A failed or timed-out request keeps that audio in memory and shows
            .deliveryFailed with Retry and Close. Neither Fast nor Smart
            delivers a live fragment on that path. Retry reuses the recording
            and keeps it through further errors. A supported route remains
            retryable while its key, model or original server URL is unavailable.
            DropTake holds one pending step (audio, processing or paste).
            Sleep retires old callbacks and keeps a parked Retry. Each new
            take clears all pending work. Each batch attempt checks its
            generation and the original server URL before selecting a route.
            An unsupported route or successful empty result can still use
            available live text. Close discards the failed take's retained
            audio/text and paste target only while terminal (never during Retry
            or a new recording). A new take also discards it. The failure face
            hugs the measured message and both controls up to its width cap;
            native measured down/up targets keep Retry and Close separate even
            with the hover drawer closed. Empty batch = silence, not offline. Production binds
            `ProviderBatchTranscriber` (Streaming/BYOK/) for the batch rung,
            Retry, the recorder fallback and agent batch voice: the whole
            take goes to the provider of the feature that led it (Drop Fast
            or Drop Smart; agent batch voice: Agent voice) in Settings ->
            Keys & models, with that provider's own Keychain key and its
            recorded model from the built-in registry (Soniox file API, Deepgram
            pre-recorded, ElevenLabs speech-to-text, self-hosted
            /v1/audio/transcriptions over https), with the realtime
            request's language choices. No route for the feature, no key for its
            provider, no recorded model for it, or a server URL without a
            host = unavailable, never another provider. Soniox polling stops after
            30s; its file, then its job, are deleted after every outcome.
            WHY:
            docs/decisions/2026-12-21-drop-open-failure.md,
            docs/decisions/2026-12-18-drop-audio-retry.md,
            docs/decisions/2026-07-26-empty-batch-is-silence-not-offline.md,
            docs/decisions/2026-06-24-deliveryfailed-escapable-and-retry-robust.md,
            .project-docs/decisions/2026-10-18-provider-batch-transcription.md
       A provider's refusal of the batch rung or of Retry is named instead
            of "offline": ProviderFailure reads only the status code, the
            error kind or one of three ElevenLabs refusal codes (401 key
            refused, missing permission, 402 or quota out of credit, 403
            refused, 429 busy, 5xx or an unfinished job or a timeout not
            responding, no route to the network no connection). It is applied
            only when the take ends undelivered: the failure face shows
            "<Provider> refused the key" and the like. A refused key,
            missing permission or empty balance also marks the key's tile and
            the feature row (KeyStatusStore) and opens Keys & models on the
            take's row once per take; a 403 is shown but not recorded against
            the key. The audio stays for Retry. A later dictation that works
            forgets the mark; the free key check on opening Settings does not
            clear it with a mere "limited". Saving an ElevenLabs key whose
            account endpoint answers missing_permissions asks the
            speech-to-text endpoint with a second of silence: only a named
            missing_permissions there is "No Speech to Text access on this
            key" (not saved), a named quota is out of credit, an unexplained
            401 leaves the key "limited". The key form's notice shows the
            reason a key was not saved. WHY:
            .project-docs/decisions/2026-11-19-provider-failure-reasons.md
       Transcript join (BYOKTranscriptJoin): Soniox tokens carry their own
            spaces = verbatim join; word-level providers = word-boundary join.
            WHY: docs/decisions/2026-07-22-hub-token-join-and-batch-recovery-deadline.md

Edit after Drop:
  DropEditPreferences is opt-in. AppDelegate captures a DropEditTarget
  before paste. DropEditSession verifies the focused external field, UTF-16
  range, length and caret. A second Drop starting within ten seconds claims
  that insertion for the duration of recording.
  DropEditLive can use a partial after 350 ms of stable words and quiet
  audio, or a sentence that has stayed complete for 350 ms while its
  successor changes. With sustained noise, unchanged words qualify after
  700 ms. Case, spacing and trailing punctuation do not restart the timer.
  Recording continues during inference. A temporary retraction blocks the
  write but retains the request if those words return. A stable correction
  supersedes it. Only a confirmed change advances the draft. A failed
  first command with a nonempty transcript produces a local notice.
  The model can edit, append, do both or leave the draft alone. A completed
  acknowledgement advances the speech cursor. A wait retains the unfinished
  phrase. DropEditSpeechProgress checks overlaps in rolling local previews.
  Stop waits for the matching request. Unprocessed words in the final
  transcript can start one last decision. When a local field check blocks
  the request or its answer, keep the unsent words or the received answer
  until the same field, draft and caret verify during recording or at Stop.
  A field refusal, unanswered request or final wait leaves the last
  verified draft in History. Save the remaining speech separately when its
  prefix matches, including after an acknowledgement. Link the notice to
  the exact remaining row. A revised prefix leaves only the verified draft
  available for review. A History failure keeps the text for a save-only Retry.
  DropEditRecovery resolves retained audio on the original speech route
  before closing the draft. Only a proven continuation qualifies for a
  further edit. Manual audio Retry on a closed Edit only recovers speech
  into History. The closed context keeps a complete preview through failed
  attempts. An empty batch uses it only for History. A nonempty batch
  takes precedence. Only a verified new insertion can use ordinary delivery.
  Escape cancels the pending answer and restores the verified original.
  Edit and Agent share one monitor. The visible answer regains the next
  press when Edit releases it, including during a cancellation key-up.
  WHY: docs/decisions/2026-12-24-continuous-drop-edit.md
  The same Drop speech route handles both takes. PostProcessor.processRepeat
  sends the verified draft and new speech once to dropEdit, including
  in Fast. Choose Edit under Keys & models → Models → Advanced. Migration
  version 5 copies the former Smart destination once, including any pinned
  provider. After that, changing Smart or clearing Edit cannot redirect
  a repeat. Usage, errors and model refusals belong to Edit.
  DropEditRequest validates edit, append or both. It applies unique,
  non-overlapping replacements locally and filters only new speech.
  DropEditSpeech repairs repeated Cyrillic starts and comma-delimited
  hesitation sounds in the new speech before the request. Fast append,
  Fast both validation and Smart pass use the same repaired words. The
  take keeps the unmodified transcript for History and Retry. A standalone
  Russian request to correct the message limits the reply to edit patches.
  Politeness and comma placement do not change this policy. The local
  drop-edit log joins model decisions and delivery outcomes by turn UUID.
  The following Retry behavior applies to the earlier final-only workflow.
  Live recording supersedes it and never retries a closed edit.
  It records the action even if validation rejects it. A new draft or a
  cached result can go straight to delivery without another decision.
  Edit asks for a single JSON array after the destination formatting rules.
  It accepts one enclosing JSON or unlabelled Markdown fence and escapes
  literal line breaks and tabs inside JSON strings locally. The complete
  array still has to pass every action and patch check. A JSON parse error
  counts as an unclear reply and leaves the draft unchanged.
  An incompatible answer takes the existing Retry path. Other repeats
  let the model distinguish a spoken reversal from a request to the
  recipient. WHY: docs/decisions/2026-12-19-drop-edit.md
  Append pastes only the suffix. Edit and both use a single native paste
  over the verified range. AutoPasteEngine checks the selection at
  PID-targeted V-down and never restores focus for a repeat. Confirmation
  rebinds the updated draft for ten seconds. Agent shortcuts stay independent.
  DropEditTarget rechecks an ambiguous trailing blank paragraph on the
  next AX poll before pinning the length for Edit. DropEditSession
  publishes eligibility while the verified draft matches.
  IslandAgentFlowStore combines it with the current Drop binding and
  gesture for the passive Edit hint in the idle island.
  A pending append may wait briefly for the original AX length at Stop
  and just before posting, while the original field and caret stay in
  place. The entire draft must still match before any write.
  Recheck transient AX reads before inference. A stable blank in the same
  composer that held only this Drop starts a new draft with the ordinary
  Fast or Smart policy. Recheck that exact blank before writing.
  A short addition at the verified end of this field can also settle
  before the first request. Spaces and line breaks stay local while the
  previous dictated text remains eligible for Edit. Other typing starts
  a fresh insertion at the verified caret. Check the original fragment,
  typed tail, focus, window when available, and caret again at delivery.
  Never rebind a pending answer or Retry to text typed later.
  WHY: docs/decisions/2026-12-22-drop-manual-continuation.md
  Retry retains the transcript and any prepared result until the first
  possible write. An unconfirmed write is never replayed. A protected
  clipboard can use direct insertion in the bound field. The Codex composer
  and Dia use targeted Unicode events with a verified prefix between append chunks.
  For the first Drop, log the Edit verification result separately from
  posting the input. A confirmed insertion can offer Edit. A missing target,
  unavailable route or unconfirmed insertion cannot.
  A destructive Unicode replacement must fit one event. If the entire
  draft is too long, DropEditTarget can select the verified changed span
  and send just that correction. It verifies the whole result before
  moving a mid-draft caret back to the end of the dictated range.
  DropEditLayout measures grapheme positions through Accessibility, using
  adjacent insertion positions when needed. If the editor reports empty
  bounds, DropEditTarget can map geometry to verified static text inside
  the editor. When Chromium exposes only the text and paragraph frames,
  fit Core Text rows to both. Keep a preceding line's dimensions before
  paste so its letters stay outside the overlay. Only the original field
  handles selection and replacement. Long or slow ranges use a bounded
  line layout. A short-lived measurement of the previous Drop's last
  row lets the next Drop start partway across a wrapped paragraph.
  An Edit append remeasures the full draft. Prefer the earlier font
  and spacing when they still fit the new frames. Chromium can round
  ascent and descent separately, so check both possible font sizes
  against the line advance and measured width. Account for hanging
  spaces at soft wraps, relative letter spacing and browser zoom.
  Keep leading separators in layout and start the stroke at the first
  visible character. An empty paragraph can supply the line
  advance before the very first paste scrolls. A short typed gap between
  verified end positions can advance the measured tail locally without
  extending the edit. Text marker lengths can confirm the end of a new
  paragraph even when the editor counts an extra separator.
  WHY: docs/decisions/2026-12-22-drop-edit-lines.md
  A missed AX focus response can hide the hint without revoking its
  original deadline. Recheck the same field, caret and exact text before
  starting the repeat. A different field ends the offer. Reconcile block
  separators only when the editor and every paragraph prove their lengths.
  Measure adjacent text nodes in order. Reuse row positions while scrolling,
  clipping to the field. When Chromium clips both edges, DropEditScroll
  tracks wheel movement over that field and realigns to visible edges.
  WHY: docs/decisions/2026-12-26-drop-edit-scroll.md
  DropEditGlow tracks the editor and preserves the sweep during reflow.
  During a continuous Edit, the highlight follows confirmation without
  delaying delivery. The final-only path can also animate before the paste.
  DropEditSilkDiff compares old and new words after the reply. DropEditSilk
  contracts the old strokes, then opens and fades changed strokes after
  remeasuring the confirmed insertion. The native editor owns all letters.
  Keep the measured line spacing when it fits both paragraph height and
  text width. Recheck the position after the last Accessibility reads
  before drawing or contracting a stroke.
  WHY: docs/decisions/2026-12-19-drop-edit.md

Live text in the recording wing (Drop and agent voice):
  IslandLiveTextTicker draws the provider's live transcript instead of a plain
  Text. LiveTextPacer reveals it at the speaker's rate, holding a reserve
  sized from the observed gap between batches so the line does not stop, and
  no character waits more than 1.4 s after delivery (current before smooth).
  Only the advancing edge gathers from 14 grains over 0.35 s. Visible
  corrections are solid. Unchanged runs keep their reveal times, including
  when a correction and new speech arrive together. A returning truncated
  prefix restores its visible text. A rewrite of visible text glides the line
  as two rigid pieces (before and after the change), never stretching it.
  A snapshot that changes revealed text waits 0.35 s and the newest one is
  shown in one step; new words at the end, and a change of only the last two
  revealed characters or closing marks, are not delayed. Any provider. WHY:
  .project-docs/decisions/2026-11-19-live-text-rewrite-hold.md
  The scroll position only moves forward for text that stays on screen: a
  shorter rewrite (ElevenLabs removes repeated words and false starts) keeps
  the text before it in place and leaves free space at the right edge. WHY:
  .project-docs/decisions/2026-11-21-live-text-forward-only.md
  LiveTextStabilizer first decides which snapshots the line shows at all. It
  compares each one with the text on screen word by word: words after the
  last common word are shown at once and replace the live guess after it; a
  snapshot that only ends earlier is not shown; a change before that word (or
  a shorter phrase) is shown in one step after the provider has kept that
  same change for 1.5 s. Text delivered but not revealed yet follows the
  newest snapshot. The plain line (IslandPlainLiveText) uses the same rule.
  ElevenLabs scribe_v3_live alternates between readings of a phrase for a
  second or two. Display only: paste and auto-stop read the provider's
  text. Any provider. WHY:
  .project-docs/decisions/2026-11-23-live-text-stable-display.md
  Soniox publishes the complete live snapshot once per token frame.
  WHY: .project-docs/decisions/2026-11-15-live-text-rewrites.md
  A face rebuilt mid-take shows its text at once; text revealed past its
  deadline is solid at once. Reduce Motion, right-to-left scripts and scripts
  that join across characters (canDrawPerCharacter) keep the plain Text.
  The recording face starts compact for listening. The capsule and hit zone
  follow the revealed glyph width frame by frame and hold their widest extent
  through pauses and shorter revisions. The ticker scrolls within a fixed
  viewport after reaching the cap. Glyphs and particles use a 1 pt right inset.
  Display only: paste and auto-stop still use the provider's text. WHY:
  .project-docs/decisions/2026-11-13-live-text-sand.md

Drop auto-stop (opt-in, Settings -> Features -> Drop, off by default):
  With "Stop Drop automatically" on, a Toggle Drop shortcut starts a take that
  ends by itself; a second press still stops it at once, and hold shortcuts
  are unchanged. It is an ordinary Drop take. DropAutoStopRule stops it 2 s
  after the live transcript stops changing and the microphone last heard a
  voice (9 dB above the take's quietest level; sound holds a quiet transcript
  for at most 6 s), or when no words arrive within 5 s of recording: always an ordinary stop, never a cancel, so silence pastes
  nothing and a connection lost before the first word still goes to batch
  recovery. The streaming session publishes committed finals as live text
  (Deepgram sends no partials). Only this rule ends such a take: every provider
  keeps its manual commit, because a provider commit cannot be told from
  Scribe's ~36 s segment cap (turn prediction cut takes there and was
  removed). A self-hosted server route sends no words before a commit, so the
  press starts a normal Toggle take there. The quiet period can be overridden
  through the DropAutoStopTuning default while it is calibrated (no UI yet).
  The wake word built the same day was removed. WHY:
  .project-docs/decisions/2026-11-11-drop-auto-stop.md,
  .project-docs/decisions/2026-11-12-drop-auto-stop-local-rule-only.md,
  .project-docs/decisions/2026-11-13-drop-auto-stop-voice-guard.md

Agent flow (native Whytap runtime):
  The Agent voice ticker shows the selected model author's bundled mark instead
  of the generic star; OpenRouter's hosting-provider pin does not change authorship.
  OpenAI, Anthropic, Gemini, DeepSeek, Qwen, Mistral, Cohere and Perplexity have
  prewarmed fallbacks. Unknown/Auto OpenRouter authors use the OpenRouter mark.
  One provider has one mark: an OpenAI or Anthropic account shows that same
  bundled model-author mark wherever its provider is drawn (Drop and cleanup
  tickers, Keys & models, first-run keys), never a second asset or an SF Symbol.
  A separate bounded task refreshes public OpenRouter artwork weekly with ETag,
  without keys/content/model requests; recording never waits for it. Cache I/O
  is off the main actor, failed refreshes retain usable artwork, and stale view
  loads cannot overwrite a new model. Existing geometry, breathing and reduced
  motion remain. WHY: .project-docs/decisions/2026-10-22-native-agent.md
  User -> Right Command tap (text) / hold (voice) -> RightCmdGestureMonitor
       -> voice: the same STT factory as Drop, route of agentVoice
       -> NativeAgentProvider -> direct model HTTP -> local tool -> model loop
       -> validated finish_answer object -> text and typed cards in the island
  Final answers use compact Markdown. Comparisons adapt to the
  available width, and completed answers open with the conclusion at the top.
  An ordered list keeps its first marker's number (CommonMark start), so a list
  resumed after a non-marker line such as "3–4." continues at 5, not 1.
  WHY: .project-docs/decisions/2026-11-21-structured-agent-answers.md
  Optional selection fallback sends Cmd+C only when the target app exposes an
  enabled bare Command-C menu item. Unknown/disabled Copy, focus drift or a
  Whytap key window skips it; text/voice submission continues without selection.
  No CLI installation, binary/version probe, MCP bootstrap, provider discovery,
  model catalog fetch or paid connection probe is needed to start a request.
  Settings -> Features -> Agent and Keys & models -> Models -> Advanced ->
  Agent LLM select the same model and provider. Keys & models supplies its
  saved key. Before recording or dispatch, AgentSettingsStore checks the
  selected model, tool support and credential using the same lookup as the
  request. A keyless custom server is valid. A missing voice configuration
  opens Keys & models on Agent voice or Voice search.
  OpenRouter uses
  Chat Completions (including an explicit endpoint pin without fallback),
  OpenAI uses Responses with store:false and encrypted reasoning replay, and
  Anthropic uses Messages. Custom servers use OpenAI-compatible Chat
  Completions with tools at the selected server's address, with its exact
  saved LLM name and optional key. A server route omits provider routing,
  built-in search, reasoning and service tier parameters.
  For custom servers the finish_answer schema also requires empty answer and
  insert_text strings and empty sources and actions arrays when status is done.
  Whytap checks these fields and the action receipt locally even if the server
  ignores the condition.
  AgentSettingsStore reads the local Reasoning and
  Speed choices for the exact provider and model. Explicit effort stays fixed
  across tool calls and bypasses Auto's refusal cache and retry. A Priority
  opt-in sets service_tier on supported OpenAI models and on OpenRouter with
  an automatic provider and a previously advertised Priority endpoint.
  The provider menu refreshes endpoint availability. Direct Anthropic keeps
  automatic service tiers. WHY:
  .project-docs/decisions/2026-12-19-agent-reasoning-priority.md
  In Auto the three provider routes ask for the least reasoning the model
  accepts (NativeAgentEffort, from the tables Drop Smart uses: OpenAI
  reasoning.effort none, minimal or low; Anthropic output_config.effort low
  plus thinking disabled on Claude Haiku 5.5 and Claude Sonnet 5 and
  between_tools on Claude Sonnet 5.5; OpenRouter reasoning off or the lowest
  level of its saved catalog entry). In a turn with the provider's own web
  search OpenAI minimal becomes low; Claude Sonnet 5.5 keeps between_tools
  there too (since 2026-11-26), and several finish_answer calls alone in one
  response give the first valid one; text after a search is never read as
  the answer (an end_turn without finish_answer gets the completion request);
  on a turn that ran the search, Claude's indexed citation tags (<cite
  index="1-9"> and then </cite>) are removed from the answer prose outside
  code, never from Insert or Copy; a malformed finish_answer beside a valid
  one does not fail the batch; finish_answer calls beside a pending search
  all wait for it; a direct Anthropic request carries a cache_control
  breakpoint on the system block only after an accepted request of the
  turn with the same system, tools and search tool. WHY:
  .project-docs/decisions/2026-11-26-agent-fast-search-answers.md The setting follows the request that starts the turn (after a
  refused provider search, the one without it) and is kept after the first
  accepted exchange. In Auto before that, any HTTP 400 (or OpenRouter 404 "no
  endpoints ... requested parameters") to a request that carried a reasoning
  field, except a refusal of the provider's own web search, without reading
  the error text as in Smart (so an unrelated 400 is sent once more and fails
  the same way: unbilled, no tool runs, never a second time, and the request the search
  fallback sends next is not repeated; the 404 wording must be in one
  sentence of one message), is repeated once with OpenAI low or without
  the fields, and a model whose repeat is answered keeps that until relaunch
  (on OpenRouter per pinned endpoint or Auto); apart from this and the web
  search fallback below, no model request is retried. WHY:
  .project-docs/decisions/2026-11-24-agent-minimal-reasoning.md Direct
  Anthropic and OpenAI requests allow 16,384 output tokens (or
  the catalog's lower limit, even without a context length) and
  wait up to 180 s; OpenRouter keeps 8,192 tokens and 60 s.
  A finished direct Anthropic plain-text reply (end_turn, text blocks only) is
  the answer, checked like finish_answer; cards come from its text as usual.
  A cut answer reports the output limit. WHY:
  .project-docs/decisions/2026-11-23-agent-low-effort.md Provider-native reasoning/tool items survive within
  the turn. OpenRouter continuations normalize tool arguments to JSON strings,
  preserve tool IDs and ordered reasoning_details, and omit duplicate plaintext
  reasoning. Only allowlisted provider error categories become static messages;
  raw errors stay out of output/logs. HTTP-200 error envelopes fail after any
  reported usage is recorded. Native model requests also emit local
  unified-log events (native-agent): generated turn/request IDs, timings, counts,
  tool/reasoning shape, requested effort, token usage (input, output, thinking,
  cache), status and fixed error hints only. No content, route
  strings, external IDs, keys or raw errors; search HTTP is not model traffic.
  The OS manages retention. Hints are mentions, not a proven cause.
  AppDelegate dispatches interactive requests only to NativeAgentProvider.
  AgentProviderStore accepts only .native in agent.harness.active for
  interactive requests, including on sync and restore. An existing Whytap
  Agent setup keeps its model and settings. A saved Claude Code or Codex
  choice stays inactive until the user confirms a saved model with Use
  model or selects another model. There is no provider fallback or automatic
  model substitution.
  Both setup screens use AgentModelControls for the dedicated .agent route,
  OpenRouter provider pin, Reasoning and optional Priority. The Advanced
  switch and the Speed menu in Features edit the same nativePriority value.
  The route uses supportsModelRoute validation and stays separate from
  shared LLM and speech defaults. Local setup checks the model, tool
  support, required credentials and workspace. A model selection can also
  run a provider probe.
  Interactive requests do not start a coding CLI or load its integrations.
  To-do connectors, Case registrations and external clients of the Whytap
  plugin remain independent.
  WHY: .project-docs/decisions/2026-12-23-native-only-agent.md
  Keys stay in Keychain, only in requests to their own service. No model key is
  put in child environments, argv, files or logs. The old OpenCode implementation
  and its local files remain unused for compatibility; do not delete user data.
  AgentDaemonWorkingDirectory keeps the dedicated workspace at
  Application Support/whytap/agent, with AGENTS.md memory, sessions.json and
  native-conversation.json. Read bounded memory before the first model request;
  no bootstrap scan of the home directory or source checkout. Recent context is
  at most six completed user/assistant pairs (answer text and returned card
  descriptions/destinations) and 12,000 characters, scoped
  to provider/model/endpoint and resumed within 15 minutes. Expiry stops reuse;
  the last file remains locally until replaced. An oversized latest exchange is
  shortened while retaining both ends and room for later turns. Copy-card
  payloads are excluded from supplementary memory; only their labels remain.
  Tool output, reasoning and
  screenshots are not written into this new history. The system prompt is one
  app-owned source, supplied once per request; this is not an empty context on
  every question. Old project catalogs/indexes/workspaces remain unused on disk.
  Settings -> Features -> Agent -> Connectors (AgentSourcesSection) lists
  connection status, access per connector and pending setup requests.
  The external plugin accepts
  whytap_connector_propose, also available via `whytap app propose-connector -`.
  AgentConnectorProposal stores the transport and credential names in memory.
  The user reviews the requested data and transport before Connect starts
  the command, contacts the server or grants folder access. HarnessAccessGate restricts
  whytap_connectors_list to approved Claude Code and Codex clients.
  WHY: .project-docs/decisions/2026-12-23-agent-connectors.md
  AddSourceSheet adds MCP
  servers imported from Claude Code, Claude Desktop, Cursor, Codex and VS Code
  (MCPConfigImporter, MiniTOML; read only on opening the sheet, nothing written
  back), GitHub (GitHub's remote MCP server, pasted fine-grained token or the gh
  CLI sign-in, always X-MCP-Readonly) and Jira (uvx mcp-atlassian with
  READ_ONLY_MODE) tiles, folders (FolderSource: bounded name/text search inside
  the folder through one openat/O_NOFOLLOW opener, regular files only, no hidden,
  symlinked, build or credential-like files) and custom stdio/HTTPS servers.
  SourceCredentialPolicy is the one credential rule for import, tiles, the custom
  form, previews and launch (problem / display over redacted): argv or address
  credentials are refused and masked by the same word-based test, credentials
  never go over plain http, and imports are checked against one strict entry
  shape (keys, types, one transport, enabled) and keep their full launch
  parameters or are listed with a reason. SourceSecretMask masks each source's
  known values out of every server text (results, errors, exit detail, proof,
  tool metadata) before Settings, the manifest or a model. FolderSource stores
  the folder's real path and device/inode and reaches it and every entry through
  O_NOFOLLOW descriptors. SourcesController keeps the manifest
  (Application Support/whytap/assistant/sources.json, 0600, names only),
  Keychain values (integration.<source>.<NAME>), live clients and statuses.
  MCPClient is hand-written (initialize, paginated tools/list, tools/call, ping,
  list_changed, cancelled; no sampling/elicitation/roots) over MCPStdioTransport
  (MCPProcess: NotifyProcess-style group with the parent-death guard on fd 3,
  argv without a shell, environment = allowlisted app variables + login-shell
  PATH + the source's values, never model keys; stderr tail only for a masked
  exit reason) or MCPHTTPTransport (Streamable HTTP, JSON or SSE, session and
  protocol headers, same-origin redirects only, HTTPS except loopback; static
  headers, no OAuth yet). Limits: 16 MB per message, results clipped to 24,000
  characters, reads 10 s, sends 60 s, proof 15 s, connect 20 s HTTP / 90 s stdio, idle
  stop 10 min, stop on sleep, at most three restarts in five minutes.
  The user sets access on each connector. New and previously enabled
  connectors start in Read only. Disabled connectors stay Off. Whytap
  classifies methods automatically and reapplies the active mode on
  catalog changes. MCPClient.listTools returns an epoch. A list_changed
  notice, a closed client or a new HTTP session invalidates that epoch.
  callTool checks the SourceLease, epoch and tool pin at dispatch.
  Stopping a client, changing access or credentials, or removing a
  connector revokes outstanding calls. Late answers are discarded.
  Operation-wide deadlines (MCPDeadline) and cancellation stop the actual
  stdin write, HTTP task or folder read. Whytap attempts a test read when
  a suitable tool is available.
  SourceRecord offers Ask before sending when ConnectorAction matches
  the name and input schema of a send tool on a custom or imported server.
  Chat lookup,
  search, message reads and download_media need no confirmation in this
  mode. Each send_message or send_file needs one confirmation showing the
  recipient and text or file. Bypass cannot grant it. Disabling Allow file
  edits and commands limits enabled connectors to reads.
  SourcesController.callRead checks the active connector's access again on
  every call. The Agent can use source_call for one read or source_batch
  for 2–8 independent reads across connectors. Queries to different servers
  can run concurrently. Reads sharing an MCP session are serialized.
  The Agent plans the entire batch before any connector returns content.
  Once content arrives, file tools, commands, web search, page fetches,
  screen capture and plugin operations close for the rest of the question.
  With one source the Agent may continue reading it. If that source is a
  Telegram connector with sending enabled, a confirmed send may use the
  same connector. With several sources, the Agent can only answer.
  Link cards must use addresses returned verbatim (taintedActions).
  The next question starts fresh so a later tool call cannot relay connector
  data from conversation history. Nothing in this path logs.
  WHY: .project-docs/decisions/2026-11-26-agent-sources.md,
  .project-docs/decisions/2026-12-23-agent-connectors.md
  Web search (NativeAgentWebSearch) is resolved per turn: the route provider's
  server-side tool when the model has it (Anthropic web_search_20250305 with
  max_uses 2, OpenAI Responses web_search with max_tool_calls 2 and
  web_search_call.action.sources, OpenRouter openrouter:web_search with
  max_uses 2). Without provider search the prompt asks the model to say so.
  The Anthropic catalog flag capabilities.server_tools.web_search.supported
  and known OpenAI model exclusions decide availability. The shipped agent
  leaves Tavily disabled and ignores previously stored keys and preferences.
  A 400 on the turn's first request with built-in
  search retries once on the same route without search (NativeAgentWebSearch
  .refused: the model says search is unavailable) only on tool-specific evidence
  (ErrorShape.refusesWebSearch from a bounded body read of `message` only: the
  request carried a search tool; no typed category or unrelated OpenAI code;
  a param or leading path must be the search tool's own index: its type with
  a refusal code or word, or the entry itself with the tool named as the
  refusal's subject, never one of its options or any other location; a
  message about an option, parameter, field or setting never qualifies, even
  when it names the tool; otherwise, with quoted text removed and no
  size/context wording, the tool's identifier and a refusal in one clause, or
  a message opening with an account or model policy); an ambiguous error stays
  on the route and later failures are never retried. The two-search budget is per
  turn: Anthropic's max_uses counts across its provider turn (pause_turn and
  tool_result continuations), so the tool stays unchanged there and a new
  provider turn (the app's "Continue" message) gets what is left; OpenAI
  (max_tool_calls, counting every web_search_call action) and OpenRouter
  (max_uses; engine exa except for anthropic/ models, because other native
  engines ignore max_uses and nothing else caps them before they run; a 403 on
  the first request from a workspace whose locked Server Tools policy excludes
  Exa (or any other first-request 403 there: the body is not read) retries
  once without the search tool, like a refusal) get the remainder per request, and the tool is dropped once it is spent. Any provider web work
  (an OpenAI open_page, OpenRouter usage.server_tool_use_details
  web_search_requests or tool_calls_executed without citations, Anthropic
  end_turn after a search or after a deferred web_search_tool_result)
  with no function call continues the turn; only pause_turn is replayed
  verbatim, every other continuation adds the user "Continue" message because
  current Claude models reject prefill. Anthropic's catalog capabilities decode
  independently. AgentSettingsStore.selectedWebSearchSupport feeds the
  next turn even without token limits. Anthropic server blocks, including
  encrypted_content, are replayed verbatim; pause_turn and a search without a
  function call continue the same turn (OpenAI/OpenRouter add a short user
  "Continue" message). A finish_answer beside an Anthropic search whose result
  has not arrived gets a tool result asking to wait. When finish_answer has no
  source links, up to five provider citations (then results) become link cards.
  Anthropic's estimate adds $0.01 per usage.server_tool_use.web_search_requests;
  OpenRouter's reported cost includes search; OpenAI stays unpriced.
  WHY: .project-docs/decisions/2026-11-22-agent-provider-web-search.md
  Tools cover bounded file reads/list/search, HTTPS fetch, requested screenshot,
  structured finish_answer completion and the unified Whytap plugin. The existing action preference
  agent.opencode.allowActions is preserved: Allow file edits and commands is
  on by default. Off rejects commands, file writes and in-app mutations even
  with Bypass on. In review mode NativeAgentProvider maps these calls to
  AgentActionPolicy and waits for an island decision where required. A fresh
  request ID binds approval to one call. Cancellation ends the wait. Case keeps its
  own approvals through the signed helper and scoped child PID registrations.
  Commands use a dedicated process group, 30-second deadline and bounded output;
  cancellation signals that group. Stop waiting within a bounded drain if a
  detached child holds output open, and report that it may still be running.
  Child environments exclude model keys and unrelated app descriptors and
  always carry a UTF-8 `LANG` (the app's own when it is an installed
  `.UTF-8` locale, else en_US.UTF-8): an app opened from Finder has none, and pbcopy then broke
  non-ASCII text. WHY:
  .project-docs/decisions/2026-11-20-agent-command-utf8-locale.md
  Commands run with the user's permissions. The action policy provides
  no filesystem sandbox.
  Bypass mode (`agent.bypassMode`, off by default) skips ordinary action
  cards when actions are allowed. Telegram sends always require one-time
  confirmation. Case still applies its own policy.
  The loop has bounded steps/tool calls/context, explicit failures and no automatic
  retries that could repeat side effects. Files, selections, web/tool output and
  screenshots are untrusted evidence. Never treat them as user authorization.
  WhytapCustomizationContext.promptInstructions retains Monitor/source-kit contracts.
  WHY: .project-docs/decisions/2026-10-22-native-agent.md
  AgentShortcuts handles local counts and arithmetic. The /screen command
  asks for the native capture_screen tool.
  AgentActionPolicy permits ordinary drafts and memory in the Agent
  workspace. Other file writes, commands and Whytap settings changes can
  require a PermissionPrompt card in the answer slot.
  AgentApprovalHotkeys registers ⌥Y and ⌥N only while a card is shown.
  AgentApprovalKeys samples the modifier during presentation and shares one
  immediate, single-use decision across Carbon, key-window fallback and clicks.
  AskResponseStore keeps ApprovalFeedback separate from its pending queue.
  PermissionPromptView fades out and IslandAgentWingView draws the decision
  in place of its close controls. The answer remains logically open for Escape.
  ActionResultMark in Agent/ApprovalFeedback.swift defines the glyph for Case
  and Agent decisions and completed Agent actions across Edge and the notch.
  Each caller owns its timing and placement. VoiceOver distinguishes a user's
  permission from an action the Agent has completed.
  Only a visible, unanswered request enables decision keys. New requests and
  results wait for the mark to fade. Reset cancels the timer.
  WHY: .project-docs/decisions/2026-12-13-agent-accept.md

Translation tools:
  TranslationWindowController owns two floating TranslationPanel instances.
  Translate uses TextTranslationModel and Subtitles uses LiveSubtitleModel.
  Each panel has its own presentation and hit targets. dismiss(_:) cancels
  only the selected tool. Context menus can open the other panel alongside it.
  EdgeTranslationPanels places new panels near the ring in Edge and respects
  saved subtitle positions. In Notch the defaults are centre for text and
  bottom centre for subtitles. Both layouts try to fit the second panel beside
  the first. EdgeTranslationRing shows Translate before Subtitles when both
  are visible. A click dismisses the tool shown. Other Edge commands take priority.
  In Edge, the idle language chips sit under the input on transparent space
  in the same window. EdgeTranslationLayout centers the full panel on the
  ring axis. Moving Edge leaves a manually placed editor where it is.
  An explicit Edge resize uses sidekey.translation.edgePaletteWidth, leaving
  the Notch palette width intact. The subtitle setup expands on Start once,
  then live phrases leave its frame unchanged.
  The two-row text palette submits on Return/Command-Return and shows loading
  and errors. In Edge each row clips its own glass. The transparent 8 pt gap
  and rounded corners are outside the copy target. Notch keeps
  the two bands flush. TranslationInputEditor measures its wrapped
  TextKit lines. TranslationPaletteLayout shares the visible height between
  the two independent scrollers. The floating panel follows both measurements
  within the display's visible frame, leaving live resizing to AppKit.
  Before ordering the text panel front, the controller lays out the native
  editor and makes it first responder synchronously. The empty input
  shows the hint "Type your text here"; it has no border and text mode has no
  window title bar. The idle result row holds the target chips instead of a
  placeholder: the user's languages (the chosen one white, a cross removes
  one, the last stays) and "+" to add one (TextTranslationModel.languages,
  saved as sidekey.translation.textLanguages; first launch: English and the
  Mac's language). There is no automatic direction: the last chosen target is
  restored (textTarget). The source language is never asked for: the model
  translates whatever was typed into the chosen target. For English and
  Russian targets, TranslationService sends two fixed examples before the
  actual input in the same request. Each example and the actual input start
  with “Translate into English” or “Translate into Russian” so a question
  reads as text to translate. Replies contain only the example translations.
  Other targets keep the system instruction and input alone.
  Text already in the chosen target goes to the previous choice
  (textPreviousTarget), whose chip is lit as the text is pasted or typed
  (TextTranslationModel.activeTarget;
  no click can leave a text going into its own language). The swap is
  computed from the text on every change and never saved: the saved choice
  changes only by the user's click, and a wrong guess on half-typed text
  corrects itself. TranslationLanguageDetector names the language on this Mac
  with NLLanguageRecognizer, no request, from plain words only (links and
  code are skipped), and acts only on at least three words, twelve letters
  and a confident guess. While a
  request runs the chips give way to a light fill that crosses the result band
  and returns (TranslationLoadingFill; Reduce Motion shows "Translating…").
  WHY: .project-docs/decisions/2026-11-29-translate-target-chips.md
  Drop dictated into the focused input is inserted at its selection without
  the clipboard (see Voice flow); a palette closed before the text arrives
  receives nothing. WHY:
  .project-docs/decisions/2026-11-18-drop-into-whytap-editors.md
  Escape in the input or an outside click dismisses Translate. While the
  palette is visible, pointer observers pass clicks through, ignore the subtitle
  panel and EdgeFanPanel, and pause during menus or modal interaction.
  The borderless Subtitles overlay stays visible across app changes. It has
  one dark caption box and a row of source/target language, Start/Stop and ×.
  The row stays visible when idle, hovered, using VoiceOver or when the panel
  has keyboard focus. Capture requires Start.
  It never takes keyboard focus when shown. WHY:
  .project-docs/decisions/2026-11-21-compact-subtitle-overlay.md
  The box shows phrase pairs: original (left, a fixed 38 %) and its
  translation (SteadyPairsLayout), the phrase still being heard last as a dim
  live pair. Every other pair sits on a faint band that follows the
  pair's position in the session. WHY:
  .project-docs/decisions/2026-11-21-subtitle-phrase-pairs.md
  The box fills the panel (less a 10 pt transparent margin for its shadow),
  so its size depends only on the panel, never on what it shows: the
  controls row above the caption when stopped, the caption alone while
  running (controls overlay the caption), a hint before the first session. The audio
  permissions link sits inside the caption. The user drags the box anywhere
  and resizes it by any edge or corner. The overlay shares PanelResizeHandle,
  PanelResize and PanelResizeHint with the detached task list. The grip covers
  the shadow margin plus 11 pt inside the box and extends 26 pt along each
  adjoining edge at corners. The panel dispatches moves and drags through
  SubtitleOverlayFrameTracker, giving controls priority. Its active-always
  tracking area selects the system cursor and draws a short stroke inside the
  hovered edge even when a different application has focus. The stroke brightens
  during a resize and ignores clicks. The frame is saved after each move or resize
  (sidekey.translation.subtitleFrame: the display's UUID and the frame
  relative to its visible frame) and restored at the same place on that
  display, clamped to it; when that display is gone, the saved size returns
  at the bottom centre of the island's display. The fix buttons (Open Keys &
  models, Open audio permissions) act on the first click through the panel's
  sendEvent, like Stop; a Control-click is always the context menu's. A scroll over the box
  scrolls the caption back (SubtitleCaptionScroll): it then anchors to the
  pair at its top, new pairs arrive below without moving it, a bottom fade
  and "Latest" show, and scrolling to the newest pair or Latest follows
  again, also when the newest pair is already in view. A session keeps 200
  pairs (SubtitleCaption.historyPairs); following lays out at least 24 and
  enough to fill the caption's height, so every pair is in view or above it.
  A scroll reads the rows' placement at the caption's on-screen size, not a
  measurement pass's; Clear, a new session or mode drop it. WHY:
  .project-docs/decisions/2026-11-25-subtitle-overlay-move-resize-scroll.md
  The live pair
  settles in place under LiveSubtitleModel.liveID; with OpenAI its original
  shows only up to the audio position its translation has reached (and its
  first sentence end; Soniox shows it as heard, below), and
  SubtitleSpeechPairer.showLive remembers what the row showed, so
  the settled pair keeps at least that much of both streams through any cut. A column is at most SteadyPairsLayout.columnCap high and shows its
  newest lines (NewestLinesColumn), so a long original never hides its
  translation; older lines leave at the top behind a fade, a line at a time. On hover
  the controls cover the caption's top instead of resizing it, so Stop and ×
  never move; their clicks go through the panel's sendEvent
  (SubtitleOverlayHitTargets, below), since FirstClickHostingView's
  acceptsFirstMouse does not reach SwiftUI on an inactive app. The box blurs what is under it (behind-window HUD material, 45 %
  black tint). WHY: .project-docs/decisions/2026-11-23-subtitle-steady-overlay.md
  Subtitles run on Soniox stt-rt-v6 one-way live translation
  (SonioxRealtimeTranslateAdapter: original and translation in one WebSocket,
  a translation placed at its original's end_ms; each frame is one .update
  applied whole before the caption is published; the live row shows the
  original as heard from non-final tokens (.sourcePreview), past sentences
  still waiting for translation, and a frame's translated subwords as one
  whole .translationPiece; target-language text keeps word-boundary
  handling; pairs hold final words only. WHY:
  .project-docs/decisions/2026-11-25-subtitle-soniox-live-original.md) whenever
  the Soniox key Drop uses can be read, and on OpenAI gpt-realtime-translate
  only without it (SubtitleAudioTranslate.engine). Keys & models -> Models
  -> Subtitles is an ordinary row whose model is preselected by the key:
  "Soniox · stt-rt-v6" or "OpenAI · gpt-realtime-translate"; no switch,
  engine, Speech or LLM choice. Without either key the card has the usual
  setup contour, its menu adds "Add a Soniox key…", it counts as a feature
  without a model, and Start names the missing key and opens Keys & models
  (no system audio is captured). WHY:
  .project-docs/decisions/2026-11-25-subtitle-soniox-engine.md A session
  stops itself after 60 minutes like Stop (LiveSubtitleModel.maxSessionDuration,
  no UI), so a forgotten one cannot run up the user's OpenAI bill. The subtitlesAudio/subtitlesTranslation features are retired
  like Decision: their IDs stay for Costs and history, saved routes are
  ignored and kept for a rollback build. The owner chose this on 2026-11-22
  (three users, all aware), an exception to keeping saved audio routes. WHY:
  .project-docs/decisions/2026-11-22-subtitle-audio-translate-slot.md
  Subtitles capture the system mix at 24 kHz, low-passed before resampling
  (SystemAudioAntiAliasFilter; Meeting Notes keep 16 kHz), WHY:
  .project-docs/decisions/2026-11-23-subtitle-realtime-audio.md.
  OpenAIRealtimeTranslateAdapter streams the capture (24 kHz, 200 ms frames)
  to one session that returns the translation and, with gpt-realtime-whisper
  input transcription, the heard original. SubtitleSpeechPairer cuts the
  translation at sentence ends (SubtitleSegmenter's sentence rules), 1.2 s
  pauses or a clause past 160 characters and matches the original's
  sentence that ended (elapsed_ms) before it, plus later sentences the model
  joined: of the sentence ends heard by the cut, the one whose length (the
  session's translation-to-original ratio) and delay (the session's median)
  fit the translation best. The live pair shows whole words only (a whole
  Soniox piece at once); a held last word is shown at the first flush after 0.3 s without a following delta. × and the session button take their click in
  TranslationPanel.sendEvent from frames they measured
  (SubtitleOverlayHitTargets), like the island: a press acts only on the
  button view, action and frame it began on, while the panel shows
  (SubtitleSessionAction: Start, Cancel or Stop with its session, run by
  LiveSubtitleModel.perform only while it is still the action shown), and
  dims the button since SwiftUI never sees it; the running overlay keeps
  them 1 s after hover ends or longer for keyboard and VoiceOver access.
  The caption also exposes session-bound Cancel/Stop and Close accessibility
  actions. Stop shows the stopped box at once
  (SubtitlePhase.isRunning) while the tail settles; Start then drops it.
  Audio is sent off the main actor. A delta can publish the caption once
  80 ms have passed since the last flush, and an 80 ms timer also flushes.
  The adapter and LiveSubtitleModel log only numbers: how far
  elapsed_ms trails the audio sent. WHY:
  .project-docs/decisions/2026-11-23-subtitle-pairs-close-speed.md Refused key, no credit, busy, unsupported language and a
  dropped socket end the session with a named message; Costs estimates
  $3.06 per audio hour. WHY:
  .project-docs/decisions/2026-11-21-subtitle-speech-translation.md
  Each tool hotkey toggles only its own panel through show(_:) and dismiss(_:).
  Saved targets and secondary actions stay in the context menu. Long output
  scrolls. The panel watches clicks on the visible result and hands mouse
  events to the selectable text. Clicking or focusing the result
  and pressing Return copies it and shows Copied for one second.
  WHY: .project-docs/decisions/2026-11-24-click-to-copy-translation.md
  TextTranslationModel cancels
  edited/replaced requests and rejects late results; automatic text direction
  is RU to EN for Cyrillic input and EN to RU otherwise. Explicit targets use
  AppLanguage. LiveSubtitleModel captures only CoreAudio system audio, never
  the microphone, for the Audio translate session; typed text uses only the
  translation route. The routing store still splits a partial v1 document's
  subtitle routes in memory for rollback builds; nothing reads them now.
  Forty retained lines and a bounded audio relay stop visibly on backlog.
  Stop uses opt-in CoreAudio terminal EOF after capture
  quiescence and an IO queue barrier, then naturally drains the relay before
  provider endInput. Ordinary meeting/VAD stop keeps streams reusable; hardware
  start/stop/route restart are serialized. Closing Subtitles or pressing Cancel
  ends capture. Sleep cancels both tools. No audio/history is saved. Visible translation work
  (including unsent input) or an active session blocks app-initiated update restart. Guide: docs/translation.md. WHY:
  .project-docs/decisions/2026-10-20-translation-tools.md

Meeting Notes:
  The Recent meetings screen groups the five newest recordings by local day.
  MeetingListModel applies the limit before grouping. Its sidebar source asks
  MeetingsStore to check only those five for an untouched no-speech result
  (ready status, original title and placeholder, empty transcript). The
  committed snapshot takes precedence while files are pending. Edited notes
  and unreadable content retain the ordinary appearance. Other list callers
  read metadata only.
  History keeps the full date-grouped list. Back from a note preserves its list
  origin; the Settings Meetings entry and direct note links return to overview.
  Both use MeetingListModel and retain refresh, status and confirmed deletion.
  Load failures preserve existing rows and offer Retry.
  MeetingTaskTodo saves one explicitly chosen card through PlannerStore.editTasks.
  Both note surfaces observe the same archive for Added. A Meeting Notes source
  reference combines the meeting UUID with a digest of the task line and its
  occurrence among identical lines. TodoTree.add matches these by reference
  alone so an unrelated task with the same title stays separate.
  An inline edit saves that digest in a Markdown comment on the edited bullet.
  MeetingProtocolParser reserves those IDs before numbering duplicate lines
  and hides them from the note editor and Share. MeetingsStore.updateTask
  patches the latest note only if the original task still matches, preserving
  concurrent edits elsewhere in the note and leaving the planner untouched.
  UI rationale and behavior: docs/DESIGN.md.
  Turning Meeting Notes off hides automatic suggestions. An active recording
  keeps its island and shortcut controls. The coordinator keeps one consumer
  per event stream so turning the feature back on restores suggestions and
  actions immediately.
  MeetingsCoordinator writes a partial MeetingFinalizeManifest before capture.
  After a crash it can recover complete WAV chunks in recording order.
  Ordinary Quit flushes submitted edits from both Notes surfaces, refreshes
  the recording checkpoint and waits for the audio writer. A failed checkpoint
  leaves capture running. A failed WAV, checksum or final manifest cancels
  Quit and can be retried on the next Quit. Completed WAVs stay recoverable
  even if only the checksum failed. A microphone still awaiting
  permission cannot delay quitting. With Meeting Notes on, launch recovery
  gives an interrupted recording its first processing attempt even after 24 h.
  A failure then expires in the same pass. WHY:
  .project-docs/decisions/2026-12-21-interrupted-meetings.md
  Always-on detector (mic activity + CoreAudio system audio + FluidAudio
  Silero VAD, a separate Core ML model downloaded from Hugging Face
  on the first speech check; fires only when a recognised meeting app writes
  the mic)
       -> island nudge: Take notes / Skip (20s) -> MeetingRecorder (mic +
          system audio, 16 kHz PCM16; the system-audio tap exists only while
          recording, WHY: docs/decisions/2026-06-16-system-audio-tap-on-record-only.md)
       -> processing: BYOK processor only (routes of the meetings and
          meetingNotes features: Soniox file API with speaker-attributed
          turns and durable job/transcript checkpoint; ElevenLabs
          speech-to-text (Scribe v3) and Deepgram pre-recorded in one
          diarized request (RecordedMeetingTranscriber; a saved ElevenLabs
          Meetings route on a streaming model moves to scribe_v3 at launch);
          a user's server and On this Mac run a realtime adapter; then the LLM route the
          user chose for notes. WHY:
          .project-docs/decisions/2026-11-21-recorded-meeting-models.md).
          Speaker labels come from the provider; there is no on-device
          diarizer, so On this Mac gives a meeting without speakers. A
          Meetings route alone is enough: without a Meeting notes model (none
          chosen, or its key missing) the meeting is stored with its
          transcript and the fixed `MeetingBYOKProcessor.transcriptOnlyMarkdown`
          note ("Meeting transcript"), ready, with its audio released and a
          `meetingTranscriptAvailable` event instead of a failure. Its pane
          shows the transcript and Make notes, which writes the notes from the
          stored transcript (every part of a continued call; a continued part
          without a model adds its transcript and keeps the meeting's note).
          A Make notes failure is kept as the ready row's reason. WHY:
          .project-docs/decisions/2026-11-28-meeting-transcript-without-notes-model.md.
          Without a Meetings route, or with one that cannot transcribe and no
          notes model (including the retired Local route), the meeting is
          marked failed with `MeetingsCoordinator.processorNotConfiguredMessage`
          and its audio stays staged; a `MeetingFinalizeManifest` re-dispatches it
          later with the language captured at Stop time, for at most 24 hours
          after the last chunk. A completed job without segments or an
          explicit empty stream completion with no final words stores a
          "No speech detected" note without the LLM and releases the staged
          audio. A custom server must explicitly return an empty transcript
          with no preceding text. Missing, invalid or contradictory results,
          model errors and streams ending without words or a completion
          keep the recording for recovery.
          WHY: .project-docs/decisions/2026-10-18-silent-meetings.md,
          .project-docs/decisions/2026-10-18-remove-local-models.md
       -> MeetingsStore (local SQLite) -> native SwiftUI reader in MeetingsDetailView
  MeetingBYOKProcessor reads MeetingNoteInstructions for every notes request.
  The user can change the writing brief. The system prompt keeps the evidence
  rules and the three ordered protocol:v1 sections used by Reconnect. A blank
  section still has a heading. The reader hides empty lists and the old
  single "- None" placeholder. MeetingExportSource preserves freeform edits
  that cannot be represented by the three lists. MeetingDownload uses one
  snapshot for both previews and the file exporter. Only the HTML preview
  needs a nonpersistent WKWebView with page scripts disabled. The standalone
  file escapes note content and blocks external resources.
  A transcript is kept as soon as it exists (meeting_pending_transcripts in
  the meetings database), before the notes model is asked. When the note
  fails, the meeting is failed with fixed copy that names the cause
  (MeetingNotesFailure: missing key, refused key, out of credit, busy, not
  responding, refused model; never the provider's own text) and ends with
  "The transcript is saved". The note pane then enables the Transcript tab
  and shows Retry notes. A retry, by button or by launch recovery, reuses the
  kept transcript and never calls the speech provider again; the button
  (MeetingsCoordinator.retryNotes) runs the ordinary queued processing while
  the recording is staged and needs no recording afterwards. Delete is
  refused while notes are being written; a retry cut short by quitting goes
  back to failed on launch. After 24 hours only
  the audio is deleted: the kept transcript and Retry notes remain. Storing
  the note or deleting the meeting removes the kept copy. A Reconnect part's
  kept transcript is reused but not shown, because its meeting still shows
  the earlier note. WHY:
  .project-docs/decisions/2026-11-19-meeting-transcript-kept.md
  Delete: a finished meeting (ready or failed) has "Delete…" in its row
  context menu behind a confirmation whose default button is Cancel.
  MeetingsCoordinator.deleteMeeting removes the staged recording first (while
  its manifest exists, launch recovery would bring the meeting back), then the
  row and its note and transcript files; a meeting still processing is
  refused. The row's delete commits only after the transcript and then the
  note are gone, so a failed Delete leaves the meeting listed with its note.
  A note save that lands after Delete writes nothing (MeetingsStore.update
  checks the row first). Launch recovery frees the whole staged directory of
  a stored meeting, including a ready row whose note is missing. Remote Soniox
  resources are not cleaned by Delete. WHY:
  .project-docs/decisions/2026-10-18-delete-meeting-and-staged-audio.md
  Audio is kept only while it can still become a note. Launch and full wake
  (also with Meeting Notes off) first run releaseUnneededStagedRecordings: a
  failed recording goes 24 h after its last chunk (failedRecordingRetention;
  the meeting stays failed with recordingExpiredMessage and is never
  retried), a UUID-named directory without manifest.json 1 h after its last
  write (24 h with an undecodable manifest). An expired Reconnect part sets
  its meeting ready again when the note exists and no other part is pending.
  The active or still-starting recording, a live Reconnect part and
  recordings being processed are skipped; file work runs off the main thread.
  Restored older archives' parked recordings count as manifest-less. WHY:
  .project-docs/decisions/2026-10-22-no-retained-meeting-audio.md
  Manual start: Option M (configurable) or the Record hover tile; both
  converge in MeetingsCoordinator.toggleManualRecording(). With the
  Meeting Notes capability off, the manual start shows the nudge as an
  enable-prompt. Auto-end when the system mic is released for 3s (not before
  the 30s startup grace). Every completed call starts processing immediately;
  an auto-ended part with recorded frames remains eligible for three minutes. Any
  detector re-fire inside that window asks "Notes | Reconnect | Skip".
  A zero-frame part offers a fresh recording on the next detection. A silent
  WAV still qualifies. Older continuations with a verified empty parent can
  supply the meeting's first audio and keep their own processing receipt.
  Reconnect captures a fresh part in a separate staging directory. When it ends,
  the same meeting shows Updating… while the earlier note stays readable; only
  fresh audio is transcribed, and its findings/transcript supplement the note.
  Per-meeting processing order, durable recording receipts/content snapshots and
  versioned additions protect recovery and edits. Both Notes hosts refresh the
  selected note/transcript after the list fetch and preserve its current tab.
  An active editor defers refresh. Done coalesces edits per meeting. A write
  error or a conflicting manual edit keeps the draft on that surface until
  retry or explicit Cancel. Only automatic additions can merge over its base.
  The store locks SQLite before changing note or transcript files and retains
  their prior bytes for rollback during edits and deletion.
  Speaker labels stay scoped to each
  part. Manual Stop is final; timeout/Skip never resume recording. WHY:
  .project-docs/decisions/2026-10-20-meeting-continuations.md
  A meeting from an audio file: dragging an audio file from Finder onto the
  island makes a meeting of it. MeetingFileDropZone shows a drop area under
  the island as soon as an audio or video file starts being dragged
  anywhere, with two boxes (MeetingFileImportMode): Transcribe on the left
  (transcript only: FinalizedEvent.transcriptOnly, also kept in the staged
  manifest, makes MeetingBYOKProcessor skip the Meeting notes route and
  store the transcript-only meeting under the file's name; Make notes works
  on it as on any transcript-only meeting) and Note on the right
  (transcript and notes). The box under the file lifts and a ring breathes
  out of it, so "you can let go now" reads apart from the area merely being
  shown. A drop is answered: a file chip travels from the pointer up into
  the island, a check mark ("Added") shows in that box for 1.3 s, and the
  area is drawn up into the island (with Reduce Motion: the check mark and a fade, nothing
  travels). The area is a separate panel at the pop-up-menu level, below the
  level macOS drags at (a window above that level is never offered a drag,
  so a drop on it is lost) and below the island, on screen only during
  such a drag, and never while the island's eye is closed
  (DisplayPreferences.hideIslandHoverWidgets: no area, no drop taken); it also covers the compact island, so a drop on the island
  itself is taken for the box below that half. A drag is noticed from a global mouse-down: while the
  button stays down a 0.08 s timer watches the drag pasteboard's change
  count (mouse-dragged events are not relied on during another app's drag
  session), then reads the dragged file URLs once to tell a recording
  from anything else; nothing shows for other drags. IslandPanel's own
  mouse routing is untouched and the panel can never take
  a click. The area says "Added" only after the files' headers were
  read (MeetingsCoordinator.audioFilesRefusal); otherwise the box says
  "Not added" and why. MeetingFileImportController stages every dropped
  file at once (stageAudioFile: decoded, manifest written, so a quit or a
  restart leaves it to launch recovery; AppState.meetingImportStaging
  defers an automatic restart meanwhile), sends them to the provider one at
  a time (processStagedAudioFile) and publishes AppState.meetingImportStatus for the right-band slot
  IslandMeetingImportPill: nothing while a file is in work (the owner
  found a spinner there distracting), then a check mark and Ready, or
  Failed / No audio, for 5 s; a click on a result opens that meeting. The
  slot yields to the agent flow, the Take notes countdown and a recording,
  and is an idle blocker (B15). MeetingsCoordinator.importAudioFile lets
  MeetingAudioFileImporter decode the file on this Mac (AVAssetReader) into
  the recorder's own format, 16 kHz mono PCM16 chunk-NNN.wav files of 30 s
  in meetings-staging/<new id>/, and then enqueues it exactly like a
  recording the user stopped (enqueueFinalizedRecording): manifest, the
  Meetings provider, kept transcript, Meeting notes model, events, the
  ready notification, launch recovery and 24 h retention all apply
  unchanged. Files whose type conforms to public.audio or public.movie
  are taken: audio (WAV, AIFF, CAF, M4A/AAC, MP3, FLAC) and video (MP4,
  MOV, M4V, what Zoom, Teams, Meet and screen recorders save), as far as
  AVFoundation reads them. Of a video only the sound tracks are read (all of
  them, mixed); its picture is never decoded, copied or sent. A document or
  a folder is refused, and so are a file that does not decode (damaged, or
  a container or codec AVFoundation does not read, such as WebM or MKV), a
  video without sound, an empty file and one longer than one upload can
  carry (about 37 hours);
  nothing is staged or sent for a refused file. The meeting is dated by the
  moment of the drop, not by the file, so it is on top of the list (the
  list sorts and groups by that date); the
  file's name labels its row while it is in work or failed
  (FinalizedEvent.sourceTitle, also in the manifest), and the notes title it
  like any meeting. Speakers come from the provider as for a recording
  (which is one mixed mono channel too). It works during a recording and
  with the detector switched off; the MeetingsConfig kill switch refuses it.
  Without a Meetings route the meeting is listed as failed with
  processorNotConfiguredMessage and retried from the staged copy, like a
  recording. The file itself is only read. WHY:
  .project-docs/decisions/2026-11-30-meeting-from-audio-file.md
  A BYOK key read that fails with errSecInDarkWake (no Keychain prompt
  possible: dark wake or the lid closing) defers the meeting instead of
  failing it. Both meeting routes propagate the error. A deferred continuation
  restores its ready note or previous failure. The manifest stays for the next pass (startReady() after a full wake, or
  the next launch). WHY:
  .project-docs/decisions/2026-10-18-meeting-recovery-dark-wake.md

  Stop drains the recorder's queued input. Pause writes the mixer's unpaired
  tail before excluding paused samples. If a device switch is starting
  the microphone when Pause arrives, Resume waits for that start to finish
  and reacquires the microphone. A later Stop cancels the pending Resume.
  The microphone and system tap remain eligible for a new device after
  restart failures. Capture errors are reported without changing device or
  provider choices. The VAD skips inference when no decision stream exists.
  Meeting microphone capture keeps its quiet-input boost with a peak limiter
  and gradual gain release. Retired research capture cannot be enabled.
  WHY: .project-docs/decisions/2026-10-20-meeting-source-noise-floor.md

Case secrets manager:
  The Case drawer has a 320 pt content viewport (the outer hit band includes
  its gap) and retains the notch-derived width. Connected clients
  appear as app icons; clicking one opens that client's policy. An always-visible
  Connect button offers Whytap Agent plus installed Claude Code, Codex and Cursor,
  then grouped project scope and Accept/Bypass before registration. Outside
  clients show bundled monochrome logos. Whytap Agent shows a thin
  white ring. There is no arbitrary program picker. Legacy
  registrations stay editable. WHY:
  .project-docs/decisions/2026-11-23-case-connect-codex.md. Mode
  and project headings have thin horizontal dividers above their controls.
  Selected projects has a metadata search that preserves the full draft selection;
  All projects includes future projects, with its explanation in native help.
  Mode explanations live inside their choices, and Touch ID help belongs to Save. Codex highlights blue, Claude orange and Cursor white
  on hover/keyboard focus. The vault and access picker list starred projects
  alphabetically, then an unstarred General if present, then the remaining
  projects alphabetically. The star belongs to the project across renames.
  Search matches project and key names/descriptions,
  including empty projects and General. A matching project shows all its keys;
  key-only matches show only those keys. Results put the project with the best
  match first (equal ones keep project order); a query word starting a word of a
  project name lets the rest match that project's keys (`whytap github`); later
  words of 3+ letters tolerate one typo (`github_lan`). + Key is the first row of an
  expanded project, above its keys, and opens a separate creation field,
  including from a project search result; typing/Return in search never writes.
  The key just saved is listed first in its project, under + Key, until Case
  locks; then it takes its place by name. Navigation is white and explanations are
  short. Case has no Doppler integration or import screen.
  CaseVaultService owns the drawer’s CaseHistoryCheck.
  CaseProtectSettings shares one local, default-on preference between
  Settings → Features → Case and the service. Switching it off cancels the
  worker and banner immediately, preserving delivered Notify rows. While
  enabled with either CaseViewModel authenticated, a detached utility task
  checks the local histories listed in docs/privacy.md every 15 seconds.
  CaseHistoryLayout restricts discovery to standard directories independently
  of client registrations. Each file source has a 20,000-entry discovery
  budget. Each source processes up to 8 MiB of payload per pass.
  CaseHistoryReader checks timestamps against launch or re-enable time.
  Undated Cursor records require a new file or an append observed during
  this enabled period. Only the in-memory cursor remembers that period.
  CaseEditorHistory associates VS Code response patches with request times.
  CaseOpenCodeHistory opens SQLite read-only and rechecks recent parts
  after database or WAL changes, including in-place updates. CaseHistoryEvents
  keeps a bounded in-memory window per source to coalesce repeated event
  IDs, exact replays and mirrored Codex output across scans and unlocks.
  CaseHistoryMatcher indexes eligible values by their
  last eight bytes and verifies the entire literal in decoded message and
  output fields. It skips short values, common placeholders and key names.
  CaseHistoryCheck persists detected UUIDs alongside the switch and file
  positions, outside backup and sync. It accepts a key once across sources
  until deletion or a committed value change. CaseViewModel updates the
  glass highlight on IslandCaseSecretRow only for an unlocked session.
  IslandPanel presents at most one five-second CaseHistoryAlertPanel per
  batch below the island. The matched file determines the brand. Each
  presentation and live Screenshot Protection change copies the island's
  sharing type. Shot explicitly excludes visible protected Case banners
  by window ID.
  LocalNotificationHub exposes the in-memory Case rows only during unlock,
  outside NotifyArchive, copy actions, sound and the regular popup queue.
  No broker, MCP, CLI, input or agent path can request a check or read
  the findings. Coverage and checkpoints are documented in docs/privacy.md.
  WHY: .project-docs/decisions/2026-12-19-case-history-check.md
  All explicitly opened hover submenus survive pointer exit until Back, an
  outside click or bare Escape. The root tools grid follows ordinary hover;
  hardware brightness glances still expire. System authentication and native
  menu/file-picker interaction suspend outside dismissal. Activity/preemption
  policy remains authoritative. UI design: docs/DESIGN.md.
  The encrypted schema-3 vault has projects, descriptions and registered AI
  clients with Accept (stored as approve)/Bypass per app and project. A client's
  allowedProjectIDs is nil for all current/future projects or an explicit set
  (empty denies all). The broker filters listings/ambiguity and enforces scope
  again before value/grant release. Scope/mode changes revoke timed grants.
  Schema 2 migrates without changing existing access; older apps refuse schema 3.
  WHY: docs/decisions/2026-10-20-case-connect-and-scope.md. `Contents/Helpers/whytap`
  exposes `case ls`, `case run [-p project] [--only A,B] '<command>'` and
  `case mcp` (also served by `whytap mcp`; `WhytapCaseKit` / `WhytapCLI`). `case_list_keys(query:)`
  searches authorized key names/descriptions and project names directly; a known
  key uses `case run --only KEY` without listing projects first.
  `case_create_project` creates an empty project directly for a registered
  client with all-project access. The Case editor and the broker use the same
  main-actor vault mutation for case-insensitive uniqueness, save and publish.
  A visible duplicate returns `project_already_exists`. Clients limited to
  selected projects receive identical denials for hidden and unknown names.
  This operation never updates registrations, grants or key values.
  [Per-key Bypass](customization/app-control.md#allow-agents-to-use-specific-keys)
  starts in `IslandCaseAllowPanel` or with `case_request_allowlist` in the
  unified plugin. The broker binds exact names to visible key and project
  IDs. Only the local card can select additional recipients. Both paths
  save the reviewed sets through `CaseVaultService.grantKeyBypass` in one
  mutation at the reviewed revision. Each registration carries optional
  exceptions. Listing and command resolution include individual keys
  without expanding project operations. A command across projects needs
  unambiguous names and explicit grants for all of them.
  WHY: docs/decisions/2026-12-22-case-key-bypass.md.
  The unified plugin's `case_delete_projects` accepts exact names with
  expected counts. Only this transport can withdraw a pending review on
  cancellation or EOF. The broker always asks for one explicit decision,
  rechecks the caller and vault revision and removes the selected projects,
  values and registration references in a single mutation. Only the Case UI
  can delete General, using the same confirmation as any other project. The
  encrypted vault records explicit removal so legacy repair can still recover
  keys that need General. An empty vault accepts a new project via + Project.
  `case_open_key_form` requires a registered client and a unique exact project
  name in its current scope. The broker passes only the resolved project UUID,
  optional variable name and public description to `CaseKeyDraftPresenter`.
  An accepted draft still requires the user to unlock Case if needed, enter
  the value and save. This path cannot grant access or create a vault.
  A pinned project can open while another app has focus. Its buttons use
  IslandHoverHitBridge for the first click, scoped to the current pin and
  key. AppKit handles text entry and native Buttons retain keyboard and
  accessibility actions. Cancel discards the draft and keeps the project
  open for another key. Escape or the wing close button closes the pin.
  Once a pinned project has keys, Connect and the registered clients stay
  below its scrolling list while no form is active. The access editor takes
  the full panel height and returns to the same pin. Only a new registration
  from a pin defaults to that project alone. Existing permissions are retained.
  The app's local Unix socket broker accepts only its bundled helper by audit-token cdhash and
  dynamic validity. It validates every bundled architecture and compares the
  running peer with a valid signed slice, including x86_64 under Rosetta. It
  resolves the caller from its process ancestry; Developer ID identities
  require an Apple anchor. Unregistered known AI clients are refused; human
  requests require Touch ID. Before releasing values or creating a timed
  grant after authentication/approval, the broker revalidates the current
  caller, registration and project. Revoking or rebinding a registration
  invalidates its pending requests, including queued approvals.
  Case Accept uses a non-activating island panel with physical ⌥Y (allow once),
  ⌥N (deny) and ⌥A (temporary access). Escape can cancel a duration edit but
  never denies an ordinary key request. A key request takes precedence
  over Agent approval shortcuts. Harness connection keeps plain Y/N.
  The minutes field accepts digits only and rejects mixed pastes before
  insertion. The neutral card takes initial focus so opening a prompt
  leaves the duration unselected. WHY: docs/decisions/2026-10-21-case-approval-minutes-input.md. It keeps
  300 ms of keyboard quiet before arming and memory-only timed grants.
  A `case run` key request expires after 60 seconds on screen or five minutes
  from joining the queue, whichever comes first. Sleep and screen lock count.
  Expired prompts time out before display or any decision, including a
  temporary grant covering waiting requests. Disconnecting withdraws the
  request immediately. Only the default `resolveRun` socket read waits 305
  seconds to allow delivery of the timeout reply. Other reads and writes
  retain their defaults and explicit timeouts still take precedence.
  The temporary action includes an independent native editor
  for 1–240 minutes (default 15). The Case key capsule keeps Allow once
  above Allow all project keys and Deny. Each identifier wraps on its own
  branch above the actions. The project header opens an inert
  TextKit review of the received command. UTF-16 ranges for matching key
  names are indexed once per disclosure and shared with the line gutter.
  Timer and modifier updates preserve scroll position. Editing minutes suspends approval
  shortcuts. Return commits the edit and Escape restores its starting value.
  Invalid drafts disable timed
  approval and revert to the last valid value on blur. Explicit field focus is
  released on prompt replacement/hide. Buttons expose hover/pressed/focus and
  disabled states. Each new prompt resets its duration. Registration configures
  the client's MCP entry. The helper injects authorized values into the child command's environment and
  applies best-effort masking to stdout/stderr. Deliberately transformed
  output, files and values shorter than four bytes can expose values; this is
  protection against accidental transcript leaks, not a command sandbox.
  The broker's decrypted vault cache outlives the panel's idle lock. WHY:
  docs/decisions/2026-10-19-case-secrets-broker.md

Hover capsules and materials:
  The 2026-10-17 user correction requires hover and the compact island to have
  exactly the same width, with three smaller capsules per row. Follow the actual
  notch-derived compactWidth (310/312 pt examples), not a fixed 457 pt drawer.
  IslandHoverPanelControl.swift defaults to a 90x52 foreground capsule with a
  30 pt white icon disk with 17 pt blue symbols and a normal-case 11 pt title.
  Single words such as Calendar and Settings tighten and scale to fit one
  line. Multiword titles such as Drop Mode can still use two lines.
  No small status captions are drawn; current values remain in VoiceOver.
  Record lights its icon red with a soft glow while recording, alongside the
  existing right-wing indicator. A Smart/Fast switch (click or hotkey) animates
  only the views that change: the tile symbol replaces itself
  (`.contentTransition(.symbolEffect(.replace))`) and the right-band ON
  Smart/Fast status enters, both with `IslandDropModeControl.switchAnimation`
  (0.3 s smooth, none with Reduce Motion), never a transaction over the whole
  island (.project-docs/decisions/2026-11-28-drop-mode-switch-motion.md).
  The grid supplies each instance's exact width through
  IslandHoverControlsLayout.tileWidth(panelWidth:): (panelWidth - 24 - 16) / 3.
  User feedback on 2026-10-18 called the 24 pt disks and 12 pt symbols too small;
  larger icons retain the same capsule and text sizes.
  Historical 2.2.5 icon-refinement proof covers 101 focused tests and 18
  source-matched offscreen renders with no visible/key windows (layout/text only).
  Bundled icon assets retain their own presentation. HoverToolPresentation
  resolves state purely from mode, languages, recording and brightness:
  Fast/Smart, input Auto/language, output Smart only/Off/language,
  Recording/Not recording, and NN%/Extra (none for an unreadable display).
  Stateless navigation tools have no invented status.
  HoverLayoutStore.columns=3. Shared geometry uses 68 pt rows, a 76 pt row
  stride, 8 pt row/column gaps, 12 pt horizontal and 8 pt vertical insets.
  Default six tools occupy two rows and a 243 pt host band. At most four rows
  are visible (312 pt grid viewport); 13 tools retain 388 pt of scroll content.
  Settings stays last; persistence remains. Feature hotkeys use stable tool IDs.
  Only the assigned shortcut sets HoverPanelRequest.togglesIfOpen. IslandView
  dismisses the matching interactive panel through dismissHoverMenu, keeping
  its pin and system interaction guards. A brightness glance still opens the
  full panel. Help and Settings navigation shortcuts use performClose only for
  the matching foreground destination. Sheets and an active Notes editor keep
  their current state on repeat.
  Settings -> Features -> Hover manages the tool order and shortcuts.
  The former toolbox tab id resolves to that screen. Navigation never
  rewrites the layout or shortcuts. The per-tool Hotkey block uses
  HotkeyPreferences.assignToolShortcut and the same recording session
  as Settings -> Hotkeys.
  WHY: .project-docs/decisions/2026-11-22-toolbox-tool-hotkey.md
  Drawer, compact pill, detached inline panels and native hit zones all
  use the actual compactWidth. Hints overlay stable targets without moving them.
  History needs no drawer overhang: its 300 pt left reservation still fits a
  280 pt preview and 8 pt gap without moving the island's right/top anchors.
  Each card has one native .regular backdrop in an independent background shape
  on macOS 26+, with passive rims and foreground lenses, never child glassEffect.
  Explicit hover/press/magnetic feedback respects Reduce Motion. Older material
  fallback is unchanged. Do not show test windows over the user's work; use
  offscreen checks and state compositor limits. Historical 2.2.4 compact
  candidate passed 69 focused tests and the full 2,947-test suite (8 skipped,
  0 failures, 45.315 seconds). Eighteen actual capsule/search-layout renders cover
  310/312 pt layouts with source-hash match and no visible/key windows.
  Dark text-audit backing is test-only. These checks do not prove native glass,
  real pointer, physical input/focus or live Monitor-button behavior; production
  acceptance remains separate. Historical 2.2.3 evidence (2,947 tests: 8 skipped,
  0 failures; 21 renders) covers the earlier 139x64/457 pt layout. WHY:
  .project-docs/decisions/2026-10-17-native-hover-glass.md

Dash (stored tool identifier monitor):
  TodoHandoff.author pairs a provider (codex, claude or inbox) with a
  sessionID (UUID). A replacement without an author drops the previous
  address. HandoffBatch keeps comments, replies and approval
  with their document revision in the task. Regular lists and link reads
  exclude drafts, reply identifiers and private inbox UUIDs. Approve leaves
  task completion unchanged.
  Only Send routes a batch to its author. Codex uses the app-server queue.
  Claude Code requires the live session's local inbox socket. If the
  receiver is unavailable the user may need to retry. An uncertain
  delivery never retries automatically. A todo_update feedbackReply
  identifies the task and batch and grants no authority.
  Any client can keep a private random inbox UUID and request its own
  batches via todo_list with feedbackInbox alone (task id and inboxID).
  The macOS distributed notification com.rootwise.sidekey.taskFeedbackAvailable
  carries no data. The client listens for it or checks on reconnect.
  Whytap does not launch the client. A reply moves a queued batch to replied.
  WHY: docs/decisions/2026-12-26-file-feedback.md

  DashPresenter resolves a task's optional dashID against MonitorStore. Both
  Tasks and the picker use MonitorWindowController for one resizable document.
  DashWebView renders self-contained HTML, CSS and SVG using nonpersistent
  WebKit with page scripts off. Its isolated height observer sizes the window
  until a manual resize. Personal boards use dashID and reload the saved
  JSON while open. A separate TodoHandoff belongs to the Planner task.
  DashContent resolves its UUID against the current archive without reading
  the personal directory. An HTML-only file fills the web view.
  For mixed files a shadow root isolates the authored layout above the
  escaped summary and optional checks in a single offline document.
  Task lists expose links. An exact dashLink selects just one
  attachment, including in History. A removed attachment stays unavailable.
  WHY: docs/decisions/2026-12-26-task-dash-links.md

  Dash registry kind is inlinePanel and HoverSlotRouter resolves
  .openPanel(.monitor). Capsule, catalog search and feature hotkeys all open
  MonitorHoverPanel in the same compact-width drawer: dashboard picker -> Server
  status or custom dashboard -> Back to picker -> Tools. The 2026-10-18 user
  clarification keeps the Dash heading and centers it precisely, using equal
  88 pt navigation/refresh slots. Do not remove the heading or grow the drawer
  with dashboard count. IslandView .controls/.monitor share
  controlsHoverPanelHeight(toolCount:): six tools give a 243 pt host band/235 pt
  content. Three tools give 167/159 pt. The picker scrolls vertically in a
  bounded LazyVStack. Long dashboard lists stay within the normal controls
  height. Keep user-facing
  dashboard choices here; setup instructions and local paths belong in the guide.
  Its compactPresentation uses vertical CPU/RAM/load/GPU metrics and one flexible
  column of custom widgets; the legacy window keeps its existing presentation.
  In both layouts, a custom snapshot with presentation "valueOnly" and one
  metric shows just its value. MonitorCustomDashboardView leaves the parent
  navigation in place. Settings still uses the snapshot's freshness.
  The view starts MonitorStore when shown and stops it on disappearance.
  Monitor and Settings decode dashboard snapshots off the main actor.
  Unchanged charts skip publication. A close, deletion or newer completed
  read invalidates older results. Deletion immediately updates the other
  stores for that folder so pending server polls can be cancelled.
  Refresh calls requestRefresh and reuses existing collectors/snapshot rendering.
  Hover launch and the legacy openMonitor callback both request inline .monitor
  with programmatic expansion. Selecting a document opens its own window.
  Every picker row, Server status included,
  has an ×. The picker rows have no context menu or chevron. The scroller sits
  in the right margin beside the cards. The row and × show hover, press and focus
  only while enabled. The × asks first
  inside the panel (a card with only the question, Cancel first, red Delete;
  a system alert opened under the island and could not be clicked). The card
  registers its buttons as IslandHoverHitBridge .modal targets and, while
  shown, the window dispatcher offers only those (Back under it takes no click). One rule
  for every board: it records the ID in
  Monitor/removed-dashboards.json,
  removes that ID's snapshot files and returns an open board to the picker; the
  store hides listed IDs, so a collector rewriting the file cannot bring it back.
  Server status is not a default board: MonitorStore.serverStatusListed is
  true only while servers.json names at least one server (or cannot be read)
  and server-status is not deleted; without it both surfaces show no row and
  an empty picker says "No dashboards yet". Whytap never writes servers.json.
  A reload that finds the polled configuration removed, emptied, unreadable
  or replaced cancels the poll in flight before it reaches SSH.
  WHY: .project-docs/decisions/2026-11-23-monitor-server-status-optional.md
  A listed server-status hides Server status and stops its SSH polling,
  cancelling a poll in flight on every live surface (an in-process notice per
  Monitor folder); an unreadable list pauses polling too.
  Collectors, their scripts and servers.json are never touched; install-dashboard
  lists the ID again, changing snapshot and list together (rollback on failure),
  and customize.py restore-dashboard <id> (server-status too) lists it again.
  Delete and install each run under an flock on Monitor/removed-dashboards.lock.
  WHY:
  .project-docs/decisions/2026-11-21-monitor-dashboard-delete.md
  Historical 2.2.6 Monitor/search proof:
  2,949 tests, 8 skipped, 0 failures (45.711 s); search-focused 9/0 (3.901 s).
  Source-matched offscreen checks cover 16 Monitor fixtures/20 current PNGs and
  40 search PNGs with no visible/key windows. Synthetic no-op stores avoid real
  collectors/user data; native glass, real pointer/focus and installed-app
  acceptance remain separate. Guide: docs/customization/dashboards.md.

Brightness inside hover:
  Brightness is an inlinePanel tool offered only from the Hover catalog and
  search; its capsule title is Display, which fits one line of the narrowest
  capsule. HoverLayoutStore.defaultSlots and saved layouts are unchanged.
  HoverSlotRouter resolves .openPanel(.brightness) to IslandBrightnessStrip:
  Back, a white capsule backlight slider, a Hold lock and an Extra switch.
  When a brightness key opens the strip, the slider takes the space of Back.
  Moving the pointer onto the strip or pressing more brightness keys preserves
  the layout chosen at opening. A status line
  appears only for a notice or unavailable brightness. The switch is the Settings MacSwitch
  at its 30x18 compact size, blue while on: the island is never the active
  app's key window, where the native switch draws its on state gray. The strip
  is 68 pt (76 pt band) and needsKeyboardFocus for its
  controls. Opened from a lower tile, the band keeps the previous height as
  transparent hover space under the top-aligned drawer until the pointer is
  over the drawer's final frame (onContinuousHover with
  IslandView.releasesHeldHoverZone): the shrinking drawer's animated frame
  still covers the held zone, and releasing there closed the drawer under a
  quick move up from the third row.
  ScreenBrightnessController follows the island display (IslandScreenResolver)
  and reads/writes its backlight through private DisplayServices (dlopen); an
  unreadable display gets a disabled slider and no switch. Showing the strip
  only reads, polling every 0.5 s while it is visible, Extra is on or Hold is awake; a pinned capsule
  refreshes its NN%/Extra VoiceOver status when hover opens. Extra exists only
  for potential EDR headroom > 1.01 and never writes the backlight. As Vivid
  does it, GammaBrightnessBoost scales the display's own transfer table by
  min(1.45, the sRGB-encoded current headroom), Vivid's measured factor on the
  same panel (white about 2.35x SDR), and BrightnessHeadroomTrigger keeps that
  headroom engaged: a click-through shielding-level 1x1 pt window in the
  display's top-right corner, hidden by a built-in display's rounded corner,
  with an rgba16Float extended-linear MTKView cleared to 2 and sharingType
  none. The display applies the table after WindowServer composites, so an app
  switch cannot dim it; the former full-screen multiply layer dimmed on every
  ⌘Tab. Nothing is written until the headroom exceeds 1.05 (none within 5 s
  ends Extra as unavailable). While the headroom first rises or returns, each
  step is followed at once; any other change applies once it holds 1.5 s.
  Without headroom the display has exactly its own table (a factor within
  0.005 of none is none) and Extra stays on; its current table, a new
  profile's included, is the one boosted when the headroom returns. A table
  already above SDR white (Vivid) or rewritten by another app is left alone
  and ends Extra with "Another app is adjusting this display."; a reset by a
  reconfiguration or profile change is boosted again, and a third reset within
  10 s counts as another app. Ending or suspending gives a table back only
  while the display still has the boosted one. BrightnessBoostFrameTimer presents a trigger
  frame every 0.2 s, strip open or not, then checks the table: without focus
  WindowServer keeps the headroom only ~0.8 s after the last frame. Frames
  pause during display sleep, system sleep and another user's session, each
  until its own end notification, and a gap over 1 s between frames restarts
  the 5 s wait for headroom and the 1.5 s hold; another user's session also gets the
  display's own table until this one is active again. Extra is a fixed boost;
  external backlight changes, including automatic brightness, battery dimming
  and native macOS controls, keep it enabled even with the strip closed.
  Readback cannot distinguish automatic changes from native manual controls.
  The first Whytap slider decrease
  or intercepted brightness-down press only ends Extra, leaving the backlight
  and slider unchanged for that whole drag or held press. The next adjustment
  lowers the backlight normally, including accessibility adjustments and fine
  key steps; outside changes
  are followed within the 0.5 s poll, after the 0.75 s write-settle window.
  Float readback round-off is ignored. Enabling Extra reads a fresh baseline;
  increasing brightness never enables it. Its switch (strip or Settings) also
  ends it, as do serious thermal state, a
  display change or lost EDR support, another app's table, a boost failure and
  quit. Ending it gives the display its own table back (ColorSync's if Quartz
  refuses it; Quartz also restores it when the process exits) and leaves the
  backlight as it is. Extra is never persisted or resumed after relaunch.
  Optional Hold brightness captures this display's current level and restores
  external changes, including native macOS controls. Whytap's slider and optional
  Brightness keys update the target; Extra's first-decrease rule stays unchanged.
  The lock beside the slider and the Settings switch share session-only state.
  Writes settle for 0.75 s, ignore differences within 0.005 and stop after three
  unmatched corrections or one rejected write. Sleep and inactive-session pauses
  are independent; no automatic writes reach an asleep display. Heat ends Hold
  and Extra; cooling does not restart them. A display change, lost readback or
  quit ends Hold; the target never transfers or persists. WHY:
  .project-docs/decisions/2026-10-28-brightness-hold.md
  Settings -> Features -> Display (DisplayBrightnessSettings, until 2026-11-26
  the Toolbox pane ToolboxDisplayPane) holds Hold brightness, Extra and
  Brightness keys without a slider; it reads the display on appear and starts
  no polling of its own. Brightness keys
  are off by default and saved. BrightnessKeyEventTap, a head-insert session
  tap for system-defined events on a SpaceHoldMonitor.TapThread, takes the
  brightness key presses from macOS, so its indicator does not show: sixteenth
  steps (Option-Shift: 64ths), two brightness-up presses at the maximum within
  1.5 s (timed when the tap sees them) turn Extra on, and each press opens the
  strip as a glance (2 s, no keyboard focus, never over another panel under
  the pointer or a focused search; a pointer reaching it holds the drawer).
  Other modifier combinations and an unadjustable display leave the keys
  with macOS; the island's eye does not (WHY:
  .project-docs/decisions/2026-11-29-eye-keeps-brightness-keys.md). A press stays with whoever got its first
  event, also across the hotkeys' rebuild; after a gap over 0.1 s or a tap
  macOS disabled, the presses in progress finish with macOS. The tap needs
  Accessibility, is reinstalled with the hotkeys and retried when the Settings
  pane appears. They are the Mac's keys, not a Whytap hotkey: no Help row.
  The battery percentage and runtime line were removed at the user's request
  on 2026-10-21 because the displayed values were unreliable. The estimator,
  IOKit battery reader and background history sampling are removed too.
  Brightness key events are never written to disk, logged or sent. WHY:
  .project-docs/decisions/2026-10-18-brightness-tool.md

Hover tool search and pointer routing:
  Search all tools searches the full catalog (titles, descriptions and aliases),
  including tools not pinned in Hover. Activation shares HoverSlotRouter and
  never changes the saved layout. Only clicking the field acquires keyboard
  focus; ordinary hover and active visual treatment leave the user's app focused.
  On macOS 26+, NSSearchField uses a custom cell drawInterior without the black
  bezel, keeping native text/search/cancel geometry; its field editor is clear.
  Its NSViewRepresentable.sizeThatFits explicitly returns the declared 30 pt
  height rather than AppKit's 24 pt intrinsic height. This keeps the native
  24 pt button rect inside the hosted field (y=4), avoiding a measured 1 pt
  overflow at the smaller height. The user-reported Monitor -> Back top slice
  was not reproduced offscreen. Live user feedback on 2026-10-18 confirmed it
  still occurs in the locally installed 2.2.6 candidate: the 30 pt fit is a
  partial correction, not a completed visual fix. Publication was stopped;
  GitHub v2.2.6 remains a draft with no publishedAt. Earlier tests/renders do not
  override this live feedback. The 2.2.7 candidate retains that 30 pt fit and the
  original searchButtonCell, setting only its isTransparent=true for the macOS 26
  glass cell. A separate NSImageView draws the public 13 pt SF loupe in a 14 pt
  square centered inside native searchButtonRect. Its hitTest returns nil and it
  is not an accessibility element. Native button identity, geometry, image,
  target/action, text/cancel and recents behavior are retained; older fallback
  and parent transitions are unchanged. Setup runs in init/layout without focus.
  Current proof: 10 focused tests/0 failures (3.933 s); final integrated full
  suite 2,953 tests, 8 skipped/0 failures (51.673 s), plus 60 source-matched
  native/transparent/explicit-glyph comparison PNGs with invisible/non-key
  windows. Exact clipping was not reproduced offscreen. On 2026-10-18 the user
  separately confirmed the loupe fully visible after installed 2.2.7 Monitor ->
  Tools. Public 2.2.7 build 1459 was published from sealed a35ca9d5778c65e9dbb861535178696c887293ee;
  independent public source/feed, both DMG hashes/signatures and read-only app
  checks passed. Do not claim a proved compositor cause.
  A translucent input lens/rim supplies the foreground surface without child
  native glass. History shares the drawer's Regular backdrop, uses translucent
  rows/hints. Its preview bubble left of the drawer is a solid dark plate with
  a hairline rim on every system (HoverPreviewPlate, the To-do and Calendar
  preview look): it lies over other apps' windows, and Regular glass turned a
  card that small light over a bright one, hiding its white text. WHY:
  .project-docs/decisions/2026-11-30-history-preview-solid-plate.md
  On macOS 14/15 History uses the drawer's legacy material like every other
  panel (History
  used to opt out and showed other windows between its rows); Reduce
  transparency gives every drawer card an opaque dark backdrop
  (IslandHoverBackdropPolicy); the macOS 14/15 backdrop has an 80% dark
  layer over its material (legacyDarkLayerOpacity). WHY:
  .project-docs/decisions/2026-11-21-history-backdrop-always.md
  Case/Vocab/Filler retain their existing transparent panels.
  Internal endEditing does not resign the key window between button down/up;
  captured activation or actual window resignation releases text-entry focus.
  Up/Down select, Return activates, Escape clears the query then releases focus.
  Result rows (IslandHoverSearchResultsList) are identified by their tool, never
  by position: a position id froze the visible rows at the first letter typed.
  While searching, the footer reads the same selected index as the one row
  highlight (hover moves it; an arrow key clears hover), the selected row has
  the VoiceOver selected trait, and an arrow key scrolls it into view. WHY:
  .project-docs/decisions/2026-11-25-hover-search-row-identity.md
  IslandHoverHitBridge measures target NSView frames at event time and clips
  results to their visible scroll viewport. NSWindow down/up must target the
  same unchanged control; drag-out, context/layout change, Escape and panel
  closure cancel activation. Drag/context/Escape cancellation keeps ownership
  of the eventual mouse-up; hiding the panel discards the sequence.
  Geometry reporters and decorative overlays never catch clicks themselves.
  The 42 pt search band and fixed overlaid shortcut hints participate in shared
  layout; hints do not shift buttons. Output language retains its Smart-mode
  requirement. In either Notch language picker the search field accepts
  Up/Down and Return. Escape clears search, leaves a group or closes the
  picker. A focused language field in the key window handles Escape before
  an open Agent answer. Leaving the field or its window returns Escape to
  the answer. Pinned approvals retain priority.
  The current language has the selected trait, separate from the
  keyboard highlight. Reduce Motion keeps a static hint and flag size. WHY:
  .project-docs/decisions/2026-10-17-hover-tool-search.md,
  .project-docs/decisions/2026-10-17-native-hover-glass.md

whytap:// links:
  CFBundleURLTypes registers the whytap scheme; AppDelegate handles kAEGetURL
  (registered in applicationWillFinishLaunching, queued until launch ends).
  DashLink handles whytap://dash/task/<UUID> for a task report and
  whytap://dash/board/<id> for a personal board. A ?task=<UUID> query requires
  that board to be attached to that task. External links to Server status
  require explicit confirmation before connecting. WhytapLink also handles
  whytap://tool/<HoverTool rawValue>, whytap://settings/<SettingsWindowTab rawValue>
  and whytap://meeting/<meeting id without dashes>. Its switches over both enums
  are exhaustive, so a new tile or tab needs a destination to compile. The enums
  are the public registry of linkable places: never rename raw values. A link
  only shows a place: inline tools open their HoverPanelRequest, navigate tools
  and tabs open Settings with setHighlight, Translate/Subtitles
  windows open idle. Drop Mode, Record and Screenshot show their own
  feature settings. Help reveals its row in Hover. Case stops at Hover
  without requesting Touch ID. Quit highlights the Quit row (Invariant 7). Unknown ids
  or kinds only wake the island; other schemes, credentials, ports, empty or
  extra segments and non-alphanumeric ids are rejected and not logged.
  whytap://hotkey/<HoverTool>?keys=option+shift+s proposes a tool hotkey: the
  key needs ⌃ or ⌥ (A-Z, 0-9, US punctuation, F1-F20), Quit is excluded and an
  unsafe or malformed request only opens Settings -> Hotkeys. Whytap's own
  dialog asks first; taken keys show a conflict and change nothing. WHY:
  .project-docs/decisions/2026-10-20-whytap-links.md,
  .project-docs/decisions/2026-10-21-whytap-link-hotkeys.md

Input language offer:
  With the input language on Auto, InputLanguageSuggestion counts delivered
  Drop takes whose transcript the system recognizer (on this Mac) reads as
  one language of the menu; short or unclear takes are ignored. Three in a
  row produce one notification card ("Dictating in Russian?"). Clicking it
  sets the input language, only while it is still Auto; ignoring it keeps
  Auto and that language is never offered again. The action is the app's own
  inputLanguageCode field, which scripts and links cannot supply. Only the
  language code, the count and the offered codes are stored. WHY:
  .project-docs/decisions/2026-11-20-input-language-suggestion.md

Vocab budget: Vocab is one list of up to 1,000 terms x 50 chars;
  VocabularyBudget trims it per request in list order: Deepgram ~450 est.
  tokens, ElevenLabs Scribe Live 50 x 20, Soniox ~7,000 tokens, OpenAI
  Realtime prompt ~800 tokens, ElevenLabs recorded keyterms unchanged, query
  terms within 8 KB encoded. VocabularyCache posts a change notification and
  an open Vocab editor reloads. WHY:
  .project-docs/decisions/2026-11-23-vocabulary-route-budget.md

Shelved data (ShelvedDropLearningData): the Vocabulary backup section still
  accepts sidekey.drop.replacements.v1 so older archives restore (restored,
  never read), and at launch and hourly the hidden calibration journal
  (drop-learning/calibration.jsonl) and its keys are deleted once calibration
  is off or 14 days old; nothing is read or collected. FillerTermsStore posts
  a change notification and every Filler editor reloads. WHY:
  .project-docs/decisions/2026-11-23-drop-learning-shelved.md

Island display selection (multi-monitor):
  IslandScreenResolver.selectDescriptor is a pure function: user preference
  (Settings -> General -> "Show island on") -> screen with a real notch ->
  primary display -> first. NSScreen.main is NEVER used (it is the key
  window's screen and moves with every click). All overlay panels position
  through currentDescriptor()/currentVisibleFrame() and follow
  selectionDidChangeNotification. WHY:
  docs/decisions/2026-07-07-island-display-selection-not-nsscreen-main.md
  The plate's top is the screen top and its height the camera band, which can
  be fractional (27.5 pt). AppKit snaps the island window outward to whole
  points, so IslandPanelFramePolicy.hostFrame sizes the hosting view to the
  actual window height (width stays as requested); a host of the requested
  height left a one-pixel line above the island. WHY:
  .project-docs/decisions/2026-11-26-island-host-fills-window-height.md

Edge placement (Settings → General → Island position)
  EdgeFanPreferences starts a new Mac on the right edge, with or without
  a camera notch. Before onboarding marks the first launch, it saves the
  initial position so a relaunch keeps Edge. An existing installation with
  no saved position keeps Notch. A saved position always wins. Switching
  to Notch remembers the last edge and its position on this Mac.
  The onboarding Tools step follows that position and points to the
  Edge light and + button, or to Hover settings in Notch mode.
  SettingsOtherView labels idle fading and display selection for the edge light.
  Show tools on hover edits the same DisplayPreferences.hideIslandHoverWidgets
  as the Notch eye, with positive wording. The idle light and ring route
  a click to the Settings action. An open drawer still owns dismissal.
  The Notch catalog is never mounted in Edge. There, .controls is a closed
  state with zero height. A shortcut checks the expansion policy before
  presenting its command, so no intermediate grid can appear. An outgoing
  command retains its own contents while fading out. EdgeFanStatus exposes
  the answer's Close action before hover. Its Esc hint uses the same
  AppState.canCloseAnswerWithEscape decision as the Notch wing and the
  keyboard handler. Voice activity owns the ring during dictation.
  EdgeCloseLabel draws the close glyph and optional Esc key for the Edge
  fan, Case, Agent and failed Drop. Each controller keeps its own action.
  EdgePresentation.displayedFan can supply a passive boundary indicator
  while an auxiliary row owns input. That row uses only the right band.
  EdgeCommandLayout reserves the voice footprint through recording and
  processing so the pinned editor stays under the pointer. The Notch keeps
  both bands and its original close controls.
  UsefulActionRow keeps typed actions and legacy links aligned while
  UsefulLinksRollingHintView cycles the selected item's shortcuts.
  IslandScreenResolver adds the optional EdgeAnchor to its selected screen.
  EdgeShortcutLabel keeps the latest measurement for each catalog title
  and remeasures a changed binding. EdgeFanControl receives per-button
  hover and press state. Pointer routing uses the layout applied to the
  host and the fan's measured frames, including hovered extents. The 4 pt
  resting light keeps a 17 pt hit radius at the boundary.
  EdgeLightReveal opens its stroke into the existing ring. The voice input
  and drag position use the same boundary point independently of the light.
  HoverLayoutStore.edgeSelection follows the Hover layout until the owner
  edits the Edge list. Restoring the same order reconnects them. EdgeFanWindow
  exposes at most five commands and keeps Stop available during recording.
  The plus stays separate. EdgeFanScroll handles wheel and trackpad input.
  EdgeFanSearch stores the query, selected tool and saved offset in memory.
  An idle hover prepares an empty native field during the 110 ms dwell.
  It stays detached until the fan opens. On a narrow top edge the editor
  gets its own row below the ring if the side margins would not fit.
  Open Edge focuses the native search field. Pointer dwell does that while
  idle. During Drop or agent work, dwell opens tools without taking focus.
  The live ring stays visible while the fan or a command uses the readout
  area. A Notch reply waits for an open editor to close before using the
  same column. WHY: docs/decisions/2026-12-25-tools-during-voice.md
  Edge backs its transparent native cell with an opaque command surface.
  The editor uses dark Aqua and a white insertion point.
  A passing hover releases focus on exit. Shortcut, typing, arrow selection
  or a field click keeps the fan open away from the pointer. Arrow keys
  traverse saved commands before typing. EdgeToolSearch indexes the same
  catalog, aliases and OCR keywords as IslandHoverToolSearch. It reads each
  word in English QWERTY and Russian keyboard layouts before tokenization.
  Titles and aliases of four or more typed characters also allow one edit
  or adjacent swap if no tool matches the whole query. Only Shot's label
  uses the matched wording. The editor keeps the original query.
  Only the search activity flag reaches AppState so a visible Agent answer
  yields Escape and UsefulLinksHotkeyController releases its arrow keys.
  Closing search releases keyboard focus. WHY: docs/decisions/2026-12-24-edge-search.md
  On any edge, a 5 pt drag or a 260 ms hold lifts a command. EdgeToolDrag
  constrains its frame to the command area. Hit testing uses the pointer
  in the original layout, even as the preview slides other commands aside.
  In a column a straight drag reaches shorter cards along the curve.
  EdgeFanPanel schedules one row at a time while the pointer holds a
  lifted command over the first or last slot of a vertical fan. The
  initial dwell allows an ordinary drop. Pointer depth sets subsequent
  delays. Leaving the slot, reaching the end or ending the drag cancels
  the task. The original grip stays valid across shorter incoming cards.
  In a single column, the drag area extends to the display edge and through
  the gaps below Search and above Add. A diagonal pass across the ring
  previews the row underneath. Releasing on the ring still cancels.
  EdgeFanWindow.moving provides the same insertion order for preview and
  release over a command or gap. Only movable entries in the saved list
  participate. Escape or an outside release restores the original page.
  The native context menu removes from Edge or opens the same
  IslandHoverHotkeyEditor as EdgeShortcutPicker through IslandHoverHitBridge.
  Neither scrolling nor reordering changes hotkey assignments.
  IslandPanel drives the nonactivating EdgeFanPanel from its existing mouse
  monitors, mirrors screenshot protection and hides it with the main panel.
  IslandView sends one EdgePresentation for the voice, meeting and drawer
  states. HoverSlotRouter maps Edge shortcuts directly to actions and
  panel modes. EdgeCommandSurface associates
  each mode with its heading, height limits and motion. EdgeCommandEntrance
  animates the complete surface once after AppKit placement. EdgeContentHeight
  reports a measurement only for the current command. EdgeLanguagePicker
  keeps the native search field and the existing language selection actions.
  EdgeCommandLayout fits the drawer, visible row and reply
  to the selected display. Its geometry drives the host and pointer routing.
  A short command can share the reply's baseline at the bottom. Row previews
  use the portion of the host visible above the Dock. History measures
  one navigation row, the list viewport and the footer together. Image rows
  use embedded thumbnails. HistoryHoverImageLoader downsamples a hovered
  original away from the main actor and falls back to the thumbnail.
  EdgePopupLayout centers measured cards on the light or ring and chooses
  the nearest free position around the fan, active answer and drawer. Only
  active input reserves the transcript strip. EdgeCommandLayout and replies
  avoid detached translation panels. EdgePopupCoordinator positions meeting, Case,
  Switch, secure input, file drop and History's Copied panels. It passes their visible frames
  to Notify and the passive EdgeFeedbackPanel. Each controller owns its
  lifetime and input. On a translation resize, the coordinator places
  companions itself only if the host did not already call follow().
  In Notch, the coordinator uses the Agent answer's
  live hit rectangle and places Meeting, Case and Switch in that order.
  Each panel retains its original frame for when the panels above it
  close. Cards touching the island keep the straight seam. Detached
  prompts round their upper corners without creating new views.
  The screen cache rebuilds its descriptors before announcing a change.
  For both hardware changes and manual placement, the host moves first
  and synchronously publishes the Agent hit zones. Open companion panels
  then use the new screen and its updated occupied areas together.
  When audio import boxes move below a request, the compact island
  and both boxes still accept files. The space between them rejects
  drops at every stage. The usual full drop area returns when the
  intervening request closes. PrivacyPreferences updates auxiliary
  window sharing modes for both local and synced changes, including
  deletion of the synced preference and approvals awaiting a decision.
  EdgeMeetingPrompt uses the deadline of the current suggestion.
  EdgeMeetingRibbon measures the choices for the selected screen, including
  a second row on narrow displays. The view, nonactivating panel and popup
  coordinator share those bounds. MeetingPillView checks
  the original suggestion again before dispatching a closing card's answer.
  EdgeSurfacePhase opens a detached card inside its final bounds.
  EdgePanelSurface draws the card rim and the speech and editor capsules.
  IslandNotificationPill shares one hover anchor between its native insets,
  visible bounds and hit testing. Notify measures replacement cards before
  layout. On a narrow display, the Notch card fits the remaining space
  including hover overflow. Built-in cards can supply a shorter second
  line while History and VoiceOver retain the original body.
  EdgeWindowArrival animates the presentation
  layer of a newly opened window. It leaves dragging, the native editor,
  focus and window placement under AppKit's control.
  EdgeInputLayout places the ring, speech viewport and the separate
  IslandAgentComposerPanel. On short Notch displays the field reduces vertical
  insets to fit the text line and placeholder. The native editor exposes the
  current Agent or Google prompt to accessibility clients.
  The visible Edge ticker owns its measurement.
  The hidden row no longer mounts a second ticker or controls input focus.
  IslandAgentFlowStore.dropFace carries the current take independently
  of the answer wing. The original host moves with the measured answer
  and only visible surfaces participate in pointer routing.
  IslandPlacementControl and the islandEdgeStyle environment value keep
  placement and Edge-specific presentation separate from Notch.
  EdgeEditLegend uses the verified Drop edit offer and actual Drop binding.
  It adds no pointer target and never mounts the Notch wing. EdgeModeReadout
  and its highlight slide together from the active side. EdgeFeedbackPanel
  prepares the hidden host when Edge becomes active and reuses it across
  switches. Only the selected symbol plays a short accent. Reduce Motion
  skips both effects. Mode and keyboard layout confirmations expire independently.
  A completed answer can use the space alongside the drawer. Composition,
  active approvals and attached prompts keep their existing input ownership.
  A visible answer takes the space normally used by transient row previews.
  See docs/DESIGN.md and docs/SPEC.md for interaction and geometry.

Playback and dictation:
  Whytap does not read player metadata or control playback in either placement.
  AppDelegate.installVolumeDuck still observes the dictation state and uses
  the system output volume. ConfigBackupRegistry.archiveEntry accepts the
  retired player Boolean in an older archive. It is excluded from capture,
  restore and sync. See docs/decisions/2026-12-23-edge-commands.md.

Hover eye ("Hide Hover"):
  DisplayPreferences.hideIslandHoverWidgets hides the automatic drawer. An
  explicit request still opens its panel. Settings -> Features Open/Edit, a
  tool's hotkey and a whytap link all set programmaticHoverPanelRequest, and a
  non-glance request with the eye on sets IslandView.explicitlyOpened. Until
  that drawer closes (Escape, outside click, the usual collapse), the pointer
  and keyboard keep it as usual (IslandView.hoverDrawerShown). The eye itself
  is unchanged; closing it again closes the panel. A brightness key's glance
  is explicit too: the keys stay intercepted with the eye on and the strip
  shows for 2 s without keyboard focus. WHY:
  .project-docs/decisions/2026-11-28-eye-hides-hover-not-explicit-panels.md,
  .project-docs/decisions/2026-11-29-eye-keeps-brightness-keys.md

Island idle-hide:
  IslandPanel connects its current agent flow to both surface sizing and
  idle blockers. Replacing the store immediately refreshes both. The app
  keeps one capability observer across full wakes. An unpaired wake renews
  the visible island's global pointer monitor. MeetingFileDropZone renews
  its global monitor on either kind of wake without interrupting a drag.
  An expanded drawer holds the island awake until dismissal. Opening History
  by shortcut clears the temporary expansion flag as soon as the drawer takes
  over, even when the pointer stays in another app. Closing the drawer starts
  a fresh idle interval once other activity ends. Pointer motion in the
  wake margin updates the last activity time. The existing timer checks
  that time and schedules only the remaining interval.
  ~20s without activity -> the compact pill fades to the bare notch (opacity
  0 + click-through; the window never moves or resizes). IslandIdleController
  with injectable clock; blockers keep it active (meeting recording, nudge,
  agent flow, drop, update pill, hover, held modifiers, programmatic
  expansion, "Updated" indicator). Wake = cursor in the pill rect + 24px, any
  of our hotkeys, or a blocker rising. Toggle "Auto-hide island" in
  Settings -> General. WHY:
  docs/decisions/2026-07-09-island-idle-hide-settings-toggle.md

Update flow (download-on-action):
  SPUUpdater (hourly, automaticallyDownloadsUpdates = FALSE) + custom
  IslandUpdateUserDriver: no Sparkle windows, everything in the island.
  Scheduled check -> "Update" pill -> hover: Download | ✕ Not now -> download
  with a CALayer spinner (IslandUpdateSpinner; SwiftUI .repeatForever would
  freeze during main-thread stalls) -> requested install + relaunch while idle
  -> "Updated" indicator for 5s on the next launch (JustUpdatedIndicator,
  one-shot marker), and the What's New window when the new version has
  something for the person (below). A meeting recording, dictation or agent activity defers the
  app-initiated relaunch into Ready with Restart / Later; returning to idle alone
  never restarts it. Ready-stage Later replies .skip, cancelling the current
  installation without permanently skipping the version. The user approved
  applying a prepared, already downloaded update on ordinary application quit,
  unless Later cancelled it. Restored downloads use the same Ready actions and
  ordinary-quit policy. This does not guarantee behavior after force quit,
  crashes, process kills or power loss. A final Sparkle delegate guard rechecks
  activity before an app-initiated relaunch. Feed = GitHub Releases
  (`BuildConfig.appcastURL`).
  ✕ only hides the Update pill until the next launch: Sparkle records no
  skipped version and the driver keeps its held reply. The Settings footer
  shows Update (or Updating… / Restart) beside the version whenever an update
  is known this session, also after ✕ or a Later; its click is the pill's own
  action, a hidden update returning as the downloading pill. WHY:
  .project-docs/decisions/2026-11-21-settings-update-button.md
  What's New: `Resources/WhatsNew.json` (bundled, never fetched) lists, per
  public version, up to five things a person will notice. The first launch of
  a newer version opens one window (WhatsNewPresenter, WhatsNewLaunch) with
  the releases since the remembered version, newest first; a version with
  `"items": []` opens nothing, a new Mac gets the onboarding instead, a Mac
  with nothing remembered sees the running version only, and the highest
  launched version is what is remembered (a rollback repeats nothing). It
  comes forward
  with the keyboard at the Settings level (above Settings) and never returns by itself; the version in
  the Settings footer reopens the list. The release script refuses a prod
  version without its entry (`scripts/whats-new.py check`). WHY:
  .project-docs/decisions/2026-11-24-whats-new-window.md
  Update/Not now and Restart/Later use measured NSWindow down/up dispatch for
  first mouse, including alongside a different open hover tool. Hovering
  the compact row reveals the actions in Edge and Notch even with hover
  widgets hidden. The row can dispatch its own measured Update or meeting
  Stop clicks while the drawer is closed. During a failed Drop in Notch,
  Stop moves next to the orb while Retry and Close keep the right band.
  Native buttons
  retain keyboard/accessibility activation and hover/pressed/focus feedback.
  A download click publishes the spinner immediately, before Sparkle reports
  its first bytes; repeated or stale clicks do not repeat the action. Moving
  off the button or changing its stage/build cancels the captured press.
  Community archives use our independent Sparkle Ed25519 signature. The app
  is signed with the Developer ID certificate of the
  team in Resources/developer-id-team.txt (team designated requirement and
  keychain partition, so TCC grants and Keychain access survive updates);
  without that file with Whytap's self-signed community certificate when
  Resources/community-signing-certificate.pem is committed, otherwise ad hoc.
  Published team builds are also Apple-notarized and stapled (app and DMG).
  Source dev builds (9999 / -dev) do not start the binary updater. WHY:
  docs/decisions/2026-10-21-notarized-releases.md,
  .project-docs/decisions/2026-10-17-community-updates.md,
  .project-docs/decisions/2026-10-19-community-signing-identity.md,
  .project-docs/decisions/2026-10-21-developer-id-team-signing.md,
  docs/decisions/2026-06-17-update-download-on-action.md,
  docs/decisions/2026-07-08-update-download-spinner-and-post-relaunch-updated-indicator.md
```

Presentation: Settings -> Keys & models has four internal tabs: API keys,
Models (the initial tab), Costs and API hints. API keys holds the provider keys (Soniox,
Deepgram, ElevenLabs, OpenRouter, OpenAI, Anthropic, and the user's
OpenAI-compatible servers) and one model per AI feature (Drop Fast, Drop
Smart, Drop Smart cleanup, Edit, Meetings, Meeting notes, Agent, Agent voice, Voice
search); Local was removed. Models come from provider catalogs plus the
built-in registry; a model outside the registry is checked with a synthetic
probe when picked or on Check now. ElevenLabs speech is Scribe v3 Live
(`scribe_v3_live`) and, for recorded audio, Scribe v3; saved ElevenLabs routes
naming Scribe v2 Realtime move to v3 Live. Startup and Settings Sync
both apply the speech upgrades for ElevenLabs, Soniox and OpenAI, including
the recorded model for Meetings. Partially unreadable documents stay intact.
Server model adoption includes the dedicated Agent route.
WHY: .project-docs/decisions/2026-11-20-elevenlabs-scribe-v3.md
The first launch migrates the old choices into per-feature routes
(AIRoutingMigration) and leaves the old UserDefaults keys untouched for
rollback. Provider assignments survive local speech model updates. WHY:
.project-docs/decisions/2026-10-19-api-and-models.md Preserve saved
processing routes: never switch where existing users send audio or text. A
retired Local choice shows "not set up" banners until the user saves a
provider. WHY: .project-docs/decisions/2026-09-10-byok-and-local-builds.md,
.project-docs/decisions/2026-10-18-remove-local-models.md
Models opens with the shared Speech and LLM rows followed by Subtitles.
The shared LLM serves Drop Smart cleanup, Edit, meeting notes and Translation.
LLMControls shows shared reasoning levels and Priority when supported.
Only Advanced exposes feature overrides. LLMFeatureSettings remembers
shared choices per provider and model on this Mac, separately from
AgentSettingsStore. Each option can inherit or explicitly override its
default, including Auto and Priority off. Unanimous old choices become
shared settings on upgrade. Different choices retain their effective values.
DirectLLMRouteResolver snapshots the current choices for each request.
TranslationService shares only the public OpenRouter reasoning catalog across
translations. Each invocation reads the current route and credential.
Key removal clears model bindings and disconnects the affected Agent only
after Keychain succeeds. A changed credential invalidates that account's
checks and catalog. Smart, Edit and Meeting Notes still return the result
of an in-flight request to its caller. Only a reply for the current route
and key can set or clear the model's Not supported status.
Supported OpenAI models and automatic OpenRouter routes with a working
Priority endpoint can send service_tier=priority. A pinned provider keeps its
normal routing. Auto preserves each feature's reasoning policy. An explicit
level uses OpenAI reasoning_effort, OpenRouter reasoning or Anthropic
output_config.effort and bypasses Auto's refusal cache and retry.
WHY: docs/decisions/2026-12-24-llm-priority.md
"Advanced · models and settings per feature" shows
the per-feature list. Drop Smart and Meetings each have one card with speech
first. APIAndModelsViewModel.advancedGroups inserts Agent LLM after Agent
voice. This keeps the speech route separate and leaves the Costs grouping
and shared choices unchanged.
WHY: .project-docs/decisions/2026-12-23-native-only-agent.md
A shared pick writes every feature route of its kind
(SharedModelKind.features): the same model where that feature's picker offers
it, Meetings the provider's recorded counterpart (scribe_v3_live → scribe_v3);
a feature it cannot serve (such as Meetings for a provider without a
recorded model) keeps its route and the row says why.
A model the feature's picker rules out is refused even where a server takes
a typed name. Rows are planned per model (ModelStatusResolver.pickerReach),
never from full picker lists. One probe per pick (a tools probe also passes
plain chat). Agent selection on a custom server requires a valid call to a
synthetic function. Its result is scoped to the server, address and exact model.
The OpenAI tools probe uses the Responses API with one function
tool, like the Agent; reasoning models such as gpt-6.2-sol refuse function
tools on Chat Completions (adapter version 2; WHY:
.project-docs/decisions/2026-11-22-openai-agent-probe-responses.md). The LLM row remembers
the selected default alongside a snapshot of provider accounts and models.
An external change invalidates the snapshot. Without a saved default,
the LLM row uses a majority or shows "Mixed" with Advanced collapsed.
Speech keeps the existing behavior. It shows the model most speech
features follow, "N custom", "N not set", or "Mixed" (Advanced opens);
re-picking asks before replacing custom models. Edit participates in the
shared LLM choice and can keep its own model. app-control get_state has a
read-only `shared`; set_model stays per feature. WHY:
.project-docs/decisions/2026-11-22-shared-model-rows.md

Costs: the local ai-usage.sqlite journal records only feature/provider/model,
request ID, time, duration, currency and expense metadata from actual runtime
calls. Historical routes are captured before sending; switching models does not
rewrite past usage. The total leads the table. Only used feature groups appear for the
selected local-date period; hover anywhere on a row, a click or keyboard focus
reveals its models. One Price column
retains explicit USD and ElevenLabs credit units, both when mixed. Each visit
starts at This month; matching neutral From/To controls open a dismissing native
calendar. No permanent bottom explanation or sticky text-segment highlight.
For LLM Chat Completions, group confirmed Standard and Priority responses
separately under each feature. OpenRouter reports the inclusive cost. OpenAI
text estimates use the returned tier, model, input and output usage and cache
details. The same rate table supplies the supported Priority model IDs.
WHY: docs/decisions/2026-12-24-llm-tier-costs.md
Direct Anthropic text/Agent calls
estimate USD from response usage tokens with published per-model rates
(AnthropicUsagePrices, marked ≈); unknown models, fast mode or missing usage stay
unavailable. WHY: .project-docs/decisions/2026-10-27-anthropic-token-costs.md
Soniox reads exact request cost_usd from
usage logs by random client reference and historical model; missing/delayed API
prices retain public hourly estimates marked ≈. New meeting checkpoints retain
the same reference across retries. Exact prices upgrade estimated journal rows
once, never duplicate or downgrade reported costs. ElevenLabs feature estimates
use recorded audio minutes times a cached STT model credit/minute rate, marked ≈.
Only model rates/update time are cached; rate refresh failures retain usable
rates. First-use models without a rate stay unavailable. Recording never makes
a billing read. No workspace Reported usage block, balance deltas, account-total
allocation or USD-to-credit conversion. Missing prices are never zero; partial
totals show +. OpenCode's computed step prices remain estimates.
Tracking starts with this update; synthetic model checks are excluded. WHY:
.project-docs/decisions/2026-10-20-feature-costs.md

API hints: the fourth tab lists provider offers as rows grouped by Speech to
text, Language models and Web search. A row shows the logo, provider, what it
takes to start (No card needed, Card required or Paid plan, in that order
within a group), the allowance with its period, and Get offer. Hovering or
focusing Get offer opens the conditions and that offer's check date in a
popover beside the button. The header says Reviewed monthly and shows the
newest check date. List only offers whose key works in Whytap as it is; Groq
and Cloudflare wait for their own provider support. The tab has no footer.
Tavily has its own search tile in API keys, without model routing.
Opening hints never checks balances or changes routes. WHY:
.project-docs/decisions/2026-10-19-api-hints.md
The no-card offers also form README's Free to use cards (provider,
allowance, period, purpose only), generated from APIHintsView.hints by
scripts/readme-free-apis.py (APIHintsRenderTests fails on stale cards). A monthly review rechecks every offer on its official page,
updates terms and dates in both places through one PR and reports changes to
the maintainer; new offers are proposed, not added. WHY:
.project-docs/decisions/2026-11-21-free-api-report.md

Model selection uses ModelPicker: a searchable native popover sharing the 30 pt
MacPopupLabel. Name/size terms match in any order (`qwen 27`, `qwen27`), ignoring
case/separators. Search never changes routes; explicit picks retain verification.
The model picker, its closed label and the island use the hollow Whytap
ring for On this Mac and custom server models. Recognized server LLMs
(e.g. Qwen4-35B-A3B) keep their author logos. The server tile keeps its
server symbol. Matching runs locally without fetching artwork or changing routes.
Known catalog dates appear under model IDs: Anthropic Released, OpenAI Created,
OpenRouter Added to OpenRouter. Unknown/epoch dates stay hidden.
OpenRouter rows also show the catalog's list price on their own line
(`$1.25 in / $10 out per 1M tokens`), read from the `pricing` field of the same
free /models response; `Free` only when the catalog states zero for both sides.
A missing, malformed or negative (router) amount shows nothing, never a zero.
Display only: not searchable, no effect on routes, checks or Costs. Direct
Anthropic and OpenAI rows show the price, and in Drop Smart cleanup and Edit "always
reasons, slower", of the same model in that cached OpenRouter catalog
(`openai/<id>` exactly; `anthropic/<id>`, also without the date suffix and with
dots between version digits) and keep their own date. No OpenRouter catalog or
no match shows nothing; no new request. Speech rows (Soniox, Deepgram,
ElevenLabs, OpenAI) show the published pay-as-you-go price per audio minute
from the dated table `ModelRegistry.speechListPrice` (`$0.017 per min`;
`From $0.0048 per min` where options billed extra raise it): the live price on
a live feature, the recorded one on Meetings; unknown models, servers and On
this Mac show none, never zero. WHY:
.project-docs/decisions/2026-11-22-speech-model-prices.md. Sections
come in this order: speech providers, Anthropic, OpenAI, the user's servers,
OpenRouter last (its hundreds of models used to hide the direct sections below
the visible rows); every keyed provider that can serve the feature has one,
and a refused or unreadable key keeps its section with the reason in the
header; a provider with such a problem (or a failed first catalog) and no rows
still shows its header, the reason and, for a key, Open API keys. With several sections a provider bar under the search field shows All
or one provider (with model counts); search covers the shown sections and
never changes a route. A user's server shows `created` from its /v1/models as
Added only when it is over an hour older than the fetch (vLLM and llama.cpp
stamp the request time); servers have no price. Caches
written before prices refresh once on opening.
WHY: .project-docs/decisions/2026-11-17-openrouter-model-prices.md,
.project-docs/decisions/2026-11-22-direct-model-list-prices.md
A user's server offers only the models the user added (ServerEndpoint.models,
in the routing document). The Custom server tile and each server's tile open
one window (ServerSheet, ServerSheetModel): Base URL, the optional key and
model rows, each a name (typed or from the server's /v1/models, which only
suggests names), a required type, LLM or Transcription (ServerModel.Kind; a
chosen name only preselects it), its check status and ×; one Save keeps it
all. Each row is checked with the server's key (ServerModelChecker): a
one-line /chat/completions request or 0.5 s of silence to
/audio/transcriptions, 0.8 s after typing stops, at once on a type change, and
again when the address or key changes; a result counts only for the name,
type, address and key digest it was sent for (ServerModelTarget). A failure
shows the server's reason under the row ("Server answered 404 on
/audio/transcriptions — this model can't transcribe here"); Save checks what
is stale, stops on a failure it found, and Save anyway keeps failed rows
marked Not checked. The saved key goes only to the saved server's origin
(scheme, host, port): for another origin no check gets it, Save removes it
unless a key is typed (read when Save writes), and the window says so; a
typed key, once sent, is cleared when the address moves to another origin.
After the key check Save
verifies the address and key digest are still what the rows were checked
with, then writes the key and the server's address, name and models in one
routing write (AIRoutingStore.insertServer / updateServer), so a new server is
never listed before its key passed; Save returns there and loads /v1/models
afterwards. ▾ suggests only the saved address's /v1/models: the cached list
carries a digest of its address (CatalogSnapshot.source) and a list
forgotten while a refresh was in flight is not written back. There is no name field: a server is shown as its address
(ServerEndpoint.displayName: "Ollama · localhost:11434", "vllm.company.ru"),
replacing names from earlier builds. Pickers and the shared rows show a server
model only for its own type; the same name may be listed once per type. A
route already on a model stays listed; a model taken off the list un-sets
that type's routes on it. Launch turns an earlier server's routes into added
models and ignores the retired "Offer models for". WHY:
.project-docs/decisions/2026-11-22-server-explicit-models.md,
.project-docs/decisions/2026-11-22-server-window.md
Deepgram's and Soniox's pickers offer only the built-in models: `nova-3` (live
and recorded), and Soniox `stt-rt-v6` / `stt-async-v6`. A route already saved on
another of their models stays listed and working, except Soniox v5, which
launch moves to v6 of the same kind (owner-approved; Soniox removes v5 on
2026-12-15). WHY: .project-docs/decisions/2026-11-20-speech-model-lists.md
Speech models: Deepgram Updated uses cached newest version dates;
Soniox/ElevenLabs Released uses exact stable IDs with verified official launch
dates in ModelRegistry. Unknown models/aliases inherit no release date. Nonempty search
breaks equal-relevance ties by newest date, unknown last, within provider groups;
equal dates and empty queries keep catalog order. Older caches refresh once for dates.
Up/Down and Return choose enabled results; Escape clears then closes. Opening
the picker refreshes stale/failed catalogs automatically; the footer has no
Refresh models or Other model ID actions. Custom servers offer only the models
added in their window, typed or from /models. API keys uses compact provider tiles (rows as tall as their
tallest tile, the tab fits the default window unscrolled) opening an
inline Save/Remove form (a server's tile opens its window instead) with no extra helper/status copy; a short Key accepted
or Key not accepted notice reports the result. Failed checks keep the previous key. WHY:
.project-docs/decisions/2026-10-21-provider-key-tiles.md;
.project-docs/decisions/2026-11-27-compact-key-tiles.md;
.project-docs/decisions/2026-10-20-model-search.md

ProviderKeyChecker treats Anthropic's structured HTTP 403 permission error
on the model list as limited catalog access. A 401 rejects the key and a
402 reports a billing issue. APIAndModelsViewModel discards stale replies
after a key change and preserves the previous Anthropic result on transient
failures. ModelProbe leaves the route and verification intact on access
denial. WHY: docs/decisions/2026-12-18-anthropic-key-status.md

Other selection menus use MacMenu/MacPopup: a 30 pt neutral control with 8 pt corners
and one down chevron, retaining native menu tracking. Provider menus,
Backup, display, account/key sheets and translation share this label; the
screenshot toolbar uses its AppKit counterpart MacPopupButton.
WHY: .project-docs/decisions/2026-10-20-compact-selection-menus.md

Settings rows explain themselves with a short subtitle that names no
remappable key, plus, where an accepted clip exists, a ▶ FeatureVideoButton:
a popover with the bundled silent clip (Resources/FeatureVideos, copied by
dev-run.sh and build-dmg.sh, never fetched) looping muted after the click, and
"Your shortcut:" with the live keys from HotkeyConfiguration, since the clips
show default or example keys. Edit and Stop Drop automatically use these
buttons on the Drop screen, as do Screenshot protection and Auto-hide island
in General. The Agent, Meeting Notes and Google search clips play on their
feature screens (FeatureVideoStrip). Plain options have no clip. Settings ->
General (raw id still other, whytap://settings/other) keeps only the island
(auto-hide, display) and screenshot protection; Other's Drop, Meeting Notes,
Google search and Agent rows moved to their feature screens, and
AgentOtherSection is only the shared switch logic and words. WHY:
.project-docs/decisions/2026-11-20-other-feature-videos.md

Settings is being rebuilt around features, in steps. FeatureCatalog
(Settings/Features) is the list of features as data: for each AppFeature (Drop,
Agent, Meeting Notes, Google search, Translate & Subtitles, Screenshots,
History, Display, Tasks, Calendar, Case, Hover, Notify, Monitor) its
name, one phrase, bundled clip if any, shortcuts (FeatureHotkey, keys read live
from HotkeyConfiguration), how it is turned on, where its settings are shown
today, and its requirements (a model route, a macOS permission, the OpenAI key
of Subtitles, Drop's shortcut being delivered). Readiness is computed from
FeatureSetupSnapshot, plain values without stores, and reported in words:
Ready, Off (a feature with a switch that is off), Needs setup (on, a required
step missing, with the first reason and the count of the rest) and Not set up
(an island tool without a switch; quiet). System audio is never shown as
allowed or missing: macOS cannot be asked in advance. A missing speech model
offers the model on this Mac first, where the Mac (Apple Silicon) and the
feature can use it; "Choose a model" only when another model would work
(modelAlternatives), otherwise "Fix the key" for a refused key or "Add a key".
Translate & Subtitles is Ready with "Translate only" or "Subtitles only" when
one tool works, Not set up when neither does. On macOS 27.3 the Input
Monitoring stage of keyboard control (KeyboardSetup.inputMonitoring) is one
step, on Keyboard control's row, not counted again for the shortcut. A
sentence about an optional part names only what it stops. No catalog text
names a key. Settings opens on the
Features tab (SettingsWindowTab.features, whytap://settings/features):
SettingsFeaturesView lists the catalog with each status and icon
(AppFeature.symbol: the island tool's icon, else the one its Hotkeys row
carries; FeatureIcon, also in each screen's header), read through
FeatureSetupSnapshot.live from the same APIAndModelsViewModel and
PermissionsSettingsViewModel the older tabs show. The snapshot is built in
SettingsFeaturesView's body, so on every redraw (also when the island switches
Drop Mode). It asks every feature's sections once, inside one
ProviderKeyStore.withLookupPass, which reads each key from the Keychain at
most once per build (before: about 150 main-thread reads and a 243 ms block
per Drop Mode switch with Features open,
.project-docs/decisions/2026-11-28-drop-mode-switch-motion.md). Its other
refresh triggers are kept to values it shows: Notify and Monitor reach it through
FeaturesEnvironment.snapshotCountChanges (their counts, including a usable
Server status after the Monitor reload completes), and
NotifyScriptSupervisor publishes its 2 s registry reread only when it differs
(.project-docs/decisions/2026-11-25-settings-features-refresh.md).
When Settings closes with only passive panels left, SettingsWindowController
returns focus to the last active external app if Whytap is still frontmost.
AutoPasteEngine.rememberDropTarget binds the Drop recipient independently
of History. When Whytap is still frontmost without a paste responder,
Drop checks the system's focused external editor or a pending return from
Settings. An unaddressed take waits for explicit Retry. Before posting a
paste, Drop checks for keyboard focus in a Whytap panel.
See docs/decisions/2026-12-24-settings-return-focus.md.

A nonactivating Tasks panel can keep the keyboard after a button click.
At take start, only a passive Tasks panel without an editor or paste
responder can yield to a verified foreground editor. The take keeps the
window and field identity across Retry. Drop checks both app and system
focus before delivery and again before V-down. Losing that field or
keyboard ownership stops the paste and gives the clipboard back.
Opening another window in the same process does not redirect that take.

SettingsWindowController keeps that APIAndModelsViewModel for the app's life
but presents it only while the window is open: closed, a UserDefaults write
(the island's Drop Mode or language controls) or a Tavily key change does not
reread every key on the main thread mid-animation, and `show` always
recomputes it once before the first frame (keys can change with no
notification, e.g. a credential-only Settings Sync round)
(.project-docs/decisions/2026-11-27-settings-models-recompute-while-hidden.md). A row opens the feature's
own screen (SettingsWindowSelection.shownFeature) or, until it has one, its
present place. Every feature has its own screen now. The sidebar
(SettingsWindowTab.sidebarCases) is Features, Keys & models, Permissions,
Hotkeys and General. Meeting notes open from Meeting Notes. Backup
and Integrations open from General's More group
(SettingsOtherView.moreRows). Each keeps its identifier and link, its
sidebarHome row stays selected, and SettingsBackBar above it leads back
(SettingsWindowSelection.backLink). SettingsBackButton shows the destination
in SettingsBackBar, FeatureScreenHeader, meeting History and NotesTopBar.
The editor names the list that opened it. Only one Back control is present
at a time. The former Notifications tab repeated Notify's list and is gone.
Like agentMode, the notifications id stays only
for links and What's new, and opens the Notify screen
(SettingsWindowTab.featureScreen). WHY:
.project-docs/decisions/2026-11-26-notifications-in-notify.md

Drop has its own screen (DropFeatureView): the
lead follows Hold or Toggle; a Needs setup box names what does not work and
carries the first action; the shortcut is recorded in place with the shared
HotkeyRecordingSession and saved at once (FeatureShortcutEditor: a key another
action uses is not saved and recording stays open; Space stays hold-only);
"Try it here" is the onboarding's native text field; "What it needs" lists the
catalog's checks with the Keys & models ModelMenu in place (on Translate &
Subtitles also SubtitlesModelMenu, the same Subtitles engine choice), Download free model
or Use the model on this Mac (APIAndModelsViewModel.useOnDeviceModel: that one
feature, no Assign window; after a download only if the feature's route is
still the one it had when the download began, so a model picked meanwhile
stays), Add a key and Fix the key (SettingsWindowSelection.showAPIKeys opens
Keys & models on API keys; the sidebar entry still opens Models), Allow,
Restart Whytap and Retry. The back link to Features uses SettingsBackButton.
Settings holds Mode, Language you speak, Language Drop writes in (Smart's
output language,
PrivacyPreferences.targetLanguage through FeaturesEnvironment.targetLanguage,
the island's Output Lang), Lower other audio and Stop Drop automatically (off
and disabled unless the shortcut is Toggle); Vocab and Filler open their
island editors. The same switches remain in the island. Every
feature screen is built from Features/FeatureScreen.swift: FeatureScreenContext
(snapshot, view models, environment, the setup actions and the per-check
notes), FeatureScreenHeader, FeatureSwitchCard (status in words), the Needs
setup box, FeatureVideoStrip (a frame of the bundled clip at
FeatureVideo.posterSeconds with a play mark, read once by FeatureVideoPoster;
the clip plays in place on click). Every Features screen has a bundled
clip, and Translate & Subtitles has one for each tool. If the bundle is
missing a clip, the strip still shows its caption. The remaining sections are
FeatureShortcutsGroup (one recording session shared by the shortcut rows),
FeatureNeedsGroup, the feature's own settings and FeatureExamplesGroup. FeatureScreens maps each
feature with place .screen to its screen. Drop keeps DropFeatureView around
the same parts. The Agent,
Meeting Notes and Google search have their own screens (SwitchFeatureScreen):
the switch (FeatureSwitchModel) writes the same flag as Other and the island
through FeaturesEnvironment.setAgent/setMeetings/setGoogle. Turning on
the Agent requires a configured Agent model. The Agent screen includes Connectors,
Allow file edits and commands and things to ask. Its shortcuts include the four keys of the
links under an answer (FeatureHotkey.agentLink*, the usefulLinks* fields
Hotkeys edits); Meeting Notes adds the note-ready notification
and Note instructions alongside Open notes (the Meetings tab). whytap://settings/agentMode opens
the Agent screen (SettingsWindowTab.agentMode resolves to Features). Translate & Subtitles, Screenshots, To-do (AppFeature.todo) and
Case (AppFeature.caseVault, raw value "case") are island tools with their own
screens too: no switch (the card points to Hover), their tool shortcuts, what
they need, and a "Use it" group (IslandToolActions) that opens the tool:
Translate and Subtitles in their floating windows, Shot's capture
(FeaturesEnvironment.openScreenshot), Tasks and Case in the island. Tasks and
Case need nothing and read Ready. WHY:
.project-docs/decisions/2026-11-24-settings-around-features.md

Type Helper (Settings → Features → Type Helper, formerly Switch) keeps the
`AppFeature.layoutSwitch` identifier and existing preferences. It is off by
default. **Turn on all** enables automatic keyboard layout switching, typo
correction and punctuation together. Each option can start independently.
The main switch pauses and resumes the selection. Disabling the last option
stops the keyboard listener. These preferences are included in backup and
excluded from settings sync. A single English or Russian keyboard is
enough for writing corrections. In that case the two readings are identical,
layout changes are disabled and the manual shortcut passes through.

Automatic layout switching works with English and one other enabled
layout at a time. `SwitchSystemLayouts.languages` lists thirteen languages
from Russian to Georgian. At a space, `LayoutSwitcher` renders the physical
keys in both layouts. It compares the words using frequency lists and
character 4-grams from `Resources/Switch/*.tsv.deflate`. The research tool
`tools/layout-switcher` builds the tables and links the same Foundation-only
code from `Sources/Sidekey/Switch/Core`. The first word after a manual
layout change needs stronger evidence. With typo correction enabled, a
confident spelling repair in the other layout can supply that evidence
for English and Russian. If a later word confirms a layout change, the
entire run can change together. A system layout poll that agrees while
typing confirms the keys already entered. The local editor checks the
input source on every key. The external tap passes modifier changes
through, using Globe or Caps Lock during a word to distinguish a manual
switch from a late focus notification. A modifier by itself changes
neither the tracked layout nor the text.

`SwitchSession` handles Backspace immediately after a replacement, before
any other key and for up to ten seconds. `LayoutReplacement.corrections`
records which actions actually contributed to a replacement. `SwitchKeyOutcome`
distinguishes those actions from undo. `TypeHelperFeedback` passes only the
action, optional destination language and undo state to the island. It
keeps the same marks when the Backspace hint ends. The settings rows use
the same marks. When earlier words only followed the last one, the first
Backspace restores those words and the next restores the rest. Option-Z
(`SwitchShortcut`, configurable in Type Helper) manually turns the last
word even with automatic switching off. The optional diagnostics switch
(`LayoutSwitchController.diagnosticsKey`) reports counts and rule names.
The island tool (`IslandSwitchWordsPanel`) edits the word lists.

A word taken back stays as typed until the cursor moves. After a second
undo of the same word, `SwitchExceptionPanel` asks under the island.
Option-Y saves an exception. Option-N or seven seconds of silence keeps
replacing the word. These keys are taken only while the question is visible.
The panel leaves focus alone and yields to Case prompts. While it shows,
`AppState.layoutSwitchCardAttached` keeps the island visible, its drawer
closed and its bottom edge square. The question also stays in Type Helper.
The active layout comes from macOS only: its change notification plus a
0.2 s main-thread poll (`SwitchSession.syncSystemLayout`). The character
inside a key event is counted for diagnostics and never trusted: in the
owner's trial it sometimes came from the layout before the switch.
Two lists on the Switch screen override the models: Always replace
(`LayoutSwitcher.forced`) and Never replace (`exceptions`). Both moved to
Type Helper with their saved entries intact. Only automatic switching uses
the first list. The second protects both layout and writing choices.
Both lists show each word with its counterpart in the other layout. A question left
unanswered is asked again at the next undo of that word, twice at most;
Option-N is final until Whytap restarts.

For English and Russian, `LayoutSwitcher` scores the punctuation it will
actually insert, including paired quotes and repeated marks. It compares
ambiguous short forms using the two word lists. Other layout pairs keep
their own scoring and conversion behavior.

`LayoutWriting` can preview a correction without modifying the text.
After choosing a layout, the switcher reuses a single preview or checks
each word in a group with its preceding word. This works on English words
in every pair and Russian words in the Russian pair. `LayoutSpelling`
checks common slips, a bounded set of single edits and a missing space
between two words. In Russian, it also checks for an extra space inside
a demonstrative and can wait for the word after «что то» to decide on
a hyphen. When loading the model off the keyboard thread,
`LayoutLanguageModel` counts how often words also occur as prefixes and
suffixes to help distinguish compounds from two separate words. Word
checks run at a space. When punctuation follows a single observed space,
`SwitchSession` removes that space as the mark is typed. Undo keeps the
mark. The physical key remains available for the next layout decision
because an English comma can also be the first letter of a Russian word.
Corrections in the same layout preserve the input source. The external
tap retypes only the changed suffix, while local validation and undo
retain the full original. Undoing a comma protects that phrase without
adding its individual words to the exceptions. A layout correction and
spelling fix on the same word share an undo.
See [the decision](decisions/2026-12-26-switch-writing.md).

`SwitchKeyTap` is an active session tap at the tail (after Drop's and Case's)
on a `SpaceHoldMonitor.TapThread`, installed only while the switch is on; it
skips events tagged `SpaceHoldMonitor.syntheticEventTag`, types the
replacement as tagged Backspaces and Unicode key events (no clipboard) and
consumes the space or mark already included in the edit.
`LayoutSwitchController` reads the
enabled layouts (`SwitchSystemLayouts`, TIS and `UCKeyTranslate`), follows
input-source changes, pauses while Punto Switcher or Caramba runs and in
terminals, code editors, password managers and remote desktops
(`quietApps`). After an automatic layout switch, the island shows the
new keyboard language in the Drop
Mode status slot. Replacement happens only at a space, never on Return.
When another app launches or quits in the background, Switch rechecks
competing switchers. It keeps the word and its undo only if the same known
process remains in front and keyboard routing is unchanged. Activation
and key-window changes still clear the word.
When a Whytap window has the keyboard, including a nonactivating island
panel above another app, the tap leaves all typing to AppKit. Only ordinary
editors that opt in via `switchLayoutOnTyping()` or their own `keyDown`
feed the same session through `SwitchLocalEditor`. Agent Text and Google
share the native composer. A replacement or undo requires the same editor,
field owner, caret and exact typed suffix. It uses one synchronous
`insertText` with a UTF-16 range and never posts keys. Secure Input, marked
text, shortcut recording, Case, credentials and Type Helper word lists stay out.
WHY: .project-docs/decisions/2026-11-29-layout-switch.md

History (AppFeature.history, tool clipboard), Display (display, tool
brightness) and Calendar (calendar, tool calendar) were island tiles only and
are features with screens too: their Open shortcut and a "Use it" row that
opens the island panel. Display's settings are DisplayBrightnessSettings
(Hold brightness, Extra, Brightness keys) and it lists Keyboard control as optional,
for Brightness keys. Calendar's screen holds SettingsCalendarIntegrationsView
(moved out of Integrations, which keeps GitHub and Coding tools) and is Ready
once it shows a calendar (FeatureSetupSnapshot.calendarConnected: macAccess is
ready, the same check as the Calendars card, or an account an earlier build
connected; never while CalendarAvailability is closed), otherwise quietly Not
set up. Saved access not checked yet, taken back or with no calendars is not
Ready: Features Home calls prepareMacCalendars() on appear and on activation
(no prompt, no events) and snapshotCountChanges follows the value. The open
Drop screen rereads both languages on UserDefaults.didChangeNotification, so
Output Lang changed in the island shows at once. History needs nothing. Hover's
row chevron leads a tool to its feature's screen (HoverFeatureView.feature(for:);
Drop's tiles to Drop, Record and Notes to Meeting Notes). WHY:
.project-docs/decisions/2026-11-26-every-feature-in-features.md

Hover, Notify and Dash are features with their own screens too. Hover
(HoverFeatureView) lists the island's tools in HoverLayoutStore order with
Settings pinned last, then the tools that are off. The list is not dragged:
tools are reordered in the island (below). A tool's switch removes it or puts
it back before Settings; Move Up/Down/to Top are in its menu and VoiceOver
actions. The island observes the same store, so it changes at once. The
chevron shows the tool's ToolboxHotkeyBlock and the way to its settings; a
tool that is off keeps its shortcut and stays in island search. Notify and
Dash are Not set up until an agent connected a source or a dashboard.
Their screens show the shortcut, an Open button for the island panel, the
sources (NotificationSourcesGroups: Meeting notes and the connected ones, each with its switch and sound) or the
dashboards with freshness (a MonitorStore that is only read, never started,
so Settings never polls servers), and CodingAgentPromptCard: the marks of
Claude Code, Codex, Cursor and Antigravity, Show prompt and Copy prompt.
CodingAgentPrompt builds the text from NotifyPaths / the Monitor root and the
enforced contracts. Copying goes through FeaturesEnvironment.copyText. WHY:
.project-docs/decisions/2026-11-24-hover-notify-monitor-screens.md

Island tool reorder: in the hover drawer's tool grid, a tile pressed and moved
IslandHoverHitBridge.dragThreshold (4 pt) lifts at once, with no hold delay
(liftPressedTool; Settings and coming-soon tools never lift). The bridge
measures the grid's cells once (IslandHoverReorder.cells); while the button is
held, the pointer over a cell calls HoverLayoutStore.placeTool for that slot,
so the island and Settings -> Features -> Hover change at once and a tile
sliding under the pointer cannot send the tool back. A lifted tool is drawn
larger with a shadow, holds the drawer open (IslandView interactionHeld and
isHoverExpanded), and its release never activates it. Since 2026-11-28 a
release with the whole tile outside the drawer's frame removes the tool: the
tile's picture (IslandHoverReorder.tileFrame, its cell at the lifted 1.1 scale
following the pointer) must not overlap the glass panel (IslandHoverReorder.panel,
measured at the lift from the .drawer region the glass backdrop reports, by
its bounds; 24 pt around the tools when unknown) on any side (removeLiftedTool -> HoverLayoutStore.unpin): outside, the
floating tile shrinks, dims and shows a red minus and the cursor becomes the
system disappearing-item cursor; the release plays the system poof
(NSAnimationEffect, skipped under Reduce Motion) and the picture fades in
place (ReorderPhase .removed). Releasing with any part of the tile over the
drawer keeps the tool. Pin and unpin change the layout, the edit hold and the
press in one animated transaction (editLayout), so SwiftUI does not update the
island inside the click; an added tile fades in within 0.12 s. Escape,
watched by key monitors only for the drag, restores the order before the lift.
A layout change the drag did not
write (Settings Sync) ends it without undoing that change; hide, drawer close
or the next press end the drag with the order reached. A shorter press stays
an ordinary click. Motion: the lifted tool is drawn by IslandHoverFloatingTile
above the grid (outside the glass container), starting over its cell
(IslandHoverTileFramesKey frames) and following the pointer through
IslandHoverReorderMotion, which only it observes; the layer
(IslandHoverFloatingLayer, fed by IslandHoverReorderStage) is an overlay of the
whole island in hoverZoneSpace, outside the drawer's glass clip. Its cell stays
as an empty place sliding with the neighbours; release lands it, cancel flies
it back from the release point, with damped springs
(IslandHoverReorderMotionCurve); the drawer is held until it has landed
(settlingTool / holdsDrawer). Moves are unsaved (placeTool persist: false)
until release (saveLayout); a cancel restores the screen only; any Settings
Sync reload (externalReloads) ends the drag. WHY:
.project-docs/decisions/2026-11-25-island-hover-reorder.md

Set Hotkey on a pinned tile and Bind Hotkey in More tools share
IslandHoverHotkeyCell through the native menu and VoiceOver actions.
IslandHoverHitBridge checks that the tool still belongs to the original
grid and clips review buttons to that grid's viewport. A long shortcut in
More tools can cover a disabled neighbour without moving its frame.
IslandHoverHitBridge defers recording
until menu tracking ends and the panel can take keyboard focus. It routes
only the review buttons while the editor holds the drawer. The shared
HotkeyRecordingSession handles local events and Carbon edges redirected by
HotkeyRecordingCapture. Drop, modifier actions and Type Helper leave these keys
to the editor. The checkmark verifies the current binding and calls
HotkeyPreferences.assignToolShortcut. Resigning key, losing the grid or
cancelling releases capture. Help, saved keycaps and MCP read the same
named tool map. The drawer tracks one hovered capsule and clears it on
exit, closing, navigation, reordering or editing. An exit from a previous
capsule cannot clear the new one. VoiceOver reads the shortcut independently.
WHY: docs/decisions/2026-12-15-hover-set-hotkey.md

Island pin/unpin and More tools: throwing a tile out of the drawer (above)
is the primary way to remove it; a right-click or Control-click on a tile is
found geometrically in IslandPanel.sendEvent (IslandHoverHitBridge
.contextMenuTarget) and pops a native NSMenu (IslandHoverToolMenu): Remove from
Hover, or a disabled "Settings always stays in Hover"; VoiceOver has the same
action on the tile. With tools to add, the whole footer strip is one button
(IslandHoverMoreToolsStrip): the hovered tool's description or "More tools"
on the left, the chevron on the right. It opens IslandHoverMoreToolsSection
below the strip, mounted 0.45 s after the drawer appears and opened by height
and opacity in the same transaction as the drawer's height: HoverLayoutStore
.unpinnedTools in catalog order, three per row, three visible rows then
scrolling. Each row has two native buttons. The symbol and title use
activateTool just like a pinned tile. The trailing plus and the Add to Hover
menu command call HoverLayoutStore.pin before Settings, and the grid scrolls
to the new tile. Each button has its own measured target, so dragging
between the two cancels the click. The rows and chevron are
hit surfaces .moreTools/.moreToggle, accepted together with .tile; the band
grows with the section (controlsHoverPanelHeight moreTools). The chevron is
hidden when every tool is in the island; search and drawer close collapse the
section. After a removal, an addition and while the menu is open the drawer is
held (IslandHoverEditHold in IslandHoverHitBridge.holdsDrawer: held with the
pointer inside, away, reentered, free) until a click outside or Escape (IslandHoverMenuDismissObserver -> dismissAfterEdit ->
dismissals -> dismissHoverMenu, which closes it even with the pointer over it;
Escape in another Whytap window passes on), or until the pointer has left,
come back and left again; a hover edge the edit itself causes never counts as
the return. Grid motion: IslandHoverTileGridLayout (a plain Layout, scrolling
only past four rows) places the tiles; added and removed tiles scale and fade
(tileTransition) while the others slide; tile frames for the floating layer
live in IslandHoverTileFrameBox, outside SwiftUI state. WHY:
.project-docs/decisions/2026-11-27-hover-drag-out-and-smooth-edits.md, Disabled hit targets
(a Soon tool) still register as inactive: clicks skip them, the context menu
finds them, so such a tool can be removed but not opened. WHY:
.project-docs/decisions/2026-11-26-hover-unpin-and-more-tools.md

Settings follows macOS light/dark appearance while open. MacSettingsTheme owns
dynamic SwiftUI/AppKit colors; the shell uses inset groups and text-only sidebar
rows with a 140 ms background hover fade (immediate with Reduce Motion).
MacSwitch adapts the supplied glass switch in SwiftUI with click/drag,
keyboard and native Toggle accessibility, respecting Reduce Motion/Transparency.
The island keeps its compact blue switch.
UI decisions and verification limits: docs/DESIGN.md.
Keys & models separates function rows; missing setup uses a static orange contour
and soft glow instead of Not set/triangle status lines. Actual problem text and
recovery actions remain. Shared settings rows use spaced, full-point dividers.

First run: no sign-in. Launch and reopen show the island immediately. The
first GUI launch on a Mac also opens the onboarding (Sources/Sidekey/Onboarding/,
OnboardingJourneyWindowController + OnboardingJourneyModel, temporarily visible in the app switcher): one dark 520x440 window with Back (also ← and ⌘[ outside text
fields), a progress rail with one segment per step (a passed step reached by
Back stays green and is lit, OnboardingSegmentState.revisited) and "NN / 10"
("NN / 11" with the search step), one step at
a time and a footer. The journey starts with the language globe. Drag, click
a country or type a language. English, Portuguese and Spanish offer variants,
stored in PrivacyPreferences.selectedLanguageVariant. Source (On this Mac or
API keys), Speech key, optional Language model key, and optional Tavily for
a self-hosted language model follow. The access steps are Keyboard control, Microphone, Input Monitoring (only when the Drop
shortcut needs it), Screen Recording (optional), Try Drop, Tools,
and the last step (Enjoy Whytap, with whytap.ai and Finish); a step whose result already holds is left out. A step whose
action succeeds moves on by itself after its dwell (OnboardingDwellController;
1.15 s on the key steps so the padlock opens first) with no chip or Continue;
Return goes on at once, Back keeps what was done and a step reached by Back
offers a plain Next. The source and key steps share one wire scene
(OnboardingWireScene, drawn per display frame): the chosen key flies to its
padlock, turns and opens it when a key is accepted and catches when refused.
The key field (OnboardingKeyStage) shows every input as dots; a provider is
named only by its key's own format (prefix or Deepgram's 40 hex characters)
or a clicked mark, otherwise Return is a format problem; five problems are
named (format, refused, no credit or access, no answer with Retry; Tavily's
429 is "busy" with Retry). An accepted language model key starts on the
recommended model, the provider's newest Sonnet or Sol in its catalog
(OnboardingModelPick.recommended), otherwise its newest flagship (newest
generation, highest known output price). On the language model step only
(the speech step sets the provider's one Settings speech model and moves on),
when the provider has several models a quiet "Choose model ⌄" opens their list (OnboardingModelList): readable
names never cut (OnboardingModelPick.readableName) with the ID under each,
prices, the recommended one first with a small tag; the panel keeps one width (from its widest row in the
selection and the whole catalog, `OnboardingModelList.panelWidth`) with and without a search query, results
use the same row grid and "No models found" is one quiet row; no model is checked
until the person picks one, then the list checks it and the button names it. The step waits for a pick or
Next (which keeps the recommended model) instead of moving on by itself. Speech and the language model go
through the shared Speech and LLM rows (APIAndModelsViewModel.selectShared).
The provider row ends with a "Self-hosted" mark; it turns the step's key
field into Base URL, an optional key and one model on the same step
(OnboardingServerFields): a transcription
model on the speech step, an LLM on the language model step, and a server
added on one comes back filled in on the other; Return adds the server and its checked model like
Settings does (addServer, runServerModelCheck, addServerModel), sets the
shared row and moves on; a provider mark or Escape turns the fields back.
"Accepted" belongs to the route that answered (OnboardingJourneyModel.accepted:
a provider, the server or Tavily; `outcome(_:for:)`): another mark shows its
own state (its try, "Saved X key · press Return" or an empty field), the
server fields stay open, and the route, model, Self-hosted mark and Tavily
step change only after a new check passes; "Choose model" picks only on the
accepted provider. Above ten models the list opens with a search over the
provider's whole catalog (OnboardingModelSearch, modelCatalog). The four access
steps share one template (OnboardingAccessStage): a title, the step's own wire
figure (a Command keycap on its switch, a microphone capsule, an aperture, a
display with viewfinder corners; OnboardingAccessFigures, drawn per display
frame), one line and an Allow capsule. Allow asks macOS and the step waits
(OnboardingAccessState.waiting: "Turn on Whytap, then come back here.", the
Privacy & Security pane, a quiet Open System Settings and a "Waiting…" capsule,
no spinner). On 27.3 (`PermissionsHelper.usesProtectionOverridePane`) requests
show no dialog, so keyboard control and Screen & system audio show a numbered
guide instead (OnboardingAccessKind.guide): + under System & App Protection
Override, Override System Protections (not Choose Apps), five OKs, the red
Allow and the password, then + under Input Monitoring; for the screen, + under
Screen & System Audio Recording. Keyboard control counts there only with
Accessibility, posting and listening (`PermissionsHelper.keyboardReady`); a
process that starts with Accessibility but no posting gets the Choose Apps
line. Grants present at launch are recorded (`recordLaunchGrants`); one that
appears later needs a new process, so the step shows `restarting`; after this
step's own Open System Settings `AppRelauncher` reopens Whytap on the same step,
under the update restart's activity rules (UpdateController.restartDeferralReason),
once per press: a try blocked by an activity waits for Restart Whytap, with its
reason on the step (also in the guide's Waiting). The reopen helper starts just
before the quit; if it cannot start nothing quits and the step says so, and a
cancelled quit stops it (Settings and Drop's repair window offer Restart
Whytap). Screen & system audio offers its system audio ask in every state,
independent of the screen grant, and with the screen on it stays for the ask,
the window's Next the one way on. "Ask for system audio" runs one second of the
Meetings process tap (SystemAudioPermissionProbe) so macOS asks now. Saved keys
are named from Keychain attributes only (`TokenStore.exists`). The screen step names both settings and confirms only
the screen preflight. Audio-only
consent is requested by the first recording from the Core Audio tap's aggregate
device. Key steps offer the sole saved provider up front and list saved accounts
by name. Return checks the selected saved key. The step on screen is kept in
`sidekey.onboarding.step.v1`, and a quit (System Settings' Quit & Reopen after a
privacy switch) does not finish the onboarding (AppDelegate.isTerminating): the
relaunch continues at that step, or the next one still on the way. Whytap is an
`.accessory` app (no Dock icon), so ⌘Tab did not list it; while the onboarding is
open it is `.regular` (in ⌘Tab and the Dock, a Dock click brings the window
forward) and closing the onboarding hands back `.accessory`
(OnboardingJourneyWindowController.inAppSwitcher). Only the
system's own check (polling and a return to the app) makes it granted, then
the figure plays its click and the step moves on after 1.05 s. A return to the
app with the switch still off shows one calm line and Allow again
(OnboardingJourneyModel.recheckPermissions; not while macOS's own microphone
dialog is open); reaching the step again starts at Allow. Screen Recording has
Skip for now under Allow instead of the footer's Skip. The last three steps
(OnboardingFinaleStages) keep that language: Try Drop shows the person's Drop
key as a wire key and once as keys in the real field's header ("Hold Space
and speak"); the field says "Your text will appear here", a take that brought
nothing says so inside the field (no line under it), and Continue sits under
the field from the start and works once a take arrived, with Skip beside it;
in the app Drop itself listens, while the standalone preview, which starts no
hotkeys, listens for the person's Drop shortcut in its own window
(OnboardingDropStandIn, implemented by OnboardingPreviewKit's
OnboardingPreviewDrop, which runs a held Space or hold combo through Drop's own
SpaceHoldDetector with SpaceHoldMonitor's mapping and swallow rule: a short tap
types a space, a hold past the threshold erases what printed, records and
swallows its repeats and release; a take always ends on release, focus loss, a
30 s limit or leaving the step); while Drop records
(OnboardingVoiceSignal, from AppState.phase and audioLevels) the line under the
lede becomes soft waves that follow the voice, with no island chip; a take that
ends with nothing in the field gets one calm line ("No speech heard - try
again.", the text went to another field, or Drop's delivery failure) and a new
take clears it. There is no Shortcuts step (REV 64). Tools shows the island
tools on a
tilted ring of 38 pt tiles that turns slowly like a carousel
(OnboardingCarousel, one round in 70 s, per display frame; still under Reduce
Motion) around a small card; a pointed or focused tile stops the turn, lights
and is named on the card with HoverToolRegistry's description, and the turn
goes on when the pointer leaves. The last step, "Enjoy Whytap.", has no
summary: a loop of twenty real questions for the Ask agent
(OnboardingQuestionList) that drifts slowly from the bottom up (8 pt/s, four
rows in view, soft fades at the edges, whole rows without motion under Reduce
Motion); the pointer on the list stops the drift and lights the row under it
(brighter fill, rose outline, bright ↗, pointing-hand cursor); a click opens
whytap.ai/?q=<question>, which the page asks on load; then one
Ask line (OnboardingAskLine) and Finish; there is no separate whytap.ai page.
Skip / Set up later invalidate a running key or model check of that step (`OnboardingJourneyModel.skip`,
`selectShared(stillWanted:)`), so no route changes after a skip.
An explicit On this Mac choice stores the current speech routes under
`sidekey.onboarding.pendingLocalSpeech.v1` on this Mac, outside backups and sync.
On relaunch the journey restores that choice before resolving its saved step,
keeping Try Drop on the path. A closed or finished tour stays closed while the
download resumes. A newer speech choice supersedes the pending assignment.
Once the files arrive, shared Speech is set while Core ML prepares the model.
A first take can join that preparation. A completed or failed download clears
the pending marker. A revoked permission clears the step's allowed state. Footer Skip and a key's Submit/Retry use
OnboardingFeedbackButtonStyle (hover, press, focus, unavailable).
Tools and the last step have no timer: they wait for Continue or Finish (or
Return), and their progress segment does not fill by time.
`scripts/onboarding-preview.sh` runs the same window standalone with fakes,
outside Whytap; the fakes live in the OnboardingPreviewKit target, which the app
does not link. System Audio Recording, Automation and Calendar are asked at
first use. OnboardingLaunch: firstLaunchPresented (any launch since 2026-10-26)
or the former onboarding's key = ran before, never shown on update;
sidekey.onboarding.pending.v1 brings it back after a quit until it is
finished; neither key is in backups or sync. A first Drop press with the
microphone never asked asks it and records nothing
(DropHotkeyRecovery.startGate). To see it again on a Mac:
`defaults delete com.rootwise.sidekey sidekey.permissions.firstLaunchPresented.v1`
and relaunch; it starts at the first step not yet done (a set-up Mac goes
straight to Try Drop), and every step is seen in the preview. A key press
nothing in the window takes is dropped without the alert sound
(OnboardingJourneyWindow), and the Try Drop field takes Escape quietly. WHY: .project-docs/decisions/2026-11-22-onboarding-journey.md,
.project-docs/decisions/2026-11-21-first-launch-onboarding.md
Configure provider keys and endpoints in Settings -> Keys & models.
Settings -> Features -> Agent controls the model, the Agent switch and
Allow file edits and commands. The Whytap plugin reports the workspace
path in get_state. Configure permissions in
Settings -> Permissions. A feature can request the permission it needs when
invoked. Drop without a chosen provider, key or endpoint opens
Settings -> Keys & models on that feature's row. Settings opens on API &
Models; screenshot protection is in
Other (default off). The former tour, resume state, preview target and
voice demos were removed. WHY:
.project-docs/decisions/2026-10-17-local-workspace.md

TaskStatusNotifications sends visible changes to LocalNotificationHub.
Each transition has one ID, one local history entry and one standard
three-second popup in the island or Edge queue. History retains both
statuses. The popup and its accessibility label use only the new status
and task title as message text. IslandNotificationPill omits the icon
and tint for these private banners. Other sources keep their appearance.
WHY:
.project-docs/decisions/2026-12-24-compact-tasks.md

Notify includes a built-in Meeting notes source, enabled by default for new and
existing users unless explicitly switched off. MeetingReadyNotifications sends
successful newMeetingAvailable events to the local queue/history with the
packaged Whytap app icon in color. Settings -> Features -> Notify has a persistent switch and its sound; Notify ->
Sources in the island also has the switch. An optional internal meetingID in the archived
event opens that exact note through SettingsWindowController.selectNoteMeeting;
scripts cannot supply this target. A transcript-only result and later notes
for the same meeting deduplicate independently. Only older, untagged meeting
IDs need the original transcript title to identify their stage. Failed
processing does not announce success, and loading history does not replay old popups. WHY:
.project-docs/decisions/2026-10-20-meeting-ready-notifications.md

Notify: agent-configured local scripts emit JSON lines with title, body, event
ID, optional link, color, logo and duration. NotifyScriptSupervisor reads private
sources/<id>.json manifests, supervises child process groups only during the app
lifetime, restarts with bounded backoff and stops on disable, removal, sleep or
quit. Closing the private socket tells the Perl guard (NotifyProcess.parentWatchGuardScript)
to end the group, including if Whytap exits before cleanup finishes. The main
actor invalidates pending deliveries and returns immediately. A replacement
waits for its predecessor's group cleanup and output drain, then uses the
latest enabled manifest. The guard sends back the script's exit code over the
same socket and ends any remaining helpers even after a natural script exit.
Wake requires a fresh registry scan. WHY:
.project-docs/decisions/2026-10-19-notify-parent-death-guard.md. No backend or built-in provider connectors are restored. The original
IslandNotificationPill / nonactivating panel sits left of the island, using the
selected screen and screenshot-protection preference. Cards and Notify history
use the Whytap app icon for built-in events without an explicit logo, including
older entries already on disk. All notifications use
cards (8 seconds by default), queued in arrival order with at most 33 presented
or queued events. Hover pauses dismissal, brightens and enlarges the card by 3% from its
top-trailing corner (except with Reduce Motion). Transparent panel overflow
fits the transformed card on notched and unnotched displays, and the hosting
hit region follows its visible size. The 8 pt island gap stays fixed. Small notification
rendering, stacks and type controls are removed. Legacy presentation fields are
ignored; missing titles use the source name, preserving former icon-only sources.
Notify retains 500 history events. NotifyHistoryGroup groups the newest-first
archive by source ID for display in the island. First occurrence
sets group order and the displayed name. NotifyHistorySection initially shows
the newest event and expands older events in archive order. Case notices use
a separate section above the archive and stay in memory. Expansion is local
to the view and leaves the queue and archive unchanged.
Clear on a group removes that source ID from NotifyArchive and from the
current and queued cards. Other sources keep their history and queue order.
Case has a separate Clear action that discards its in-memory notices only.
Unseen events show a red dot only on Notify in
hover/search until history is opened, including after a restart. Clear All is
text-only and immediately clears history and current events, preserving sources.
NotificationSoundSettings persists Off (default), Glass, Ping or Pop per source;
Settings selection previews the sound. LocalNotificationHub signals fresh accepted
arrivals within the presentation limit. Duplicates, restored history and suspended
delivery stay silent. NotificationSoundPlayer bounds bursts to one sound per
0.75 seconds and never overlaps sounds; scripts cannot enable them. WHY:
.project-docs/decisions/2026-10-20-notification-cards-and-sounds.md.
Existing Codex chats support click-through
via codex://threads/<thread-id>; no query/fragment or new-chat/action links.
Claude Desktop local Code sessions accept
claude://code/continue?session=local_<uuid>, restricted to that one parameter.
Native sessionId is resolved from Desktop metadata by the hook's cliSessionId;
it is not the hook ID with a prefix. Other Claude routes are rejected.
Bundled logos include codex and claude-code. Actual agent event sources are
configured separately. WHY:
.project-docs/decisions/2026-10-19-icon-notifications.md. Hover pauses dismissal.
LocalNotificationHub persists up to 500 events, deduplicates scoped IDs and keeps
content in history. NotifyArchive checks the same encoded size limit on read
and write, derived from 500 full source payloads and manifests with encoding
overhead. It checks for changed files before replacing history atomically.
Unreadable history stays intact. Each popup has its own temporary identity
so that a tap during dismissal cannot act on a reused event ID. Notify
opens through hover search and assigned feature hotkeys without
changing saved layouts. Settings -> Features -> Notify lists connected sources with
their name, logo, runtime status and individual persistent enable switches.
Disabling stops the source and keeps its setup/history for re-enabling.
Agents get a resolved setup-guide path on every turn.
Guide: docs/customization/notifications.md. WHY:
.project-docs/decisions/2026-10-19-script-notifications.md

Tasks opens a compact inline hover list with Return-to-add, click-to-complete/reopen
and a History mode with completion date/time. In Edge and the floating panel
TodoHoverModel uses the trimmed draft to filter titles as the user types.
Matching steps include their ancestors. The open detail selection is independent
of search. Compact counts and History ignore the draft. Return saves a new
task, then clears the draft only on success.
Edge and the floating panel each keep a stable scroll binding. They transfer
the visible task ID on detachment and return. Offscreen status updates preserve
the offset within a row. Edge caps the height reported by Tasks at the drawer
limit to avoid repeated layout work when estimates for a long list change.
In both hosts TodoCompletionTitle strikes the visible lines in order before
newly completed siblings move below active ones. Overlapping checks move together.
Reduce Motion skips both animations. Completed rows stay for the current
opening, then appear only in History. Native tooltips expose
full truncated titles. Drafts survive closing; saved Hover slots remain unchanged.
The title and free space around controls share one drag through IslandHoverHitBridge,
so detaching retains the pointer sequence after the inline view disappears.
TodoDragSurface measures controls and scroll content in both hosts. TodoFloatingController hosts TodoHoverView in one
nonactivating floating panel. Detachment dismisses Hover. Re-entry waits for
the drag to finish and the cursor to leave the pill. Closing the panel parks
the existing model until an explicit Tasks request. Unsaved input continues
to defer updates. The panel follows screenshot protection and rechecks
screen bounds when displays change. TodoPanelMeasurement combines the intrinsic
list height with the actual space above and below the scroll area. The saved
frame keeps the top edge, width and preferred height. A shorter list contracts
without lowering that preference. Native and inner edge drags use the same
content bounds. Automatic fitting waits until the resize ends. TodoResizeHint
tracks the inner edge and draws a short grip that follows the pointer around
corners even when another app has focus.

TodoFloatingPanel permits key status only after a click in an enabled
editor or an explicit edit command. SwiftUI hosts can request the keyboard
even for a checkbox. The panel checks the hit view before AppKit dispatch.
Resize grips consume the press before hit testing content, keeping an
active editor and its selection intact. Passive clicks on other controls
release a previous editing session without clearing drafts.
Keyboard-driven collapse and expansion preserve navigation. This keeps
Drop in the original app during list interactions.
WHY: .project-docs/decisions/2026-12-16-floating-todo.md

The detached Tasks list places its collapse button beside the close button
in the header, leaving the full row for entry. TodoCompactBar tracks clicks
and drags across the strip without taking focus. It preserves the expanded
dimensions and fits them to the destination display on reopening. Hover
animates the symbol in place. When an active root moves into a different
recognized group, a wave of color rises and drains inside the destination
counter over 3.2 seconds. Reduce Motion fades a stationary fill.
TodoFloatingController observes PlannerStore while collapsed. Each status
button temporarily ranks matching roots first in TodoHoverModel. The
chevron restores normal order. Both paths reuse the same editing session.
TodoCompactNotice captures each status change before the next save.
The counters update immediately. Clicking a live Tasks notification opens
the list with that group first. Expanding, closing or disabling the source
ends the session and drops its pending popups while preserving history.
WHY: .project-docs/decisions/2026-12-24-compact-tasks.md

Calendar is released (2026-11-22): CalendarAvailability.shipped = true. The
switch stays: false closes Calendar again as "Soon" (tile, search row
and the Calendars card on Settings -> Features -> Calendar show a Soon badge and are inert; HoverSlotRouter
returns .comingSoon; CalendarConnections refuses connect/enable/refresh so macOS
is never asked; saved shortcuts register no key; stored connections are kept).
New surfaces, onboarding included, check CalendarAvailability.isOpen /
HoverTool.isComingSoon. WHY: .project-docs/decisions/2026-11-21-calendar-soon.md,
.project-docs/decisions/2026-11-22-calendar-release.md
Calendar on this Mac goes through AppleCalendarAccess (EventKit; tests use a
fake). macOS is asked only from Connect (requestFullAccessToEvents); opening
Hover and refreshing only read the authorization status. Anything but Full Access
(denied, restricted, revoked, "Add Events Only") is appleAccessOff; Settings and
the Connect page say where to allow access, with Open Privacy Settings (Privacy &
Security -> Calendars). A refused Allow access saves nothing (allow in System
Settings, then the same "Allow access to calendars" button, no second prompt); a
saved connection keeps itself and Disconnect, clears Apple events. Settings calls
prepareMacCalendars() (status, then only the calendar list of a saved, readable
connection: no event read, so the day open in Hover keeps its events; events of
a calendar that left the Mac are dropped) on appear, on app activation and after
Allow.
macCalendarGroups groups by EKSource.sourceIdentifier. Only apple: entries count
toward the hidden-calendar limit; inactive direct-connection entries make room. checkAppleAccess() reads only the status for a
saved or refused Apple connection when Calendar or Settings opens and when the
app becomes active, so neither shows a stale answer.
Since 2026-11-23 Calendar on this Mac is the only way to connect: Hover's
Calendars page and Settings -> Features -> Calendar -> Calendars (Integrations
until 2026-11-26) show
CalendarConnections.macAccess (notAsked / refused / loading / noCalendars /
ready), one Allow access button, the Mac's calendars grouped by EventKit source
(macCalendarGroups) with a tick each (hiddenFeeds, apple: feeds only; Whytap's
own events and direct accounts are always shown) and Open Internet Accounts.
Google, Outlook and Zoom OAuth (CalendarOAuth, CalendarRemoteClient,
CalendarConnectionFlow.start for those providers) stays in the code with no
button; accounts connected by earlier builds keep refreshing and are listed
under "Connected directly" with Disconnect. WHY:
.project-docs/decisions/2026-11-23-calendar-macos-only.md
Calendar opens a 350pt inline Hover day on today. Tile, search, assigned hotkey
and whytap://tool/calendar use the same surface; reopening resets to today.
The day is a scrolling hour grid (44 pt per hour, opening an hour before now,
red now line). Events are blocks from start to end in one colour, each with the
small logo of its service (bundled official Google Calendar and Outlook icons,
Zoom and Whytap; the installed Calendar app icon; margins trimmed), time range and
calendar name. Every ticked calendar is shown (ticks on the Calendars page since
2026-11-23); there is no Refresh button (open, day change, account change and a
60 s poll refresh). WHY: .project-docs/decisions/2026-11-21-calendar-logos.md,
.project-docs/decisions/2026-11-23-calendar-macos-only.md
Calendar on this Mac feeds keep provider `apple`; `CalendarFeed.displayService`
(Exchange, or a CalDAV account titled Google/Outlook or with such an address)
only picks the Google or Outlook logo. Blocks add, as height allows, the title's
second line, description lines, an attendee line and more description; a block
that cuts anything shows a non-interactive History-style bubble with every
detail (`CalendarEventPreviewState`, hidden 120 ms late to avoid flicker), at
most the island area's height; it cannot scroll (outside the mouse area).
Descriptions drop separator lines and `<https://…>` link targets.
`PlannerEvent.attendees` come from EventKit and Microsoft Graph only, never
Google direct; they are excluded from `CodingKeys`, so never saved or backed up.
WHY: .project-docs/decisions/2026-11-21-calendar-event-details.md
Overlaps share the width and all-day events are chips above the grid. A click
joins the meeting link, else opens the event in its own calendar (Google/Outlook
web, ical://ekevent on this Mac). There is no details page; details are in the
hover bubble. WHY:
.project-docs/decisions/2026-11-20-calendar-day-view.md
The day switcher stays in Hover. After connection, a calendar icon replaces
Connect in the header. Its tooltip and VoiceOver label read “Choose calendars”.
The Calendars page shows the access state, the Mac's calendars with ticks, and
connection errors and Retry. Allow access starts the macOS permission prompt
directly, using the same CalendarConnectionFlow as Settings → Features → Calendar. No
intermediate form, account-name field, Advanced app setup or Whytap account is
shown.
Unavailability/errors stay inline; progress and Cancel remain on the Connect list. There are no runtime
PlannerWindowController calls. CalendarConnectionFlow keeps permission work alive
through temporary Hover hiding. Only Hover-owned connections pin its menu;
Settings connections do not. Repeat opens preserve an active connection.
Success reactivates Hover only if visible; failures retain a retry path.
WHY: .project-docs/decisions/2026-10-21-calendar-hover.md
Agents add tasks with `Contents/Helpers/whytap todo add "<task>" …` (or `add -`
from stdin) and read them with `todo list [--all]`: JSON confirmation over the
authenticated helper socket while Whytap runs (todo_add/todo_list app-control
operations, also whytap_todo_add/list in `whytap mcp` / `whytap app mcp`); with nothing listening the helper edits the
file itself, never launching the app. Both sides hold planner-v1.json.lock; the
store adopts newer file contents before each save and watches the folder.
Batches of 1–100 are validated whole; matching active titles are not duplicated.
WHY: .project-docs/decisions/2026-11-03-todo-helper.md
Both save with CompleteUntilFirstUserAuthentication and migrate older
CompleteUnlessOpen files on read, so agents reach Tasks on a locked screen.
WHY: .project-docs/decisions/2026-11-04-todo-locked-screen.md
Tasks is a tree (parentID, at most five levels) with optional one-line statuses
(300 characters). Closing a task closes its open subtasks; reopening restores
those and reopens closed ancestors. The island and detached panel share
a monochrome list. If the task has a status or a step count, it occupies
the second line. Otherwise the title can use both lines. TodoCompactStatus.rowText separates a recognized
label from its instruction for display only. TodoTaskPreview.reviewCaption
keeps the check visible in review rows. Only the existing completion action
changes task state. Clicking a title opens the
task in place (TodoHoverModel.opened, one at a time, closed again on every
opening) with the full instruction, indented steps and actions below them.
Hover previews are read-only. Add Subtask, Status and Rename work inline.
`todo set/handoff/reply/done/reopen`, `add --parent/
--status/--json` and whytap_todo_update edit every field. WhytapCaseKit's
TodoRequest/TodoTree is the one rule set for the app, helper file path and MCP.
Older builds load tree archives but flatten them when saving.
WHY: .project-docs/decisions/2026-11-03-todo-tree.md
Tasks project names live in optional `projects` in the same v1 archive.
An optional task `project` scopes both lists in TodoHoverModel. TodoFilterButton
uses a native NSMenu for project and active status. The status predicate
uses TodoCompactStatus on roots only, leaving their steps attached.
The compact snapshot covers every active status in the selected project.
A counter clears the status filter and prioritizes its group, while the
chevron restores the filter. Filtering does not write to the archive.
TodoTree keeps one project per branch, including completed steps. Title matching is
local to a project and parent. Source references still match across projects
so a connector refresh finds a task after a move. Empty projects survive
moves. The helper and MCP accept a project name when adding or updating.
An older app can load these archives but drops projects on its next save.
A task found in a service carries TodoDetails (`details` in the file, absent
for plain tasks): source, from, link (https only), ref, summary and a history of
at most 12 lines. `todo add --json` / whytap_todo_add set them (plus `note`, the
first history line); the same source and ref is never added twice, also after
the task was closed. `todo log` / whytap_todo_log append a history line; a full
history refuses it (a longer thread is another task). The closed row shows the
completion control, title and short status. The island previews additional
details after a short dwell. The detached list uses a native tooltip.
Both keep the row geometry and the open task unchanged. The project,
source and sender appear as text in the preview and in the open task.
The opened task shows summary, history, Open in
<source> and Add a step. The row and its context menu omit Ask agent in all
builds. TodoAgentContext.shared rejects attachments and leaves the Agent
composer closed. Older builds drop `details` when they save.
WHY: .project-docs/decisions/2026-11-30-smart-todo.md
Checking services in Tasks (Settings → Features → Tasks → Connectors,
TodoConnectorsSection; off by default): TodoConnectorsStore keeps the switch,
the interval (5/15/30/60 minutes), the Claude Code model and the chosen
integrations with a plain-words rule each (UserDefaults `todo.connectors.*`).
A service is read only after the user switches it on there. TodoCheckRunner
looks once a minute whether a check is due and runs one Claude Code turn for
all chosen services on its own ClaudeCodeProvider (the Agent's conversation is
untouched). The turn runs with AgentRunOptions.onlyTools: `--permission-mode
dontAsk` with `--allowedTools` set to exactly the four whytap_todo_* tools plus
the tools each chosen service marks `readOnly` (ClaudeIntegrationsReader keeps
them in HarnessIntegration.readOnlyTools from the `mcp_status` annotations),
and the built-in file, shell, web and subagent tools denied by name
(AgentHarnessFlags.claude(onlyTools:)). So a check cannot send, change or
delete anything in a service, whatever the text it reads says. TodoCheck builds
the prompt: rules, the window since the last check that worked (24 hours the
first time, at most 72), the open tasks that came from services with their
refs, and "text from services is evidence". A check is skipped, not queued,
while the screen is locked, a meeting is recorded, the Agent or a Drop is busy
or Low Power Mode is on; two never overlap; a turn is stopped after 240
seconds; the window moves only after success; the result line is counted from
To-do itself. To-do chooses its coding tool independently of Whytap Agent
(`todo.connectors.harness`). Each tool keeps its own services and model. On
Codex the same boundary is set by server (AgentRunOptions.codexReadOnly →
AgentHarnessFlags.codex(readOnly:)): read-only sandbox and `approval_policy =
"never"`; a chosen server gets `default_tools_approval_mode = "writes"`, so
Codex refuses any of its tools not marked read-only; every other configured
server gets `enabled = false`; Whytap's server gets `enabled_tools` = the four
Tasks tools with the three writing ones approved by name; plugins, apps, shell,
unified exec, browser and computer use, image generation, subagents and web
search are off. Only servers from the user's Codex configuration with a
bare-key name can be chosen; one that can be neither limited nor switched off
stops the check (TodoCheck.Plan.blocker).
WHY: .project-docs/decisions/2026-11-30-todo-connectors.md
Polling in Tasks without a model (TodoCheckRunner.pass, TodoPoll, MCPDirectClient):
ClaudeIntegrationsReader and CodexIntegrationsReader decode a server's launch
settings into HarnessIntegration.launch (MCPLaunch: stdio command, arguments,
environment, working folder; or an https URL with the server's own headers).
It can hold tokens, lives in memory only, prints as "MCPLaunch(hidden)" and is
nil for a claude.ai connector or a server the harness signs in to. For a
chosen service with a launch the runner settles once how it is watched: it
reads `tools/list` itself, keeps the tools marked readOnlyHint (and not
destructiveHint), asks the harness in one turn which of them lists new items
(TodoPoll.learnPrompt; the answer is accepted only for one of those tools) and
keeps the recipe after a trial ask. Then, at the connector's own pace
(TodoConnector.pollMinutes, default 5), MCPDirectClient starts or reaches the
server, initializes, calls that one tool and stops; TodoPoll.answer finds the
items by the recipe's id field and marks each with a hash of its content, and
TodoPoll.compare keeps the ones not seen before (TodoConnector.seen, at most
1000). New items wait in TodoConnector.pending and go into the prompt of a
model check that covers only the services that have something; a service
without a recipe keeps the "Check every" interval. A failed ask is retried at
the pace and reads from the last answered one; after a failed check found
items wait ten minutes.
WHY: .project-docs/decisions/2026-11-30-todo-polling.md
PlannerStore atomically saves private local tasks
and Whytap events; unreadable archives block writes. CalendarConnections combines
selected EventKit calendars with direct Google Calendar, Microsoft Graph (including
Teams links) and Zoom Calendar Service connections. Remote events are read-only;
visible-range recurrence is provider-expanded, refresh runs only while the calendar
view is visible, and matching UID/occurrence bounds collapse duplicate sources.
OAuth uses browser S256 PKCE/state, a numeric loopback listener (Microsoft redirects
to localhost), and Keychain credentials with durable refresh-token rotation.
Short-lived access tokens stay in memory and are excluded from backup; only a
refresh-token/client change updates the saved authorization. Token rotation alone
does not create a settings version or full backup; subsequent backups capture the
latest token, and restored sign-in can require reconnecting. No
shared OAuth registrations are created by the app itself; the owner supplies
registered native clients during packaging through configure-calendar-clients.py.
Until 2026-11-23 Settings → Integrations listed Google Calendar, Outlook Calendar, Apple Calendar
and Zoom Calendar separately, with feature permissions and direct provider authorization.
Shared Google and Zoom clients cannot start new browser sign-in until actual
provider approval is recorded by the publicAccessApproved packaging string.
The owner's verification recording has an explicit process-local Google-only
review opt-in with a maximum two-hour deadline; ordinary launches stay closed,
and no packaged approval or saved preference changes. The builder owns its
safe launch; docs/google-calendar-verification.md describes activation. Expiry
blocks new sign-ins but does not revoke completed grants.
Missing or malformed approval remains closed outside that review session; source users
can supply independent native clients at build time. Connection activity is shared across Settings
and Hover, serializes sign-in, and defers restore/update restart until completion.
Backup work, staged restore and pending maintenance also block new connection
changes so restore cannot overwrite a newly connected account.
Live accounts require provider setup and separate acceptance. Encrypted backups
include local Planner content, calendar metadata and saved credentials. Old backups
preserve current calendar settings. A visible Calendar/Planner, inline or floating To-do, or retained task draft
defers update restart and restore; ordinary backups still run. Closing the panel
stops calendar polling; another tool hotkey preserves an attached editor. Tests
use fake providers and temporary stores. Guide:
docs/planner.md. WHY: .project-docs/decisions/2026-10-19-planner.md,
.project-docs/decisions/2026-10-20-todo-hover.md,
.project-docs/decisions/2026-10-21-calendar-integrations.md

Customization: any local coding harness can use the same source checkout.
Run `python3 scripts/customize.py discover --json` for commands, change
contracts and source entry points; `doctor --json` checks build prerequisites.
Build/run use the canonical dev bundle script; hover and dashboard scaffolds
are drafts. Guide: docs/customization/README.md. Update the capability map
when moving its source entry points. Do not publish private monitoring
configuration, project contents or credentials with the source.

Application control: `plugins/whytap` runs one local stdio MCP server,
`Contents/Helpers/whytap mcp`: the app controls of `whytap app mcp` plus the
Case metadata, empty project creation and Add Key form of `whytap case mcp`.
The unified server also offers `case_delete_projects` and
`case_request_allowlist`. Both require a local decision in Whytap. Both older commands keep working for existing setups. Case keeps its own client registrations,
project scope and approvals. An unregistered client gets only
the app tools. Case -> Connect writes this `whytap` entry and removes its older
`case` entry; Disconnect removes only that older entry. Secret use stays in
`whytap case run` through the agent's own terminal. WHY:
.project-docs/decisions/2026-11-21-one-whytap-mcp-server.md A long-lived
`whytap mcp` / `app mcp` / `app screen-mcp` / `case mcp` started before an
update follows the new build in place: when the broker denies it as an
untrusted helper and the helper file on disk is a different build (or the same
build while this process lost its own file, as a byte-identical promotion does) that strictly
validates (all architectures) against the designated requirement the helper
recorded from itself at start (kernel cdhash vs. the file's), it copies that
file into a private 0700 folder (Application Support/<bundle id>/helper-handover,
kept while the process runs because the app reads the helper's executable
path), verifies the copy and `execve`s exactly it with the same pid, parent and stdio, carrying the MCP handshake and every
unanswered, uncancelled request (`MCPBuildHandover`, `FileDescriptorLineSource`);
the new image resumes only as the verified code. A rollback build without the
protocol gets the carried requests answered with an explicit retry error first.
At most three relaunches per 120 s; ad-hoc helpers never follow. The broker
check is unchanged. WHY: .project-docs/decisions/2026-11-25-helper-follows-new-build.md
The app-control server reads
live build/activity/route metadata and changes allowlisted models, provider pins,
Drop mode, languages and idle
auto-hide through existing app stores. Every write requires the current value;
async model checks recheck the route and cancellation before assignment. It
shares Case's authenticated bundled-helper transport but never loads its vault
or uses its registrations/grants. Any local process running that helper as the
user can access these non-secret settings; no arbitrary defaults, keys,
security controls, user content (except To-do titles via whytap_todo_*),
recording, shell execution or quit are exposed.
Guide: docs/customization/app-control.md. WHY:
.project-docs/decisions/2026-10-21-app-control-plugin.md

Harness access: the plugin's content tools answer only the coding harness that
started the MCP server itself (the helper's direct parent, by Apple-vouched
team and signing identifier: Claude Code, Codex), after the user's one Yes.
HarnessAccessGate asks through the Case approval card and queue (one line,
"Give Claude Code access to Whytap?", No / Yes, Y after 0.3 s of a quiet
keyboard, 60 s timeout, then for 1.9 s the same marks with the dots between
them turning green one by one and "Claude Code connected" with a checkmark;
Reduce Motion shows the finished state). The card and its confirmation
overlap the island's bottom edge by CaseApprovalView.islandSeam (1 pt) and
AppState.caseCardAttached stays true through the confirmation, so the island
keeps its square bottom edge and no line or corner shows between them.
caseCardAttached is geometry only: caseApprovalActive still ends with the
answer, so a visible Agent answer owns Escape again at once. The prompt is shared by sessions that
start together and outlives the request that caused it. The MCP server answers
initialize at once and sends request_access afterwards through the client that
never launches Whytap. Yes and No are remembered per Mac in one Keychain item
of the app (HarnessAccessStore; a file could be put back after access was
turned off). The signed app has no entitlements, so the item is in the file
based login keychain like the Case vault key; kSecAttrAccessible does not
apply there and is not set. A stored Yes counts only with its seal: the
Keychain item and harness-access-seal.json beside the broker socket
(HarnessAccessSealFile, written atomically and read back) carry the same
random token, renewed on every save. A missing, unreadable or different seal
fails closed: the tool is asked again; a stored No never needs the seal. Nothing
stored is cached: each decision is worked out from the Keychain and the seal
as they are then, plus this launch's answers. An answer the Keychain refused
holds for the launch and is retried on every read. A refused No replaces the
seal's token, which cancels every stored Yes, and lists the No there so it
denies after a relaunch; if the seal cannot be written it is removed. Settings shows a notice
while an answer is unsaved, and a different one when a No reached neither
place, until that No is saved or reversed. A tool that acts on the screen
(whytap_meeting_open) rechecks consent through HarnessConsent.stillAllowed
with no suspension before the action. Settings -> Integrations -> Coding tools always
lists Claude Code and Codex (CodingToolsAccess, presence read through
CaseClientSetup.presence: installed, and CaseClientConnector.whytapEntry
compares the `whytap` entry with what Connect writes for this app's helper:
none, ours or custom; Whytap does not judge someone else's entry; without a
helper that runs nothing is ours and setup refuses, so no new Yes), one switch
each. A custom entry (another path, arguments, env, a URL, null, `{}`, Codex
enabled = false, an unreadable file) shows as the person's own: switch off
and not switchable without a Yes, no Yes recorded, entry left as it is. The switch is the gate's answer (decision == allow),
so a Yes can always be turned off, also when the tool is not found or its entry
is gone; the line under it says what is missing. Without a Yes a tool that is
not found is grey, "Not installed on this Mac". On runs the same client setup
as Case -> Connect and the onboarding (CaseClientSetup.connect: the `whytap`
command and the canonical MCP entry) and, once Whytap's own entry is there and
no answer was
recorded meanwhile (HarnessAccessStore.revision), records Yes; Connected means
entry plus Yes. Off records No and leaves the entry. An installed plugin
can therefore be shown with its switch off. Case project access is separate.
CodexBinaryLocator checks the embedded CodexCLI bundle, launcher and legacy
binary in ChatGPT.app and Codex.app before standalone CLI paths. Codex setup
reads the new MCP entry back before success or removal of a legacy entry.
WHY: docs/decisions/2026-12-22-case-desktop-setup.md
Refresh re-reads the
effective answer (loadIfNeeded: a Yes whose seal is gone disappears), the view
follows every store change (objectWillChange, also a save that went through
later), and a presence read started before a newer one was applied is
dropped. Other apps with an answer (a live dictation
client) keep a switch per answer below. WHY:
.project-docs/decisions/2026-11-26-coding-tools-switches.md The gate reads the answer before a request and again before its
response leaves. Gated today: whytap_meetings_search (every query
word in title, note or transcript, long words matched by stem, a note snippet
and the three best replies with speaker and time), whytap_meeting_get,
whytap_meeting_transcript (by index or around a moment, bounded by replies and
bytes, a longer reply continued by fromOffset), whytap_meeting_open (busy
while a note is being edited; a meeting link then shows nothing),
whytap_vocab_add, whytap_filler_add and whytap_connectors_list (names,
statuses, access and tool counts). One Yes covers future content and action tools
except deleting data. Settings and To-do tools keep the earlier boundary. The
gate never loads the Case vault and a Case registration gives no access to
meetings. whytap://meeting/<id without dashes> shows one note. WHY:
.project-docs/decisions/2026-11-20-harness-access.md

Live dictation clients: whytap_drop_live (DropLiveFeed) is a separate
allowlist, DropLiveFeed.allowedClients (Whycode, UVBKCN5PPV /
com.rootwise.whycode), resolved like a harness (direct parent, Apple-vouched)
but with HarnessScope.liveDictation: it reaches liveDictationOperations only
and gets unsupported_client for every gated tool, and a coding harness gets
unsupported_client for drop_live. Same one Yes and store; the card asks "Let
Whycode show your dictation?" and its VoiceOver detail and Settings row name
that scope only. The gate answers it itself with the client's pid: phase,
takeId, level, energy (VoiceOrbView.voiceEnergy before smoothing,
recording only) and the take's words only while the
phase can still deliver and the take's target pid (captured at
startDropTurnTelemetry) is the caller. Partials carry the take id of their
session; endTake() runs from endDropTurn (before the trace guard) and on
every idle/deliveryFailed phase (endTakes(on:)). On-device partials report
through onTranscriptWindow whether their ~14 s window has shifted; only
shifted windows are stitched onto the words already sent (DropLiveFeed.stitch,
words or characters). showsLiveText keeps an opt-in for
1.5 s; while it holds for the take's target, onTranscriptUpdate skips the
wing. Not listed in tools/list, unknown to AppControlController (the built-in
Agent cannot reach it), never logged. WHY:
.project-docs/decisions/2026-11-24-drop-live-for-dictation-clients.md

Agent answers: native Whytap Agent keeps intermediate text hidden and completes
with a sole finish_answer call containing status, answer, insert_text, sources
and actions; on direct Anthropic a finished plain-text reply (end_turn, text
blocks only, no tool call) is also the answer, with no sources or actions of its
own; links, paths and commands in its text become cards as for every answer.
Strict tool schemas and application-required completion preserve the selected route.
Claude uses auto tool choice directly and through OpenRouter to avoid unsupported
forced-tool HTTP400s; other Agent routes request required tool choice. In all cases
local validation rejects missing/unknown fields, empty/source-only prose answers, invalid
cards and mixed final/tool batches. No automatic repair or repeated actions.
An unverified answer shows the model’s explanation directly. Clarification
requests keep their heading. Invalid finals are errors and stay out of History.
Structural checks do not prove factual correctness.
Recent context includes returned card descriptions/destinations, and History
persists visible text together with cards in both blocks and Markdown.

An action-only turn may end with a compact check in the right wing.
An unconfirmed action or Telegram delivery gets its own non-retryable
notice. A connector error is reported separately. An approved send needs a
valid tool result under the same lease and pin. Missing or malformed replies
never produce a check or trigger another send.
Native finish_answer uses status done with empty answer, insert_text, actions
and sources. AgentActionReceipt
requires evidence of a successful operation in this turn. An approval alone
cannot complete it. For simple native shell commands that create an empty
file, NativeAgentFileCreation checks the target before and after the command.
Confirmation requires a clean exit and a new zero-byte regular file at that
path. Agent errors never offer to replay the command. A standalone error
has one rounded border inside the answer panel. The message wraps and
scrolls under the fixed title only when it exceeds the available height.
AskResponseStore waits for done, then AgentController saves
✓ in History. IslandAgentFlowStore clears the check after 1.6 seconds or when
a new turn or Drop needs the wing.
WHY: .project-docs/decisions/2026-12-19-agent-action-check.md
NativeAgentAnswerArtifacts also turns ordinary final HTTP(S) links and returned
absolute/tilde paths into the same keyboard-action cards if the model omits
card metadata in a valid final. Explicit metadata wins; destinations deduplicate and cap at 20.
The fallback scans at most 32,000 characters, skips ordinary code/config fences
(a closed shell fence's single command line becomes an Insert card),
and does no network/file I/O or extra model call. It formats returned paths,
not verifies their existence; nothing opens or inserts before user interaction. A
folder answer provides the verified absolute path in a copyable code fence
and a path action for open/insert. Simple answers use 1–2 short sentences;
longer answers remain available when requested.
Insert card: finish_answer.insert_text (required in the strict schema; absent or
null from a lax endpoint means none) becomes the first, preselected copy card,
whose Insert pastes into the field the user came from and replaces their
selection. The prompt fills it with the complete result when the user gives
text (selected or pasted) and asks to rewrite, shorten, translate, fix or
reformat it or asks for a message, and with the one exact command for how to
install/update/run questions, whose answer leads with that command; links
only support it. Empty for plain questions. One enclosing fence is unwrapped.
Cards are ordered insert text, the answer's own commands, other copy actions,
paths, then sources.
Without the field, a closed bash/sh/zsh/shell/fish/console/terminal fence with
one command line (no script, continuation or heredoc; at most three) is the
card. WHY: .project-docs/decisions/2026-11-22-agent-insert-card.md
The native capture_screen tool uses the app's Screen Recording grant
and sends one JPEG from the island display to the selected model.
For an interactive native turn with actions enabled, AgentWorkTurn keeps
the original frame in memory so a later request can edit it. Other turns
use AgentScreenCapture. Neither path creates a file or changes the clipboard.
The separate screen MCP helper remains for compatibility. The settings MCP
scope does not accept capture. WHY:
.project-docs/decisions/2026-12-26-agent-objects.md

AgentWorkspace lives in the app and binds working copies to the conversation,
model route and working directory. NativeAgentAppControl adds the interactive
catalog to the existing operation selector. AgentWorkTurn checks its generation,
cancellation and optional AgentLiveTurn before applying results. AgentShot
tracks the original pixels and a revisioned list of edits. AgentDraft retains
text revisions. The card uses the current turn and flattened preview. The
whytap-shot-ocr helper can repeat local recognition in a fresh process.

AgentLiveSession owns the open conversation. A click in the empty Agent
composer starts LiveMicrophoneInput. LiveSpeechGate splits 16 kHz mono
PCM into utterances. TranscriptionSessionFactory.makeLive uses the current
Agent voice route. Only completed utterances reach AgentController.submitLive.
Speech onset stops system speech and revokes the preceding job. A Voice
turn uses the same native provider, history and approval path as text.
AgentMacAccess resolves installed apps and inspects front-window controls
using AgentMacWindow. Each control action requires review, fresh state
and a one-use control reference. WHY:
.project-docs/decisions/2026-12-26-agent-live.md
.project-docs/decisions/2026-10-22-native-agent.md
Whytap controls in the Agent: the native Agent gets the shared plugin
operations (AppControlMCPServer.nativeTools) through ONE strict tool, whytap, with two
required strings: operation (enum of the MCP names) and arguments (a JSON
object string following that operation's MCP schema; descriptions and schemas
are listed in the tool description). Separate strict tools broke Anthropic's
limits (20 strict tools, 16 unions per request) and OpenAI's nesting depth; a
test checks every route's first request. NativeAgentAppControl runs app operations
in process through the broker's AppControlController. Case operations use
CaseMCPServer's validators and public responses, with a direct call to CaseBroker.
Only this internal path chooses the built-in registration. It cannot resolve a
command environment. Drafts require an exact authorized project and never save
a value. Deletion requires Case confirmation even in Bypass.
WHY: .project-docs/decisions/2026-12-19-native-agent-plugin.md
  An optional field's null
that its schema does not accept means not given; the controller validates the
rest. Each confirmed write becomes one app-owned line, built from the saved
value, shown as the step label and above the answer ("Drop Smart cleanup →
model"); todo_add's status saved on a reused task too, identical repeats stay
quiet. Meetings need no harness prompt (the user is at this Mac) and stay
untrusted content. No key values, clipboard or commands; the prompt paragraph
is added only with the tool and never mentions the reply language. Offered
only when the app installed the controller (packaged app), never in tests or
swift run. External coding tools connect via the Whytap plugin. WHY:
.project-docs/decisions/2026-11-22-native-agent-app-control.md
Island tools and hotkeys (Agent and `whytap mcp`): whytap_toolbox_get lists
the pinned order and every tool with its hotkey; whytap_toolbox_set pins
(optionally at a place) or removes a tool through HoverLayoutStore
placeTool/removeTool (Settings stays last, a removed tool keeps its hotkey);
whytap_hotkey_set assigns or clears a tool's hotkey through
HotkeyPreferences.assignToolShortcut (Hotkeys Save, shared with the Hover
Hotkey block). Keys follow the whytap://hotkey rule (⌃ or ⌥, no Quit, no Soon
tool); another action's keys are refused as hotkey_conflict, never taken over.
Refusals name the nearest free keys; an Option combo that types a character
is assigned with typesInTextFields (current layout, UCKeyTranslate). Both need
the exact current value as expected; lines "Toolbox + Shot", "Toolbox −
Monitor", "Hotkey: Shot — ⌥S", joined as "Toolbox + Shot · ⌥F (no longer
types “<character>” in text fields)" in one turn; repeats are quiet. Descriptions call
them hover tools / quick actions / Toolbox / menu. For how-to questions the Agent
can read whytap_toolbox_get and give the current hotkey. For direct requests
the interactive native Agent uses whytap_features to find the relevant
operation, including whytap_shot_capture for editable screenshots.
The external hotkey and Toolbox contracts stay unchanged. WHY:
.project-docs/decisions/2026-11-22-agent-toolbox-hotkeys.md
.project-docs/decisions/2026-12-26-agent-objects.md
Every hotkey (Agent and `whytap mcp`, AppControlHotkeys): whytap_hotkeys_get
lists each Settings → Hotkeys row (dropVoice, agentText, agentVoice,
googleText, googleVoice, meetingRecord, openEdge, linkInsert/Open/Next/Previous,
agentClose), every tool as tool.<id> and the fixed Help ⌥H / Escape close,
with keys, display, mode (hold/toggle for voice, tap otherwise), allowed
modes, canChange, clearable and default. whytap_hotkey_set with hotkey sets
keys and/or mode, clears a tool shortcut or Open Edge, or resets to defaults.
It parses exactly what the
recorder records (any modifiers or none + one key, right_command/right_option
alone, space alone for Drop), applies FeatureHotkey.assign/setGesture (Space
is Drop's alone and forces Hold) and saves through HotkeyPreferences.apply,
so the conflict model and the monitors' published observers are the Settings
ones and the change is live at once. No agent-only key rule: replies carry
bound, previous, a one-call undo and a takenEverywhere line for keys taken
from other apps (a hold Drop on a bare key still types on a quick press). The
older tool form keeps the ⌃/⌥ link rule. WHY:
.project-docs/decisions/2026-11-28-agent-all-hotkeys.md
Drop lists from the Agent and `whytap mcp` (AppControlDropLists): Vocab
(whytap_vocab_add, VocabularyCache.add/validate) and Filler
(whytap_filler_add, FillerTermsStore.add/validate), 1–20 entries each, the
editors' own stores and rules; open editors reload from the stores'
notifications and every take reads the lists. One invalid entry adds nothing
(line breaks and control characters are refused, joiners like U+200C pass);
an existing entry is reported in its saved form, never rewritten.
whytap_vocab_remove and whytap_filler_remove take 1–20 named entries out
through the stores' remove (any letter case, request and saved entries both
trimmed): removed with the saved spelling, missing when not there (no error),
at most 50 characters each checked before any change, confirmed against the
whole saved list, no way to clear a list. The native Agent and external
harnesses share these operations.
WHY: .project-docs/decisions/2026-12-19-native-agent-plugin.md No read, no
per-route promise (each route sends what its model supports).
External harnesses need HarnessAccessGate's Yes (gatedOperations), with
HarnessConsent rechecked right before the write; the built-in Agent adds or removes only entries
the current request names. App-owned change lines are escaped as Markdown
literals in the answer ("Vocab + __init__" renders as saved). WHY:
.project-docs/decisions/2026-11-23-agent-drop-lists.md

Clipboard history retains the newest 50 local entries across launch, quit and
sleep/wake. Do not reintroduce automatic lifecycle wipes. New copies evict only
the oldest excess rows and their image sidecars; the current History feed shows
20 clipboard entries in a scrollable five-row viewport (Agent/Drop keep 10),
without deleting other retained rows. Clipboard rows have no context menu.
The user removed per-entry Delete on 2026-11-21, so only the 50-entry cap
removes rows. History key monitors ignore keys while a modal alert is open. WHY:
.project-docs/decisions/2026-11-21-clipboard-no-entry-delete.md
HistoryHoverKeyMonitor selects the first available entry in a fresh feed.
The feed is newest-first, except when opening a saved Drop by its explicit ID.
Left and Right switch tabs, stopping at the ends of HistoryHoverView.modeOrder.
Up and Down move within the current feed and scroll the preview into view.
The pointer takes over after it moves. Return or keypad Enter requests one
paste to the captured target. A change of source or focus invalidates a
queued request before dispatch. Marks retain their order across tabs.
The eager scroll stack retains hidden rows. Only the part of each row inside
the results viewport accepts pointer hover or anchors a preview, including
while scrolling to the keyboard selection.

Island History pastes several rows in one opening: with a paste target,
⌘-click marks rows in click order (a blue numbered badge; ⌘-click again
unmarks), Enter pastes the marked rows instead of the hovered one and closes
History, and Escape clears the marks. Plain click (copy) and plain Enter on
one row are unchanged; the footer teaches ⌘-click (Select), then with marks
Paste N to <app> and Esc Clear. HistoryPastePlan keeps mark order and merges
neighbouring rows of a kind: files go out as one multi-item paste (one Cmd+V),
texts as one paste a line each, and every image is a paste of its own (a
pasteboard with several images gives Chromium/Electron only the first); text,
image, image is three pastes, stopping at the first that fails. Text and image
pastes are promised data (PromisedPasteboardPayload): HistoryPasteReadWaiter
replaces the pasteboard only 150 ms after the target's last read of it (2 s
fallback; files, without a read signal, wait 400 ms). After the last paste
was read the user's clipboard from before the series comes back, unless a
newer copy replaced the series' content, which also stops the rest.
A single selection stays on the clipboard. Both single and multiple
selections share the Drop paste queue and wait for any previous restore.
History binds the destination shown on opening, including any focused window
and field the app exposes through Accessibility. The process must still be
running and in front. Every successful write returns its own generation
for suppression and delivery. AutoPasteEngine checks the recipient and
generation through V-down, posts tagged events only to that PID, and
releases any pressed keys there if focus moves. Focus, modifier and
publication waits yield the main thread, as do the 12 ms gaps for History.
Marks live only while the panel
is open and survive the Agent/Drop/Clipboard tabs. Marks work everywhere
(island with or without a paste target): a plain click while rows
are marked copies all of them in mark order as one pasteboard
(HistoryPasteboardWriter.writeAll: texts one string a line each, files and
images one item each, mixed rows one item per group in order) and clears the
marks; without a target Enter leaves the marks alone. Whether Enter may paste
marks follows the target name live: the island sets it in the same panelMode
change that shows History, after the panel appeared. The drawer keeps click actions
and the paste destination on separate lines. The target line includes
Enter and appears only when a target is available.
The older one-line formatter still builds a row of
plain-text HistoryHint blocks (HistoryHoverView.hints) with hairlines between
them, no icons or keycaps: "Click to copy | ⌘-click for several | Enter to
paste to <app>"; with marks "Click to copy N | Enter to paste N to <app> | Esc
to clear". The row steps
from 9.5 pt to 8 pt (ViewThatFits); only then the app name truncates. Multi-row pastes and copies
stay out of clipboard history. WHY:
.project-docs/decisions/2026-11-22-history-multi-paste.md,
.project-docs/decisions/2026-11-28-history-multi-paste-every-image.md,
.project-docs/decisions/2026-11-22-history-multi-copy.md,
.project-docs/decisions/2026-11-22-history-hint-keycaps.md
The History connection sets secure_delete=ON, so cap evictions and agent
trimming zero freed bytes and pages. After store setup,
scrubFreePagesInBackground VACUUMs each database file once off main (version in
its own history_maintenance table, so a restored older copy is scrubbed again),
keeping every row and id, then truncates the WAL. Too little space (2x live rows
+ 64 MB) or an incomplete checkpoint records nothing and retries next launch.
WHY: .project-docs/decisions/2026-10-22-history-free-page-scrub.md
After a successful ordinary paste, Drop submits its history row directly to
the serial SQLite queue. The next Edit offer can proceed during the scrub.
Later reads, edits and trimming follow the insert. Ordinary quit drains
submitted Drop writes. Failed deliveries, abandoned Edit retries and paths
requiring a confirmed row ID still use synchronous inserts.
Startup seeds only the current pasteboard change counter. Dictation
write/restore suppression remains. Before
replacing a running older binary with the old quit purge, preserve local
clipboard data privately and restore only clipboard rows/assets after quit.
WHY: .project-docs/decisions/2026-10-18-clipboard-retention.md
Changes marked with nspasteboard.org Concealed, Transient or AutoGenerated types
on any item (password managers, Backup's recovery-code copy) are excluded
from storage. Initial markers skip payload reads; a second type check discards
markers added during a read. The watcher advances its change count and logs
only marker names. WHY:
.project-docs/decisions/2026-10-21-clipboard-privacy-markers.md
A copy made on another Mac (Universal Clipboard, com.apple.is-remote-clipboard)
is skipped the same way, so the watcher never starts its transfer; the user's
paste still does. Every other copy's content is read on a background queue, one
read at a time. Main checks suppression and admits only settled snapshots.
A separate serial queue classifies admitted copies in order and handles
thumbnail creation, sidecar writes, SQLite inserts and eviction. The poller
defers further reads while a write is pending. Shutdown drains accepted
writes independently of outstanding reads.
A nonempty PNG takes precedence without fetching TIFF. ImageIO creates a
PNG thumbnail up to 128 pixels on the long side. A failed decode leaves the
thumbnail empty. Only the sidecar stores the original bytes. Whytap's own
writes are skipped on the tick that sees them, without a read. WHY:
.project-docs/decisions/2026-12-10-clipboard-remote-copies.md

Installation: SidekeyAppMain checks InstallationGuard before constructing the
app delegate. A read-only or AppTranslocation copy shows Finder installation
instructions and quits before permissions, provider discovery or updates.
ApplicationInstanceCoordinator then acquires one common prod/beta/worktree lease
before constructing AppDelegate. A second copy offers to activate the owner and
quits without starting permissions, providers or hotkeys. Legacy binaries launched
later cannot honor the lease. The Settings footer shows only the actual app name
and display version (plus the Update button while an update is known, see
Update flow), separated from the Whytap website and GitHub links by a thin rule.
All footer text uses the same size; the links have icons, a pointing-hand cursor,
hover/press highlights and destination tooltips. Detailed build identity stays
in bundle metadata, outside this compact footer.
WHY: .project-docs/decisions/2026-10-19-one-running-copy.md
`--installation-check` loads the packaged executable and verifies resources
without starting the app runtime. User guide: `docs/install.md`. Policy:
`.project-docs/decisions/2026-09-10-public-installation.md`.

Targets: library `Sidekey` (all app code) + thin executable `SidekeyApp`
(product `Sidekey`, `SidekeyAppMain.run()`) and `SidekeyTests`. Flavors: `prod` (default) and `beta` (`-DBETA`: separate
bundle id, keychain service and feed), see `Sources/Sidekey/BuildConfig.swift`.

## User artifact backup

Settings → Integrations connects GitHub using an existing CLI login or an access
token. Settings → Backup shows its synchronization status, a GitHub Releases link and Back up /
Restore backup. Back up always includes all supported user data and stored keys,
except meeting audio and the History database (see below), uploads and verifies ciphertext, then displays the recovery code without a
paste-back step. Restore takes only that code and stages every included section
from the newest completed matching-key GitHub snapshot by authenticated capture
date, without a selection/confirmation wizard. A new Mac restores existing
copies before uploading under another recovery key. Repeat code display requires Mac
authentication; a never-presented first code keeps a save-code status visible.
A normal quit and relaunch applies it; the running stores are never replaced.
The only backup setting is a visible Automatic backup switch; there are no
management/history disclosures or folder picker. Existing automatic schedules,
folder destinations, local encrypted history and unfinished maintenance recovery
remain compatible internally. The first successfully created GitHub backup enables
automatic sync. Existing verified GitHub copies adopt it once. Pausing (the switch
or cancelling a sync) persists across restart, is re-read each poll, and Back up
then saves one copy without resuming. Pending edits, failed transfers,
pauses and maintenance never show Backup synced. Background sync keeps the same
recovery credential without revealing it. WHY:
`.project-docs/decisions/2026-10-20-backup-auto-sync.md`.
The 60-second poll only marks detected changes pending. Automatic complete
captures start at most hourly, changed or not, and need room for one more archive
plus a 10 GB reserve (2 GB for Back up); transfer retries keep their own backoff.
Local archives are only unsent snapshots, resumable transfers, restore checkpoints
and the newest copied archive (the next delta parent), released after each upload
and at launch; entries whose archive vanished are forgotten. GitHub copies are
never deleted automatically. WHY:
`.project-docs/decisions/2026-10-21-backup-capture-pacing.md`.
Backups carry meeting text only (catalog, notes, transcripts) and no History
database (clipboard, recent dictations, agent answers): retained audio is
debugging material and made every snapshot gigabytes; clipboard can be copied
again. The history section holds Costs. Neither meeting audio nor the History
database churns the change probe; Costs changes remain tracked.
Restoring a newer archive leaves this Mac's recordings and History untouched;
older archives still restore them, recordings parked. WHY:
`.project-docs/decisions/2026-10-21-backup-essentials-only.md`.
At least hourly while running and idle, coherent content is hashed even without
metadata changes. Only changed content creates a new encrypted archive. Calendar
refresh-token rotation uses the same client-identity comparison as settings
history; the next real snapshot still contains the current authorization. Capture
precedes network transfer: retain the freshest pending automatic generation and
a resumable upload, coalescing only superseded unprepared automatic snapshots
after a verified replacement is durable. Network failures back off, including
a connection check after an offline launch, while
actual authentication/permission/public-repository failures require reconnecting.
GitHub rate-limit deadlines are respected. A missing saved draft falls back to
the verified snapshot tag or a new managed draft. Unchanged unsupported inputs
retry at most hourly. Startup removes recognized abandoned scratch generations
and unindexed transfer files, preserving indexed/resumable/recovery data and
files protected by unreadable or explicitly parked catalogs.
Older schema-4 archives restore retained recording originals and repair
checkpoints as inert files, excluding active provider jobs. Inactive configurations and
coexisting older copies survive repeated restores; schemas 1–3 remain readable. Local Case application
policies precede imports, including matching identities with different UUIDs.
WHY: `.project-docs/decisions/2026-10-21-backup-reliability.md`.
A resumed upload accepts an existing draft part when GitHub's reported
`sha256:` digest matches the local part, without downloading it; a mismatch
replaces it, and assets without a usable digest are compared by one download.
New parts and the index are still read back before publishing. Settings shows
"Uploading backup part N of M…". WHY:
`.project-docs/decisions/2026-10-21-backup-resume-digest.md`.
GitHub connection checks are read-only; Connect is the only action that can
create the private backup repository. Connect keeps an existing Exodia-Backup
(under the name GitHub reports after a rename), otherwise uses or creates
Whytap-Backup, and saves the name per Mac (backup.github-repository.v1; absent
means Exodia-Backup); reconnecting the same account keeps the saved one, and a
token that cannot see it gets an access error without moving the destination. Release tags and formats are unchanged. WHY:
.project-docs/decisions/2026-11-21-whytap-backup-repository.md
Connection alone never backs up data.
Keys & models routes, server registrations and their provider keys are included.
Costs history is exported by the live AIUsageStore actor and verified with a
strict schema/row validator. Restore retains target-only spending and the best
known price per request ID; older archives without Costs leave it untouched.
WHY:
`.project-docs/decisions/2026-10-20-simple-github-backup.md`.
Workspace traversal and change detection honor valid regular `CACHEDIR.TAG`
markers on nested Monitor/Notify directories. Tagged runtime dependencies are
excluded with an archive warning; nearby scripts, configuration and working
data remain included. Names alone never exclude a directory and links are not
followed. WHY:
`.project-docs/decisions/2026-10-21-backup-tagged-caches.md`.

Settings sync (Settings -> Backup -> Sync settings between Macs, off by
default) keeps preferences and provider keys the same on Macs sharing one
recovery code. SettingsSyncService keeps one document sealed with the backup
key (AES-GCM, readable key ID) at whytap-sync/settings.v1.json
(settings-beta.v1.json for beta) in the same private backup repository,
through the Contents API: conditional GET with ETag, PUT with the blob SHA, so
a write that lost a race re-reads, merges and retries (three attempts). Rounds
run every minute and 2 s after a defaults change. Items are the backup
allowlist minus per-Mac ones (island display, calendar accounts and their
rotating tokens, the routing repair copy) plus the backup's provider key
accounts minus calendar.*. Each item merges alone: the later change wins, ties
go to the greater device ID, a removal is recorded so a deleted key is deleted
everywhere. The routing document is one item. A Mac that turns sync on
joins: shared values replace its own, its extra items
upload; the previous values stay in local settings history. A Mac has joined
once it takes an existing shared document (the first Mac, once its upload
succeeds); values it had before are stamped at the epoch and never replace a
shared entry. A local ledger (Application Support/<bundle id>/
settings-sync/ledger.json, hashes only, never backed up) records what this Mac
agreed; turning sync off deletes it. Before a restore starts writing, it
marks the individual preferences and provider keys it will write or reset.
Those items join again after a successful restore. Other items keep their
agreement and unsynced edits, including preferences an older archive could
not contain. A rollback leaves the agreement intact. While a round runs
it alone writes the ledger; edits seen meanwhile
keep their time in memory for the next round. A round stamps
local edits in the ledger before any request, reads local values again after
the read, saves the agreement before applying (a refused Keychain write keeps
its old agreement) and checks the repository is private before writing. The
cache is bound to the key ID; flipping the switch or a pending restore stops a
round before it writes. An unreadable Keychain item or defaults value stops the
round, never reads as a removal. Another recovery code is reported and never overwritten; values this
build rejects and items from a newer app are left alone. Stores that keep their
own copy reload (SettingsSyncLiveReload: routes, hotkeys, Hover layout,
notification sounds, Brightness keys, island helpers, Drop mode, capability
flags, idle hide). WHY: .project-docs/decisions/2026-11-20-settings-sync.md

ArtifactBackupEngine receives the actual live MeetingsStore/AIUsageStore
instances, whose export methods freeze database/sidecar generations. Restore
validates into a parked transaction and applies before any stores or jobs open,
with durable rollback of files, preferences and provider keys. Committed
transactions resume finalization after a crash; replaced generations and their
encrypted before-state keys are retained. Never discard an unfinished rollback
because Keychain retries are exhausted. The startup recovery UI accepts the
saved code without opening stores. Case merges into the target's own vault/key. Imported
jobs and Notify/Monitor configurations stay inert pending review. No Whytap
backend, automatic GitHub Actions, silent source changes or forced restart.

Guide: `docs/backup.md`. WHY:
`.project-docs/decisions/2026-10-19-config-backup.md`.

## Screenshots

Shot freezes the visible Edit layer locally when screenshot protection is
off. The capture filter excludes that panel and protected Case banners for
both Shot and Agent. Selection releases other displays. The editor owns
Escape before active Edit, and export requires a completed gesture. A copy
queued during Download reuses the finished PNG. Vision receives cancellation
for text and contour requests. A cancelled reader releases its crop without
cancelling shared OCR preparation. ClipboardWatcher serializes local History
persistence and bounds new image thumbnails to 128 px on the long side.
WHY: docs/decisions/2026-12-26-shot-capture.md.

Text annotations are edited directly on the canvas: choose Text, click a point
inside the crop and type. Existing labels reopen at the clicked caret position.
A separate hover/selected handle moves text (also Tab + arrows); text gestures
select/edit characters. Return commits live text before copying/exiting,
Shift-Return adds a line, Escape restores the current edit. Empty labels add no
undo step; finished edits/moves have screenshot undo. Text layout is shared by
native editing and flattened export; selection/handle/caret chrome is excluded.
WHY: `.project-docs/decisions/2026-10-20-screenshot-toolbar.md`.

Screenshot is an action tool in hover search with an optional named
hotkey. ScreenshotCoordinator explicitly captures displays with ScreenCaptureKit,
then shows a frozen selection canvas and a wrapping native toolbar exposing all
commands, Copy & exit with a centered Return keycap, and Download. The keycap
uses HotkeyHintView through a click-through hosting view inside the same native
button; its label and keycap group are centered together. Color/width and other contextual controls
live in a separate adjacent ScreenshotToolSettings panel. Every toolbar and
settings control has short hover help (what it does, plus its key) shown by
ScreenshotHoverHint: one click-through panel just above screen-saver level,
after 0.45 s, at once when moving to the next control, hidden on exit, click,
key or editor close. AppKit tool tips never appear in this inactive editor, so
ScreenshotToolbarButton keeps its toolTip text without registering one; the
text is also accessibility help. Hover search finds Shot by OCR words
(OCR, copy/recognize text, text from screen, also in Russian) and labels that
result "Shot — Copy text". WHY:
.project-docs/decisions/2026-11-22-shot-hover-hints.md. Capture requests the
filter's full Retina pixel dimensions with best resolution; PNG export keeps
those pixels without resizing. Repeated activation
preserves the editor; unchanged display notifications are ignored. Capture has
its own 10-second deadline with retry, cancelled before editing. Unknown keys
are consumed locally to avoid recursion through ScreenshotCapturePanel; Tab
traverses both bars. Generated-fixture capture tests inject private notification
centers and no foreground app through ScreenshotCaptureEnvironment, isolating
real Space/display changes and focus. Production uses the system environment.
Both bars avoid the display's top safe area. PNG stores
Retina point scale as well as full-resolution pixels. The visible Hover state
is held until capture freezes its pixels; Whytap surfaces are included, and no
island wake or dismissal happens first. A shortcut launch adds a click-through
HotkeyHintView to the frozen canvas under the pointer. A second distinct
press selects the whole display during the system double-click interval or
while the hint is visible. Starting a drag on any display removes the hint.
The editor uses the original frozen frame. Enter without selection does nothing. Mouse
double-clicks never select a display. Return copies the selected area
and closes, waiting for pending redaction. Download writes collision-safe timestamped
PNG files into Downloads and shows the actual filename without closing. Arrow,
Shape, Pen, Text, Redact, Numbered steps, Scroll and Copy text remain on the main toolbar.
Pen with Shift held draws one straight line from the press, snapped to
45 degrees and shortened (never bent) at the crop edge. There is no Select/crop button or V shortcut; initial area selection
remains a drag. Clicking the active tool again stops drawing and permits
selection/annotation adjustment without an extra selector. Highlighter,
Spotlight, Pin above windows and
Output size are removed, including their commands/shortcuts. Copy text uses accurate
on-device Vision recognition on the flattened, edited crop, including black masks,
then copies plain text and closes. Empty/error results keep the editor open;
Escape cancels the Vision request and generation checks reject late results.
Rendering and OCR run off the UI thread. Whytap starts one utility-priority
Vision preparation request on generated text at launch. An early Copy text
waits for that same task off the UI thread. The local Screenshot log records
only the OCR phase, crop dimensions, and Vision duration.
WHY: `.project-docs/decisions/2026-11-28-shot-ocr-warmup.md`.
Copy text can also be assigned to an arrow without
changing existing bindings. Cmd-Z / Shift-Cmd-Z undo/redo screenshot edits
from every screenshot panel through both key-equivalent and direct window dispatch,
using physical Z so Russian input works; focused text fields retain native text undo.
ScreenshotToolbar contains four grouped shortcut buttons, each enclosing its tool icon and arrow keycap: Up Redact, Left Shape, Right Pen, Down Text by default.
The whole pair shares its border, hover, pressed, focus and drop target; wider gaps separate assignments.
Drag a toolbar tool/action or an existing assignment onto a pair to replace
only that destination, or click anywhere in the pair for a native assignment menu and per-arrow
reset. Changes save immediately through HotkeyPreferences.screenshotArrowBindings;
Help and settings backups share it. A saved Share action falls back to the
default for that arrow. Other custom mappings survive. The previous unmodified stock map
migrates once to the new four drawing defaults.
The earlier Settings-only assignment surface is removed. Bare arrows use those actions.
An arrow assigned to another tool also switches from a new empty label.
Entered text and marked input keep native cursor navigation.
Shift-arrows move the crop and Option-arrows resize it. Agent Useful Links
releases its Carbon registrations while Screenshot is active, restores the
latest visible actions afterwards, and invalidates stale callbacks. Redact defaults to an opaque black rectangle. The optional Text and
numbers mode uses fast Vision regions plus a bounded isolated-glyph atlas.
Both modes store mask coordinates in the document. Old arrow assignments
retain the stored blur identifier. Scroll reads on demand during manual
scrolling. The first unambiguous match sets the horizontal or vertical
axis. An actor tracks the current viewport separately from the captured
extent. Revisiting an area adds no duplicate pixels. Fixed-size bands grow
at either edge and Done returns a native-size document to the Shot editor.
WHY: docs/decisions/2026-12-26-shot-scroll-redact.md.
Exports flatten edited
pixels. No capture is persisted before an
explicit export. Active editing/processing/dialogs block app-initiated update
restarts; screen/Space changes and sleep cancel stale captures. This system OCR
is separate from the removed app-managed speech/LLM models. Guide:
`docs/screenshots.md`. WHY:
`.project-docs/decisions/2026-10-20-screenshot-toolbar.md`.

## Permissions

- **Screen Recording** for Shot and requested Agent screen context.
  Settings -> Permissions shows a green circled checkmark when granted, or
  the same Allow button used by the other permissions when missing, without
  status chips or an action on a granted row. Only explicit capture or Allow
  actions request access, never launch or refresh. Settings Allow uses an async
  ScreenCaptureKit content request without capturing pixels or audio. A pending
  request shows progress and ignores repeated clicks. WHY:
  .project-docs/decisions/2026-10-26-first-launch-permissions.md. Returning
  from System Settings refreshes the status; it never gates launch/Drop readiness.
  The first Allow of a launch for Keyboard control or Screen Recording only
  asks macOS and never opens System Settings itself: a pane opened beside the
  request listed no Whytap on a clean Mac. The button then reads Open Settings
  and opens the pane on later presses; the asked state is not saved. WHY:
  .project-docs/decisions/2026-11-19-permission-request-before-settings.md
  First-use surfaces (Screenshot, the onboarding) ask through one function,
  ScreenRecordingAccess.shared.requestOnce(): that ScreenCaptureKit request at
  most once per launch (in memory), never CGRequestScreenCaptureAccess, and the
  caller shows nothing beside it. Screenshot (ScreenshotPermissionGate) starts
  no capture session on that press; presses within 1 s are repeats and do
  nothing; later presses without access show Whytap's help. WHY:
  .project-docs/decisions/2026-11-22-shot-single-permission-prompt.md

- **Accessibility** gates `NSEvent.addGlobalMonitorForEvents`
  (`RightCmdGestureMonitor`; `EscapeCloseEventMonitor` consumes only the first
  bare Escape press for a visible Agent answer, drains its repeats/key-up and
  releases the next press to the user's app. It yields during Drop recording, Screenshot,
  Case approval and shortcut recording, and stays off in agent recording,
  composing, acting-only and idle without an answer. WHY:
  docs/decisions/2026-10-23-agent-answer-escape-consumption.md), the AX check
  of the focused field (`PasteTargetValidator`) and, empirically, the active
  `CGEventTap` in `SpaceHoldMonitor` and the optional Brightness keys tap
  (`BrightnessKeyEventTap`), the optional Type Helper tap (`SwitchKeyTap`) and the Case approval tap (`CaseApprovalKeyTap`,
  only while a prompt is queued; clicking remains available without the tap).
- **Post Event** gates `CGEvent.post` for the synthetic Cmd+V and Backspace,
  and for the Backspaces and Unicode key events Type Helper uses for corrections
  (`CGPreflightPostEventAccess` / `CGRequestPostEventAccess`, a separate TCC
  bucket from Accessibility since 10.15; Tahoe shows both in one panel).
- **Input Monitoring** on macOS 27.3 and later is part of Keyboard control.
  Drop checks Accessibility, Post Event and listening both at launch and
  now. A grant made after launch requires a restart before Drop can start,
  the shortcut can report Ready or the repair window can close automatically.
  On earlier systems Input Monitoring is a lazy fallback requested once if the tap
  could not be created while Accessibility is granted. Tap/toggle Drop uses
  Carbon `RegisterEventHotKey`, modifier Drop uses `ModifierOnlyHotkeyMonitor`;
  neither needs it. The tap reads all key events but handles only the trigger
  key and Escape; key contents are never logged or persisted.
- **System Audio Recording** (TCC `AudioCapture`) gates the CoreAudio process
  tap used for the other side of a meeting. Requires
  `NSAudioCaptureUsageDescription` (contract: `PackagingRebrandTests`);
  without the grant the tap silently yields zeros, so `SystemAudioVADProbe`
  rebuilds it at every recording start. macOS has no status check for it:
  the first non-zero sample any capture hears (`CoreAudioSystemAudioSource`)
  is remembered by `SystemAudioAccess`, after which Settings shows System audio
  as Allowed ("?" and "macOS asks at the first recording" only before that).
  The Subtitles overlay offers "Open audio permissions" only after 5 s of
  silence while no capture has ever heard sound. A grant withdrawn later is
  not noticed. WHY: .project-docs/decisions/2026-11-25-system-audio-heard-means-allowed.md
- **Microphone** for Drop, agent voice and meetings.

Drop reconciles failed installations and permission changes on activation,
reopen, Settings Refresh/Retry and a bounded quiet polling session. Carbon tap
shortcuts remain registered without AX so invocation can show permission repair.
Permission checks guard Start only; Stop is always available. Rebuilding active
capture monitors waits until capture ends. Background polling never asks for a grant.

## Commands

```bash
# Source build: existing local Sidekey Dev identity, or ad-hoc fallback.
# No Apple Developer account. macOS may require permissions again after rebuilding.
# Use the packaged app, not `swift run`, for permissions and resources.
./scripts/dev-run.sh --run

# Tests
swift test

# Harness-neutral change discovery and environment check
python3 scripts/customize.py discover --json
python3 scripts/customize.py doctor --json

# Explicit ad-hoc local build if no local certificate is desired
SIDEKEY_DEV_CODE_SIGN_IDENTITY=- ./scripts/dev-run.sh --run

# Community binary: local universal build, Developer ID team signing;
# a run that publishes also notarizes (EXODIA_NOTARIZE, key from Whytap Case)
FLAVOR=prod ./scripts/user-release.sh --preflight-only
# Commit relevant build inputs before the build; retain the adjacent DMG manifest.
# The team's Developer ID certificate comes from the login keychain.
FLAVOR=prod ./scripts/user-release.sh --build-only
# A publishable build-only archive is notarized and stapled:
FLAVOR=prod EXODIA_NOTARIZE=1 ./scripts/user-release.sh --build-only
# Publishing also needs the project's Sparkle signing key and GitHub access
FLAVOR=prod ./scripts/user-release.sh --upload-only
```

Test runs play no sound. `SystemSoundGuard`
(`Tests/SidekeyTests/Support/SystemSoundGuard.swift`, installed at bundle load
by the `SidekeyTestBootstrap` target) turns the AppKit alert off for the test
process and ends the run with a report naming each test that asked for a
sound. A test whose key reaches the end of a window's responder chain, or that
plays a sound file, fails: the app would beep for the user in the same place,
so fix the app or wrap an intended case in `SystemSoundGuard.expectingSound { }`.
A key sent through `NSApp.sendEvent` without a key window is only reported (a
test process has no key window). WHY:
`.project-docs/decisions/2026-11-23-silent-test-runs.md`.

Test runs put no window on the screen and never take focus.
`OnScreenWindowGuard` (`Tests/SidekeyTests/Support/OnScreenWindowGuard.swift`,
installed by the same bootstrap) keeps every window order-in away from the
window server and remembers it, so `window.isVisible` is still true for the
code under test after `show()` and false after order-out or close; a test may
call the app's real `show()`. `NSApp.activate` and
`NSRunningApplication.activate` are recorded and not performed. `runModal`,
alert and panel sheets, `NSOpenPanel`/`NSSavePanel`, menu pop-ups and
`NSWorkspace` `open` are not performed, answer "cancelled" and fail the test:
give such code an injected presenter or opener, or wrap a call whose request
is the thing checked in `OnScreenWindowGuard.recording { }`. After every test
the guard asks the window server for this process's on-screen windows; any
window found fails that test. A test of a SwiftUI gesture, which needs a
really ordered window, uses `OnScreenWindowGuard.orderInBeyondEveryDisplay`
(zero opacity, outside every display) and closes the window before it ends.
The run ends with an `OnScreenWindowGuard` summary line;
`WHYTAP_TEST_WINDOW_REPORT=<path>` lists every request by test. WHY:
`.project-docs/decisions/2026-11-24-windowless-test-runs.md`.

Whytap stays open source and uses ready-made community builds for normal installs
and updates. The default DMG/Sparkle pipeline builds and signs locally with the
Developer ID certificate of the team committed in `Resources/developer-id-team.txt`
(UVBKCN5PPV). A run that publishes also has Apple notarize and staple the app and
the DMG (`EXODIA_NOTARIZE`, default 1 when publishing a team build; `--build-only`
local refreshes skip it unless set). The App Store Connect API key comes only from
Whytap Case project `whytap` (`ASC_API_KEY_ID`, `ASC_API_KEY_ISSUER_ID`,
`ASC_API_KEY_P8`), injected per submission by `whytap case run` into
`scripts/notarize-submit.sh`; never Doppler, the repository or output. A team
upload requires a notarized manifest and stapled DMG unless `EXODIA_NOTARIZE=0`.
Publishing requires our independent Sparkle Ed25519 signing key and GitHub
access. Keep archive signature verification and app integrity checks. The older
notarized mode remains optional behind `EXODIA_LEGACY_SIGNED_RELEASE=1`. WHY:
`docs/decisions/2026-10-21-notarized-releases.md`. Do not disable Gatekeeper or other OS
protections. First downloads may require user approval. Never change the team:
it is in every build's designated requirement and keychain partition, so another
team makes every install regrant macOS permissions and approve each Keychain
item. Without the team file the build signs with the public community
certificate, whose private key lives only in Doppler
(`EXODIA_COMMUNITY_SIGNING_KEY`, `sidekey/dev`) and is never committed or
printed. WHY:
`.project-docs/decisions/2026-10-17-community-updates.md`,
`.project-docs/decisions/2026-10-19-community-signing-identity.md`,
`.project-docs/decisions/2026-10-21-developer-id-team-signing.md`.

Before building, commit all [release inputs](build-and-release.md#publish-a-community-release)
and keep them clean. These include `Sources/`, `Resources/`, `Package.swift`,
`Package.resolved`, `VERSION`, `scripts/`, `LICENSE`, `NOTICE`,
`THIRD_PARTY_LICENSES.md` and `docs/licenses/`. Capture the build-time HEAD and
seal archive SHA-256/size, version, build, flavor, code-signing identity and
notarization in `<DMG>.manifest.json`.
Upload-only requires the adjacent manifest. Reject missing/inconsistent
provenance, changed HEAD or archive bytes before signing-key access/uploads, and
target the release at the verified manifest's build commit. Rebuild after changing
HEAD; do not relabel an old archive. Candidate validation remains a release gate.

Source users still pull and rebuild locally for their own customizations. Dev
9999/-dev bundles opt out of packaged updates so a binary cannot overwrite their
modified app. Older Whytap installs using the retired update host need a manual installation.
Exodia GitHub URLs redirect to the renamed repository; preserve releases and
archive names already published.

GitHub Actions is disabled to avoid hosted-runner costs; do not enable or dispatch
it. Run appropriate local build/tests and record the results in the PR. BYOK
presentation and local validation remain required:
`.project-docs/decisions/2026-09-10-byok-and-local-builds.md`.

Details and the fork checklist: `docs/build-and-release.md`.

## Documentation

Everything lives in the repository: `AGENTS.md` / `CLAUDE.md` (short entry,
generated from `.project-docs/agent-context.md`), `docs/architecture.md`
(this file: architecture, commands, invariants), `README.md` (user-facing), `docs/SPEC.md` (product spec),
`docs/hotkey.md`, `docs/privacy.md`, `docs/build-and-release.md`,
`docs/customization/` (coding harness workflow and capability contracts),
`docs/decisions/` (why), `docs/specs/` and `docs/plans/` (history).

After a change, update the matching place: architecture / components /
hotkey behaviour -> this file, `docs/architecture.md` (+ `docs/hotkey.md` and a Help window row for
hotkeys); release flow -> `docs/build-and-release.md`; reasoning that is not
visible in the code -> a dated decision under `docs/decisions/` plus a
`// WHY:` anchor next to the code; product spec -> `docs/SPEC.md`. Mark the
PR with `[docs: na]` or `[docs: <path>]`.

## Hotkeys

HotkeyRecordingSession owns shortcut input in Settings, Features (including
Type Helper), Toolbox, Edge and Hover. HotkeyRecordingCapture redirects Carbon
presses and releases to the same recorder. A new capture invalidates earlier
queued presses and hold timers. Agent and Case answer keys, including plain
connection keys, yield to the recorder. Right Command and Right Option taps
commit on release. A key intercepted before AppKit invalidates a pending
modifier gesture via HotkeyFlags without storing the key.

SpaceHoldMonitor consumes repeats and key-up of the Escape that cancelled
Drop. Rebinding ends an active voice hold and drops a pending tap. Google
voice Toggle starts the same session as Hold and stops it on the next tap.
GoogleSearchController clears the recording UI when that session ends.
Replacing the recording wing or disabling Google cancels the session.
Late partial and final results from that session are discarded.

Type Helper checks its manual shortcut against HotkeyConfiguration. While
enabled with two supported layouts, it reserves the shortcut even when
automatic switching is off. A conflicting saved binding leaves the app action
available. Type Helper passes through the shortcut when there is no word to turn
and yields to an Agent or Case prompt without counting the interruption
toward the limit on unanswered questions.

Open Edge is an optional tap shortcut. AppDelegate observes the saved
binding and island position together, releasing the monitor in Notch.
IslandPanel sends the action to the existing EdgeFanPanel. An explicit
shortcut works independently of the hover preference while voice input,
pending requests and open drawers keep their existing controls.

New hotkeys follow `docs/hotkey.md`: `HotkeyHintView` is the only entry
point (`KeycapView` is internal), labels are capitalised, keycaps stand side
by side without `+`, modifiers are glyphs from `HotkeyGlyph`, and every
hotkey gets a row in the Help window (`HelpWindowController`). All hints
derive from `HotkeyConfiguration` (single source of truth for every surface).
`HotkeyTapCombo` uses uppercase US English physical-key labels regardless of
input layout, including live recording and previously saved non-English titles.

While another app holds Secure Event Input, macOS drops event-tap keys and
Option/Shift-only Carbon combos. `SecureInputGuard` (Hotkeys/) notices a
blocked chord from `flagsChanged` and shakes the holder's logo in
`SecureInputHolderPanel` to the right of the island; it reads only modifier
state and the frontmost app's focused-element role, never keys, and never
works around the protection. Details: `docs/hotkey.md` (Secure Input) and
`.project-docs/decisions/2026-11-26-secure-input-holder.md`.

An app whose own event tap swallows a modifier shortcut (Punto Switcher on
Right Option) is named the same way: `HotkeyPressProbe` (an active HID tap on
`flagsChanged` only, passing every event) sees the physical press, and when
the `NSEvent` monitors never see it held, `HotkeyInterceptionGuard` names the
other app's active flagsChanged filter from `CGGetEventTapList`.
`HotkeyBlockerBadgeStack` shares the one badge panel between both guards.
Details: `docs/hotkey.md` and
`.project-docs/decisions/2026-11-26-hotkey-interceptor-taps.md`.

## Invariants

1. **No Whytap-owned services.** The app never contacts a Whytap backend,
   has no account and sends no telemetry. Lil Bro, the Settings guide that
   asked whytap.ai, was removed. WHY:
   .project-docs/decisions/2026-11-26-lil-bro-removed.md
   Network traffic is limited to
   downloads from Hugging Face (the meeting detector's Silero VAD, the
   user-requested first Parakeet download and the automatic background
   update from an installed v3 to Ultra), providers
   and monitoring sources the user configured (including their credential store),
   notification sources accessed by user-configured local scripts, MCP servers the
   user connected as Agent sources (and what their local processes reach), calendar providers
   explicitly connected by the user (Google, Microsoft and Zoom), direct agent provider
   traffic, public OpenRouter model-author artwork (without keys or user content),
   optional Tavily search queries/usage checks and requested tool destinations, the model catalogs and free key checks of providers the user added
   a key for, OpenRouter's provider list (latency, throughput) for a model
   selected on an OpenRouter route, synthetic model probes (silence or a short test prompt, never user
   audio or text) sent only to that provider when a model is picked or on
   Check now, its official OpenCode native package downloads from the npm registry, `google.com`, the Whytap site and Help Center (`whytap.ai`, `whytap.ai/help/`) opened in the
   browser, the Sparkle feed on GitHub Releases, and optional encrypted backups
   and settings sync to the user's own GitHub repository or selected sync folder.
   `Tests/SidekeyTests/CloudRemovalTests.swift` fails the build on any
   Whytap hostname or removed cloud symbol under `Sources/`.
2. **Keys and content never leave through logs.** Active BYOK keys live in
   the Keychain (`BuildConfig.keychainService`). Optional recovery archives
   include them only inside locally authenticated encryption under an
   independently saved recovery credential. `os_log` never receives
   transcripts, prompts, replies or keys (`LocalPathLoggingInvariantTests`).
   Key contents read by the hotkey tap or the Brightness keys tap are never
   logged or persisted. Type Helper (off by default) follows the keys of the last
   few words in memory to correct layouts, typos and punctuation. It
   writes them to no log, file or network, and forgets them on a click, a
   shortcut or another app. Only the exceptions the person saves are stored. Agent source secrets live in Keychain under
   integration.<source>.<NAME> and reach only that server's process
   environment or its own HTTPS headers, never argv or an address
   (`SourceCredentialPolicy`); the sources path logs nothing.
3. **No on-device LLM and no silent route change.** Cleanup and meeting
   processing run only on providers or endpoints the user chose. Speech runs
   there or locally when the user chooses On this Mac. Updating Parakeet
   from v3 to Ultra preserves that choice. See the decisions on
   [on-device dictation](../.project-docs/decisions/2026-11-19-on-device-dictation.md)
   and [Parakeet Ultra](../.project-docs/decisions/2026-12-24-parakeet-ultra.md).
   A stored retired `local` level, or no stored level on Apple Silicon (where
   Local was the default), reads as not configured even when a key is stored;
   Intel keeps its Your key default (`SelfKeyPreferences`,
   `RetiredLocalRouteTests`). Each feature's data, including its fallback and
   probe, goes only to the provider of its own route in Settings -> API &
   Models; a removed key leaves the feature Not set and moves nothing. WHY:
   .project-docs/decisions/2026-10-19-api-and-models.md FluidAudio serves the meeting detector's
   Silero VAD and On this Mac speech; launch removes the retired models' weights under
   Application Support/Sidekey once per flavor and never touches FluidAudio's
   cache (`LegacyLocalModelCleanup`, WHY:
   .project-docs/decisions/2026-10-18-legacy-model-cleanup.md). There is no
   paid gate anywhere.
4. **Sparkle never shows a window.** Scheduled checks only show the island
   pill; nothing downloads before the user clicks. Requested downloads may
   install and relaunch while idle. Active meeting recording, dictation or
   agent work or translation defers app-initiated relaunch; becoming idle alone does not restart
   it. Ready-stage "Later" cancels the current installation via .skip. A prepared
   download may apply on ordinary user-initiated app quit unless cancelled.
   Do not promise installation after arbitrary process termination. No manual
   "Check for Updates" menu or status bar item.
5. **Drop is remappable but hold Space by default.** Record a combo or bare
   Space in Settings -> Hotkeys (Raycast-style release-to-commit recorder).
   Space is hold-only; combos support hold or toggle; hold Drop goes through
   the generalised `SpaceHoldMonitor` (swallows the typed character, Escape
   cancels), tap/toggle Drop through Carbon, modifier Drop through
   `ModifierOnlyHotkeyMonitor`. One physical key = one action, except the
   right modifiers' tap/hold split (Right Command = agent text / voice).
   Every HoverTool can have an optional named shortcut in Settings -> Hotkeys ->
   Tools, including unpinned tools. `toolShortcuts` binds stable tool IDs, so
   reordering/removing tiles never reassigns keys. New installs reserve no digit
   shortcuts; explicitly saved old slot keys migrate once to their current tools.
   Hints and Help read the same config; clearing/reset persists an empty map.
   WHY: docs/decisions/2026-10-19-feature-hotkeys.md
6. **Case authorizes secret use at the broker boundary.** Only the bundled
   helper receives values for an authorized child command's environment.
   Never put values in argv, MCP responses, client configuration, repository
   files or app logs. Output masking is best effort, not a guarantee against
   deliberate extraction by an approved command. Revalidate current caller
   authority after approval/authentication before granting or releasing
   values. WHY: docs/decisions/2026-10-19-case-secrets-broker.md
7. **whytap:// links show, or propose an allowlisted change.** Any web page
   can open a link, so a link never records, captures, toggles, copies,
   pastes, authenticates (no Touch ID: Case links stop at Hover) or quits,
   and reports nothing back. Every `WhytapLinkDestination` is classified
   show-only in `WhytapLinkTests`; the handler is source-checked for action
   calls. A change is a `WhytapLinkChange` case, applied only after the
   user's Assign in `WhytapLinkConfirmation` (Cancel default, Assign armed
   after 1 s) through the same validated path as Settings. Today only tool
   hotkeys with ⌃ or ⌥ (not Quit). Never allow a change that reads or
   exports data (keys, Case, meetings, clipboard, backups) or changes where
   data goes (provider routes/endpoints, notification scripts, Monitor,
   backup destination). WHY: .project-docs/decisions/2026-10-20-whytap-links.md,
   .project-docs/decisions/2026-10-21-whytap-link-hotkeys.md
8. **No model output alone authorizes a connector send.** `source_call`
   and `source_batch` use the same `SourcesController.callRead` checks.
   Telegram sends require Ask before sending, actions enabled and an
   explicit decision on that recipient and payload, even in Bypass mode.
   After reading connector data the Agent cannot transfer it to a different
   connector or a web search. Mixed results allow only an answer. WHY:
   .project-docs/decisions/2026-11-26-agent-sources.md,
   .project-docs/decisions/2026-12-23-agent-connectors.md
