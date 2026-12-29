<p align="center">
  <picture>
    <source media="(prefers-reduced-motion: reduce) and (max-width: 639px), (prefers-reduced-motion: reduce) and (min-width: 768px) and (max-width: 903px)" srcset="docs/assets/readme/edge/summit-phone-still.webp">
    <source media="(prefers-reduced-motion: reduce)" srcset="docs/assets/readme/edge/summit-still.webp">
    <source media="(max-width: 639px), (min-width: 768px) and (max-width: 903px)" srcset="docs/assets/readme/edge/summit-phone.webp">
    <img src="docs/assets/readme/edge/summit.webp" width="100%" alt="Whytap — Space to think. Hold Right Command to ask Agent to find a document on your Mac and send it to Sasha on Slack. Agent finds Brief.pdf and asks for voice confirmation before sending. Computer Use fills out a form from an email. Hold Space to dictate with Drop and hold it again to edit. Take notes records a meeting and captures decisions and tasks.">
  </picture>
</p>

<p align="center">
  <a href="https://whytap.ai/"><picture><source media="(max-width: 369px)" srcset="docs/assets/readme/edge/website-phone.svg" width="66"><source media="(max-width: 619px), (min-width: 768px) and (max-width: 887px)" srcset="docs/assets/readme/edge/website-phone.svg"><img src="docs/assets/readme/edge/website.svg" alt="Whytap website"></picture></a>&nbsp;
  <a href="https://github.com/AbsoluteMode/whytap/releases/latest/download/Whytap-latest.dmg"><picture><source media="(max-width: 369px)" srcset="docs/assets/readme/edge/download-phone.svg" width="99"><source media="(max-width: 619px), (min-width: 768px) and (max-width: 887px)" srcset="docs/assets/readme/edge/download-phone.svg"><img src="docs/assets/readme/edge/download.svg" alt="Download Whytap for Mac"></picture></a>&nbsp;
  <a href="https://maxbutorin.dev/"><picture><source media="(max-width: 369px)" srcset="docs/assets/readme/edge/author-phone.svg" width="66"><source media="(max-width: 619px), (min-width: 768px) and (max-width: 887px)" srcset="docs/assets/readme/edge/author-phone.svg"><img src="docs/assets/readme/edge/author.svg" alt="Max Butorin, author of Whytap"></picture></a>
</p>

<p align="center">
  <sub><b>macOS 14.2+</b> · Apple Silicon &amp; Intel · <a href="docs/install.md#download-and-open">Notarized</a></sub><br>
  <sub><a href="#get-started">Homebrew</a> · <a href="https://whytap.ai/help/"><b>Help</b></a> · <a href="docs/privacy.md">Privacy</a> · <a href="LICENSE">Apache&nbsp;2.0</a></sub>
</p>

<p align="center"><picture><img src="docs/assets/readme/edge/star.svg" alt="" width="29" align="absmiddle"></picture> <sub><b>Star this repo</b> to help others find Whytap.</sub></p>

## Get started

<p align="center">
<a href="https://github.com/AbsoluteMode/whytap/releases/latest/download/Whytap-latest.dmg"><picture>
  <source media="(max-width: 639px), (min-width: 768px) and (max-width: 903px)" srcset="docs/assets/readme/edge/download-dmg-phone.svg">
  <img src="docs/assets/readme/edge/download-dmg-wide.svg" width="100%" alt="Download the DMG. Open it and drag Whytap to Applications.">
</picture></a>
</p>

<picture>
  <source media="(max-width: 639px), (min-width: 768px) and (max-width: 903px)" srcset="docs/assets/readme/edge/homebrew-label-phone.svg">
  <img src="docs/assets/readme/edge/homebrew-label-wide.svg" width="100%" alt="Homebrew">
</picture>

```sh
brew install absolutemode/tap/whytap
```

<picture>
  <source media="(max-width: 639px), (min-width: 768px) and (max-width: 903px)" srcset="docs/assets/readme/edge/start-phone.svg">
  <img src="docs/assets/readme/edge/start-wide.svg" width="100%" alt="Set up speech. Choose API keys for a provider or On this Mac to work offline on Apple Silicon. Allow access. Enable Keyboard control to insert text and Microphone to record your voice. Try Drop. Click a text field. Hold Space while you speak, then release to insert your words.">
</picture>

<details>
<summary><picture>
  <source media="(max-width: 400px)" srcset="docs/assets/readme/edge/panel-setup-phone.svg" width="92%">
  <source media="(max-width: 639px)" srcset="docs/assets/readme/edge/panel-setup-phone.svg" width="94%">
  <source media="(max-width: 767px)" srcset="docs/assets/readme/edge/panel-setup-wide.svg" width="96%">
  <source media="(max-width: 903px)" srcset="docs/assets/readme/edge/panel-setup-phone.svg" width="95%">
  <source media="(max-width: 1011px)" srcset="docs/assets/readme/edge/panel-setup-wide.svg" width="96%">
  <source media="(max-width: 1279px)" srcset="docs/assets/readme/edge/panel-setup-wide.svg" width="96.5%">
  <source media="(min-width: 1280px)" srcset="docs/assets/readme/edge/panel-setup-wide.svg" width="97.5%">
  <img src="docs/assets/readme/edge/panel-setup-wide.svg" width="92%" align="absmiddle" alt="Step-by-step setup · 6 steps">
</picture></summary>
<p></p>

<picture>
  <source media="(max-width: 639px), (min-width: 768px) and (max-width: 903px)" srcset="docs/assets/readme/edge/setup-steps-phone.svg">
  <img src="docs/assets/readme/edge/setup-steps-wide.svg" width="100%" alt="1. Pick a language. Type a language or click a country on the globe. If available, Auto-detect any language lets Whytap choose for you. 2. Set up speech. Pick one speech source. On Intel, you start at the key field. Choose API keys, paste your speech key and press Return. For your own server, choose Self-hosted under the key field, enter the base URL, optional key and transcription model. On Apple Silicon, On this Mac downloads the model for offline speech. 3. Allow access. Follow the macOS prompts. Enable Input Monitoring only if asked. Allow Keyboard Control and Microphone. 4. Try Drop. Click the test field. Hold Space to dictate, then release to insert text. Once the text appears, choose Continue. 5. Language model. For Smart, Edit, Translate and meeting summaries. Select Drop Smart or Edit, then Add a model. Paste your API key and press Return. Select Next to keep the recommended model or Choose model to pick another. For basic dictation, select Drop Fast and Continue. To set up Agent separately, open Settings → Features → Agent, choose a model that supports tools and turn on Agent. 6. Open Edge. Hover over the light at the edge of your screen. Choose Finish.">
</picture>

</details>

<p align="center">
  <a href="https://whytap.ai/help/"><picture><source media="(max-width: 639px), (min-width: 768px) and (max-width: 903px)" srcset="docs/assets/readme/edge/help-card-phone.svg" width="100%"><img src="docs/assets/readme/edge/help-card-wide.svg" alt="Help Center. Something not working? Tell us what went wrong, anytime. Share a screenshot, report a bug, or suggest a feature. Talk to the agent." width="49.5%" align="absmiddle"></picture><picture><source media="(prefers-reduced-motion: reduce) and (max-width: 639px), (prefers-reduced-motion: reduce) and (min-width: 768px) and (max-width: 903px)" srcset="docs/assets/readme/demo-ask-still.webp" width="100%"><source media="(prefers-reduced-motion: reduce)" srcset="docs/assets/readme/demo-ask-still.webp"><source media="(max-width: 639px), (min-width: 768px) and (max-width: 903px)" srcset="docs/assets/readme/demo-ask.webp" width="100%"><img src="docs/assets/readme/demo-ask.webp" width="49.5%" align="absmiddle" loading="lazy" alt="Demo of the Help Center agent drafting a GitHub feature request for a Qwen provider."></picture></a>
</p>

## Features

<details open>
<summary><picture>
  <source media="(max-width: 400px)" srcset="docs/assets/readme/edge/story-agent-phone.svg" width="92%">
  <source media="(max-width: 639px)" srcset="docs/assets/readme/edge/story-agent-phone.svg" width="94%">
  <source media="(max-width: 767px)" srcset="docs/assets/readme/edge/story-agent-wide.svg" width="96%">
  <source media="(max-width: 903px)" srcset="docs/assets/readme/edge/story-agent-phone.svg" width="95%">
  <source media="(max-width: 1011px)" srcset="docs/assets/readme/edge/story-agent-wide.svg" width="96%">
  <source media="(max-width: 1279px)" srcset="docs/assets/readme/edge/story-agent-wide.svg" width="96.5%">
  <source media="(min-width: 1280px)" srcset="docs/assets/readme/edge/story-agent-wide.svg" width="97.5%">
  <img src="docs/assets/readme/edge/story-agent-wide.svg" width="92%" align="absmiddle" alt="Agent — Give your Mac a task by voice or text">
