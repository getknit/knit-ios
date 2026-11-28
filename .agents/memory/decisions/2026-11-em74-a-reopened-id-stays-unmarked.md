---
id: "2026-11.em74"
slug: a-reopened-id-stays-unmarked
title: "A reopened id stays unmarked until a copy opens"
date: 2026-11-28
topics: [ratchet, router, spool, interop]
---

# ADR 2026-11.em74 — A reopened id stays unmarked until a copy opens

Status: Accepted (2026-11-28)

**Context:** a node that takes a sealed DM it cannot open, because it no longer holds the session, lets one more copy
of that id past its dedup, so the sender's re-seal after the reset can land (`Router.reopen`, ADR 2026-10.5sk9). Here
the next copy the router admitted after the reopen took the mark again, before anything verified or opened it: `admit`
inserted the id, and `deliver` verified later. So a stale copy between the re-seal passes could keep the id marked,
and the DM could fail to show. An iPhone meets a reset after a reinstall, which keeps the Keychain identity and loses
the database (ADR 2026-09.tkww, ADR 2026-10.wcex), and after any broken session.

knit-next fixed the same shape in `bfdbad276` (its ADR 2026-10.dmgw, amended 2026-11-18; the amendment still reads
Draft there). The spool door had two accepted limits of the same family, a spool's first sight and the radio's own
reopen (ADR 2026-11.adrq, P7 prep), which the roadmap meant to close with a memo of signed bytes, equal bytes dropped.
That memo is the alternative knit-next weighed and turned down: the same bytes can open later, for a follow-up that
arrived ahead of its reset, when an incidental floor ends, or when a peek raced a commit.

**Decision:** we mirror knit-next's guard. A reopened id stays unmarked until a copy of it opens (`ReopenGuards`,
`Router.reopen(_:sender:now:)` and `settle(_:sender:spool:now:)`, `MeshEngine+ReopenGuard`). No wire, vector,
capability, schema or Android change: the guard is node-local, and Android already runs its half.

- **The table.** One table in `Router` serves both seen sets, with knit-next's numbers (`SeenSet.kt:211-225` at
  `989abec66`): a guard lives 22 minutes (twice the window plus two minutes, so it outlasts the second pass); each
  signature gets 3 deliveries a window, refilling a window after its first; a guard keeps 8 signatures, the least
  recently tried evicted; the table holds 1,024 guards, and `makeRoom` drops a lapsed or settled guard first, oldest
  first, then the newest live guard of the sender holding the most. Ids and senders compare by their bytes (ADR
  2026-09.jc2x), and tries are keyed on the signature's bytes.
- **The reopen.** It needs either set to hold the id inside its window, happens once per id per window from the last
  reopen, and removes the id from both sets. Only a signed frame reopens (`Route.signed`), at every site: a
  reset-triggering typed failure on every route, the spool's included, the answered-before case, and a store unit that
  failed on a first verdict. The unsigned v3 tick never arms a guard, so a keyless flood of tick-shaped frames naming a
  pinned peer cannot evict that peer's real guard. The reopen runs ahead of the floored-reset, era and retired-base
  gates, so a stale copy after a lapse re-arms the guard.
- **Both doors** meet a guarded id after the id's shape (`FrameId.admits` still answers first) and ahead of the meter
  and the mark (`Admission.guarded`). The order is fixed: the shape knit-next's `signedBySender` checks (a chat, no
  group, addressed to us by bytes, not from us, signed), then the sender equal to the guard's by bytes, then the
  signature verified against `verifierBundle(for:)` in a store unit of its own, and only then a try. A copy that claims
  the guarded sender and carries a lifted signature over other bytes spends nothing. A unit that does not commit is an
  unread drop (`reopenedUnread`): unmarked, no try, no key request, nothing parked. A guarded copy is never relayed,
  bridged or counted as an overhear, and it reaches `handleChat` through `deliverGuarded`, never `verify(_:)`.
- **The settle.** Once in `committed(_:_:answering:anchored:)`, which every committed DM open passes (link, spool, the
  replay sweep, the start replay, the floored re-open and its backlog), and once at the exists-gate's true answer on a
  signed route. Never on a duplicate. A settle does nothing without a live guard naming that sender; it marks the
  spool's set for a spool route and the radios' set for every other route.
- **No reset evidence from a guarded copy** (`Route.guarded`): it carries the id and `sentAt` of the copy that armed
  the guard, which before this change would have been deduplicated and counted nowhere. A floored reset first held from
  a guarded copy re-opens as non-evidence. knit-next counts a guarded copy that fails (`onRatchetFailure`), and nothing
  observable differs: after our own sealed reset clears the heuristic's distinct-id memory, the six-hour reset floor
  outlasts the 22-minute guard, and without a reset the id's first failure is already in that memory.
- **The spool door.** A copy whose signed bytes equal custody's under the id settles kept and unopened before any try,
  and never settles the guard: a stale original equal to custody's copy must not mark the id. A copy from another
  sender, of another shape, or unverified is neither carried nor tried and settles delivered. A verified copy from the
  guarded sender whose tries are spent is carried, not delivered. A copy delivered on a try is never bridged. No
  guarded outcome is `.notTaken`, so the heal does not pull it again every round. The first-sight keep and the
  take-back of P4a's mark rule are gone; `reopenPulled` stays for a store unit that failed.
- **What it shows.** `status`'s router line counts `reopenGuardsArmed`, `guardedDelivered`, `reopenedUnverified`,
  `reopenedSpent` and `reopenedUnread`. A guarded drop logs at debug with the id's prefix and no sender.

**Consequences / limits:**

- **Both of ADR 2026-11.adrq's re-seal limits are closed,** the spool's first sight and the radio's own reopen, and the
  roadmap's bytes memo is not built.
- **A spool-only copy whose bytes custody already holds is never opened at the door.** That is this port's own saving
  over knit-next, which opens it under the tries. If something other than a floored reset would cure it, it waits for
  the next start's custody replay. The tree before this change behaved the same.
- **Many cheap identities can evict an honest sender's newest guards** through `makeRoom`. An evicted guard leaves its id
  unmarked, and the next failing copy arms it again, which is the old behaviour and no worse.
- **A floored reset's backlog arms no guard** here (`reopensOnFailure` and `failedOpen` keep `mayBeEvidence`), where
  knit-next's does. knit-next needs it because its backlog feeds the reset request and so can provoke the re-seal a
  guard protects. Here the backlog is no evidence and provokes nothing, and a door copy of the same id that failed has
  already armed a guard that is still live, so an arm from the backlog would be refused or redundant.
- **A guarded id costs a verify per copy.** While a guard stands, each copy that claims the guarded sender costs a store
  read and a signature check, where a duplicate cost a set lookup. Deliveries stay bounded by the tries, and knit-next
  pays the same.
- **The guards live in memory**, as knit-next's do. A restart clears them with the seen sets, and a start's replay
  reopens nothing.
- **What keeps it true:** `RatchetResealReachTests+Guard` (the stale copy between the passes, which failed on the tree
  before this change; three forged copies under a lifted signature; another pinned identity; a lapse re-armed; a flood
  of reopens; 1,025 one-guard senders), `ReopenGuardsTests`, `RouterReopenGuardTests`, `MeshEngineReopenGuardTests` (an
  unsigned tick flood arms nothing; a failed key read drops unread), `MeshEngineFlooredResetTests+Guard`, and
  `SpoolSeenSetsTests+Reseal.aFirstSightOfXsOldSeal…LeavesNoMarkAndPass2Lands`.
