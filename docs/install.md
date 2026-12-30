# Install Whytap

The normal installation uses a ready-made macOS build. You do not need Xcode,
a terminal or an Apple Developer account to use it.

Download [`Whytap-latest.dmg`](https://github.com/AbsoluteMode/whytap/releases/latest/download/Whytap-latest.dmg)
from [GitHub Releases](https://github.com/AbsoluteMode/whytap/releases). Whytap
needs macOS 14.2 (Sonoma) or newer and runs on Apple Silicon and Intel.
Releases before 2.2.17 were published as **Exodia**; it is the same application.

## Download and open

1. Download the Whytap DMG from the repository's Releases page.
2. Open it and drag **Whytap** into **Applications**.
3. Open Whytap from Applications, then eject the disk image.

Community builds are signed with the Developer ID certificate of Whytap's Apple
team and notarized by Apple; the app and the disk image carry a stapled
notarization ticket, so the check also works offline. On the first launch macOS
asks once whether to open an app downloaded from the internet; choose **Open**.
Releases up to 2.2.15 were not notarized: if macOS says it cannot verify the
developer of such a download, follow **System Settings → Privacy & Security →
Open Anyway** for that download;
[Apple explains this per-app approval](https://support.apple.com/102445).

Notarization does not grant Microphone, Accessibility or Keychain access. The
first upgrade from an older community-signed build may ask for those again.
Approve Keychain access in the macOS window only (Always Allow if you trust
this Whytap build); never enter the login password into an agent or chat.
Later updates signed by the same team retain the same identity.
You never install or trust a certificate yourself. Current builds carry the
same team identity, so macOS keeps privacy permissions such as
Microphone and System Audio Recording and access to Whytap's Keychain items
across updates. Earlier builds were signed with Whytap's self-signed
certificate or ad hoc, so the first team-signed update asks for these
permissions one last time and asks once for each Keychain item; choose
**Always Allow** there. Sparkle update signatures verify Whytap's archives separately from Apple's
launch checks.

Requirements: macOS 14.2 or newer, on Apple Silicon or Intel.

## Verify your download

Optional: check that the download is Whytap's notarized build and see which
source commit it came from. Whytap's Apple Team ID is **`UVBKCN5PPV`**. Open
Terminal and go to the folder with the download first, for example
`cd Downloads`.

1. Gatekeeper's verdict on the disk image, before opening it:

   ```bash
   spctl -a -vv -t open --context context:primary-signature Whytap-latest.dmg
   ```

   Expect `accepted`, `source=Notarized Developer ID` and an `origin` line
   ending in `(UVBKCN5PPV)`.
2. The installed app's identity and verdict:

   ```bash
   codesign -dv --verbose=2 /Applications/Whytap.app 2>&1 | grep -E '^(Identifier|TeamIdentifier)='
   spctl -a -vv /Applications/Whytap.app
   ```

   Expect `Identifier=com.rootwise.sidekey`, `TeamIdentifier=UVBKCN5PPV`,
   `accepted` and `source=Notarized Developer ID`.
3. The source it was built from: newer releases also attach
   `Whytap-latest.dmg.manifest.json`, written when the DMG was built. Compare
   its `archive_sha256` with

   ```bash
   shasum -a 256 Whytap-latest.dmg
   ```

   `source_revision` is the commit the release was built from
   (`https://github.com/AbsoluteMode/whytap/commit/<source_revision>`), and
   `code_signing` and `notarization` should read `team:UVBKCN5PPV` and
   `notarized`. The manifest's `archive` field keeps the versioned build name
   (for example `Whytap-2.2.26-build1500.dmg`); it is the same file as
   `Whytap-latest.dmg`. Releases published before the manifest was attached
   have only the DMG and `appcast.xml`.

Sparkle checks each in-app update separately with Whytap's Ed25519 key before
installing it. A build you made yourself from source is ad-hoc or locally
signed and does not pass these checks; that is expected.

## Install with Homebrew

If you use [Homebrew](https://brew.sh), one command installs the same signed and
notarized DMG from GitHub Releases:

```bash
brew install absolutemode/tap/whytap
```

The cask lives in the public tap
[AbsoluteMode/homebrew-tap](https://github.com/AbsoluteMode/homebrew-tap). It pins
the release tag and the SHA-256 of that release's `Whytap-latest.dmg`. Whytap
requires macOS 14.2 or newer. The cask is refreshed by the release process after each
release, so it can trail the newest release by a short time (`brew upgrade --cask
whytap` catches up). Whytap updates itself through Sparkle, so you do not need
`brew upgrade` to stay current; the cask is marked `auto_updates`. Quit a running
Whytap before `brew install` or `brew upgrade` replaces the app.

`brew uninstall --cask whytap` removes the app only, like moving it to Trash
(see [removal](#troubleshooting-and-removal)). `brew uninstall --cask --zap whytap`
also deletes Whytap's data in your user Library folder, including meeting notes, history
and the Case vault. [Back up your data](backup.md) first in **Settings → General →
Backup & sync**. Keychain items are never touched.

## Moving from Exodia or an older Whytap

Whytap is the restored product name. Quit the running app normally before
replacing it. Keep one installed working copy: move the previous **Exodia.app**
out of Applications as a rollback copy, then install **Whytap.app**. Do not run
both copies together or delete Application Support data or Keychain items.

The production bundle ID, Keychain services, storage paths and Sparkle public
key are unchanged; the signing identity changed once, to the Developer ID team
described under [Download and open](#download-and-open). This rename does not require
new privacy permissions. Existing Exodia GitHub links redirect to Whytap.
Older Whytap builds using the retired update host still need one manual install;
changing this GitHub repository does not migrate those feeds.

## First launch

The tour shows four things you can do on your Mac. Use **Continue** to
move on or go back with the arrow. The examples need no keys or permissions.
Open `whytap://show/onboarding` to revisit the tour.

1. **Type with your voice.** Watch Drop type a sample. If you already use
   Drop, try your own shortcut in the field. **Set up Drop** connects it.
2. **Meeting Notes.** Whytap detects meetings and offers to record.
   Choose **Take notes** to start. When you leave, recording stops
   automatically. A language model (LLM) turns the transcript into notes
   with decisions and next steps. You can also keep just the transcript.
3. **Whytap Agent.** Connect an LLM that can use tools. With access to Jira
   and Git, the agent can answer project questions during a call, such as
   “Did we merge the fix for APP-142?” You choose which tools it can access.
4. **Your tools live in Edge.** Hover over the indicated light. To save a
   task in your own To Do list, enter a title and click **Add**. **Overview**
   opens [whytap.ai](https://whytap.ai/). Click **Finish** to close the tour.

### Optional Drop setup

1. **Language and speech.** Choose the language you speak or use automatic
   detection. On Apple Silicon, choosing **On this Mac** starts the download
   of Parakeet Ultra (about 630 MB) for offline speech recognition.
   Ultra supports 25 European
   languages (Bulgarian, Croatian, Czech, Danish, Dutch, English, Estonian,
   Finnish, French, German, Greek, Hungarian, Italian, Latvian, Lithuanian,
   Maltese, Polish, Portuguese, Romanian, Slovak, Slovenian, Spanish, Swedish,
   Russian and Ukrainian). **API keys** lets you use Soniox, Deepgram,
   ElevenLabs, OpenAI or your own server. Choose a provider or server on
   Intel or for a language outside the local model's list. Whytap stores
   provider keys in macOS Keychain.
2. **Permissions.** Allow Keyboard control and Microphone for Drop. Reopen
   Whytap if macOS asks you to after changing a permission.
3. **Try Drop.** Back in the tour, hold **Space** in the field, speak and
   release. Use your own shortcut if you changed it.

Later you can change everything in **Settings → Keys & models** (keys, the On
this Mac model, a model per feature) and **Settings → Permissions**. A feature
without a model opens Keys & models on its row when you use it; Whytap never
picks another provider for you. If you used **Local** before October 2026,
choose a speech model again: the old local models were removed.

### Automatic update from Parakeet v3 to Ultra

If Parakeet v3 is installed on your Apple Silicon Mac, Whytap downloads
Ultra from Hugging Face in the background when it starts (about 630 MB).
You can keep dictating with v3 until Ultra loads successfully on your Mac.
If you're offline or the update fails, Whytap keeps v3 available and tries
again the next time it starts. Existing dictations finish on v3. The next
one uses Ultra once it is ready. Your provider choices stay the same.
Whytap keeps the old v3 files for rollback, so the two versions together
take about 1.1 GB.

To remove both versions, click **Remove** under **Settings → Keys & models →
API keys → On this Mac**. This clears the model choice for features that
used local speech. To reinstall Ultra, click **Download** in the same card.

Moondream trained [Parakeet Ultra](https://huggingface.co/moondream/parakeet-ultra)
from NVIDIA’s [Parakeet TDT 0.6B v3](https://huggingface.co/nvidia/parakeet-tdt-0.6b-v3).
FluidInference [converted Ultra to Core ML](https://huggingface.co/FluidInference/parakeet-ultra-coreml)
and quantized the encoder to 8 bits. The model weights are licensed under
[CC BY 4.0](https://creativecommons.org/licenses/by/4.0/).

### Set up the optional Agent

1. In **Settings → Keys & models → API keys**, add your OpenAI, Anthropic or
   OpenRouter key or an **LLM** under **Custom server**. Skip this step if
   you already set up your model.
2. In **Settings → Features → Agent**, choose a model that supports tools and
   turn on **Agent**.
3. Tap **Right Command** to type a question. To ask by voice, set up speech
   and hold **Right Command**.

Your provider may charge for model requests. See the [Agent guide](agent.md#connect)
for setup after an update, action approvals and voice settings.

### Choose a text model and its settings

Open **Settings → Keys & models → Models → LLM**. Choose a provider and
model in the same menu. Below it, set the options your model supports.

- **Reasoning** sets how much the model reasons. **Auto** keeps each feature's usual behavior.
- **Priority** requests faster processing and can cost more. OpenRouter requires
  **Provider → Auto** and a working Priority endpoint.

Open **Advanced** and expand a feature to override its provider, model or
individual options. For example, set Priority to Off for Drop Smart while
keeping the shared setting for meeting notes. Choose **Shared** in either
menu to follow the common value again. For a different model, use
**Use shared model and settings** to restore both together.

This Mac remembers your choices for each provider and model. **Advanced →
Agent LLM** and **Features → Agent** edit the same dedicated model for
Whytap Agent. **Agent voice** selects speech recognition for spoken questions.

## What it costs

Whytap is free. Its [open-source core](../README.md#license) uses Apache 2.0
from version 2.3.1. Whytap has no plans, accounts or credits of its own.
It is built for people and teams who already have one of these:

- **Provider keys**, billed by the provider per use. Speech providers include
  Soniox, Deepgram, ElevenLabs and OpenAI. Language model providers include
  OpenRouter, OpenAI and Anthropic.
- **A ChatGPT or Claude plan with monthly API credits.** OpenAI gives ChatGPT
  Pro ($100, $200 or $500 a month, by tier) and Business seats API credit;
  Anthropic gives Claude Max ($100), Ultra ($200) and Team seats. Both must be
  linked to an API organization you own, start after seven days on the plan
  and expire at the end of each billing cycle. Check
  [OpenAI's terms](https://developers.openai.com/api/docs/guides/chatgpt-api-credits)
  and [Anthropic's terms](https://support.claude.com/en/articles/17154008-monthly-api-credits-for-max-ultra-and-team-plans);
  they were last checked on 2026-11-22.
- **Your own servers** speaking the OpenAI-compatible API (Ollama, LM Studio,
  vLLM for text; a server with the OpenAI Realtime protocol or
  `/v1/audio/transcriptions` for speech).
- **An Apple Silicon Mac** for dictation on the Mac itself.

| Feature | Without any key (Apple Silicon) | Needs |
| --- | --- | --- |
| Drop Fast | On this Mac | a speech provider or server on Intel |
| Drop Smart | speech only | a language model for the cleanup |
| Agent (text) | if your server accepts requests without a key | a model with tool support on OpenAI, Anthropic, OpenRouter or your own OpenAI-compatible server |
| Agent (voice) | On this Mac for speech | the same Agent setup, plus a speech provider or server on Intel |
| Voice search | On this Mac | a speech provider or server on Intel |
| Meeting Notes | no: a meeting waits until both rows are set | a language model for the notes, plus speech (On this Mac gives no speaker labels; Soniox, Deepgram or ElevenLabs label speakers) |
| Translate | no | a language model |
| Subtitles | no | an OpenAI key, about $3 per hour of audio (from the version after 2.2.26; 2.2.26 uses a speech model plus a language model) |
| Shot (OCR, blur), History, Tasks, Case, Notify, Display | yes | nothing |
| Switch (beta, off until you turn it on) | yes | nothing: an English layout and one of the thirteen supported ones, and Keyboard control |

The free tiers listed under Keys & models → API hints and in the README are
good for trying Whytap; heavier use is billed by your provider. Settings → API
& Models → Costs shows what each feature has cost so far.

## Updates

When the island offers **Update**, choose **Download**. Sparkle verifies the
archive using Whytap's Ed25519 public key. When the app is idle, the requested
update installs and relaunches when ready. If a meeting recording, dictation or
agent task is active, the app keeps the update ready without interrupting it.
Finish the activity, then choose **Restart** to apply the update. A prepared
download can also apply when you quit Whytap normally. Choose **Later** to cancel
the current installation; it will not then apply on that quit. Returning to idle
does not force a restart. Installation after force quit or a crash is not guaranteed.

You can also install a newer Whytap DMG over the copy in Applications. Keys,
settings and local knowledge are stored outside the app bundle, and macOS
permissions carry over because community builds share one Developer ID team identity.

## Customize from source

Use Xcode 26 or newer with its command-line tools:

```bash
git clone https://github.com/AbsoluteMode/whytap.git
cd whytap
./scripts/dev-run.sh --run
```

This creates `build/Whytap-Beta-dev.app`, using an existing local `Sidekey Dev`
signing identity or ad-hoc signing. Version `0.0.0-dev` / build `9999` keeps the
binary feed from overwriting your custom build. Have your agent update the source
while preserving local changes, then validate and rebuild. See
[customization](customization/README.md) and [build details](build-and-release.md).

## Troubleshooting and removal

- **“Install Whytap before opening it”:** drag the app to Applications and open
  that copy instead of the disk-image copy. For source builds, use the writable
  checkout and `scripts/dev-run.sh`.
- **The shortcut or paste does not work:** open **Whytap Settings → Permissions**,
  check the Drop shortcut status and click **Retry Shortcut** after granting
  the missing permission. Refresh and reopening Whytap also recheck the monitors.
- **An unexpected copy opens:** Settings shows the version; a second copy's
  alert names the running copy's version and path. New builds allow one running copy across production and
  beta; a second copy offers to activate the existing app. Quit the running
  copy before switching. Older binaries do not implement this coordination.
- **The API key does not connect:** check the provider, key, endpoint/model and
  internet connection. Never include the key in a bug report.
- **The source build fails:** run `python3 scripts/customize.py doctor --json`
  from the checkout and include the build error and toolchain version in a
  [bug report](https://github.com/AbsoluteMode/whytap/issues/new/choose).

To remove Whytap, quit it and move the app to Trash. Keys, settings and local
knowledge remain outside the bundle so reinstalling preserves them.