</picture></summary>
<p></p>

Tap **Right Command** to type or hold it to speak. Use connectors to search Gmail, read Slack threads or check GitHub issues. With **Computer Use** enabled, Agent can click and type in your apps to fill out forms and handle other quick tasks.

<p align="center"><a href="https://whytap.ai/#agent/form"><picture><source media="(max-width: 639px), (min-width: 768px) and (max-width: 903px)" srcset="docs/assets/readme/edge/story-agent-phone.webp"><img src="docs/assets/readme/edge/story-agent-wide.webp" width="100%" alt="Agent fills in a hotel expense report using the dates, booking ID and $486 total from a Gmail receipt."></picture></a></p>

<p align="right"><a href="https://whytap.ai/#agent/form">Computer Use&nbsp;↗</a> · <a href="https://whytap.ai/#agent/custom">Connectors&nbsp;↗</a></p>
</details>

<details>
<summary><picture>
  <source media="(max-width: 400px)" srcset="docs/assets/readme/edge/story-meetings-phone.svg" width="92%">
  <source media="(max-width: 639px)" srcset="docs/assets/readme/edge/story-meetings-phone.svg" width="94%">
  <source media="(max-width: 767px)" srcset="docs/assets/readme/edge/story-meetings-wide.svg" width="96%">
  <source media="(max-width: 903px)" srcset="docs/assets/readme/edge/story-meetings-phone.svg" width="95%">
  <source media="(max-width: 1011px)" srcset="docs/assets/readme/edge/story-meetings-wide.svg" width="96%">
  <source media="(max-width: 1279px)" srcset="docs/assets/readme/edge/story-meetings-wide.svg" width="96.5%">
  <source media="(min-width: 1280px)" srcset="docs/assets/readme/edge/story-meetings-wide.svg" width="97.5%">
  <img src="docs/assets/readme/edge/story-meetings-wide.svg" width="92%" align="absmiddle" alt="Meeting Notes — Turn calls and recordings into notes">
</picture></summary>
<p></p>

Whytap detects a supported call and offers to record it. Once everyone agrees, click **Take notes**. After the call, open the notification for a summary, decisions, tasks and a transcript. Already have a recording? Drag an audio or video file to Edge and choose **Note** or **Transcribe**.

<p align="center"><a href="https://whytap.ai/#notes/save"><picture><source media="(max-width: 639px), (min-width: 768px) and (max-width: 903px)" srcset="docs/assets/readme/edge/story-meetings-phone.webp"><img src="docs/assets/readme/edge/story-meetings-wide.webp" width="100%" alt="Alex promises to send the timetable by April 8. The notes capture the deadline and the task goes into To Do."></picture></a></p>

<p align="right"><a href="https://whytap.ai/#notes/save">Meeting notes&nbsp;↗</a> · <a href="https://whytap.ai/#record/import">Import a file&nbsp;↗</a></p>
</details>

<details>
<summary><picture>
  <source media="(max-width: 400px)" srcset="docs/assets/readme/edge/story-drop-phone.svg" width="92%">
  <source media="(max-width: 639px)" srcset="docs/assets/readme/edge/story-drop-phone.svg" width="94%">
  <source media="(max-width: 767px)" srcset="docs/assets/readme/edge/story-drop-wide.svg" width="96%">
  <source media="(max-width: 903px)" srcset="docs/assets/readme/edge/story-drop-phone.svg" width="95%">
  <source media="(max-width: 1011px)" srcset="docs/assets/readme/edge/story-drop-wide.svg" width="96%">
  <source media="(max-width: 1279px)" srcset="docs/assets/readme/edge/story-drop-wide.svg" width="96.5%">
  <source media="(min-width: 1280px)" srcset="docs/assets/readme/edge/story-drop-wide.svg" width="97.5%">
  <img src="docs/assets/readme/edge/story-drop-wide.svg" width="92%" align="absmiddle" alt="Drop — Dictate wherever you type">
</picture></summary>
<p></p>

Click in a text field, hold **Space** and speak. Release to insert your words at the cursor. Choose **Fast** for a quick transcript or **Smart** to clean up hesitations and corrections.

<p align="center"><a href="https://whytap.ai/#drop/correction"><picture><source media="(max-width: 639px), (min-width: 768px) and (max-width: 903px)" srcset="docs/assets/readme/edge/story-drop-phone.webp"><img src="docs/assets/readme/edge/story-drop-wide.webp" width="100%" alt="Say “Check slide twelve, actually slide fourteen.” Drop Smart writes “Check slide fourteen.”"></picture></a></p>

<p align="right"><a href="https://whytap.ai/#drop/correction">Try voice typing&nbsp;↗</a></p>
</details>

<details>
<summary><picture>
  <source media="(max-width: 400px)" srcset="docs/assets/readme/edge/story-edit-phone.svg" width="92%">
  <source media="(max-width: 639px)" srcset="docs/assets/readme/edge/story-edit-phone.svg" width="94%">
  <source media="(max-width: 767px)" srcset="docs/assets/readme/edge/story-edit-wide.svg" width="96%">
  <source media="(max-width: 903px)" srcset="docs/assets/readme/edge/story-edit-phone.svg" width="95%">
  <source media="(max-width: 1011px)" srcset="docs/assets/readme/edge/story-edit-wide.svg" width="96%">
  <source media="(max-width: 1279px)" srcset="docs/assets/readme/edge/story-edit-wide.svg" width="96.5%">
  <source media="(min-width: 1280px)" srcset="docs/assets/readme/edge/story-edit-wide.svg" width="97.5%">
  <img src="docs/assets/readme/edge/story-edit-wide.svg" width="92%" align="absmiddle" alt="Edit — Revise your last dictation by voice">
</picture></summary>
<p></p>

With **Edit** enabled, leave the cursor at the end of your dictation. Hold **Space** again within ten seconds and say what to change. You can rephrase a sentence, change a date or add a detail.

<p align="center"><a href="https://whytap.ai/#edit/date"><picture><source media="(max-width: 639px), (min-width: 768px) and (max-width: 903px)" srcset="docs/assets/readme/edge/story-edit-phone.webp"><img src="docs/assets/readme/edge/story-edit-wide.webp" width="100%" alt="“Move it to Friday. Keep it at three.” The draft changes the day and keeps the time."></picture></a></p>

<p align="right"><a href="https://whytap.ai/#edit/date">Try a voice edit&nbsp;↗</a></p>
</details>

<details>
<summary><picture>
  <source media="(max-width: 400px)" srcset="docs/assets/readme/edge/story-translate-phone.svg" width="92%">
  <source media="(max-width: 639px)" srcset="docs/assets/readme/edge/story-translate-phone.svg" width="94%">
  <source media="(max-width: 767px)" srcset="docs/assets/readme/edge/story-translate-wide.svg" width="96%">
  <source media="(max-width: 903px)" srcset="docs/assets/readme/edge/story-translate-phone.svg" width="95%">
  <source media="(max-width: 1011px)" srcset="docs/assets/readme/edge/story-translate-wide.svg" width="96%">
  <source media="(max-width: 1279px)" srcset="docs/assets/readme/edge/story-translate-wide.svg" width="96.5%">
  <source media="(min-width: 1280px)" srcset="docs/assets/readme/edge/story-translate-wide.svg" width="97.5%">
  <img src="docs/assets/readme/edge/story-translate-wide.svg" width="92%" align="absmiddle" alt="Translate — Read and write in another language">
</picture></summary>
<p></p>

Type or paste a message into **Translate**, then click the translation to copy it. To dictate in one language and write in another, choose an output language in **Drop Smart**.

<p align="center"><a href="https://whytap.ai/#outputLang/german"><picture><source media="(max-width: 639px), (min-width: 768px) and (max-width: 903px)" srcset="docs/assets/readme/edge/story-translate-phone.webp"><img src="docs/assets/readme/edge/story-translate-wide.webp" width="100%" alt="Ask for the final deck in English. Drop Smart writes the request in German in the email draft."></picture></a></p>

