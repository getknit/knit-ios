---
id: "2026-11.pxma"
slug: a-member-who-left-changes
title: "A member who left changes neither a group's name nor its photo"
date: 2026-11-26
topics: [groups]
---

# ADR 2026-11.pxma — A member who left changes neither a group's name nor its photo

Status: Accepted (2026-11-26)

**Context:** a group's id is the hash of its founding roster, so a member who leaves stays in the founding set, and
vetting still accepts their frames (ADR 2026-09.n393). `GroupRoster.reconcile` then decided such a frame's name and
photo like anyone else's, while the roster listed its sender as gone. knit-ios #62 and knit-next #363 give the reason
that has to change.

**Decision:** a frame whose sender is not a current member, on the roster that frame leaves us with, is reconciled as
if its `GroupInfo` carried no `name`, no `photoHash` and no `photoUpdatedAt`. Android leads this paired change
(`leaver-group-edits`, knit-next ADR 2026-11.zpdc), and no wire byte, capability bit, schema or vector moves.

- **Who is current.** `GroupRoster.reconcile` computes `current` right after `vet`: the sender is among the members
  `vet` accepted. For a held row those are the stored members, plus the sender when this frame rejoins them. At first
  sight they are the frame's whole founding set, since a phone with no row has heard no leave. So the sender is not
  current exactly when we hold a row, they are among its tombstones, and this frame does not rejoin them. The rejoin
  rule is unchanged (`rejoins`, Kotlin's `rejoinBy`), and the frame's own `departed` list plays no part.
- **What such a frame changes:** only what a frame with no name and no photo would. The name and `nameUpdatedAt`
  stay, the decided photo, its clock and `photoShownHash` stay, and no rename or photo line is written. The frame's
  own photo hash is never wanted. `rosterCommitted` treats the held decided photo as it does after any photo-less
  frame: while it isn't shown and no want stands for it, the pull is re-armed, the frame's sender asked first.
- **Where it runs:** inside `reconcile`, which every roster passes through: `handleGroupUpdate`, `handleGroupChat`,
  the seed DM, and the start and hourly replays. A replay, with `keepsTies` set, takes nothing from such a frame
  either.
- **What stays as it was:** vetting and the founding set, so the frame is still accepted. Its chat, reaction or scope
  config is delivered or refused as before, and custody carries it as before. The rejoin and leave rules,
  `createdBy`, `photoWins` and its tie, `clampFuture`, `keepsTies`, and the lines' wording and subject, which is the
  frame's sender, are unchanged too.

The first alternative is refusing the whole frame. That would also refuse a departed member's chat from before their
leave, which both platforms deliver. A check on the frame's own `departed` list is the second, and it closes nothing
the rule above leaves open (below).

This amends ADR 2026-09.n393's roster rules: a member who left changes neither the name nor the photo until a frame of
their own brings them back. It is the second follow-up ADR 2026-11.ra3t names, the one that "tightens who may change
the photo", and it covers the name as well.

**Consequences / limits:** these are the costs knit-next ADR 2026-11.zpdc records too.

- **An earlier change can still travel.** A phone that hasn't heard the leave still takes the change, since there the
  sender is still current, and the members' own frames repeat what their phones decided. Older Android builds behave
  the same until they update. That is knit-next ADR 2026-09.nxcq's limit, and ADR 2026-11.ra3t's. The full fix is
  sealing the roster and the photo, item 11 of knit-next's `docs/NEXT_WIRE_BREAK.md`.
- **No check on the frame's own `departed` list.** No honest frame lists its sender there, and such a check would add
  a rule without closing the limit above.
- **A genuine rename or photo from before the leave, arriving after it, is skipped** on that phone. It lands with the
  next group frame any current member sends, since every frame repeats the name and the decided photo. If nobody sends
  one, that phone stays behind.
- **A member who left can still change either by rejoining** with a newer frame of their own, by design (knit-next ADR
  2026-09.v6fu). The others then see a rejoined line, and the rejoin rekeys.
- **Nothing is undone.** A name or photo taken before the leave arrived stays.
- **Left for follow-ups:** a departed member's chat stamped after their leave is still delivered (knit-next #364), and
  `createdBy` follows any accepted frame, a leaver's included (knit-next #365).
- **Kept true by:**
  - `GroupRosterLeaverTests`: a departed sender's frame, whether it lists them as departed or as a member stamped
    before the leave, changes neither the name nor the photo, with `keepsTies` set and not; a frame that rejoins its
    sender takes both and writes the rename, photo and rejoin lines in that order; a current member's frame
    re-asserting the leaver's photo is taken; at first sight the sender counts whatever the frame lists them as;
  - `MeshEngineGroupLeaverTests`: through the engine, a member who left changes neither by a `groupupdate`, a group
    chat, a seed DM re-served from before the leave, or a frame of theirs replayed from custody at start; their photo
    is not wanted while the held decided photo's pull is re-armed, and their rejoining frame takes both;
  - `GroupRosterPhotoTests`, `GroupRosterReplayRulesTests` and `MeshEngineGroupPhotoTests`, unchanged.
