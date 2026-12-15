---
id: meeting-from-audio-file-2026-11-30
type: decision
title: An audio file dropped on the island becomes a meeting through the recording pipeline
summary: Dragging an audio file from Finder onto the island decodes it on this Mac into the recorder's staged chunk format and enqueues it as a recording the user stopped, so transcription, notes, retries, retention and the MCP tools are the recorded meeting's own; a separate transparent panel takes the drop only while a drag is in progress, and the island's right band shows the work and a check mark.
status: confirmed
tags: [meetings, island, drag-and-drop, audio-file, byok, privacy]
canonical_for: [meeting-from-audio-file, island-file-drop]
verified_at: 2026-11-30
sources:
  - type: user-confirmed
    reference: On 2026-11-30 the owner asked for release 2.2.31, "People ask for transcription and minutes for meetings that already exist. How I see it, the user grabs an audio file and drags it onto the Dynamic Island; some animation appears there, then a check mark, and a meeting is made from the file, the same as a recorded one." He chose the meeting's date (the drop) the same day. The choices below that he did not state (title, formats, several files, a drop during a recording, no provider) were made by the implementing session from the code and are open for his correction at acceptance.
    confirmed_at: 2026-11-30
  - type: repository
    reference: Sources/Sidekey/Meetings/MeetingAudioFileImporter.swift
    confirmed_at: 2026-11-30
  - type: repository
    reference: Sources/Sidekey/Meetings/MeetingsCoordinator.swift
    confirmed_at: 2026-11-30
  - type: repository
    reference: Sources/Sidekey/Meetings/MeetingFileImportController.swift
    confirmed_at: 2026-11-30
  - type: repository
    reference: Sources/Sidekey/Meetings/MeetingFileDropZone.swift
    confirmed_at: 2026-11-30
  - type: repository
    reference: Tests/SidekeyTests/Meetings/MeetingAudioFileImportTests.swift
    confirmed_at: 2026-11-30
related: [2026-11-21-recorded-meeting-models.md, 2026-11-28-meeting-transcript-without-notes-model.md, 2026-10-22-no-retained-meeting-audio.md]
---

## Context

Meeting Notes made notes only from calls Whytap recorded itself. Users asked
for the same transcript and notes for a meeting that already exists as an
audio file. The owner's picture: drag the file onto the island, see it work,
see a check mark, and find an ordinary meeting.

A recorded meeting reaches the processor as 16 kHz mono PCM16 WAV chunks of
30 seconds in `meetings-staging/<recording id>/` with a `manifest.json`;
everything after that (the Meetings provider's pre-recorded API, the kept
transcript, the Meeting notes model, launch recovery, the 24 hour retention,
events and the ready notification) starts from those files. The recording is
already one mixed mono channel there: speakers come from the provider.

## Decision

- **One pipeline.** `MeetingAudioFileImporter` decodes the file on this Mac
  (`AVAssetReader`, every audio track mixed down) into the recorder's chunk
  format in a new staging directory. `MeetingsCoordinator.importAudioFile`
  then calls the same `enqueueFinalizedRecording` a Stop calls, with reason
  `.user` and no continuation. Nothing downstream knows the audio came from a
  file, so the provider, the model, the failure copy, Retry notes, Make
  notes, Delete, recovery and retention are the recorded meeting's.
- **Audio and video files.** A file is taken when its type conforms to
  `public.audio` or `public.movie`. The first build refused video; the owner
  asked for it the same day: "it must work from video too, because corporate
  users often record meetings as video and cannot extract the sound tracks
  or convert them themselves". Nothing else changed for it: the decoder
  reads only the audio tracks (all of them, mixed down), so the picture is
  never decoded, staged or sent. A file that does not decode (damaged, or a
  container or codec AVFoundation does not read, such as WebM or MKV), a
  video without a sound track, a file without samples and one longer than
  one upload can carry (`MeetingAudioUpload`'s 4 GB WAV limit, about 37
  hours) are refused before anything is staged or sent. Decoding streams:
  at most one 30 second chunk is in memory, whatever the file's size.