<p align="right"><a href="https://whytap.ai/#outputLang/german">Dictation&nbsp;↗</a> · <a href="https://whytap.ai/#translate/read">Text translation&nbsp;↗</a></p>
</details>

<details>
<summary><picture>
  <source media="(max-width: 400px)" srcset="docs/assets/readme/edge/story-type-helper-phone.svg" width="92%">
  <source media="(max-width: 639px)" srcset="docs/assets/readme/edge/story-type-helper-phone.svg" width="94%">
  <source media="(max-width: 767px)" srcset="docs/assets/readme/edge/story-type-helper-wide.svg" width="96%">
  <source media="(max-width: 903px)" srcset="docs/assets/readme/edge/story-type-helper-phone.svg" width="95%">
  <source media="(max-width: 1011px)" srcset="docs/assets/readme/edge/story-type-helper-wide.svg" width="96%">
  <source media="(max-width: 1279px)" srcset="docs/assets/readme/edge/story-type-helper-wide.svg" width="96.5%">
  <source media="(min-width: 1280px)" srcset="docs/assets/readme/edge/story-type-helper-wide.svg" width="97.5%">
  <img src="docs/assets/readme/edge/story-type-helper-wide.svg" width="92%" align="absmiddle" alt="Type Helper — Fix typos and keyboard layout slips">
</picture></summary>
<p></p>

Choose which fixes you want for keyboard layout, typos and punctuation. Whytap checks each word when you press Space. Press **Backspace** while the undo hint is visible to keep your original.

<p align="center"><a href="https://whytap.ai/#layoutSwitch/layout"><picture><source media="(max-width: 639px), (min-width: 768px) and (max-width: 903px)" srcset="docs/assets/readme/edge/story-type-helper-phone.webp"><img src="docs/assets/readme/edge/story-type-helper-wide.webp" width="100%" alt="Typing Sounds with the Russian keyboard layout produces Ыщгтвы. Type Helper restores Sounds and switches to English."></picture></a></p>

<p align="right"><a href="https://whytap.ai/#layoutSwitch/layout">See Type Helper in action&nbsp;↗</a></p>
</details>

<details>
<summary><picture>
  <source media="(max-width: 400px)" srcset="docs/assets/readme/edge/story-subtitles-phone.svg" width="92%">
  <source media="(max-width: 639px)" srcset="docs/assets/readme/edge/story-subtitles-phone.svg" width="94%">
  <source media="(max-width: 767px)" srcset="docs/assets/readme/edge/story-subtitles-wide.svg" width="96%">
  <source media="(max-width: 903px)" srcset="docs/assets/readme/edge/story-subtitles-phone.svg" width="95%">
  <source media="(max-width: 1011px)" srcset="docs/assets/readme/edge/story-subtitles-wide.svg" width="96%">
  <source media="(max-width: 1279px)" srcset="docs/assets/readme/edge/story-subtitles-wide.svg" width="96.5%">
  <source media="(min-width: 1280px)" srcset="docs/assets/readme/edge/story-subtitles-wide.svg" width="97.5%">
  <img src="docs/assets/readme/edge/story-subtitles-wide.svg" width="92%" align="absmiddle" alt="Subtitles — Follow a call or video in two languages">
</picture></summary>
<p></p>

Choose the spoken language and your translation language, then click **Start**. Whytap captions audio playing on your Mac and shows the translation alongside it. Scroll back to reread a line without pausing the video.

<p align="center"><a href="https://whytap.ai/#subtitles/live"><picture><source media="(max-width: 639px), (min-width: 768px) and (max-width: 903px)" srcset="docs/assets/readme/edge/story-subtitles-phone.webp"><img src="docs/assets/readme/edge/story-subtitles-wide.webp" width="100%" alt="An astronomy talk plays in English with live French captions."></picture></a></p>

<p align="right"><a href="https://whytap.ai/#subtitles/live">See live subtitles&nbsp;↗</a></p>
</details>

<details>
<summary><picture>
  <source media="(max-width: 400px)" srcset="docs/assets/readme/edge/story-calendar-phone.svg" width="92%">
  <source media="(max-width: 639px)" srcset="docs/assets/readme/edge/story-calendar-phone.svg" width="94%">
  <source media="(max-width: 767px)" srcset="docs/assets/readme/edge/story-calendar-wide.svg" width="96%">
  <source media="(max-width: 903px)" srcset="docs/assets/readme/edge/story-calendar-phone.svg" width="95%">
  <source media="(max-width: 1011px)" srcset="docs/assets/readme/edge/story-calendar-wide.svg" width="96%">
  <source media="(max-width: 1279px)" srcset="docs/assets/readme/edge/story-calendar-wide.svg" width="96.5%">
  <source media="(min-width: 1280px)" srcset="docs/assets/readme/edge/story-calendar-wide.svg" width="97.5%">
  <img src="docs/assets/readme/edge/story-calendar-wide.svg" width="92%" align="absmiddle" alt="Calendar — See your day across calendars">
</picture></summary>
<p></p>

Open **Calendar** in Edge, click **Connect** and choose which calendars to show. Check your schedule across accounts or hover over an event to see its location and guests.

<p align="center"><a href="https://whytap.ai/#calendar/place"><picture><source media="(max-width: 639px), (min-width: 768px) and (max-width: 903px)" srcset="docs/assets/readme/edge/story-calendar-phone.webp"><img src="docs/assets/readme/edge/story-calendar-wide.webp" width="100%" alt="Hovering over the 10:30 API latency review reveals Room 3 and two attendees."></picture></a></p>

<p align="right"><a href="https://whytap.ai/#calendar/place">Explore Calendar&nbsp;↗</a></p>
</details>

<details>
<summary><picture>
  <source media="(max-width: 400px)" srcset="docs/assets/readme/edge/story-notes-phone.svg" width="92%">
  <source media="(max-width: 639px)" srcset="docs/assets/readme/edge/story-notes-phone.svg" width="94%">
  <source media="(max-width: 767px)" srcset="docs/assets/readme/edge/story-notes-wide.svg" width="96%">
  <source media="(max-width: 903px)" srcset="docs/assets/readme/edge/story-notes-phone.svg" width="95%">
  <source media="(max-width: 1011px)" srcset="docs/assets/readme/edge/story-notes-wide.svg" width="96%">
  <source media="(max-width: 1279px)" srcset="docs/assets/readme/edge/story-notes-wide.svg" width="96.5%">
  <source media="(min-width: 1280px)" srcset="docs/assets/readme/edge/story-notes-wide.svg" width="97.5%">
  <img src="docs/assets/readme/edge/story-notes-wide.svg" width="92%" align="absmiddle" alt="To Do — Keep track of follow-ups">
</picture></summary>
<p></p>

Open **To Do** in Edge, type a task and press Return. You can also send an action item straight from a meeting with **Add to To Do**. Check it off when you finish or restore it from History.

<p align="center"><a href="https://whytap.ai/#tasks/done"><picture><source media="(max-width: 639px), (min-width: 768px) and (max-width: 903px)" srcset="docs/assets/readme/edge/story-notes-phone.webp"><img src="docs/assets/readme/edge/story-notes-wide.webp" width="100%" alt="The call sheet is sent. Booking the studio and picking up the backdrop are still on the list."></picture></a></p>

<p align="right"><a href="https://whytap.ai/#tasks/done">Explore To Do&nbsp;↗</a></p>
</details>

<details>
<summary><picture>
  <source media="(max-width: 400px)" srcset="docs/assets/readme/edge/story-history-phone.svg" width="92%">
  <source media="(max-width: 639px)" srcset="docs/assets/readme/edge/story-history-phone.svg" width="94%">
  <source media="(max-width: 767px)" srcset="docs/assets/readme/edge/story-history-wide.svg" width="96%">
  <source media="(max-width: 903px)" srcset="docs/assets/readme/edge/story-history-phone.svg" width="95%">
  <source media="(max-width: 1011px)" srcset="docs/assets/readme/edge/story-history-wide.svg" width="96%">
  <source media="(max-width: 1279px)" srcset="docs/assets/readme/edge/story-history-wide.svg" width="96.5%">
  <source media="(min-width: 1280px)" srcset="docs/assets/readme/edge/story-history-wide.svg" width="97.5%">
  <img src="docs/assets/readme/edge/story-history-wide.svg" width="92%" align="absmiddle" alt="History — Find something you copied or dictated">
</picture></summary>
<p></p>

