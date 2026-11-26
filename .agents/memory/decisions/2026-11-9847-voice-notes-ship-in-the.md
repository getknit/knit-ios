---
id: "2026-11.9847"
slug: voice-notes-ship-in-the
title: "Voice notes ship in the store build, and the sample chats carry two"
date: 2026-11-25
topics: [voice, store, app, moderation]
---

# ADR 2026-11.9847 — Voice notes ship in the store build, and the sample chats carry two

Status: Accepted (2026-11-25)

**Context:** voice notes recorded, played and travelled as Android's do from 2026-10-26, in a debug build only (ADR
2026-10.ue3y). The gate stayed shut because nothing screens a voice note the way the content filter screens words and
photos (ADR 2026-10.rpmq, ADR 2026-10.e4kz), and App Review had held 1.0.0 under guideline 1.2 (ADR 2026-10.tydq).
Android has shipped them in its store build since its ADR 034. The sample chats (ADR 2026-11.pydf) had none, since the
store build couldn't play one.

Part of what decides who can reach the iPhone with a voice note was already in place:

- **Not Nearby.** The composer offers no mic in the room, `AppSession.send` refuses an `audio/` attachment there, and a
  room post's `audio/` attachment is dropped on receipt (`RoomAttachments`, ADR 2026-10.vzem).
- **A request's attachments aren't fetched.** A DM or group from someone new is a message request, and nothing is
  fetched for it until the user accepts (`mayFetch(for:)`, ADR 2026-10.vzem). Block and Report sit on the request's bar.

The security review of the first draft found that not fetching is not enough. A note is named by its blob, and bytes
already held under that name may have come from anyone, so the session must not read or play a request's note
whatever is held. It also found the decoder trusted the bytes too far for code that runs with no tap, on arrival and
at every launch.

**Decision:** the maintainer approved voice notes for the store on 2026-11-25. Every build hands the session its
`VoiceNotes`, and the sample chats carry two.

