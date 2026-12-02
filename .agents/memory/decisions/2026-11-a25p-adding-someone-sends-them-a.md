---
id: "2026-11.a25p"
slug: adding-someone-sends-them-a
title: "Adding someone sends them a request to add you back"
date: 2026-11-29
topics: [contacts, crypto]
---

# ADR 2026-11.a25p — Adding someone sends them a request to add you back

Status: Accepted (2026-11-29)

**Context:** the paired change `one-sided-adds` with knit-next, which leads (knit-next ADR 2026-11.sc3w, on
`feat/one-sided-adds`). When A added B by link or by scan, B's phone showed nothing until A wrote. Over the radio, B's
phone also answered A's intro by itself: Android's `IntroSync` and this port's `RatchetAnswers` answered any init that
opened, with no acceptance check. So A showed Connected before B had done anything, and B never learned it had been
added. This port sent no intro of its own: ADR 2026-10.tpr5 deferred the send half, and a scan sent nothing. Both
platforms had a second path past the user, too: the sealed-profile fan-out sealed to every confirmed session, and a
responder session is confirmed from the moment a stranger's intro opens. The maintainer chose the shape on 2026-11-28:
B's phone holds the answer until B adds A, the request lives in Message Requests, a scan sends one too, and the iPhone
ports the intro's send half.

**Decision:**

- **One sealed-only field.** `ProfilePayload.contactRequest` (keyed `"contactRequest"`) and `ProfileV2` label 11. It is
  written only as `true`, and absent otherwise; a receiver reads absent, null and `false` alike, and a non-bool refuses
  the content, as kotlinx does. It never rides `ProfileContent`. No ctl code, frame type or capability bit changes.
- **The intro's send half** (`IntroDriver`, `MeshEngine+ContactRequests`), ported from `IntroSync.kt`:
  - `want` from Add contact's link and scan and from a profile scan that verifies; refused for a blocked peer, a
    ratchetless one or a confirmed session;
  - at most 8 pending, oldest dropped, re-sent every 20 h while unconfirmed, settled once the session confirms, withdrawn
    when the peer turns out ratchetless or is blocked;
  - each copy is our sealed profile, marked, sealed as any ctl is and carried in custody.

  No pair scope and no grace: this port has none.
- **One deliberate difference in the send half:** the last send is kept in the database (`intro_pending.sentAt`)
  beside Kotlin's in-memory floor. An iPhone relaunches for Bluetooth restoration far more often than Android's service
  restarts, and each relaunch would otherwise put a fresh copy per pending peer into every custody in reach. A stamp in
  the future counts as due. The intro leaves the fan-out's dedupe unmarked, as Kotlin's does, so the first heal after
  the session confirms seals our profile once more, with the photo the peer held back while we were a stranger.
- **The answer gate.** An init gets its answer only from a sender who isn't blocked and who is one of these:
  - someone whose DM is accepted (accepted, written in or verified);
  - a member of an active group the user accepted (a stranger's group doesn't count);
  - someone we have already sealed to on that session (`sendEpoch > 0`).

  Anyone else's init keeps its debt and gets no answer, marked or not, from any build, and opening is unchanged. The
  last two widen the contract's first wording, with the maintainer's approval on 2026-11-29, as Android built it: two
  strangers who both initiated left the race's loser holding the answer, and a co-member's root-only group key frame,
  which no seed ack answers, left that co-member unconfirmed. Answering either reveals nothing new. The third clause
  carries consent forward: anyone we have ever sealed to on that session has every later init answered, a stranger
  whose DM we acknowledged included. At most 256 debts are held, oldest dropped, and a block drops the blocked
  person's.
- **The fan-out spares a quiet responder:** a session we answered no init on and sealed nothing on (`!weAreInitiator
  && sendEpoch == 0`), with a peer whose DM isn't accepted. It is Android's narrowed `exports` rule (knit-next #290, for
  intros). `sendEpoch`, not the send chain, because the epoch survives a re-root, and a peer we already sealed to must
  keep getting our profile after it resets.
- **Accepting answers at once** (`onAccepted`, after the write that makes the peer accepted: Accept or Add, a verify, Add
  contact, a written DM). A held debt is answered. Otherwise a session with no send chain under its current root gets
  our profile sealed as an answer only, its init's floor stamped, which covers a restart that lost the debt. One that
  can't be sealed yet, with the peer's ratchet profile not pinned, is owed until it pins. The start answers every
  accepted peer holding such a session. With no session, an intro is registered only when the peer's request stood, a
  restore's case, as Android's `onAccepted` does. A verify or an Accept of someone who never added us sends nothing.
- **The request store** (`ContactRequestStore`, schema `v32-contact-requests`):
  - **Recording.** A request is recorded when a marked `CTL_PROFILE` opens under the active root carrying the live
    era's init, from a sender who isn't us, accepted, blocked or dismissed under that init. A frame opened under a
    root it replaced records nothing.
  - **Keying.** One per sender, with its first-seen time and the init's ephemeral, at most 32.
  - **Replacing.** A new init swaps the entry's init silently and keeps its first-seen time, so only a request raised
    where none stood notifies. The entry is marked replaced.
  - **Evicting.** Past 32, the oldest replaced entry goes first, then the oldest of the rest. An honest sender re-sends
    the same init and is never marked, so identities that keep minting inits can't push an honest request out.
  - **Clearing.** It clears on accept, block and dismiss. A dismissal remembers `(sender, init)`, at most 32.
  - **Failing closed.** The reads that decide a request fail closed.