Open **History** to revisit clipboard items, past dictations and Agent conversations. To paste something you copied earlier, click in the destination field, select it under **Clipboard** and press Return.

<p align="center"><a href="https://whytap.ai/#history/reuse"><picture><source media="(max-width: 639px), (min-width: 768px) and (max-width: 903px)" srcset="docs/assets/readme/edge/story-history-phone.webp"><img src="docs/assets/readme/edge/story-history-wide.webp" width="100%" alt="An address copied earlier is selected for pasting into Messages."></picture></a></p>

<p align="right"><a href="https://whytap.ai/#history/reuse">See clipboard history&nbsp;↗</a></p>
</details>

<details>
<summary><picture>
  <source media="(max-width: 400px)" srcset="docs/assets/readme/edge/story-shot-phone.svg" width="92%">
  <source media="(max-width: 639px)" srcset="docs/assets/readme/edge/story-shot-phone.svg" width="94%">
  <source media="(max-width: 767px)" srcset="docs/assets/readme/edge/story-shot-wide.svg" width="96%">
  <source media="(max-width: 903px)" srcset="docs/assets/readme/edge/story-shot-phone.svg" width="95%">
  <source media="(max-width: 1011px)" srcset="docs/assets/readme/edge/story-shot-wide.svg" width="96%">
  <source media="(max-width: 1279px)" srcset="docs/assets/readme/edge/story-shot-wide.svg" width="96.5%">
  <source media="(min-width: 1280px)" srcset="docs/assets/readme/edge/story-shot-wide.svg" width="97.5%">
  <img src="docs/assets/readme/edge/story-shot-wide.svg" width="92%" align="absmiddle" alt="Shot — Capture, annotate and redact screenshots">
</picture></summary>
<p></p>

Capture an area, the whole screen or a scrolling page. Add arrows and shapes to point out a detail, then use **Redact** to cover anything private before you copy the image.

<p align="center"><a href="https://whytap.ai/#screenshot/redact"><picture><source media="(max-width: 639px), (min-width: 768px) and (max-width: 903px)" srcset="docs/assets/readme/edge/story-shot-phone.webp"><img src="docs/assets/readme/edge/story-shot-wide.webp" width="100%" alt="A train ticket shows the departure time with an arrow and the booking code covered."></picture></a></p>

<p align="right"><a href="https://whytap.ai/#screenshot/redact">Explore screenshots&nbsp;↗</a></p>
</details>

<details>
<summary><picture>
  <source media="(max-width: 400px)" srcset="docs/assets/readme/edge/story-notify-phone.svg" width="92%">
  <source media="(max-width: 639px)" srcset="docs/assets/readme/edge/story-notify-phone.svg" width="94%">
  <source media="(max-width: 767px)" srcset="docs/assets/readme/edge/story-notify-wide.svg" width="96%">
  <source media="(max-width: 903px)" srcset="docs/assets/readme/edge/story-notify-phone.svg" width="95%">
  <source media="(max-width: 1011px)" srcset="docs/assets/readme/edge/story-notify-wide.svg" width="96%">
  <source media="(max-width: 1279px)" srcset="docs/assets/readme/edge/story-notify-wide.svg" width="96.5%">
  <source media="(min-width: 1280px)" srcset="docs/assets/readme/edge/story-notify-wide.svg" width="97.5%">
  <img src="docs/assets/readme/edge/story-notify-wide.svg" width="92%" align="absmiddle" alt="Notify — Get alerts from your scripts and builds">
</picture></summary>
<p></p>

Copy the setup prompt from **Notifications** and give it to your coding agent to connect a script. When a job finishes, its alert appears beside Edge. Click to open the attached link or find it later in History.

<p align="center"><a href="https://whytap.ai/#notifs/preview"><picture><source media="(max-width: 639px), (min-width: 768px) and (max-width: 903px)" srcset="docs/assets/readme/edge/story-notify-phone.webp"><img src="docs/assets/readme/edge/story-notify-wide.webp" width="100%" alt="A build notification in Edge opens the Pacific Rail preview after 212 tests pass."></picture></a></p>

<p align="right"><a href="https://whytap.ai/#notifs/preview">See build alerts&nbsp;↗</a></p>
</details>

<details>
<summary><picture>
  <source media="(max-width: 400px)" srcset="docs/assets/readme/edge/story-dash-phone.svg" width="92%">
  <source media="(max-width: 639px)" srcset="docs/assets/readme/edge/story-dash-phone.svg" width="94%">
  <source media="(max-width: 767px)" srcset="docs/assets/readme/edge/story-dash-wide.svg" width="96%">
  <source media="(max-width: 903px)" srcset="docs/assets/readme/edge/story-dash-phone.svg" width="95%">
  <source media="(max-width: 1011px)" srcset="docs/assets/readme/edge/story-dash-wide.svg" width="96%">
  <source media="(max-width: 1279px)" srcset="docs/assets/readme/edge/story-dash-wide.svg" width="96.5%">
  <source media="(min-width: 1280px)" srcset="docs/assets/readme/edge/story-dash-wide.svg" width="97.5%">
  <img src="docs/assets/readme/edge/story-dash-wide.svg" width="92%" align="absmiddle" alt="Dash — Track live metrics in Edge">
</picture></summary>
<p></p>

Tell your coding agent what to track and where to get the data. It can build a custom dashboard for your project. Open **Dash** to check live charts and expand a board for a closer look.

<p align="center"><a href="https://whytap.ai/#monitor/latency"><picture><source media="(max-width: 639px), (min-width: 768px) and (max-width: 903px)" srcset="docs/assets/readme/edge/story-dash-phone.webp"><img src="docs/assets/readme/edge/story-dash-wide.webp" width="100%" alt="The API dashboard shows a latency spike at 642 ms and the current reading of 124 ms."></picture></a></p>

<p align="right"><a href="https://whytap.ai/#monitor/latency">Explore Dash&nbsp;↗</a></p>
</details>

<details>
<summary><picture>
  <source media="(max-width: 400px)" srcset="docs/assets/readme/edge/story-case-phone.svg" width="92%">
  <source media="(max-width: 639px)" srcset="docs/assets/readme/edge/story-case-phone.svg" width="94%">
  <source media="(max-width: 767px)" srcset="docs/assets/readme/edge/story-case-wide.svg" width="96%">
  <source media="(max-width: 903px)" srcset="docs/assets/readme/edge/story-case-phone.svg" width="95%">
  <source media="(max-width: 1011px)" srcset="docs/assets/readme/edge/story-case-wide.svg" width="96%">
  <source media="(max-width: 1279px)" srcset="docs/assets/readme/edge/story-case-wide.svg" width="96.5%">
  <source media="(min-width: 1280px)" srcset="docs/assets/readme/edge/story-case-wide.svg" width="97.5%">
  <img src="docs/assets/readme/edge/story-case-wide.svg" width="92%" align="absmiddle" alt="Case — Control which keys your agents can use">
</picture></summary>
<p></p>

Save API keys by project in a local vault. Your agent can request a key by name. Review the command and choose **Allow once** to run it without pasting the key into chat.

<p align="center"><a href="https://whytap.ai/#caseVault/find"><picture><source media="(max-width: 639px), (min-width: 768px) and (max-width: 903px)" srcset="docs/assets/readme/edge/story-case-phone.webp"><img src="docs/assets/readme/edge/story-case-wide.webp" width="100%" alt="The Kiln House project lists two keys by name. You can grant access to BOOKINGS_READ separately."></picture></a></p>

<p align="right"><a href="https://whytap.ai/#caseVault/find">Explore Case&nbsp;↗</a></p>
</details>

<details>
<summary><picture>
  <source media="(max-width: 400px)" srcset="docs/assets/readme/edge/story-plugins-phone.svg" width="92%">
  <source media="(max-width: 639px)" srcset="docs/assets/readme/edge/story-plugins-phone.svg" width="94%">
  <source media="(max-width: 767px)" srcset="docs/assets/readme/edge/story-plugins-wide.svg" width="96%">
  <source media="(max-width: 903px)" srcset="docs/assets/readme/edge/story-plugins-phone.svg" width="95%">
  <source media="(max-width: 1011px)" srcset="docs/assets/readme/edge/story-plugins-wide.svg" width="96%">
  <source media="(max-width: 1279px)" srcset="docs/assets/readme/edge/story-plugins-wide.svg" width="96.5%">
  <source media="(min-width: 1280px)" srcset="docs/assets/readme/edge/story-plugins-wide.svg" width="97.5%">
  <img src="docs/assets/readme/edge/story-plugins-wide.svg" width="92%" align="absmiddle" alt="Plugins — Control Whytap with your own AI agent">
