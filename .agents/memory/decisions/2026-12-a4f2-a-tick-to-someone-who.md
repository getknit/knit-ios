---
id: "2026-12.a4f2"
slug: a-tick-to-someone-who
title: "No tick, seed ack or key request answers someone we haven't accepted"
date: 2026-12-04
topics: [contacts, crypto]
---

# ADR 2026-12.a4f2 — No tick, seed ack or key request answers someone we haven't accepted

Status: Accepted (2026-12-04)

**Context:** the paired change `quiet-ticks` with knit-next, which leads (knit-next ADR 2026-12.ajfq, merged on its
local `main` at `952ee6480`, its branch's `ae93855cf`), for knit-ios #66 and knit/knit-next#377, both confidential. ADR
2026-11.a25p holds B's answer to A's intro until B's user accepts A. Some seals B's phone made on its own went past that
hold. A device trial found it on 2026-12-01 (a25p's amendment of that day), and 1.2.0 shipped with it, by the
maintainer's choice.

**Decision:**

- **The quiet test** (`QuietSession.quietToward(_:accepts:)`). B is quiet toward P when B holds a session with P on which
  B is the responder and has never sealed (`QuietSession.sparedByFanOut`: `!weAreInitiator && sendEpoch == 0`), and P
  fails the acceptance half of `mayAnswer`. It covers whoever reached B first and isn't accepted: someone who added B,
  a stranger whose group seed made B their responder, a stranger whose own tick did. No session at all is not quiet:
  that seal still starts one as initiator.
- **Acceptance is `mayAnswer`'s own,** one helper both call (`MeshEngine.isAccepted(_:_:blocked:)`): P's DM is accepted,
  verified or written in (`Acquaintances.knows`), or P is on the roster of a group B holds, hasn't left and accepts
  (`isAcceptedGroupMember`), with blocked senders dropped from the group's senders as `mayAnswer` drops them. The two
  must stay equal, or the quiet test would seal where the gate holds. P's own block plays no part, so blocking P never changes what B puts on the air toward P.
- **Where it is read.** Quietness comes from the row the seal itself reads, inside `RatchetSessions.seal`'s unit
  (`SealGate.tick`, beside `refusal(by:held:accepts:)`). Acceptance is read in the same unit through a closure
  (`acceptsUnprompted`), only when the row is quiet, as `fanOutPeers(isAccepted:)` reads its own. `mayAnswer` itself is
  never called there: its session read answers nothing inside a caller's unit. A stale acceptance read costs at most one
  tick in the clear, since `sendEpoch` only rises. A store that fails fails the unit: a tick then goes in the clear, as
  any failed tick seal does, and machinery sends nothing.
- **Ticks** (`ControlFrame.tick(relay:)`, `Sealing.quiet`, `ControlSealing.quiet`). Toward a quiet author the seams
  answer `nil` and `false`, so `AckSync` sends the cleartext `receipt` it already sends when a tick can't seal: a fresh
  frame id, signed, `relay = false`, point to point, one per id. An escalated batch goes over the author's link
  instead of into custody, and the room ticks taken to ride it go back to their hold. Nothing in the session moves. A
  quiet refusal is logged and counted as no fallback. The `dropBlocked` path takes the same seams.
- **Seed acks and key requests** (`ControlFrame.machinery`, now gate `.tick`). Toward a quiet sender, B adopts the seed
  and replays custody as before and sends no ack, which isn't queued: the sender's outbox re-sends, and B acks the first
  copy that reaches it once it is no longer quiet. B sends no key request and spends none of its budget
  (`markKeyRequested` is skipped and the undecryptable ids stay), so the first undecryptable frame after B stops being
  quiet asks, and the hourly replay of our custody re-counts the frames we hold.
- **The held acks go when B accepts the group** (contract revision 6, the maintainer's choice). B's Accept of a group
  thread (`onAccepted(conversation:)`) acks, once, the newest seed B holds from each member of that group, through the
  same gate, which now passes. Newest means the newest mint, by the sender's `mintedAt` and then its epoch
  (`GroupRatchetInbound.newestHeldEpochs`), never the highest number: a sender that lost its state mints from 1 again
  beside its old era's draining chains, and acking the old era's number would raise its outbox past epochs B never
  adopted. Then B's own re-sends held toward each member go under their floors (revision 7), and accepting a peer's DM
  runs that pass for the peer, sending no ack. Nothing records which acks were held: an ack A already has is stale there, idempotent,
  and moves no floor. Nothing is persisted, so a group accepted while the mesh was stopped waits for A's next re-send.
  Other ways a group becomes accepted have no hook: B's first write, a known sender writing in it, B making one of its
  senders known (accepting, verifying or writing to their DM), and a restore. B's next tick to each member then seals,
  and only the ack waits for A's next re-send or the member's key request. Accepting the sender's DM isn't a trigger:
  the a25p answer confirms the session there. Each Accept costs one sealed, custodied ack per member B holds a chain
  from, already-acked ones included.
- **A's seed re-sends back off** (contract revision 4, the maintainer's choice), on the sender's side and for any member
  that hasn't acked, since A can't tell a quiet member from a slow one. Each re-send of a seed the member leaves unacked
  doubles that member's floor in `GroupSendFloors`, per group, member and pairwise root: 15, 30, 60, 120 and 240 min,
  then 480 min at most, the curve of Android's cleartext tick retry. It drops back to 15 min on the member's ack of the
  seed it was stamped with (a stale ack, of an older epoch, changes nothing), the member's committed key request (sealed
  only once the member isn't quiet toward A, so it shows they want the seed), a new epoch of our chain, a new root or
  the member's reset, and a new seed's first send goes at once (contract revision 5). It lives in memory, so a restart
  starts again at 15 min. The 8 h cap sits under custody's 24 h, so a live copy always waits for a member who comes
  back. The triggers don't change.
- **Unchanged:** `mayAnswer`, the intro driver, the fan-out spare, the DM receipt and its ✓✓ (gate `.any`), the held ✓✓
  flush, resets, reactions, profiles, presence keys, the seed distribution a user's act starts, receiving, custody,
  KnitWire and the schema. No wire byte moves.
- **Seed re-sends toward a quiet member are held** (contract revisions 2 and 6). `flushPendingGroupKeys` and
  `redistributeGroupKey`, both through `resendSeeds`, send nothing to a member B is quiet toward, the test read inside
  the unit before the floor, so a held re-send stamps no floor and marks nothing sent, and it goes once B stops being
  quiet. This port sends no root (`gr`), so it has no root gossip to hold. Revision 2 assumed B's own chain couldn't reach
  a quiet member because posting accepts the group; but the post's row, which accepts it, is stored only after the
  seal, and a reaction or a walkie key in a group writes no row at all.
- **The distribution a user's act starts isn't held.** A post, a reaction or a walkie key in a group can mint B's chain
  and send its seed to every member at once (`sealGroupForm` → `sealSeed`). That is a seal the user starts, like a DM
  or a reaction, so it seals under a quiet row, as Android's `distributeGroupSeed` does.
- **The vector replay** (`GroupTranscriptReplay`) runs the facades alone, where adoption still reports the epoch to ack,
  so `groupKeyAckBack` and the vector's bytes stand. The engine holds that ack.

**Consequences / limits:**

- **A quiet tick is readable on the air.** An on-path observer sees B tick A's post in the clear where B seals to others,
  and so learns that B holds no answered session with A. ADR 018 refused this downgrade in knit-next; this is an
  exception for quiet sessions only, and a Nearby post is public anyway. `SECURITY.md` and `.agents/rules/copy.md` scope
  the sealed-tick claim to match.
- **A quiet group tick loses its custody route.** It reaches A only over a link, under the ledger's cleartext retry. If
  A and B never link, A's group message may show B's tick late or never.
- **So does a quiet room tick's best multi-hop route.** A room tick for an unlinked author waits in the ride hold, and
  reached a multi-hop author by riding a sealed frame toward them: the escalated group batch, our sealed DM receipt, or
  our DM's inline acks. Toward a quiet author the batch refuses, and its riders go back to the hold; the other two are
  seals the user's or the author's DM starts. So a room tick to a quiet author B never links with arrives only if one
  of them writes to the other, or not at all, as on Android (`TopologyLabTest`'s five-node line).
- **A third party's block can show, on this port alone.** Suppose P counts as accepted only through a group that is
  accepted because C wrote in it, and B hasn't sealed to P yet. Blocking C turns B's ticks to P from sealed to clear,
  until B's first seal to P. It follows from the gates' own difference over blocked senders: Android's counts every
  sender. The supervisor has put that difference to the maintainer.
- **A quiet member is re-sent seeds, backing off.** A re-sends an unacked seed at each link-up, each 60 s re-offer, each
  pin of B's profile and after B's reset, on the back-off above. Linked all day, that's about 8 custodied copies in the
  first 24 h per group and quiet member, then 3 a day, each carrying A's init and counting against A's 200-row sender
  quota for 24 h. Without the back-off it was up to 96 a day, enough for a few quiet members to push A's own frames out
  of every custody. Over a relay alone, a copy goes only when B's profile arrives again. B's accept of the group acks at
  once (above). A member that keeps sending key requests holds A at the 15 min floor, as any member could before the
  back-off.
- **A mint's own fan-out doesn't stamp the seed floor,** on either platform, so one extra copy per member follows about
  a minute after a mint. A cross-platform tidy-up for later.
- **A held key request:** if B missed A's seed, A's group messages stay unreadable on B until B accepts the group or A,
  or A's re-send arrives.
- **A session our own seal started before an add** stays open, tracked privately (knit-ios #67, knit/knit-next#382).
- **How long a quiet row holds** stays open, tracked privately (knit-ios #68, knit/knit-next#383).
- **An over-ack across a re-mint** predates this change, and the accept's ack adds a trigger for it (knit-ios #69,
  knit/knit-next#384). B's key request recovers the seed within about an hour. The fix, later and on both platforms:
  a sender ignores an ack above the epoch it sent that member.
- **A held re-send costs a little local work at each trigger** (contract revision 9). While B stays quiet toward a
  member, each link-up, 60 s re-offer, profile pin or key request that finds a seed owed reads the session and the
  acceptance facts in a unit, per quiet member and group, for as long as the row stays quiet. Nothing goes on the air,
  and no marker is kept.
- **What still answers a sender B hasn't accepted,** as a25p records: the DM ✓✓ (knit-next #290's DM half) and one
  recovery path, tracked privately.
- **The guards:**
  - `RatchetSessionsTickSealTests` (the gate at the session layer: quiet refuses with nothing written, accepted seals,
    the initiator and no-session cases never ask);
  - `MeshEngineQuietTickTests` (the parity table, a quiet refusal exactly when `mayAnswer` refuses, the third party's
    block included; P's own block never changes the form; no session starts one);
  - `MeshEngineOneSidedAddTests.aTickToTheAdderGoesInTheClearAndAnswersNothing` (the issue's case, two engines) and
    `aGroupCoMemberWhoIsNotAcceptedStaysQuietUntilItAcceptsTheGroup`;
  - `MeshEngineQuietTickLabTests` (an escalated batch goes point to point in the clear, nothing custodied; no key
    request until the group is accepted; a quiet member linked for 16 h draws seed copies on the back-off's curve, and
    they stop once it accepts the group and acks);
  - `GroupRatchetOutboundTests` (the back-off's curve and cap, each send waiting out its floor, and each drop-back,
    a stale ack moving nothing);
  - `MeshEngineQuietSeedTests` (a distribution the user starts reaches a quiet member; a re-send to one is held with no
    floor stamped, and goes once the group is accepted);
  - the `contact-request` trial in `scripts/interop.py`, whose room posts before the hold catch a tick that seals. On
    2026-12-04 it passed 28 of 28 steps both ways, knit-peer at `50f13628` on dongle A against an emulator on dongle B
    running knit-next's `ae93855cf` (merged as `952ee6480`), the lab Pixels' Bluetooth off for the run: each side's tick
    to the adder's room post arrived, and through 150 s of reads the added side stayed an unsealed responder and the
    adder unconfirmed, until the add back confirmed one root. Not tried on a phone, nor a group's ticks or seeds on a
    device.

**Amends ADR 2026-11.a25p:** its 2026-12-01 follow-up is done here, and the tick, the seed ack and the key request no
longer answer a sender the user hasn't accepted. **Amends ADR 2026-10.5sk9's P5d amendment:** a tick toward an author
who can read a sealed one is sealed unless B is quiet toward them.