- **The photo waits.** A sealed profile from a sender whose DM isn't accepted moves the name and status and leaves the
  photo fields alone, wanting nothing, so no blob want tells the sender its intro opened. Request rows and request
  chats draw a stranger's tint, never their photo.
- **What B sees:** one row per sender in Message Requests, "Added you" with Add, Block and Dismiss (Delete on a thread
  row, which dismisses too), and one count in the requests notification, naming nobody.

**Consequences / limits:**

- **An add keeps re-sending until the other person adds back.** Each copy is a DM flood naming both people, so a scan
  now tells relays that two people met, and when. `SECURITY.md` lists it. Phase 2's expiry is what bounds it.
- **The costs the contract accepts, recorded here as on Android:**
  - An older Android build's one-sided add shows a new B nothing, and waits until B adds A some other way.
  - A pending intro never expires.
  - A stranger near B can raise a request with a free identity, bounded by the cap and Block.
  - B still does the X3DH work of opening it (knit-ios #28).
- **What still answers a sender the user hasn't added.** A DM's sealed receipt does (knit-next #290's DM half, out of
  scope), and so does one recovery path, tracked privately, beside the group machinery's own open issue. This
  change neither adds nor widens any of them, and they work as on Android.
  - **So does a delivery tick for a room post or a group message** (amended 2026-12-01). A device trial with the lab
    iPhone adding a fresh knit-peer found it. B delivered one of A's room posts from A's custody and sealed its tick
    under the quiet responder session the intro built (`sealLiveTick` and `originateTick`, gate `.any`). The answer
    gate never sees that seal. The tick confirmed A's session (`pe >= 1`), so A's intro settled about 36 s in and
    stopped re-sending, and A sealed its presence keys to B. B's `sendEpoch` left 0 for good, so `mayAnswer` turned
    true and the held answer would go at A's next profile pin, still with no user action. B's request row stayed, and
    Add still converged on one root.
  - knit-next's `main` does the same (`sealTick(answer = false)`, `MeshManager.kt:3917-3956` at `31b3040f2`), filed as
    knit/knit-next#377 (confidential, 2026-12-02). Android 2.13.0 predates sc3w and answers every intro, so the gap
    hasn't shipped there. 1.2.0 shipped with it, by the maintainer's choice (2026-12-01). It reveals less than 1.1.x,
    which answered every intro.
  - **The follow-up**, a paired change with no wire change: those two seams send the tick in the clear, point to point,
    when the session is a quiet responder toward someone B hasn't accepted (`QuietSession.sparedByFanOut`, read with
    `mayAnswer`'s accepted rule in the seal's unit). It owes a two-engine test in `MeshEngineOneSidedAddTests` (A with a
    room post in custody adds B, B ticks it, B's `sendEpoch` stays 0), a group-tick variant, and the device rerun.
- **The device trial** (2026-12-01; the lab iPhone on a debug build of `main` and fresh knit-peer identities on a
  dongle, refused every other node). With the peer adding the iPhone, the iPhone held its answer 60 s, again across a
  relaunch, and after a Dismiss; its "Added you" row survived the relaunch and stayed gone after the Dismiss. Add then
  confirmed one root, with DMs both ways. With the iPhone adding the peer, the ticks above broke the hold, twice. Not
  tried on a device: dismissal's 20 h re-send, a group co-member, or a reinstall while a request stands.
- **The contract's other costs, recorded as Android records them:**
  - a stranger whose init we hold gets no sealed profile from the fan-out, so a room-only stranger sees our cleartext
    profile alone;
  - a co-member whose init opens before we accept the group waits for its next frame;
  - a marked copy of our profile is 2 bytes longer than the other copies of that version.
- **Amends ADR 2026-10.wcex:** a reinstalled phone keeps an init as answered only once it sealed under that root or
  initiated it. Before this, an intro the user never answered read as answered after a reinstall, and one race order
  left the pair split for two days. That amendment records the cost of the change, an hour's hold-out at worst.
- **A request lost between the open's commit and its write** comes back with A's next re-send, within 20 h.
- **The iPhone shows A no waiting line.** Android's profile does.
- **Android draws a stranger's face in Requests;** this port doesn't. The contract leaves the photo hold to each side.
- **The guards:**
  - `ContactRequestFieldTests` (both layouts' bytes, the refusal, never in `ProfileContent`);
  - `ContactRequestStoreTests`, `SchemaTests+V32` and `SchemaPins+V32`;
  - `MeshEngineContactIntroTests`, `MeshEngineContactRequestTests` (the gate, the live era, silent replace, dismissal,
    block, a failed unit, accept after a restart and with no session);
  - `MeshEngineOneSidedAddTests` (two engines: a one-sided add, Add, the restart and restore variants, the receipt
    check, the persisted floor);
  - `AddedYouTests` in KnitAppCore;
  - `MeshEngineAnswerGateTests` (each clause of the gate, the owed debt paid at the pin, the start's answers, the
    cap of 256), `RatchetAnchorKeepTests` and `RatchetRestoreLabTests+ReclaimKeep` (when an anchor is kept);
  - Android's `messageContentProfileContactRequest` and `messageContentV2ProfileContactRequest`, checked inline in
    `ContactRequestFieldTests` until the pin passes the merge;
  - `carolContactRequestToBob` in `ios-emitted-v1.json`, which knit-next's `IosEmittedVectorTest` opens as a Bob who
    records a request and sends no answer.

**Amends ADR 2026-10.tpr5:** the intro is sent now, from a link and from a scan, with no pair scope. **Amends ADR
2026-10.wcex:** see above.