</picture></summary>
<p></p>

Connect your AI agent to Whytap through local **MCP**. Ask it to switch dictation modes, request a key from Case or, with your permission, turn meeting notes into tasks.

<p align="center"><a href="https://whytap.ai/#caseVault/project"><picture><source media="(max-width: 639px), (min-width: 768px) and (max-width: 903px)" srcset="docs/assets/readme/edge/story-plugins-phone.webp"><img src="docs/assets/readme/edge/story-plugins-wide.webp" width="100%" alt="An agent asks to use the BOOKINGS_READ key for one booking check. Whytap lets you approve or deny the request."></picture></a></p>

<p align="right"><a href="https://whytap.ai/#caseVault/project">Key requests&nbsp;↗</a> · <a href="#plugins">Plugin setup&nbsp;↓</a></p>
</details>

## Plugins

<details>
<summary><picture>
  <source media="(max-width: 400px)" srcset="docs/assets/readme/edge/panel-agent-control-phone.svg" width="92%">
  <source media="(max-width: 639px)" srcset="docs/assets/readme/edge/panel-agent-control-phone.svg" width="94%">
  <source media="(max-width: 767px)" srcset="docs/assets/readme/edge/panel-agent-control-wide.svg" width="96%">
  <source media="(max-width: 903px)" srcset="docs/assets/readme/edge/panel-agent-control-phone.svg" width="95%">
  <source media="(max-width: 1011px)" srcset="docs/assets/readme/edge/panel-agent-control-wide.svg" width="96%">
  <source media="(max-width: 1279px)" srcset="docs/assets/readme/edge/panel-agent-control-wide.svg" width="96.5%">
  <source media="(min-width: 1280px)" srcset="docs/assets/readme/edge/panel-agent-control-wide.svg" width="97.5%">
  <img src="docs/assets/readme/edge/panel-agent-control-wide.svg" width="92%" align="absmiddle" alt="Control Whytap with your AI agent · Local MCP · stdio">
</picture></summary>
<p></p>

<p align="center"><picture><source media="(max-width: 639px) and (prefers-color-scheme: dark), (min-width: 768px) and (max-width: 903px) and (prefers-color-scheme: dark)" srcset="docs/assets/readme/plugin-grid-phone-dark.svg"><source media="(max-width: 639px), (min-width: 768px) and (max-width: 903px)" srcset="docs/assets/readme/plugin-grid-phone-light.svg"><source media="(prefers-color-scheme: dark)" srcset="docs/assets/readme/plugin-grid-wide-dark.svg"><source media="(prefers-color-scheme: light)" srcset="docs/assets/readme/plugin-grid-wide-light.svg"><img alt="Example requests and results. Meetings — “What price did we quote Atlas?” → $24 per seat · 12:08. To Do — “Save my follow-ups from the Atlas call” → Send revised quote. Notify — “Ping me when a PR needs my review” → #42 · Fix checkout. Dash — “Chart weekly sales from orders.csv” → $8,420 this week. Models — “Set up dictation for my flight” → Drop Fast · Offline. Case — “Check Case against .env.example” → Missing STRIPE_KEY." src="docs/assets/readme/plugin-grid-wide-dark.svg" width="100%"></picture></p>

## Installation

<sub>Keep Whytap open. You can send the snippet and client name to an agent with access to your Mac.</sub>

<details>
<summary><picture>
  <source media="(max-width: 400px)" srcset="docs/assets/readme/edge/setup-mcp-anthropic-phone.svg" width="92%">
  <source media="(max-width: 639px)" srcset="docs/assets/readme/edge/setup-mcp-anthropic-phone.svg" width="94%">
  <source media="(max-width: 767px)" srcset="docs/assets/readme/edge/setup-mcp-anthropic-wide.svg" width="96%">
  <source media="(max-width: 903px)" srcset="docs/assets/readme/edge/setup-mcp-anthropic-phone.svg" width="95%">
  <source media="(max-width: 1011px)" srcset="docs/assets/readme/edge/setup-mcp-anthropic-wide.svg" width="96%">
  <source media="(max-width: 1279px)" srcset="docs/assets/readme/edge/setup-mcp-anthropic-wide.svg" width="96.5%">
  <source media="(min-width: 1280px)" srcset="docs/assets/readme/edge/setup-mcp-anthropic-wide.svg" width="97.5%">
  <img src="docs/assets/readme/edge/setup-mcp-anthropic-wide.svg" width="92%" align="absmiddle" alt="Anthropic · Claude Code · Claude Desktop">
</picture></summary>
<p></p>

<p><b>Claude Code</b> &nbsp; <sub>Terminal</sub></p>

```bash
claude mcp add --scope user whytap -- /Applications/Whytap.app/Contents/Helpers/whytap mcp
```

<p><b>Claude Desktop</b> &nbsp; <sub>Settings → Developer → Edit Config · Restart Claude after saving · Merge with existing settings</sub></p>

```json
{
  "mcpServers": {
    "whytap": {
      "command": "/Applications/Whytap.app/Contents/Helpers/whytap",
      "args": ["mcp"]
    }
  }
}
```

</details>

<details>
<summary><picture>
  <source media="(max-width: 400px)" srcset="docs/assets/readme/edge/setup-mcp-openai-phone.svg" width="92%">
  <source media="(max-width: 639px)" srcset="docs/assets/readme/edge/setup-mcp-openai-phone.svg" width="94%">
  <source media="(max-width: 767px)" srcset="docs/assets/readme/edge/setup-mcp-openai-wide.svg" width="96%">
  <source media="(max-width: 903px)" srcset="docs/assets/readme/edge/setup-mcp-openai-phone.svg" width="95%">
  <source media="(max-width: 1011px)" srcset="docs/assets/readme/edge/setup-mcp-openai-wide.svg" width="96%">
  <source media="(max-width: 1279px)" srcset="docs/assets/readme/edge/setup-mcp-openai-wide.svg" width="96.5%">
  <source media="(min-width: 1280px)" srcset="docs/assets/readme/edge/setup-mcp-openai-wide.svg" width="97.5%">
  <img src="docs/assets/readme/edge/setup-mcp-openai-wide.svg" width="92%" align="absmiddle" alt="OpenAI · Codex CLI · Codex App">
</picture></summary>
<p></p>

<p><b>Codex CLI</b> &nbsp; <sub>Terminal</sub></p>

```bash
codex mcp add whytap -- /Applications/Whytap.app/Contents/Helpers/whytap mcp
```

<p><b>Codex App</b> &nbsp; <sub><code>$HOME/.codex/config.toml</code> · Skip if you used the CLI · Merge with existing settings</sub></p>

```toml
[mcp_servers.whytap]
command = "/Applications/Whytap.app/Contents/Helpers/whytap"
args = ["mcp"]
```

</details>

<details>
<summary><picture>
  <source media="(max-width: 400px)" srcset="docs/assets/readme/edge/setup-mcp-google-phone.svg" width="92%">
  <source media="(max-width: 639px)" srcset="docs/assets/readme/edge/setup-mcp-google-phone.svg" width="94%">
  <source media="(max-width: 767px)" srcset="docs/assets/readme/edge/setup-mcp-google-wide.svg" width="96%">
  <source media="(max-width: 903px)" srcset="docs/assets/readme/edge/setup-mcp-google-phone.svg" width="95%">
  <source media="(max-width: 1011px)" srcset="docs/assets/readme/edge/setup-mcp-google-wide.svg" width="96%">
  <source media="(max-width: 1279px)" srcset="docs/assets/readme/edge/setup-mcp-google-wide.svg" width="96.5%">
  <source media="(min-width: 1280px)" srcset="docs/assets/readme/edge/setup-mcp-google-wide.svg" width="97.5%">
  <img src="docs/assets/readme/edge/setup-mcp-google-wide.svg" width="92%" align="absmiddle" alt="Google · Gemini CLI · Antigravity">
</picture></summary>
<p></p>

<p><b>Gemini CLI</b> &nbsp; <sub>Terminal · Use a trusted folder.</sub></p>

```sh
gemini mcp add --scope user whytap /Applications/Whytap.app/Contents/Helpers/whytap mcp
```