- **The gate opens** as ADR 2026-10.ue3y's limits listed:
  - `AppEnvironment.voiceNotes` returns the bundle in every build. Its log line is gone, and with it `check.sh release`'s
    marker.
  - `Sources/Knit/Voice/` builds in every configuration, except `DemoVoice` (the demo's clips in `DemoMedia`) and
    `VoiceProbe` (the debug bridge's), which stay debug-only.
  - `NSMicrophoneUsageDescription` moves from `App/project.yml`'s Debug config to `App/Info.plist`, in
    `Copy.System.microphoneUsage`'s words, which `CopyTests` holds equal. A debug build's prompt says the same: its
    screen recordings' microphone (ADR 2026-10.x2cq) asks through ReplayKit's own consent first.
  - `check.sh release` now fails a store build that *lacks* the key.
- **Nothing reads or plays a request's note.** The session decodes a note, on arrival, on its bytes landing, at
  launch or on a tap, only when a voice message in an accepted DM or group names it (`AppSession.readable`). A
  request's note shows "Accept to download this voice message" in the row a note on its way takes, and isn't held as
  far as the thread is concerned (`ThreadPhotos`), as a request's photo isn't. An accept, or a verify that accepts,
  reads the thread's notes (`describeVoice(in:)`).
- **Only ADTS and MPEG-4 reach Apple's parsers.** `VoiceContainer` reads the first bytes: an ADTS sync word, or an
  `ftyp` box with an audio brand (`M4A `, `M4B `, `mp41`, `mp42`, `isom`, `iso2`). AudioToolbox is opened with that
  type (`kAudioFileAAC_ADTSType`, `kAudioFileM4AType`) and `AVAudioPlayer` with that hint, never left to guess. Bytes in
  any other container reach neither and say nothing, as bytes that don't decode already did. A picked MP3, AMR or WAV
  from Android doesn't play here.
- **The decoder bounds what the header claims:** a sample rate in ADTS's own range, 7,350 to 96,000 Hz, at most 8
  channels, and a run's start time converted with `Int64(exactly:)`, so a lying header ends the read instead of sizing
  a buffer or trapping.
- **Report and Block work on a voice message** as on any other (ADR 2026-10.f6kf). The report deletes it and blocks the
  sender, and the email says "This was a voice message" under the words. It attaches the recording no more than it
  attaches a photo. `ChatVoiceTests.reportingANoteDeletesItAndBlocksItsSender` and `ReportTests` hold it.
- **What App Review reads leans on those tools.** The review notes' 1.2 section names Report, Block and Delete on voice
  messages, says they go only in DMs and groups, and says a request's photos and voice messages download only once it
  is accepted. Nearby is "for text and photos", and the filtering line says "text and photos", which is what the
  filter screens. The maintainer chose not to
  dwell on what isn't screened, and nothing the notes say claims a voice message is.
- **The sample chats carry two notes,** so a reviewer can play one without a second phone:
  - Sam's, the newest message in his DM, so the chat list names it, and Dani's in Summit crew, after the sunrise plan.
  - Each speaks a line in a synthetic voice, so no real person's voice is in it: Kokoro-82M (Apache-2.0), with the
    voices knit-next's demo calls give the same people (`am_michael` for Sam, `bf_emma` for Dani). That is the approach
    of knit-next's `.private/scripts/make-demo-voices.py`.
  - `scripts/make-sample-voices.py` makes them into `App/SampleMedia/`, which every build bundles, as the recorder
    makes a note: AAC-LC in ADTS, mono, 16 kHz, 32 kbps. Both were 4.6 s on 2026-11-25 (72 frames), and Whisper `base.en` read
    each back as its script.
  - They are two clips because the player knows a note by its bytes, and two notes sharing one would play together.
    `DemoSpeech` names them, `DemoCast.Voice.spoken` carries one, and `DemoSeed.populate(speech:)` takes what makes it.
    `SampleSpeech` reads them in the app.

The alternative a reader reaches first for is reusing `App/DemoMedia/voice-note.aac` in the sample. It is speech-shaped
noise, which would play as a fault to a reviewer, and `check.sh release` fails a store build carrying `DemoMedia` at all.
Recording a person would put a real voice in every copy of the app, under a release nobody has signed.

**Consequences / limits:**

- **A voice message from an accepted contact is not screened.** Block, Report and Delete are the tools for one. The
  marketing scene, the store's screenshots and the trailer still have no voice note; adding one means new shots.
- **Synthetic speech can be mistaken for a person's.** The sample's banner says the people are made up, and the clips
  offer no help, as ADR 2026-11.pydf asks of its answers.
- **App Store Connect's privacy answers** are the maintainer's to update: Knit sends voice notes phone to phone,
  end-to-end encrypted in DMs and groups, and collects none.
- **The Mac owes a trial:** `check.sh release` on a Release archive (the key present, no `DemoMedia`), and the sample's
  notes played in the Simulator. Both passed on 2026-11-25 for the first draft; the Simulator walk found Sam's note
  labelled 0:05.
- **AudioToolbox still parses ADTS and MPEG-4 from contacts with no tap,** on arrival and at launch, in Knit's own
  process. The allowlist narrows that to two parsers, and a note that never reads is read again at each launch (ADR
  2026-10.ue3y), now only for accepted threads. `ToolboxVoiceDecoderTests` runs the real decoder in `test:macos`
  (`ToolboxVoiceDecoder` compiles wherever AudioToolbox does): on 2026-11-25 every cut of both fixtures, an `mp4a`
  rate of 0, 1, 7,349, 65,535 and 96,001 Hz, and 1,500 seeded mutations of each decoded or said nothing, with no trap.
- **The bytes a request names are swept at the mesh's start unless something else names them** (`sweepUnreferencedBlobs`),
  so a modified client needs bytes the phone keeps for another reason, a profile photo for one. The voice
  demo stages that: River's photo is a sample clip, and River's request names it as a voice note.
  `KnitUITests.testARequestsVoiceNoteWaitsForAccept` walks it in the Simulator: "Accept to download this voice
  message", no length read, then Accept, and the note reads 0:05. It passed on 2026-11-25. The same over the air,
  from a `knit-peer` that would need a new lie naming its photo's hash in a DM, is not built.
- **Guards:** `SessionVoiceTests.aRequestsNoteIsNeitherReadNorPlayedUntilAccepted`, `VoiceContainerTests`,
  `ToolboxVoiceDecoderTests` (the Mac), `KnitUITests.testARequestsVoiceNoteWaitsForAccept`,
  `VoicePlaybackTests.bytesInNoContainerNeverReachThePlayer`, `ChatVoiceTests.reportingANoteDeletesItAndBlocksItsSender`,
  `SampleChatsTests.theSampleHasAVoiceNoteInADirectMessageAndInTheGroup`, `CopyTests`' microphone key, `ReportTests`,
  `check_xcode_app`'s count of `App/SampleMedia`'s `.jpg` and `.aac` files, `check_release_app`'s key, and
  `KnitUITests+Sample.swift`'s step that finds Sam's note playable.