- **Date and title.** The meeting is dated by the moment of the drop, not
  by the file (the owner's choice on 2026-11-30): the list sorts and groups
  by that one date, so a week-old file dated by its creation would land a
  week down in History and out of the five newest, right after the user made
  it; and a file's own dates are often its download time. The
  notes title the meeting, as for every meeting (the list re-derives the
  title from the note's first heading). The file's name is carried as
  `FinalizedEvent.sourceTitle` (and in the manifest, for recovery) and labels
  the row only while the meeting is in work or failed.
- **The drop target is its own panel, with a visible area.** The island
  window ignores the mouse except over its rendered surfaces and hit-tests
  them by hand (docs/decisions/2026-06-16-island-mouse-dead-zone.md).
  `MeetingFileDropZone` leaves that alone: a panel below the island's level
  (see "The area's window level" below) shows a drop area under it ("Drop audio here") from the moment an audio
  file starts being dragged anywhere, lights up under the file and answers
  the drop with a check mark ("Added"). The owner asked for this on
  2026-11-30 after the first build, where the only reaction was the word
  "Drop" in the island once the file was already over an invisible target:
  "the island does not react at all; let it react when I bring a file to it
  and show an area, I put the file there and it just gives me a check mark".
  A drag is noticed from a global mouse-down and a short timer on the drag
  pasteboard's change count while the button is down; mouse-dragged events
  during another app's drag session are not relied on. The dragged file URLs
  are read once per drag to show the area for audio only; they are never
  logged. The panel sets `ignoresMouseEvents = false` explicitly and draws an
  opaque plate: the first build's fully transparent panel may have let the
  drag fall through (not established: that build logged nothing). The zone
  now logs its steps without content (`com.sidekey.meetings`, `file-drop`).
- **What the island shows.** `AppState.meetingImportStatus` drives a
  right-band slot. At first it showed "Drop" while a file was over the area
  and a spinner with "Notes" while it worked; both were removed on 2026-11-30
  (see "Two boxes, quiet work" below). Now: nothing while it works, then a check mark and "Ready" (or "Failed" / "No audio") for
  5 seconds; clicking a result opens that meeting. The slot yields to the
  agent flow, the Take notes countdown and a recording, and holds the island
  out of idle-hide. A finished meeting also raises the usual "Meeting notes
  are ready" notification.
- **Several files, a second drop.** Files are made one after another
  (`MeetingFileImportController`): one upload at a time, one mark for the
  batch, a failure outranking a refusal outranking success.
- **During a recording.** Accepted: no microphone or audio tap is involved,
  and the file has its own recording id and staging directory.
- **Detector off.** Accepted: dropping a file is an explicit request and
  needs no detector. Only the `MeetingsConfig` kill switch refuses it.
- **No Meetings provider, or a provider failure.** The recorded meeting's
  behaviour: the meeting is listed as failed with its fixed reason and the
  staged copy is retried at launch for 24 hours. The user's file is only ever
  read.

## Why

Reusing the staged-chunk hand-off makes "the same as a recorded one" true by
construction and keeps the invariants where they already hold: the audio goes
only to the Meetings route's provider, the transcript only to the Meeting
notes route, nothing picks a provider or model, keys stay in Keychain. A
second path that uploaded the original file would have needed its own
provider requests, limits, retry and failure handling for each of four
providers, and its own answer to every invariant.

A separate drop panel was chosen over registering the island window for drags
because the island's mouse routing is the most fragile code in the app (it
decides, per mouse event, whether the whole window is click-through); a panel
that exists only during a drag cannot regress it.

## What was tested

- A stereo 44.1 kHz WAV, a 65 second WAV and an AAC `.m4a` decode into chunks
  the real `MeetingAudioUpload` accepts; a garbage `.mp3`, an empty WAV, a
  document and a folder are refused with nothing staged.
- Video: an H.264 `.mp4` and `.mov` with one and with two sound tracks
  become a meeting from their sound only; a video without sound and an
  undecodable `.mp4` are refused with nothing staged.
- End to end with the real `MeetingBYOKProcessor` (fake speech API and notes
  model): drop a file, a ready meeting with notes, speaker-labelled
  transcript, the drop's date (for a week-old file) and the ready event exists; without a notes
  model, the transcript-only meeting.
- Provider failure keeps a failed row named after the file and its staged
  audio, and the next launch recovers it; no Meetings provider; the kill
  switch; two files in work at once; a file dropped during a live recording;
  the retention sweep during decoding.
- The queue, the batch mark, the drop hint and the island slot's priority.
- The drop path from the drag destination's own entry points
  (`draggingEntered`, `prepareForDragOperation`, `performDragOperation`,
  `draggingEnded` with a pasteboard that carries a real file) through the
  zone, the controller and the coordinator to a ready meeting; a document
  over the area gets no drop offer; the area's level is at or below the
  system drag level; the drop motion and its Reduce Motion form.
- The window level, outside the unit tests: a standalone AppKit harness (not
  Whytap) on the owner's Mac on 2026-11-30 dragged a file with synthetic mouse
  events onto a panel shown mid-drag. At level 1001 the panel got no
  destination call at all; at 27, 101, 499 and 500 it got
  `draggingEntered`, `prepareForDragOperation` and `performDragOperation`,
  also at 101 under a mouse-taking window at level 1000.
- The eye: closed, a drag brings no area up and the destination refuses
  every call and makes nothing; opened again, the same drop is taken. The
  "release now" motion runs only while the file is over the area and not at
  all with Reduce Motion.
- Not tested by a machine: a Finder drag onto the real island in the
  installed app, and how the drop motion looks. It needs the owner's
  acceptance in the installed app.

## The area's window level and the drop motion (2026-11-30, after build 1855)

On build 1855 the owner saw the area and liked it, and a released file did
nothing. The app log showed "drag noticed" and "drop area shown" four times
and never a destination call. The cause: the panel sat one level above the
island (`.screenSaver + 1`, 1001), and macOS does not offer a drag to a window
above the level it drags at (`NSWindow.Level.dragging`, 500), so the area
drew but was never a drag destination. The harness run in "What was tested"
confirmed it. The panel is now at `MeetingFileDropZone.panelLevel`
(`.popUpMenu`, 101): above app windows, the menu bar and the Dock, below the
drag level. The island's window (1000) is above the drag level itself, so it
does not take the drag away from the area's top strip that lies under it.

Every destination call is logged with counts only (category `file-drop`), so
a drop that does not arrive can be traced in the log. A drop that is not
taken shows "Not added" in the area instead of nothing.

The owner also asked that the drop "be accompanied by some good-looking
animation". On a drop a small file chip travels from the pointer up into the
island (the island's "land" spring, 0.34 / 0.9), the check mark then pops in
("lift" spring), and after 1.3 s the area itself is drawn up into the island
and fades. With Reduce Motion nothing travels: the check mark replaces the
hint and the area fades.

The same day the owner made it more precise: the area appearing as soon as
the file is picked up is right; "with the eye hidden it must not work"; and
he wants two motions, one for "when you can let go" and one for the release.

- **The eye.** With the island's eye closed ("Hide Hover and Music",
  `DisplayPreferences.hideIslandHoverWidgets`) the feature is off: a drag
  brings no area up (the dragged files are not even counted in the log) and
  the destination takes no drop. Before this change the eye was not looked at.
- **"You can let go now"** is distinct from the area merely being shown:
  while the file is over the area, the area lifts 3.5 % on the island's
  "lift" spring (0.24 / 0.82) and a white ring keeps breathing out of it,
  next to the drawn change (solid border, filled arrow, "Release to add").
  It settles back on the "land" spring when the file leaves. The panel has a
  12 pt clear margin around the area so the lift and the ring are not cut.
- **The release**: the file chip into the island, the check mark popping in
  with one green ring, then the area drawn up into the island.
- Reduce Motion: no lift, no rings, no travel; the drawn states and a fade.

## Two boxes, quiet work, no "Drop" (2026-11-30, after build 1857)

The owner checked build 1857: "everything works, only remove this spinner
while the progress goes, it distracts a lot + the word drop, I don't know,
won't it conflict much with our feature? + I would add two buttons, or not
even buttons but two boxes, transcribe and note".

- **No sign of work in the island.** The spinner and "Notes" are gone; the
  island shows only the result (check mark and "Ready", or "Failed" / "No
  audio"). The work is still visible in Meeting Notes, where the row is in
  progress, and a finished meeting raises its usual notification. A calm
  sign of work in the island was not added; it can be proposed separately.
- **The word "Drop" is not used** in the area or the island: Drop is the name
  of Whytap's dictation. The boxes are named by what they make, so no other
  label is needed.
- **Two boxes: "Transcribe" and "Note".** Transcribe makes the meeting with
  its transcript only; Note makes the transcript and the notes, as before.
  The code already had the transcript-only meeting
  (2026-11-28-meeting-transcript-without-notes-model.md): a ready meeting
  with the fixed note, and Make notes that writes the notes later from the
  stored transcript without the speech provider. Transcribe is that path
  chosen by the user: `FinalizedEvent.transcriptOnly` (kept in the staged
  manifest, so a recovered run keeps the choice) makes the processor not
  resolve the Meeting notes route at all. What leaves the Mac: Transcribe
  sends the sound to the Meetings provider and nothing to the Meeting notes
  model; Note also sends the transcript to the Meeting notes model.
- A transcript the user asked for is titled by the file's name, not
  "Meeting transcript". Once Make notes writes the notes, their heading
  titles the meeting, as for every note.
- The title repair that runs when the list is shown or a meeting is selected
  (`repairLocalTitle`) skips the fixed "transcript only" text: on build 1859
  it replaced the file's name with that text's heading, "Meeting transcript".
- The transcript-only pane's text no longer says the notes model was
  missing ("this meeting has its transcript only…"), since that is no longer
  the only way to get such a meeting.
- The left half of the panel, the island's strip above it included, is
  Transcribe and the right half is Note. The lift, the ring and the check
  mark play on the box under the file; the other box dims after a drop.

- On build 1857 the owner showed the breathing ring cut off at the sides of
  the area ("it vibrates and goes out of bounds in width"): the ring and the
  lift were scaled in percent, so a wide area grew far more in width than in
  height and left the panel. Both now move by fixed points (lift 3 pt, ring
  5 pt on every side), the ring breathes slower and fainter (1.6 s), and a
  test keeps the lifted box with its ring inside the panel and clear of the
  other box.

## After the council review of the 2.2.31 batch (2026-11-30)

Three models reviewed the batch once; these findings were checked against
the code and fixed.

- **Dropped files could be lost.** The queue was in memory and a file was
  decoded only when its turn at the provider came, so a quit, a crash or the
  restart for an update lost files that had already shown "Added". Now every
  file is staged as soon as it is dropped (`stageAudioFile`: decoded, its
  manifest written) and only the provider step waits its turn
  (`processStagedAudioFile`). A staged file is found by launch recovery like
  a stopped recording, with its box (`transcriptOnly`) and its name. While
  files are still being decoded (`AppState.meetingImportStaging`, seconds)
  an automatic restart waits (`UpdateController.restartDeferralReason`).
  Quit during that window is not blocked: a file whose decoding had not
  finished is not imported and has to be dropped again; the user's file is
  never touched.
- **"Added" was said by the file's type alone.** The area now answers after
  the files' headers were read (`audioFilesRefusal`: type, sound tracks,
  length, whether Meeting Notes can take files): the drop is taken at once,
  the check mark comes when at least one file can become a meeting, and
  otherwise the box says "Not added" with the reason ("File has no sound",
  "Can't read the file", "File is too long", "Meeting Notes is off"). A file
  that passes can still fail while decoded; that reason comes in the island.
- **Refusals are told apart** in the island too: "No audio" only for a file
  without sound, "Can't read", "Too long", "Notes off".
- **A result is not lost unseen.** Its five seconds start when the pill comes
  on screen (`resultShown`), not when the work ends, so a result hidden
  behind a recording or the agent waits.
- The area is not shown when files cannot be taken at all
  (`canImportAudioFiles`: the kill switch, the store, the staging folder).
- A drag started while the area still shows its answer is watched; the
  dragged files are counted once per drag, not on every move.
- The notes prompt of a file says the recording was added from a file and
  that the time of the conversation is unknown, instead of "Started at" with
  the moment of the drop. Make notes on a transcript-only meeting still
  passes the stored dates.

Left as they are, with the reason:

- The whole panel takes a drop (the island's strip above a box counts for
  that box): intended, so a drop on the island itself works.
- The Meeting Notes detector switch does not gate files: a dropped file is
  an explicit request and needs no detector.
- No cancel for an import: a recorded meeting's processing has none either;
  the meeting can be deleted.
- The island's expanded panels (level 1000) can cover the area (101) if one
  is open while a file is dragged; not seen in the owner's checks.
- A movie that references another local file is read through AVFoundation
  like any file the user chose.

## Rejected

- Uploading the original file to the provider: a second pipeline per provider.
- Registering `IslandPanel` or its hosting view for drags: touches the
  island's mouse routing and hit-testing.
- A file picker in Settings or in Meeting Notes: not asked for; a proposal
  for later.
- Converting formats AVFoundation does not read (WebM, MKV) with a bundled
  decoder: a new dependency for a rare case.
- The file's creation date as the meeting's date: see Date and title. A
  separate "added" sort order for the list was the alternative; it changes
  sorting and grouping for every meeting.
- The file's name as the meeting's final title: the list derives titles from
  the note everywhere, and a recorded meeting is titled by its notes.
- Refusing a drop when no Meetings provider is chosen: the failed row already
  says what to choose and retries by itself; a 70 pt island slot cannot.

2026-11-30. PR: see the pull request that adds this file.