<p><b>Antigravity</b> &nbsp; <sub>Terminal · Shared with the app and IDE.</sub></p>

```sh
agy mcp add whytap -- /Applications/Whytap.app/Contents/Helpers/whytap mcp
```

<p><sub>Without agy · <code>$HOME/.gemini/config/mcp_config.json</code> · Merge with existing settings</sub></p>

```json
{
  "mcpServers": {
    "whytap": {
      "command": "/Applications/Whytap.app/Contents/Helpers/whytap",
      "args": ["mcp"]
    }
  }
}
```

</details>

<details>
<summary><picture>
  <source media="(max-width: 400px)" srcset="docs/assets/readme/edge/setup-mcp-github-phone.svg" width="92%">
  <source media="(max-width: 639px)" srcset="docs/assets/readme/edge/setup-mcp-github-phone.svg" width="94%">
  <source media="(max-width: 767px)" srcset="docs/assets/readme/edge/setup-mcp-github-wide.svg" width="96%">
  <source media="(max-width: 903px)" srcset="docs/assets/readme/edge/setup-mcp-github-phone.svg" width="95%">
  <source media="(max-width: 1011px)" srcset="docs/assets/readme/edge/setup-mcp-github-wide.svg" width="96%">
  <source media="(max-width: 1279px)" srcset="docs/assets/readme/edge/setup-mcp-github-wide.svg" width="96.5%">
  <source media="(min-width: 1280px)" srcset="docs/assets/readme/edge/setup-mcp-github-wide.svg" width="97.5%">
  <img src="docs/assets/readme/edge/setup-mcp-github-wide.svg" width="92%" align="absmiddle" alt="GitHub · Copilot CLI · VS Code">
</picture></summary>
<p></p>

<p><b>Copilot CLI</b> &nbsp; <sub>Terminal</sub></p>

```sh
copilot mcp add whytap -- /Applications/Whytap.app/Contents/Helpers/whytap mcp
```

<p><b>VS Code</b> &nbsp; <sub>Terminal</sub></p>

```sh
code --add-mcp '{"name":"whytap","type":"stdio","command":"/Applications/Whytap.app/Contents/Helpers/whytap","args":["mcp"]}'
```

</details>

<details>
<summary><picture>
  <source media="(max-width: 400px)" srcset="docs/assets/readme/edge/setup-mcp-cognition-phone.svg" width="92%">
  <source media="(max-width: 639px)" srcset="docs/assets/readme/edge/setup-mcp-cognition-phone.svg" width="94%">
  <source media="(max-width: 767px)" srcset="docs/assets/readme/edge/setup-mcp-cognition-wide.svg" width="96%">
  <source media="(max-width: 903px)" srcset="docs/assets/readme/edge/setup-mcp-cognition-phone.svg" width="95%">
  <source media="(max-width: 1011px)" srcset="docs/assets/readme/edge/setup-mcp-cognition-wide.svg" width="96%">
  <source media="(max-width: 1279px)" srcset="docs/assets/readme/edge/setup-mcp-cognition-wide.svg" width="96.5%">
  <source media="(min-width: 1280px)" srcset="docs/assets/readme/edge/setup-mcp-cognition-wide.svg" width="97.5%">
  <img src="docs/assets/readme/edge/setup-mcp-cognition-wide.svg" width="92%" align="absmiddle" alt="Cognition · Devin CLI · Windsurf">
</picture></summary>
<p></p>

<p><b>Devin CLI</b> &nbsp; <sub>Terminal · User scope</sub></p>

```sh
devin mcp add -s user whytap -- /Applications/Whytap.app/Contents/Helpers/whytap mcp
```

<p><b>Windsurf</b> &nbsp; <sub>Cascade → MCP → Open MCP config file · Merge with existing settings</sub></p>

```json
{
  "mcpServers": {
    "whytap": {
      "command": "/Applications/Whytap.app/Contents/Helpers/whytap",
      "args": ["mcp"]
    }
  }
}
```

</details>

<details>
<summary><picture>
  <source media="(max-width: 400px)" srcset="docs/assets/readme/edge/setup-mcp-editors-phone.svg" width="92%">
  <source media="(max-width: 639px)" srcset="docs/assets/readme/edge/setup-mcp-editors-phone.svg" width="94%">
  <source media="(max-width: 767px)" srcset="docs/assets/readme/edge/setup-mcp-editors-wide.svg" width="96%">
  <source media="(max-width: 903px)" srcset="docs/assets/readme/edge/setup-mcp-editors-phone.svg" width="95%">
  <source media="(max-width: 1011px)" srcset="docs/assets/readme/edge/setup-mcp-editors-wide.svg" width="96%">
  <source media="(max-width: 1279px)" srcset="docs/assets/readme/edge/setup-mcp-editors-wide.svg" width="96.5%">
  <source media="(min-width: 1280px)" srcset="docs/assets/readme/edge/setup-mcp-editors-wide.svg" width="97.5%">
  <img src="docs/assets/readme/edge/setup-mcp-editors-wide.svg" width="92%" align="absmiddle" alt="Editors · Cursor · Cline · Kiro · Zed">
</picture></summary>
<p></p>

<p><b>Cursor</b> &nbsp; <sub><code>$HOME/.cursor/mcp.json</code> · Merge with existing settings</sub></p>

```json
{
  "mcpServers": {
    "whytap": {
      "command": "/Applications/Whytap.app/Contents/Helpers/whytap",
      "args": ["mcp"]
    }
  }
}
```

<p><b>Cline</b> &nbsp; <sub>Terminal · Confirm the prefilled fields.</sub></p>

```sh
cline mcp add whytap -- /Applications/Whytap.app/Contents/Helpers/whytap mcp
```

<p><sub>Extension → MCP Servers → Configure → Configure MCP Servers · Merge with existing settings</sub></p>

```json
{
  "mcpServers": {
    "whytap": {
      "command": "/Applications/Whytap.app/Contents/Helpers/whytap",
      "args": ["mcp"]
    }
  }
}
```

<p><b>Kiro</b> &nbsp; <sub><code>$HOME/.kiro/settings/mcp.json</code> · Merge with existing settings</sub></p>

```json
{
  "mcpServers": {
    "whytap": {
      "command": "/Applications/Whytap.app/Contents/Helpers/whytap",
      "args": ["mcp"]
    }
  }
}
```

<p><b>Zed</b> &nbsp; <sub>Command palette → <code>zed: open settings file</code> · Merge with existing settings</sub></p>

```json
{
  "context_servers": {
    "whytap": {
      "command": "/Applications/Whytap.app/Contents/Helpers/whytap",
      "args": ["mcp"],
      "env": {}
    }
  }
}
```

</details>

<details>
<summary><picture>
  <source media="(max-width: 400px)" srcset="docs/assets/readme/edge/setup-mcp-coding-agents-phone.svg" width="92%">
  <source media="(max-width: 639px)" srcset="docs/assets/readme/edge/setup-mcp-coding-agents-phone.svg" width="94%">
  <source media="(max-width: 767px)" srcset="docs/assets/readme/edge/setup-mcp-coding-agents-wide.svg" width="96%">
  <source media="(max-width: 903px)" srcset="docs/assets/readme/edge/setup-mcp-coding-agents-phone.svg" width="95%">
  <source media="(max-width: 1011px)" srcset="docs/assets/readme/edge/setup-mcp-coding-agents-wide.svg" width="96%">
  <source media="(max-width: 1279px)" srcset="docs/assets/readme/edge/setup-mcp-coding-agents-wide.svg" width="96.5%">
  <source media="(min-width: 1280px)" srcset="docs/assets/readme/edge/setup-mcp-coding-agents-wide.svg" width="97.5%">
  <img src="docs/assets/readme/edge/setup-mcp-coding-agents-wide.svg" width="92%" align="absmiddle" alt="Coding agents · Kimi Code · Muse Code · OpenCode · Qwen Code">
</picture></summary>
<p></p>

<p><b>Kimi Code</b> &nbsp; <sub><code>$HOME/.kimi-code/mcp.json</code> or <code>$KIMI_CODE_HOME/mcp.json</code> · Merge with existing settings</sub></p>

```json
{
  "mcpServers": {
    "whytap": {
      "command": "/Applications/Whytap.app/Contents/Helpers/whytap",
      "args": ["mcp"]
    }
  }
}
```

<p><b>Muse Code</b> &nbsp; <sub><code>$HOME/.config/muse/settings.json</code> or <code>$XDG_CONFIG_HOME/muse/settings.json</code> · Merge with existing settings</sub></p>

```json
{
  "schema_version": 1,
  "mcpServers": {
    "whytap": {
      "command": "/Applications/Whytap.app/Contents/Helpers/whytap",
      "args": ["mcp"]
    }
  }
}
```

<p><b>OpenCode</b> &nbsp; <sub>v2 · Terminal</sub></p>

```sh
opencode mcp add whytap --global -- /Applications/Whytap.app/Contents/Helpers/whytap mcp
```

<p><sub>v1 · <code>$HOME/.config/opencode/opencode.json</code> or <code>opencode.jsonc</code> · Merge with existing settings</sub></p>

```json
{
  "mcp": {
    "whytap": {
      "type": "local",
      "command": ["/Applications/Whytap.app/Contents/Helpers/whytap", "mcp"],
      "enabled": true
    }
  }
}
```

<p><b>Qwen Code</b> &nbsp; <sub>Terminal</sub></p>

```sh
qwen mcp add --scope user whytap /Applications/Whytap.app/Contents/Helpers/whytap mcp
```

</details>

<details>
<summary><picture>
  <source media="(max-width: 400px)" srcset="docs/assets/readme/edge/setup-mcp-terminal-phone.svg" width="92%">
  <source media="(max-width: 639px)" srcset="docs/assets/readme/edge/setup-mcp-terminal-phone.svg" width="94%">
  <source media="(max-width: 767px)" srcset="docs/assets/readme/edge/setup-mcp-terminal-wide.svg" width="96%">
  <source media="(max-width: 903px)" srcset="docs/assets/readme/edge/setup-mcp-terminal-phone.svg" width="95%">
  <source media="(max-width: 1011px)" srcset="docs/assets/readme/edge/setup-mcp-terminal-wide.svg" width="96%">
  <source media="(max-width: 1279px)" srcset="docs/assets/readme/edge/setup-mcp-terminal-wide.svg" width="96.5%">
  <source media="(min-width: 1280px)" srcset="docs/assets/readme/edge/setup-mcp-terminal-wide.svg" width="97.5%">
  <img src="docs/assets/readme/edge/setup-mcp-terminal-wide.svg" width="92%" align="absmiddle" alt="Terminal · Factory Droid · Grok Build CLI · Hermes Agent · Pi">
</picture></summary>
<p></p>

<p><b>Factory Droid</b> &nbsp; <sub>Terminal</sub></p>

```sh
droid mcp add whytap "/Applications/Whytap.app/Contents/Helpers/whytap mcp" --type stdio
```

<p><b>Grok Build CLI</b> &nbsp; <sub>Terminal · Skip if Whytap is already listed.</sub></p>

```sh
grok mcp add whytap -- /Applications/Whytap.app/Contents/Helpers/whytap mcp
```

<p><b>Hermes Agent</b> &nbsp; <sub>Terminal · Choose which tools to enable.</sub></p>

```sh
hermes mcp add whytap --command /Applications/Whytap.app/Contents/Helpers/whytap --args mcp
```

<p><b>Pi</b> &nbsp; <sub>Terminal · Run <code>/reload</code> in open sessions.</sub></p>

```sh
pi mcp add whytap -- /Applications/Whytap.app/Contents/Helpers/whytap mcp
```

</details>

<details>
<summary><picture>
  <source media="(max-width: 400px)" srcset="docs/assets/readme/edge/setup-mcp-custom-phone.svg" width="92%">
  <source media="(max-width: 639px)" srcset="docs/assets/readme/edge/setup-mcp-custom-phone.svg" width="94%">
  <source media="(max-width: 767px)" srcset="docs/assets/readme/edge/setup-mcp-custom-wide.svg" width="96%">
  <source media="(max-width: 903px)" srcset="docs/assets/readme/edge/setup-mcp-custom-phone.svg" width="95%">
  <source media="(max-width: 1011px)" srcset="docs/assets/readme/edge/setup-mcp-custom-wide.svg" width="96%">
  <source media="(max-width: 1279px)" srcset="docs/assets/readme/edge/setup-mcp-custom-wide.svg" width="96.5%">
  <source media="(min-width: 1280px)" srcset="docs/assets/readme/edge/setup-mcp-custom-wide.svg" width="97.5%">
  <img src="docs/assets/readme/edge/setup-mcp-custom-wide.svg" width="92%" align="absmiddle" alt="Custom · Other MCP clients">
</picture></summary>
<p></p>

<p><b>Other MCP clients</b> &nbsp; <sub>Local stdio · Name <code>whytap</code> · Full command</sub></p>

```sh
/Applications/Whytap.app/Contents/Helpers/whytap mcp
```

</details>

</details>

## Free to use

<picture><source media="(max-width: 639px), (min-width: 768px) and (max-width: 903px)" srcset="docs/assets/readme/edge/usage-phone.svg"><img src="docs/assets/readme/edge/usage-wide.svg" width="100%" alt="No Whytap account. No telemetry."></picture>

<details>
<summary><picture>
  <source media="(max-width: 400px)" srcset="docs/assets/readme/edge/panel-credits-phone.svg" width="92%">
  <source media="(max-width: 639px)" srcset="docs/assets/readme/edge/panel-credits-phone.svg" width="94%">
  <source media="(max-width: 767px)" srcset="docs/assets/readme/edge/panel-credits-wide.svg" width="96%">
  <source media="(max-width: 903px)" srcset="docs/assets/readme/edge/panel-credits-phone.svg" width="95%">
  <source media="(max-width: 1011px)" srcset="docs/assets/readme/edge/panel-credits-wide.svg" width="96%">
  <source media="(max-width: 1279px)" srcset="docs/assets/readme/edge/panel-credits-wide.svg" width="96.5%">
  <source media="(min-width: 1280px)" srcset="docs/assets/readme/edge/panel-credits-wide.svg" width="97.5%">
  <img src="docs/assets/readme/edge/panel-credits-wide.svg" width="92%" align="absmiddle" alt="API credits · Checked November 21, 2026">
</picture></summary>
<p></p>

<p align="center"><picture><source media="(max-width: 639px) and (prefers-color-scheme: dark), (min-width: 768px) and (max-width: 903px) and (prefers-color-scheme: dark)" srcset="docs/assets/readme/free-api-summary-phone-dark.svg" width="100%"><source media="(max-width: 639px), (min-width: 768px) and (max-width: 903px)" srcset="docs/assets/readme/free-api-summary-phone-light.svg" width="100%"><source media="(prefers-color-scheme: dark)" srcset="docs/assets/readme/free-api-summary-wide-dark.svg"><source media="(prefers-color-scheme: light)" srcset="docs/assets/readme/free-api-summary-wide-light.svg"><img alt="Your own keys (BYOK, billed by the provider); Local speech-to-text (on this Mac, Apple Silicon); Self-hosted (OpenAI-compatible servers). Whytap is free. Your providers bill your own keys. No card needed, Reviewed monthly, Last checked November 21, 2026. Similar paid apps cost about $600 a year; Whytap is $0." src="docs/assets/readme/free-api-summary-wide-dark.svg" width="100%"></picture></p>

<p align="center">
<a href="https://deepgram.com/pricing"><picture><source media="(max-width: 639px) and (prefers-color-scheme: dark), (min-width: 768px) and (max-width: 903px) and (prefers-color-scheme: dark)" srcset="docs/assets/readme/free-api-deepgram-dark.svg" width="100%"><source media="(max-width: 639px), (min-width: 768px) and (max-width: 903px)" srcset="docs/assets/readme/free-api-deepgram-light.svg" width="100%"><source media="(prefers-color-scheme: dark)" srcset="docs/assets/readme/free-api-deepgram-wide-dark.svg"><source media="(prefers-color-scheme: light)" srcset="docs/assets/readme/free-api-deepgram-wide-light.svg"><img alt="Deepgram: $200 one-time starter credit (Speech to text)" src="docs/assets/readme/free-api-deepgram-wide-dark.svg" width="32.5%"></picture></a>
<a href="https://elevenlabs.io/pricing"><picture><source media="(max-width: 639px) and (prefers-color-scheme: dark), (min-width: 768px) and (max-width: 903px) and (prefers-color-scheme: dark)" srcset="docs/assets/readme/free-api-elevenlabs-dark.svg" width="100%"><source media="(max-width: 639px), (min-width: 768px) and (max-width: 903px)" srcset="docs/assets/readme/free-api-elevenlabs-light.svg" width="100%"><source media="(prefers-color-scheme: dark)" srcset="docs/assets/readme/free-api-elevenlabs-wide-dark.svg"><source media="(prefers-color-scheme: light)" srcset="docs/assets/readme/free-api-elevenlabs-wide-light.svg"><img alt="ElevenLabs: 10,000 free credits each month (Speech to text)" src="docs/assets/readme/free-api-elevenlabs-wide-dark.svg" width="32.5%"></picture></a>
<a href="https://openrouter.ai/models?max_price=0"><picture><source media="(max-width: 639px) and (prefers-color-scheme: dark), (min-width: 768px) and (max-width: 903px) and (prefers-color-scheme: dark)" srcset="docs/assets/readme/free-api-openrouter-dark.svg" width="100%"><source media="(max-width: 639px), (min-width: 768px) and (max-width: 903px)" srcset="docs/assets/readme/free-api-openrouter-light.svg" width="100%"><source media="(prefers-color-scheme: dark)" srcset="docs/assets/readme/free-api-openrouter-wide-dark.svg"><source media="(prefers-color-scheme: light)" srcset="docs/assets/readme/free-api-openrouter-wide-light.svg"><img alt="OpenRouter: 50 / day free model requests (Language models)" src="docs/assets/readme/free-api-openrouter-wide-dark.svg" width="32.5%"></picture></a>
</p>

<h3 align="center">API credits with your plan</h3>

<p align="center">
<a href="https://developers.openai.com/api/docs/guides/chatgpt-api-credits"><picture><source media="(max-width: 639px) and (prefers-color-scheme: dark), (min-width: 768px) and (max-width: 903px) and (prefers-color-scheme: dark)" srcset="docs/assets/readme/free-api-plan-chatgpt-pro-phone-dark.svg" width="100%"><source media="(max-width: 639px), (min-width: 768px) and (max-width: 903px)" srcset="docs/assets/readme/free-api-plan-chatgpt-pro-phone-light.svg" width="100%"><source media="(prefers-color-scheme: dark)" srcset="docs/assets/readme/free-api-plan-chatgpt-pro-wide-dark.svg"><source media="(prefers-color-scheme: light)" srcset="docs/assets/readme/free-api-plan-chatgpt-pro-wide-light.svg"><img alt="ChatGPT Pro: $100–500 API credit each month" src="docs/assets/readme/free-api-plan-chatgpt-pro-wide-dark.svg" width="49%"></picture></a>
<a href="https://support.claude.com/en/articles/17154008-monthly-api-credits-for-max-ultra-and-team-plans"><picture><source media="(max-width: 639px) and (prefers-color-scheme: dark), (min-width: 768px) and (max-width: 903px) and (prefers-color-scheme: dark)" srcset="docs/assets/readme/free-api-plan-claude-max-ultra-phone-dark.svg" width="100%"><source media="(max-width: 639px), (min-width: 768px) and (max-width: 903px)" srcset="docs/assets/readme/free-api-plan-claude-max-ultra-phone-light.svg" width="100%"><source media="(prefers-color-scheme: dark)" srcset="docs/assets/readme/free-api-plan-claude-max-ultra-wide-dark.svg"><source media="(prefers-color-scheme: light)" srcset="docs/assets/readme/free-api-plan-claude-max-ultra-wide-light.svg"><img alt="Claude Max &amp; Ultra: $100–200 API credit each month" src="docs/assets/readme/free-api-plan-claude-max-ultra-wide-dark.svg" width="49%"></picture></a>
</p>

</details>

<details>
<summary><picture>
  <source media="(max-width: 400px)" srcset="docs/assets/readme/edge/panel-archive-phone.svg" width="92%">
  <source media="(max-width: 639px)" srcset="docs/assets/readme/edge/panel-archive-phone.svg" width="94%">
  <source media="(max-width: 767px)" srcset="docs/assets/readme/edge/panel-archive-wide.svg" width="96%">
  <source media="(max-width: 903px)" srcset="docs/assets/readme/edge/panel-archive-phone.svg" width="95%">
  <source media="(max-width: 1011px)" srcset="docs/assets/readme/edge/panel-archive-wide.svg" width="96%">
  <source media="(max-width: 1279px)" srcset="docs/assets/readme/edge/panel-archive-wide.svg" width="96.5%">
  <source media="(min-width: 1280px)" srcset="docs/assets/readme/edge/panel-archive-wide.svg" width="97.5%">
  <img src="docs/assets/readme/edge/panel-archive-wide.svg" width="92%" align="absmiddle" alt="Setup archive · December 17, 2026">
</picture></summary>
<p></p>

The [built-in Agent](docs/agent.md#connect) now uses your chosen model. Connect Codex via the [plugin](#plugins).

<p align="center"><picture><source media="(max-width: 639px) and (prefers-color-scheme: dark), (min-width: 768px) and (max-width: 903px) and (prefers-color-scheme: dark)" srcset="docs/assets/readme/free-api-setup-phone-dark.svg" width="100%"><source media="(max-width: 639px), (min-width: 768px) and (max-width: 903px)" srcset="docs/assets/readme/free-api-setup-phone-light.svg" width="100%"><source media="(prefers-color-scheme: dark)" srcset="docs/assets/readme/free-api-setup-wide-dark.svg"><source media="(prefers-color-scheme: light)" srcset="docs/assets/readme/free-api-setup-wide-light.svg"><img alt="Setup archive. Keys: ElevenLabs, OpenAI. Drop Fast: Scribe v3 Live; Drop Smart: Scribe v3 Live + GPT-6.2 Sol; Meetings: Scribe v3 + GPT-6.2 Sol; Agent: Scribe v3 Live + Codex; Google: Scribe v3 Live; Translation: GPT-6.2 Sol; Subtitles: gpt-realtime-translate (speech and translation in one model). Last checked December 17, 2026." src="docs/assets/readme/free-api-setup-wide-dark.svg" width="100%"></picture></p>

</details>

## License

<details>
<summary><picture>
  <source media="(max-width: 400px)" srcset="docs/assets/readme/edge/panel-license-phone.svg" width="92%">
  <source media="(max-width: 639px)" srcset="docs/assets/readme/edge/panel-license-phone.svg" width="94%">
  <source media="(max-width: 767px)" srcset="docs/assets/readme/edge/panel-license-wide.svg" width="96%">
  <source media="(max-width: 903px)" srcset="docs/assets/readme/edge/panel-license-phone.svg" width="95%">
  <source media="(max-width: 1011px)" srcset="docs/assets/readme/edge/panel-license-wide.svg" width="96%">
  <source media="(max-width: 1279px)" srcset="docs/assets/readme/edge/panel-license-wide.svg" width="96.5%">
  <source media="(min-width: 1280px)" srcset="docs/assets/readme/edge/panel-license-wide.svg" width="97.5%">
  <img src="docs/assets/readme/edge/panel-license-wide.svg" width="92%" align="absmiddle" alt="Apache 2.0 · Whytap core since 2.3.1">
</picture></summary>
<p></p>

**[Apache 2.0](LICENSE) · Since 2.3.1**<br>
Whytap’s open-source core covers the code in this repository. It excludes third-party material and separately distributed modules.

**[Original terms](docs/licenses/Whytap-through-2.3.0.txt) · Through 2.3.0**<br>
Earlier releases keep their original terms. Material carried forward from those releases is also available under those terms.

<p align="center"><a href="NOTICE">NOTICE</a> &nbsp;·&nbsp; <a href="THIRD_PARTY_LICENSES.md">Third-party licenses</a> &nbsp;·&nbsp; <a href="TRADEMARK.md">Trademarks</a></p>

</details>

<p align="center"><picture>
  <source media="(max-width: 639px), (min-width: 768px) and (max-width: 903px)" srcset="docs/assets/readme/edge/horizon-phone.svg">
  <img src="docs/assets/readme/edge/horizon-wide.svg" alt="I hope Whytap makes your workday better &lt;3" width="100%">
</picture></p>

<!-- Related projects -->
<p align="center"><sub><a href="https://github.com/AbsoluteMode/session-recall">Session Recall</a> &nbsp;·&nbsp; <a href="https://github.com/AbsoluteMode/flora">flora</a> &nbsp;·&nbsp; <a href="https://github.com/AbsoluteMode/harness-link">Harness Link</a> &nbsp;·&nbsp; <a href="https://github.com/AbsoluteMode/whycode">whycode</a></sub></p>
