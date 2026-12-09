---
id: "2026-11.adrq"
slug: text-dms-ride-spool-relays
title: "Text DMs ride spool relays, in debug builds until approved"
date: 2026-11-16
topics: [scope, transport, spool, interop]
---

# ADR 2026-11.adrq — Text DMs ride spool relays, in debug builds until approved

Status: Accepted (2026-11-16)

**Context:** Knit for Android has carried conversations across the Internet since 2.4.0 (knit-next ADR 064), through
spools: small relays that keep, per conversation, a bounded set of frames sealed under keys the members derive and the
relay never holds (`docs/SPOOL_PROTOCOL.md`). Every Android phone seeds the house relay
`wss://public-1.spool.getknit.app/spool/v1`. ADR 2026-09.zwdp left spools out with Android's other planes, and the
roadmap listed them under "Never on iOS". So an iPhone and an Android phone out of radio range exchange nothing, even
with both online. zwdp's reason for leaving Wi-Fi Aware out, a pairing ceremony per pair of phones, never applied to a
spool: a spool is a WebSocket to a URL.

**Decision:** the iPhone carries **text DMs** through spools, in debug builds until the maintainer approves the plane
for the store (the maintainer's call, 2026-11-16, with DMs first and group scopes a later phase). It speaks Android's
protocol byte for byte and needs no Android change.

- **What it speaks.** The record layer (§7.1–7.2: `hello`, `sub`, `digest`, `list`, `pull`, `blob`, `push`, `event`,
  `ok`, `err`), DM scopes (§3.1), the deterministic seal `0x01` (§4.3), the frame-set rule (§4.4), the heal loop with
  its invalid and accounted sets (§9.1–9.4, §9.6) and proof of work on demand (§8, knit-next ADR 2026-10.rn9j). HELLO's
  advertised limits are claims, clamped as knit-next ADR 025 clamps them.
- **The DM frame-set rule is the Kotlin's.** A `chat` between exactly the scope's two members, sealed v2 **or v3** with
  the ratchet header, or a `profile` from either. The spec's C-4.4-7 says v2 alone; `ScopeFrames.eligibleForDm` takes
  both, and the Kotlin wins (`.agents/rules/interop.md`).
- **Scopes come from the session root, on demand.** `pairwiseRoot = HKDF(root, "knit/dm/v2/export/root")` from the
  `root` and `prevRoot` the session already stores, so no column and no migration. It is derived for confirmed sessions
  only, Kotlin's `exports` rule unchanged, since two phones meet only in a scope both derive (knit/knit-next#290 bears on
  that rule). A `prevRoot` inside its drain is a retiring scope, pulled but never refilled. The roots never leave
  `KnitMesh/Ratchet`: the plane gets a scope id, a seal key and a nonce key. `/export/epoch` and `sendEpochExport` stay
  out; they are reserved for a seal version 2 nobody sends.
- **Our own unanswered reset exports nothing yet** (P2's design pass, 2026-11-16). Android keeps the replaced root's
  scope for it and refills that scope with the reset alone (knit-next ADR 2026-10.j67x), and that exception needs two
  ratchet rules this port has not taken: the slot a second re-root keeps, and the race an old era's own init must not
  start. Without them a relay-only pair could go dark or split onto two roots, so the exception lands with both rules
  as one unit, a crypto phase of its own. Until then a reset this iPhone sends reaches a relay-only peer over the
  radios alone.
- **The spool mirrors custody, both ways.** Each live custody frame a scope's rule admits is sealed and pushed when the
  spool lacks it: our own text, the sealed ✓✓ receipt (ctl 5, already carried) and the republished profile, which is
  how a relay-only contact learns a rotated prekey. A pulled frame that opens, verifies against the pinned key and
  passes the rule enters as a re-served copy (ttl reset, hops 0). The SeenSet dedupes it, it never counts as a radio
  overhear, and it is relayed onto the radios, so one online iPhone bridges the phones around it (§9.4).
- **Relays.** `public-1` is seeded; the person adds others by invite link (`https://getknit.app/r#…` or `knit://r/…`,
  `docs/RELAY_INVITE.md`), applied only after a consent sheet, with the commons fields `c`/`n` and Knit Anywhere's
  `i`/`k` ignored. A master switch, off until the person consents, runs the plane; a per-relay park keeps a relay
  without using it (knit-next ADR 063). The list lives in `AppPreferences`, but a private relay's `?k=` URL, token and
  all, lives in a Keychain item, `AfterFirstUnlockThisDeviceOnly` (ADR 2026-09.tkww): `UserDefaults` is backed up and
  sits outside the database's protection. The security review of P1 put it there (2026-11-16). A URL is redacted
  wherever it is shown. Release refuses `ws://` at
  entry and again at dial (C-7.1-2).
- **An invite's relay URL is plain.** Its bytes are printable ASCII and its authority names a host alone, with no `@`
  and no `\`, so the host a person is shown is the host the socket dials (P1's security review).
- **One gate.** `spoolEnabled` is `DEBUG` and the switch. The plane, the settings row and invite handling read it, and
  `check.sh release` fails a store build that carries the plane, as it does link cards (ADR 2026-11.hcvg).
- **No scope config is sent.** The iPhone never sends ctl 7, so Android counts it undeclared and keeps the pair on
  `public-1` (knit-next ADR 2026-10.8kfx), where every Android home is while the directory read is off. A received
  ctl 7 still advances the chain and applies nothing, as older Android builds do.
- **Nothing else moves on the wire.** No capability bit, no frame type, no schema change in the DM phases.
- **Where it lives.** The codecs in `KnitWire/Spool` (the security reviewer's); scope crypto and proof of work in
  `KnitCrypto/Scope`, and `RatchetSessions+Scopes` (the crypto plane's); the pure plane in `KnitMesh/Spool` (the
  blobs plane's, since it is custody's anti-entropy, and the security reviewer's, since a spool is a hostile server);
  the WebSocket in a new `KnitSpoolNet` target, which builds on Linux so a test can drive a real daemon. No new plane
  or persona: this port has no spool fix history to write a reviewer from (`.agents/rules/owners.md`).
- **Not in this decision:** group scopes (the group root and its gossip), pair scopes for card-only contacts, the
  typing signal lane, attachments, the commons, homes and the directory, restore anchors, and all of Knit Anywhere
  (tickets, TURN and STUN, calls, casts, badges, device proofs).
- **The alternatives, and why not:**
  - **The spool as one more radio under `LinkManager`,** the shape a reader reaches for first. A spool is no node: it
    has no identity, holds sealed blobs per scope rather than frames, and converges by digest against custody. Under
    `LinkManager` it would take a link's admission, ingress budget and overhear rules, all built for a neighbour.
    Android keeps it outside its transports too (`TransportKind.Other`, source `"spool:<url>"`).
  - **A queue of our own sends.** The spool's digest folds the scope's whole set, so a member that pushes only its own
    frames never matches it, lists every round, and bridges nobody.
  - **All of Android's plane at once.** Group scopes need the group root's mint, adoption, re-mint and gossip, a crypto
    phase of its own, and the rest is not text.

**Consequences / limits:**

- **Foreground only.** The sockets open while a scene is active and close when Knit goes to the background, and the
  spool has no push. A relay DM to an iPhone arrives the next time Knit is open, with no notification before then.
  Background refresh is a later phase, and copy must name the boundary (`.agents/rules/copy.md`).
- **Confirmed sessions only.** A contact whose session never confirmed, first contact included, cannot be reached by
  relay until pair scopes land, and neither can one whose reset this iPhone sent and the peer has not answered. Groups
  stay on Bluetooth.
- **Two roots stay two roots over the relay.** A pair split by a race and a restore, which Kotlin reclaims through its
  abandoned init and this port does not (ADR 2026-10.5sk9, knit-next ADR 2026-10.4mjm), derives disjoint scopes, so it
  stays split until the radios meet and a reset heals it.
- **What a spool sees** (spec §10): scope ids, blob sizes, timings and the phone's IP address, never node ids or
  content. `public-1` is run by the Knit project.
- **Proof of work** costs about a million SHA-256 rounds per new scope per day at the spool's usual 20 bits, mined off
  the `Mesh` actor and refused above 24 bits.
- **The pin.** The spec and the Kotlin were read at knit-next `0832b8462`; the port's pin stays `f018bc8ce`. Two spool
  commits sit between them: `2c32655bf` (the re-anchor only over the digest the listing ran against, knit-next #322),
  which this port follows, and `809cc9643` (restore anchors), which it leaves out. §13's vectors are identical at both.
- **What keeps it true:** `Tests/Vectors/spool-v1.json`, which `sync-vectors.py` reads out of §13 and
  `RELAY_INVITE.md` §5 and `--check` compares; the vector suites that pin scope ids, the seal, the digest, proof of
  work and every record; two-engine `EngineLab` tests over a fake spool; `check.sh spool` against the reference daemon
  (`knit-spool`); the release gate; and `PersonaTests` for the reviewers' paths. `.agents/context/spool.md` holds the
  constants, the file map and the trials.

**Amended 2026-11-16 (P3's design passes, before any of P3 was written):**

- **The plane spends only on people the person accepted.** A DM scope is subscribed, pulled, pushed into and mined for
  only while its peer is accepted (an accepted or authored conversation, or a verified contact, as the stores persist
  them) and not blocked. A store that cannot answer keeps the table as it stands. This port subscribes only accepted
  peers. The pair still meets: the peer's pushes wait at the spool,
  inside its 48 h retention, until the person accepts. The gate decides per scope, never per frame, so a scope's fold
  stays the spool's. Blocking a peer drops its scopes.
- **At most 128 peers have live scopes,** live scopes ranked before retiring ones, then by this phone's own record of
  recent activity, never a peer's `sentAt`. A spool's `maxScopes` can only lower the cap.
- **A late frame is delivered here and never bridged.** A pulled frame past `sentAt + 48 h`, or more than five minutes
  ahead of this phone's clock, is accounted and never relayed onto the radios: a spool can serve a frame long after the
  router's memory of it is gone.
- **A held frame that is never pushed leaves the local fold.** A retiring scope's frames, our own flagged reset, and a
  frame the spool tombstoned or refused are kept per scope (at most 512) and left out of the fold until a listing names
  the id again, so a converged scope stops listing. Kotlin keeps them in the fold (knit/knit-next#188).
- **Our own flagged reset is never pushed,** into a live scope or a retiring one: `mayRefill` with no reset exception.
- **A cold launch re-pulls once.** The accounted set lives in memory, as C-9.6-4 allows, so a cold launch re-pulls what
  custody no longer holds, at most a scope's 400 per relay, and delivers it again. Neighbours' custody refuses the late
  ones, so the cost is airtime.
- **P3 lands in two parts:** P3a, the connection, backoff and the fake spool's record layer; P3b, the frame rules, the
  heal loop, the scope table and the convergence tests.

**Amended 2026-11-16 (P3a, the connection; accepted 2026-11-18):**

- **A connection reads only what answers it.** `SpoolSession` drops every record before the spool's `hello`, and a
  `digest`, `event`, `blob` or uncorrelated scoped `err` for a scope not subscribed on that connection, before anything
  reads it. An `err` whose `scope`
  names another scope than the request its `q` names answers nothing and refuses nothing, and neither does an `err`
  whose `q` this connection issued but whose request is over: a late answer moves no subscription. `ok.missing` is held
  to the ids the pull named and was not served. None of it changes what either side sends: a conforming spool never
  trips them.
- **A `sub` cannot strand its scopes.** A `sub` answered by an `err` with its `q` and no scope (the daemon's `internal`,
  or `malformed` past its own `maxScopes`), or not answered within 30 s, forgets each scope it named that has no anchor
  yet, so the heal loop subscribes it again on its next round.
- **A pull streams.** Each named blob reaches the heal loop as it lands, so a pull holds at most one blob and its ids,
  never 256 × 64 KiB; one that times out has delivered what came. A named blob
  past the declared `maxBlob` comes back as an id the heal loop quarantines in its invalid set (§9.3), as Kotlin's
  `PullOutcome.oversize` does.

**Amended 2026-11-17 (P3b, the frame rules and the heal loop; accepted 2026-11-18):**

- **What a relay will never take leaves the local fold.** The unpushable set takes a held frame the listing leaves out
  when it is tombstoned there, refused by `mayRefill` (a retiring scope, our own flagged reset), past the tighter
  `maxBlob`, dead on arrival in a 48 h scope, refused per blob, or too large for a `push` the session can send. A listing
  that names the id puts it back. An id that went in for a listing reason leaves as soon as a listing shows the reason
  lapsed (a tombstone let go, a scope shed), and is pushed again; a push the relay refused as `too_large` or `bad_id`, or
  one past its `maxRecord`, stays refused. A pushable frame never goes in.
- **Accounting at the listing.** A listed blob this connection delivered that custody no longer holds is accounted when
  the listing names it, and so is one the round's custody read predates but custody now holds, which the fold never
  counts twice (held ids are never folded from the accounted set). A blob this connection never took is re-pulled once,
  and accounted when custody refuses it.
- **A dirty scope heals at most once per 5 s,** whatever marked it; the 60 s tick heals every scope.
- **A relay's pulls are budgeted to 16 MiB an hour.** A pull goes only while its worst case (every id at our own
  `maxBlob`, the bound the session enforces on a pulled blob) fits what the hour has left, and is charged that when it
  goes; an arrival past it is charged at once, the unused part comes back when the pull ends, and a blob served past our
  `maxBlob` is charged in full. Nothing starts the hour over but the hour.
- **The `unopenable` fault.** A blob that does not hash to its id, or one served past our `maxBlob`, counts against the
  relay: 32 in an hour, more than blobs that hashed true, end the session as `unopenable`, a fault word of this port's
  own, which counts as an unreached session for the backoff. A blob that hashes true and then fails to open, decode, fit
  the rule, verify or pass the carry gate is not counted against the relay: a pulled one is quarantined, a live one
  released.
- **Parks and stamps.** A `sub` refusal under `quota` or `pow` parks the scope for the session's clamped
  `parkMilliseconds`, and a refused stamp on a push parks it the same way; any other refused push parks nothing. At most
  two stamps are mined per scope per UTC day, counting only searches that found one; past them the scope parks until the
  day rolls. A search that found none parks the scope for the shortest park (amended by P4b2 below: the allowance counts
  stamps obtained, mined or from the engine's cache, and a whole search that found none parks until the next UTC day).
- **A live event already accounted or quarantined is dropped** before it is claimed.
- **The gate reads `DirectContacts.candidates`**, the facts the presence keys already read (accepted and authored DM
  threads, verified peers), less every blocked id; never `Conversations.isAccepted`, whose group branch counts a group's
  senders. A spool's `maxScopes` is each session's own cap, never the table's.
- None of it changes what a spool or a peer receives beyond fewer `list`, `pull` and stamped records: no record, field or
  capability moves.

**Amended 2026-11-17 (P4a, the engine's spool door; accepted 2026-11-18):**

- **One door.** A frame a spool served enters the engine through `MeshEngine.receiveFromSpool` alone, in one synchronous
  turn: the oversize profile check, the signature against the key the engine already picks for the frame, whether custody
  held it before, the router's seen set, custody's carry, delivery with no link, and whether custody holds it after. The
  read of the key and each custody read is a store unit of its own. `InboundFrame` stays the radio's. A candidate with no
  key or a bad signature marks nothing seen, asks for no key and parks nothing. A pulled copy that custody does not hold
  is carried and delivered even when the router has already seen its id, and is never bridged.
- **Settlement.** Every custody outcome, refusals included, settles as delivered with whether custody holds the frame
  live. A failed store unit settles as not taken: the router's mark this turn made for that frame is taken back whatever
  the window, and the scope owes a listing, so the frame comes again once the store recovers.
- **The bridge.** A pulled frame goes onto the radios only when this delivery newly carried it (custody did not hold it
  before, the carry changed custody, custody holds it after) and it is not late, as a flood heard from no neighbour, and
  under one budget per engine, shared by every relay, of 32 frames in a burst and one more every two seconds; a token is
  spent only on a frame the router schedules. A frame over the budget is kept, and custody's digest exchange carries it.
- **Spool frames feed no reset evidence.** A failure of a frame a spool served never counts toward the reset heuristic,
  resets nothing at once and lets nothing past the router, until the deferred reset unit. The frame's source rides with
  it into the ratchet's replay and a seed's wait.
- **A relay's copy of a DM this phone already holds is never acknowledged again.** A first delivery over the relay is
  acknowledged as any is. The accepted limit: a peer's re-sealed copy of a DM this phone already holds, reaching it only by
  a relay, earns no new ✓✓ until a radio copy arrives; it belongs to the deferred reset unit.
- **A reset's re-sealed tail never crosses the relay.** Custody keeps the first bytes stored under an id, and the heal
  pushes only what custody holds, so a re-seal of an id reaches a peer over the radios alone.
- **The table.** Its inputs (the confirmed sessions' scopes, the accepted peers, the blocked peers and this phone's own
  activity) are each read in a store unit of their own, and any that fails keeps the table. It is read again after every
  commit that may move a session row's scopes, after a block, an unblock, an acceptance, a deleted thread or a
  verification, when a retiring scope's drain ends, and every 60 s; a scope that leaves cancels its stamp search in the
  same turn. A block drops the peer's scopes in its own turn whatever the stores answer, and a later read of the blocked
  set that succeeds decides. Our own reset takes the pair's scopes out before the next heal input.
- None of it changes what a spool or a peer receives beyond fewer bridged frames on the radios: no record, field or
  capability moves.

**Amended 2026-11-17 (P4b1, the connections; accepted 2026-11-18):**

- **A relay is dialled at an accepted address alone.** `AcceptedSpoolURL` is built only by its factory: the canonical
  form, a scheme this build dials, a plain address (printable ASCII, no `@` and no `\` in the authority), no fragment, at
  most 256 bytes. `ws://` is taken only in a debug build whose caller allows it, only to `localhost` or a loopback,
  private or link-local address literal, and never with a `k=` parameter; a release build refuses it. It prints its host
  alone and mirrors nothing; in a cleartext address, an IPv4 part of more than one digit never starts with `0`, and a
  query key `k` in either case, or any key holding `%`, counts as a token. Its
  text leaves through `socketURLText`, which the socket factory alone reads. Everywhere else a relay is its
  `SpoolRelayHandle`.
- **The socket contract.** Reads are pulled: the reader asks for the next message only once its last post into the mesh
  returned, so one record is in flight per connection. A text message is dropped and counted. One send is in flight; the
  rest wait in the plane. Failures are fault words and a close code held to 1000…4999; a close frame's reason is dropped,
  and `Retry-After` comes as its first 16 bytes.
- **The plane owns a session's life.** Each dial takes a token from one counter per engine. A dial has 20 s to open. Every
  session that began ends through one path, in the same turn as the pause, removal, timeout or close that ended it, and
  that end clears the relay's queued records. A post under a token that is over is dropped. A relay is dialled only when
  its last task has ended. While a relay has no session, the plane reports only its dial deadline.
- **Inbound and outbound bounds.** Per connection, 64 records and 1 MiB as a burst, refilling over a second, text
  included; past it the reader waits for the refill. Per relay, at most 1 MiB queued to send, past which the heal holds
  its pushes until the queue drains; bytes queued with no send done for 30 s end the session as unreached. Pushes cost at
  most 16 MiB an hour, charged at the encoded size when each goes. Within one session, a blob the relay stored from us is
  not pushed again inside the hour; a scope's first `digest` of each session, and a `digest` of no blob (the relay shed
  the scope), forget that scope's entries, so a listing that lacks the blob takes it back. The hourly budget bounds
  repeats across sessions.
- **Dropped records.** A connection that drops more than two whole late pulls' worth of records (`2 × (256 + 1)` = 514:
  each pull's blobs at the largest `maxPull` and its `ok`), or more than 4 MiB of them, unread inside a rolling minute
  ends as an unreached session under the fault word `dropped`. A record of a type this build does not know counts toward
  the bytes alone, so a newer record type never ends a session by its count. Below the bound a dropped record leaves the
  connection standing, as before.
- **Backoff.** `Retry-After` is delta-seconds alone (ASCII digits, spaces or tabs around them), held to 0…60 s; a sign, an
  HTTP-date or anything else is no floor, and digits past the 16-byte cut read as 60 s. It floors the curve. A session is
  reached once it lasted 30 s or ended a round that compared a scope against the spool's anchor; a fault of ours, an
  `unopenable` end, a write stall and a close coded 4000…4003 are never reached. A session that ends before 30 s, reached
  or not, floors the next dial at the rest of those 30 s: a relay is dialled at most once per 30 s while its sessions end
  early. A pause is no failure, and a resume dials every relay at once with its count reset (P6 below: no sooner than the
  relay's `Retry-After` floor or its early-end floor, and only out of a pause).
- **The table before a send's end.** The end of a send reads the table first, as every input does, so a scope that left
  takes its held pushes with it before they go on.
- **Relays and lifecycle.** At most eight relays. A pause ends every session and keeps every heal (its accounted, invalid
  and unpushable sets, stamps, searches and owed listings); only a process start or removing the relay makes a fresh
  heal. The mesh's stop pauses the plane and its start resumes it. Turning the plane off, or a consent withdrawn, removes
  every relay.
- **A stamp answer reaches the heal with no session.** It clears the search, keeps and counts the stamp and marks the
  scope wanted; only the `sub` waits for a session. An answer the heal no longer waits on changes and counts nothing. A
  request is matched by its plane-assigned serial (P4b2 below). Every request in `mining` is attached to exactly one search
  queued or running, and ends in exactly one answer or one cancel.
- **The spool's own seen set.** A pulled id goes into a seen set of the spool's own, of the radios' size and window, and
  both doors check both sets, so a spool backlog never evicts a radio id. A failed store unit forgets the id from the
  spool's set; a reopen reopens it in whichever set holds it, each set at most once per window.
- **Logging.** At most one line per kind per relay per minute, at warning level, carrying what moved: count names,
  numbers, a relay's handle and the spec's refusal codes (any other code reads `other`). No line carries an address, a
  token, a node id, a scope id or any part of one, or a spool's own text. No per-frame line is written at warning level;
  per-frame debug lines say `spool` and name neither the relay nor the scope. `status` gains a `spool` key of handles and counts.
- None of it changes what a spool or a peer receives beyond fewer pushes and bounded reads: no record, field or
  capability moves.

**Amended 2026-11-17 (P4b2, the stamp miner; accepted 2026-11-18):**

- **One miner per engine.** The plane holds the miner's bookkeeping as a value (`SpoolMiner`): the requests by serial, the
  values they wait on, the one run, the cache and the budget. Only the runner is off the actor: one serial `DispatchQueue`
  per engine at `.utility` (Linux ignores the QoS), never the cooperative pool, a detached task or the `Mesh` actor. It
  hashes one search with a stop flag behind a KnitSync `Lock`, read every 65,536 counters, and posts the result through a
  task that holds the mesh weakly. A mesh that goes only sets the flag; a shutdown a test awaits waits for the queue
  without blocking a thread.
- **Identity by serial.** Each request takes a serial from one counter per engine, and an answer clears a scope's search
  only when its serial matches: an identical request asked again is a new request.
- **One search per value.** A value is (scope, day, bits). Every request for it attaches to it, across relays, and at most
  one search runs engine-wide. A cancel detaches its request; the search is told to stop only when none is left, and a
  request that attaches again clears the stop. Every request ends in exactly one answer (found, exhausted or over budget)
  or in its own cancel. A stopped search is never answered: it resumes from the counter it reached while requests remain,
  or is dropped.
- **The heal's answers.** Found: the stamp is kept with the bits it actually meets, and counts toward the day's two stamps
  whether a search or the engine's cache produced it, so the allowance is two stamps obtained (mined or from the engine's
  cache) per scope per UTC day. Exhausted, a whole search of 2^26 counters that found none: the scope parks until the UTC
  day after the request's day, which replaces P3b's shortest park. Over budget: the scope parks for the answer's park, at
  least 5 minutes and at most a day. Every answer reaches the heal with or without a session. The heal's daily count is
  not the CPU bound; the engine's charge per peer is, and it outlives a scope leaving the table.
- **The cache,** per (scope, day): the best stamp found with the bits it actually has, the fewest bits a whole search came
  up empty at, and per bits the counter a stopped search reached. An ask at a find's bits or fewer, or at an exhaustion's
  bits or more, is answered at once; a search resumes from the furthest counter reached at its bits or fewer. It is read when
  a request is asked and whenever the queue is looked at. An entry leaves when its day is past reuse on the wall clock,
  never because its scope left the table; past 512 entries (two days of two scopes for each of the table's 128 peers) the
  scopes not in the table go first, then the oldest day.
- **The budget.** Over a rolling 24 h on the monotonic clock, charged with each search's `tried`: the engine at most 2^29
  counters, one relay at most 2^28, one peer at most 2^27, kept in hourly buckets so a charge stays at least 24 h. A
  search starts only when the engine and both shares hold its whole remaining range (2^26 less where it resumes);
  otherwise its requests are answered over budget at once, with the park until that much frees, counted apart (over
  budget, over the relay's share, over the peer's share). A value several relays ask for is charged to the least-spent of
  those relays whose share holds, ties by handle; it is refused for want of a relay share only when none holds. The choice
  is made among the relays asking when the value is scheduled: a relay whose share is spent and asks alone is refused and
  parks, and after the park it joins a running search for the value or is answered from the cache.
- **Order.** A free runner takes the value whose charged relay has spent the fewest counters in the window, then whose
  peer has, then the scope's rank in the table (live before retiring, most recent activity first), then the oldest request.
- **Stamp bits.** A stamp is sent only while the bits it meets reach the session's `powBits`. Kotlin's stamp cache keys by
  scope alone; the bits rule, the shares and the engine cache are this port's own.
- **Retiring scopes.** A retiring scope whose drain ends within the table's 60 s reconcile asks for no search and parks
  until the drain ends, at least the shortest park, counted.
- **Pause.** No search starts while the plane is paused. A pause stops the running search with its requests attached, and
  the resume starts it again from the counter it reached, before any other value, in the resume's own turn.
- **Counts.** `status`'s `spool` key gains the miner's counts (searches started, found, exhausted, stopped, resumed;
  values refused over budget, over a relay's share, over a peer's share; requests answered from the cache, and asks not
  taken for a scope the miner's table no longer carried; counters spent in the window) and each relay's `stampsRetiring`,
  as counts alone.
- **Owed.** P6 persists the window's buckets and the cache's found entries (scope, day, counter, bits) in the database, not
  `UserDefaults`, and the plane does not ship in a store build before then. P5's `check.sh spool` runs at
  `SPOOL_POW_BITS=24` with many scopes (oracle: the `status` counts show at most one search per (scope, day, bits) and at
  most 2^29 counters spent in 24 h). P7 keeps an energy log over an hour against a lab spool at 24 bits with Knit in the
  background half the time (pass: no hashing while paused, no termination for CPU use).
- None of it changes what a spool or a peer receives beyond fewer stamped `sub`s: no record, field or capability moves.

**Amended 2026-11-17 (P5, the socket; accepted 2026-11-18):**

- **Where the socket runs.** `URLSessionSpoolSocketFactory` in `KnitSpoolNet` opens a relay's WebSocket through
  `URLSessionWebSocketTask`, one ephemeral `URLSession` per factory, on Apple platforms alone. Linux builds the module and
  opens nothing: every dial fails as `unreachable`, since FoundationNetworking's WebSocket rides the system libcurl, and the
  libcurl 8.5.0 on the build machine and in the pinned CI image has no `ws` or `wss`. Linux tests the plane against the
  reference daemon through a test-only `ws://` socket over plain TCP (`check.sh spool`); the adapter's own rules run on the
  Mac against a stub WebSocket server, in `test:macos` on every run.
- **The dial reads the address once more.** Before any socket opens, the factory runs `AcceptedSpoolURL` again on
  `socketURLText` with the build's compile-time cleartext flag and needs the same address back. Foundation's `URLComponents`
  must then read the scheme `wss` (or `ws` where the build dials cleartext), no user info and no fragment, and a host and
  port that, written as `host[:port]`, are the bytes `SpoolURL.host` reads from the same text. The port must be 1…65535,
  and the URL Foundation builds must print as the text. `AcceptedSpoolURL` refuses a `%` in the authority, so no reading
  decodes a host into another one. An address the check refuses fails as `unreachable`, and the factory logs one constant
  line, `spool dial refused by the address check`, with no address, host or handle in it.
- **The session stores nothing.** It stores, sends and accepts no cookie, and has no cache, no credential storage and no
  wait for connectivity. It refuses every redirect and judges TLS by the system's default trust. It keeps the system's
  proxy settings, as OkHttp's default selector keeps Android's: a `wss` relay goes through a proxy as a `CONNECT` tunnel,
  so the proxy learns the host and port alone. Low Data Mode and cellular are allowed, since the plane carries the
  person's own messages, in the foreground, under its hourly budgets. The upgrade asks with `Accept-Language: *` and
  `User-Agent: Knit`, and with no cookie, origin, credential or subprotocol. The task itself offers `permessage-deflate`
  on every upgrade.
- **Reads.** `maximumMessageSize` is 128 KiB. It holds on a message split into frames and on a compressed message's
  inflated size, and a larger message ends the socket as `protocol`. A text message is reported by its UTF-8 size and
  the socket stays. Nothing is read ahead of the plane's pull: a relay writing to a socket nobody reads stalls at the
  kernel's buffers (1.4 MiB in the stub's case). A send waits for the task to take its bytes, so nothing queues in the
  adapter.
- **The handshake bounds itself.** The dial fails as `unreachable` 20 s after it starts on the adapter's own clock, beside
  the plane's 20 s open deadline, since a server that reads the upgrade and never answers it held a task past the
  configuration's request timeout on the Mac. A socket quiet for longer stays open. A cancelled dial or receive ends at
  once, and its connection with it.
- **A failed upgrade** reports its HTTP status, which `task.response` carries, and the first 16 bytes of `Retry-After`. A
  redirect fails as `http` with its status and is never followed. An upgrade that names a subprotocol, or an extension the
  task did not offer, fails as `protocol`.
- **Ends and failures.** A relay's close reaches the plane as its code held to 1000…4999 (4001 and 4003 among them), never
  its reason. A failure is a fault word read from the error's code alone, so no failure, end, `status` line or log line
  carries a Foundation error, its user info or the dialled address.
- **No token over `ws://`.** `AcceptedSpoolURL` and `SpoolURL` still refuse a `k=` on `ws://` in every build. The private
  relay's case dials the test socket raw, outside the factory, and the token's path through the shipping adapter waits
  for a TLS relay in P7.
- **The release boundary.** `KnitSpoolNet` has no product, no target the app links names it before P6, and every one of
  its files is a debug build's alone. The factory logs `spool sockets are on in this debug build` as it is made, and
  `check.sh release` fails a store build that holds the line.
- **The daemon.** `check.sh spool` runs against knit-spool `a682524`, built from a clean worktree with its own Dockerfile,
  in containers on `127.0.0.1` alone (`.agents/context/spool.md`). `scripts/spool-daemons.sh` runs the pinned image ID,
  never pulls, and refuses a local tag whose ID is another.
- None of it changes what a spool or a peer receives: no record, field or capability moves.

**Amended 2026-11-17 (P6, the app; accepted 2026-11-18):**

- **Relays run only at the front.** The live mesh starts with its spool paused (`Mesh(spoolStartsPaused:)`), whatever
  starts it: a launch, iOS's relaunch for Bluetooth restoration, the bridge's `start`. One serial stream carries the scene's
  phases, the gate and the relays into the mesh in order. The spool runs while `gate && foreground`: `foreground` is false
  at launch, true on `.active`, false on `.background`, and kept on `.inactive`, so Control Center and an alert keep the
  sockets. Only the scene's own phase resumes the spool; an environment built after the scene moved (protected data
  arriving, or Retry, at the front) hears the scene's last phase replayed, never the application's state. Leaving the front
  takes a background task, ended once the pause has stopped the miner and issued every close, or at once if the stream has
  ended. A resume does nothing unless the plane is paused. Otherwise it resets each relay's failure count and dials it at
  the latest of now, the `Retry-After` floor its last refused dial named, and the 30 s early-end floor. The `Retry-After`
  floor is kept by handle across a removal and an add, at most one per relay the mesh can carry, dropped once it has passed,
  recorded too when the refusal lands after a pause while no later dial went, and cleared by a later refusal with none.
  Two bounds are accepted: a pause and a resume that both land before a refused dial's answer can dial once before that
  refusal's floor, and the early-end floor is not kept across a removal and an add, so it holds once per toggle.
- **One gate.** `spoolEnabled` is a debug build (the compile-time flag, never an argument or a defaults key), the list
  read, and the switch on under the current consent sheet, bound by this install's consent nonce. With the gate closed the
  mesh carries no relay, and the list stays.
- **The consent nonce** is 128 random bits, kept in a relay-service Keychain item (account `consent`, not synchronised,
  `AfterFirstUnlockThisDeviceOnly`), with a copy in the list. Consent holds only while the two match. It binds the consent
  to this device's install; it is no secret, and nothing in the preferences is derived from the node id. A nonce that is
  gone or differs (a backup restored onto another phone, a reinstall, a replaced identity) voids the consent. A read that
  fails gives no consent and dials nothing until a read succeeds, and voids nothing. Replacing the identity, Diagnostics'
  one way to, first voids the consent in the kept list, then deletes the item, then replaces the identity, so no consent
  outlives the identity it was given beside, whatever the delete does.
- **Where a relay is kept.** The preferences keep handles and flags alone: whether a relay is seeded, private or parked,
  the seeded marker, the switch, its consent with the nonce's copy, and the deletes owed. Every address but the seeded house
  relay's, which is rebuilt from `SpoolURL.house`, is one Keychain item under the same service, never synchronised, set
  `AfterFirstUnlockThisDeviceOnly` on add and update, and it leaves the item only as an `AcceptedSpoolURL`. That is
  stricter than "Relays" above, which kept a public relay's URL in the preferences.
  - Only a list never kept removes every item under the service before it seeds `public-1`, and removing `public-1` never
    brings it back.
  - A kept list that does not read is left as it is: nothing is swept, seeded, written or dialled, the settings say the
    list cannot be read, the case is logged by kind alone, and the list is read again at each return to the front. A field
    missing from a kept list or entry reads from the rest: the next handle is past every handle listed or owed a delete,
    and a list that lists or owes anything was seeded. Only an entry with no handle leaves the list unread.
  - A failed delete is retried at each return to the front, and handles are never reused. The list holds at most eight
    relays, the mesh's cap.
  - A read that fails leaves the relay listed and undialled until a read succeeds. A text the factory refuses is kept,
    shown as unusable and never dialled. An address another listed relay is already ready under is a duplicate: shown,
    undialled and removable, and ready again once that relay goes.
  - The list is read after the identity: preferences read before the first unlock can come back empty.
- **Consent names what is dialled.** The switch's sheet names every relay that can join under it: by host, or by number
  while its address cannot be read, which joins once it reads. A switch sheet whose list no longer matches what its tap
  would carry is shown again as it now stands instead of applied. An invite's sheet names the one address the invite came
  to, and its Add applies that address. A new invite replaces a sheet that is up, and one accepted with the switch off
  joins the list and dials nothing. What is shown is the accepted address's own `host[:port]`, and only `SpoolURL.house`
  exactly is called Knit's relay. The access-key mark says only that an address carries a `k` key, not that a relay without
  one holds no secret. The sheet says what a relay learns: a code for each conversation with the person's contacts, when
  messages move, when Knit is open, and the phone's IP address.
- **Invites.** An opened link is an invite only when it starts with `https://getknit.app/r#` or `knit://r/`, and pasted
  text is searched anywhere. Neither takes `ws://` in any build: `allowCleartext` is false for every invite and paste, and
  `ws://` stays a test socket's. A pending invite waits in memory until onboarding and the terms are done. A refusal names
  its reason and no part of the link. getknit.app's association file lists `/c` alone (checked 2026-11-17), so the `https`
  form opens the website and `knit://r/` opens Knit (`.agents/memory/roadmap.md`).
- **The release boundary.** `KnitSpoolNet` joins the `Knit` target and stays in no product. Its import, the composition
  line, the invite branch in `Launch.open(url:)` and the settings section compile into a debug build alone, and `check.sh
  release` fails a store build that holds any of their markers. A Keychain failure logs its bare status alone.
- **The miner's spend stays in memory.** The window's buckets and found stamps live in memory, so a cold launch starts
  them again. Persisting them in the database is owed before the release flip, and the plane does not ship in a store build
  before then. The DM phases keep the schema as it is.
- None of it changes what a spool or a peer receives: no record, field or capability moves.

**Amended 2026-11-17 (P7 prep, a spool's mark; accepted 2026-11-18):**

- **A spool's mark stands for a copy that delivered, or for this phone's first sight of the id.** A DM a spool served
  whose ratchet open fails, under an id custody already held, leaves no mark in the spool's seen set and is not bridged,
  so the bytes that failed never stop the peer's re-seal at either pass, however late they come. A first sight keeps its
  mark, so the radio's copy of the same bytes counts toward no reset. That earlier first-sight mark can still stop the
  re-seal at either pass: when custody does not hold the id, whether it never received it, lost it to eviction or expiry,
  or refused the carry for a sender's clock more than 5 minutes fast, and no reopen of it is live. This limit and the
  radios' own reopen limit close together in a fix paired with knit-next, before the release flip. A stale copy that keeps
  arriving costs one failed open per copy, which counts nothing toward a reset.
- **A reopen is a cheap path.** For the radios' window after a counted failure lets an id past for the peer's re-seal, a
  spool's copy under that id is marked nowhere until it delivers: one whose signed bytes custody already holds settles
  unopened, and any other is opened once. Losing the reopen removes only this path.
- Kotlin keeps one seen set, where a relay's copy takes the mark whether or not it opened; this port marks a copy that
  failed only at its first sight. A spool copy is bridged onto the radios only once it delivered. Nothing a spool
  receives changes, and a peer receives fewer bridged frames.

**Amended 2026-11-28 (P8a, by ADR 2026-11.em74, the reopen guard):** P7 prep's two bullets give way to the guard.

- **A spool's mark** is now the router's rule for both doors: a reset-triggering signed failure of a spool copy arms a
  guard naming its sender, as a radio copy's does, and the id stays unmarked until a copy opens. The first-sight keep
  and the take-back of a copy whose id custody held before are gone, and with them both accepted limits: the spool's
  first sight and the radios' own reopen. `reopenPulled` stays for a store unit that failed. The bytes memo the roadmap
  sketched is not built.
- **The cheap path** is now the door's handling of a guarded id. A copy whose signed bytes equal custody's settles kept
  and unopened before any try, and never settles the guard. A copy from another sender, of another shape, or
  unverified is neither carried nor tried and settles delivered. A verified copy from the guarded sender is carried
  first (a failed write answers `.notTaken` and spends no try), then delivered on a try, or settled delivered once its
  tries are spent. No guarded copy is bridged, and none answers `.notTaken` but a failed store unit, so the heal never
  pulls it every round.
- Spool failures now reopen, and still count toward no reset (P4a's rule stands).

**Amended 2026-11-28 (P8c, knit-next `7f12da0f8`, knit-next ADR 2026-11.ut8g):** "An invite's relay URL is plain" is now
Kotlin's one shape rule, inside `SpoolURL.isAcceptable`, so every door and the dialer refuse together:
`scheme://host[:port]`, then nothing, a path or a query, all printable ASCII with no `\` and no `#`. The host is
dot-separated labels of letters, digits, `-` and `_`, or a bracketed IPv6 literal, a port is 1 to 65535 with no leading
zero, and a host every label of which reads as a number must be four plain decimal octets, since the resolver reads
`010.0.0.010`, `3232235777` and `0x7f.1` as other addresses than their text. `RELAY_INVITE.md` §2 states the same
pattern as normative. A trailing dot, an empty label and a bad port are now refused at the invite and the factory, not
only at the dial. `SpoolURL.host` ends the authority where the socket does (at `/`, `\`, `?` or `#`) and reads the host
after its last `@`, so a row stored before the rule is titled with the host it would reach. `isPlain`, the factory's `%`
and `#` checks and the dial check stay, each as strict or stricter. A stored address the rule refuses stays listed,
unusable and undialled, as any address the factory refuses (P6). `SpoolURLTests.aSpoolURLHasOneShapeWhateverSchemeItCarries`,
`RelayInviteTests.aURLTheSheetWouldTitleWithAnotherHostIsRefused` and `everyShapeAnHonestRelayTakesStillParses` hold it.

**Amended 2026-11-28 (P8d, this port's own rule):** a cold launch forgot custody's tombstones and early-receipt memo,
which live in memory here as in knit-next (`ForwardSync.kt:80`, `:85`). So our own DM that its recipient's cleartext ✓✓
had purged came back from a relay's heal as a first sight on a fresh router, and was carried again and bridged. Every
neighbour the receipt had reached then refused it again on each new link, until its TTL. That is not the "late ones" cost
P4a accepted, since such a DM is not late. Measured before the fix (`SpoolOwnAckedColdLaunchTests`): one bridge, two writes
at the launch, and three more over two relinks. At start, after the sweep, the engine now reads custody's live index in one
store unit, and the frames of its receipts alone, and remembers each cleartext receipt there as `acknowledge` would (`ackId|acker`, stamped at the launch;
`CustodySync.seedEarlyReceipts`, `MeshEngine.resumeCustody`), so `admits` refuses that DM from the spool's door and from a
radio copy alike. The seed purges and tombstones nothing, a receipt from anyone but the DM's recipient keeps nothing out,
custody's frame quota bounds it, and a failed read seeds nothing and logs the kind alone. A sealed ✓✓ purges nothing (ADR
2026-09.p6nb), and a wiped custody loses its receipts with its DMs, so both carry again as before: a DM custody let go after a
sealed ✓✓ may come back once. The door rule that refused our own DM whose row reads ✓✓ was tried and dropped: it left a
reinstalled phone's custody without DMs that p6nb keeps live across the mesh. knit-next has the same gap
(knit/knit-next#372).

**Amended 2026-11-28 (P9a, the reset unit's export; ADR 2026-10.5sk9's P9 amendment):** "Our own unanswered reset exports
nothing yet" no longer holds: while our reset waits, the pair's table carries the reset's new root live and the replaced root
retiring, both with the reset's init, for as long as the replaced root drains (C-3.1-4). Until P9b lands the plane's half
(`SpoolScope.resetInit`, `mayRefill` letting the reset alone into the retiring scope, the pending pair taking a relay's room
together), the reset reaches a relay-only peer by the radios alone, as before. P9b also brings the ✓✓ proof for a peer's
re-seal over a relay.

**Amended 2026-11-28 (P9b, the reset unit's plane half; knit-next ADR 2026-10.j67x rule 1, C-3.1-4/5):** P4a's "Our own
reset takes the pair's scopes out before the next heal input" now reads: our own reset moves the pair to the reset's two
scopes before the next heal input. Both carry the reset's init (`SpoolScope.resetInit`, compared by bytes). Into the
retiring scope goes the reset alone, the one whose init the scope carries (`ScopeFrames.mayRefill`, Kotlin's rule), and
every other frame of ours into the live scope only. A pair whose shape changed is listed again at once (`adopt` sets
`listOwed` and judges a step in flight under the new shape), and a push queued before the change is judged again
before it leaves; both are this port's own, since its unpushable set would otherwise hide the reset. The table ranks
the retiring scope our pending reset rides right after its peer's live scope. Under a spool's `maxScopes` the pending
pair takes room together, both or neither, and a scope that waits on a stamp holds its room, so no later scope takes it
while the search runs. Kotlin has no cap order, so these rules are this port's own. A new scope on a connection already
at its cap waits for that connection to end, as in Kotlin.

The ✓✓ limit P4a accepted narrows. A relay's copy of a DM this phone already holds earns a re-ack when it is a proven
re-seal (`Route.provenReSeal`, set by the spool door alone, read by no radio path): custody holds a live copy under the
id whose signed bytes differ from the served ones, the copy is a `chat` to us, and its senders (the envelope's, the
claimed one, custody's copy's and the stored row's) all agree by their bytes. A read that cannot answer proves nothing.
Kotlin acknowledges every copy at the exists-gate; this port cannot, since its accounted set and re-ack ledger live in
memory and every cold launch would then seal one receipt per re-pulled DM. The ledger, now keyed by (author, id) as
Kotlin's, bounds a proven copy to one receipt per era, as a radio copy. Two costs remain, pinned by
`SpoolReSealReceiptTests`: after a cold launch, at most one more receipt per re-sealed DM per relay per launch, past the
ledger's floor, until custody drops the original (at most 24 h), which a persisted accounted set would remove; and a
re-seal of a DM custody no longer holds earns no ✓✓ over the relay. The radio branch of the exists-gate is unchanged.

Kotlin's `ResetOverRelayLabTest` case 3, `@Ignore`d there (knit-next #184), is a doc line in `SpoolResetLabTests`; cases
1, 2 and 4 are ported. Spool failures still stay out of the reset heuristic: rule 1 keeps the replaced era's scope
subscribed for up to 48 h, so counting its tail would make evidence of nothing. `ScopeHealResetTests`,
`SpoolResetLabTests`, `SpoolReSealReceiptTests` and its `+Rule` extension hold it.

**Amended 2026-11-28 (group scopes):** "Not in this decision" no longer covers group scopes: they have a decision of their
own, ADR 2026-11.73y4. Its first two phases, the root on the wire, the scope's crypto and the root's store and policy,
are in, unwired; adoption and gossip, the mint and the plane's group half follow once the maintainer decides who mints,
which groups earn a scope, and whether a store build sends `gr`.

**Amended 2026-11-28 (G4, the "via Internet" mark; knit-next ADR 2026-10.e42d):** the DM phases' "no schema change" no
longer holds. Migration `v30-message-received-via` adds `messages.receivedVia`, one `INTEGER NOT NULL DEFAULT 0` column
in Android's frozen codes (`DeliveryPlane.kt`): 0 unknown, 1 nearby, 2 Internet, 3 Bluetooth, 4 Wi-Fi Aware, 5 LoRa,
6 direct link. It holds the code alone, never a relay's URL, a scope or a relay handle. Old rows read 0 and are never
backfilled. The plane is the first evidence's last hop. An inbound row takes the plane its first copy crossed
(`insertIfAbsent` is exists-gated). Our own takes the plane of the receipt that flips its tick, in one statement gated on
`delivered = 0`, and `save` never rewinds it. One map, `Route.plane`, decides every call site: a spool's copy is
Internet, a link's Bluetooth (the port's only radio, as e42d names radios), and every replay from our own custody
Unknown. The custody replays are the start's replay, the floored reset's backlog and the group custody replays. Kotlin's
replays record nearby; the port records Unknown on purpose, so a later port of Kotlin's attachment-defer policy reads no
false radio evidence. The route itself travels down to the store calls, so no call site names a plane.

The app says "Arrived over the Internet" on someone else's message whose copy came by a relay, and "Delivered over the
Internet" on ours once its receipt did, with a globe ahead of the tick and the words in VoiceOver. Both describe the last
hop only: no globe is no proof a relay was not involved, and nothing says "delivered nearby". The plane enters no log line
and no notification. The debug bridge's `messages` and `message` lines carry it as `via`. No message-info view is ported.
`DeliveryPlaneEngineTests`, `DeliveryPlaneTests`, `SchemaTests+V30`, `MeshControlPlaneTests` and `DeliveryPlaneMarkTests`
hold it.

**Amended 2026-11-28 (G6a, the stamp miner's persistence):** P6's "The miner's spend stays in memory" no longer holds.
Migration `v31-spool-miner` keeps the budget's spend per share (`spool_miner_spend`: the engine, a relay by its handle
number, a peer by its node id's bytes, each at a wall-clock hour), and the cache's whole entry per scope and day
(`spool_miner_stamps` for the found stamp and the exhausted bits, `spool_miner_reached` for a stopped search's counter
per bits). All three live in the main database, under its Data Protection class and `secure_delete`, and nothing there is
hashed: anyone holding the file could brute-force a hash from the peers table, so hashing would be false comfort. Kotlin
persists none of this. Its `POW_BUDGET` is one search's limit, and its stamps sit in a per-worker map. The guard is this
port's own.

- **Reserve, then settle.** A run's whole `need` is charged to its three shares before its runner starts, in the unit
  written before any action goes out, and settled to what it tried at its end. So a run killed mid-search stays charged.
  Keeping the reservation would cut a day to about 8 runs where 32 fit, and charge a resumed run twice. A reservation that
  did not commit starts nothing. A settle that did not commit leaves the reservation on disk, which fails closed.
- **Load once, in a unit, retried.** The load folds rows dated ahead of the clock into the current wall hour, so a clock
  that went back binds once, not at every relaunch. It prunes past 25 hours and checks each row: a bad row is dropped and
  counted, and a found stamp must pass its proof-of-work check. It runs at a resume, and every 300 seconds until it
  commits. Meanwhile every ask parks the shortest park, counted as `minerUnloaded`. Once a load commits, none follows.
- **The mapping.** Hours map from the wall clock to the monotonic one rounding later, so no charge frees early across the
  two clocks' hour boundaries.
- **Block.** A block deletes the peer's spend rows, and a block queued before the first load already applies to the
  window the load brings in.
- **Only real progress is written.** A reached counter is stored only when it advances, and an entry is written only
  when its run changed it. So a search stopped before its first counter never costs the row a stamp it held.
- **The cost of a kill.** A run killed mid-search, by a force quit or by iOS, keeps its whole reservation, up to 2^26,
  and its progress is not stored: progress is written at a run's end only. The next launch searches that value again from
  where the last settled run left it. So two kills can fill one contact's daily share, and eight the engine's, for up to
  25 hours. That is the fail-closed price of charging before the run.
- **What remains on disk.** Spend rows stay up to 25 hours after a share's last charge, and stamp rows until their day
  is past reuse. A preferences reset that restarts the relay book at handle 1 may let a new relay inherit a removed
  relay's spend for up to 25 hours, which fails closed.
- **Logs and status.** Log lines carry the plane, the kind and the SQLite code only; `status` carries counts only.

`SpoolMinerStoreTests`, `SQLSpoolMinerStoreTests`, `SchemaTests+V31`, `SpoolMinerBudgetTests+Rest`,
`SpoolMinerTests+Rest`, `SpoolMinerPlaneTests+Rest` and `SpoolMinerMeshTests+Rest` hold it.

**Amended 2026-11-29 (an unmet stamp demand ends; found by the 2026-11-28 device trial):** an answer that brings no
stamp no longer sets how long a scope parks. P3b's "past them the scope parks until the day rolls", P4b2's exhausted
answer parking "until the UTC day after the request's day" and its over-budget park "at most a day", and "The budget"'s
"park until that much frees" all gave way. On the lab iPhone, a killed search left the miner over the Pixel 7's share.
The spool refused the pair's new scope with `pow`, and the heal parked it for about 24 hours. The Pixel 7 then made the
scope, so the spool would have taken a plain `sub` (S-6.4-2). But the heal kept its demand and only asked the miner
again, so no `sub` went out, and the iPhone could not read the Pixel 7's answer over the relay until the radio carried
it.

Every answer that brings no stamp now ends the demand: exhausted, over budget (the unloaded miner's answer and a failed
reservation's included), the day's two stamps spent, and the retiring skip. The scope parks for the spool's own hint,
the clamped `parkMilliseconds` (5 minutes to an hour) of the `pow` refusal that started or last met the demand. The heal
keeps it per scope (`ScopeState.demandPark`) and clears it with the demand and on a digest. With none kept, the scope
parks 5 minutes; the retiring skip keeps its own park. After the park, the next pass sends a plain `sub`, and a
subscribed scope's next push goes without a stamp. A spool that holds the scope by then takes it. One that refuses `pow`
again starts a new demand, which the miner answers in the same turn from its cache or its budget with no search, and the
scope parks again: one `sub` and one `err` per park, and no hashing for that value. A demand for a new value, as when
the spool changes its bits, may search again: an exhausted answer no longer holds a scope to one search a day, and only
the miner's shares and the day's two found stamps bound it. A found stamp, a search in flight and a refused stamp keep
the demand, as before, so a refused stamp is asked again within the day's two. The miner's own answer now bounds only
its CPU; `SpoolMinerBudget` and the cache are unchanged. A spool whose hello asks no bits but refuses a push with `pow`
parks that scope for the refusal's park and starts no demand, as a `sub` refused so already did; before, the demand
stayed set and the push went again every round.

Kotlin keeps `stampDemanded` until a digest. When `stampFor` mines nothing, it sends the SUB with no stamp, and a second
`pow` parks the scope for `retryMs` held to 5 minutes to an hour (`ScopeSync.kt:1995-2005`, `:3312-3334` and
`:3697-3723` at `989abec66`). This port ends the demand instead and lets the miner's cache and budget answer the next
ask, where Kotlin mines again on every SUB. The records on the wire are the same.

G6a's "The cost of a kill" changes with it. A kill still costs up to 25 hours of the hashing budget, but a scope goes
dark for at most one park, and a peer that made the scope is reached at the next plain `sub`. The heal's park lives in
memory, so a relaunch ends it too. One limit stays: a parked scope takes no room in a pass. On a spool at its
`maxScopes`, a later scope can take the room during the park, and a reset's new scope then waits for the connection to
end. Kotlin does the same, filtering `refusedUntil` before `take(room)`. `ScopeHealUnmetDemandTests` and
`SpoolUnmetDemandLabTests` hold it.

**Amended 2026-12-05 (G3a, the background: a drain before the pause and a background refresh window):** "Foreground
only" and P6's "Relays run only at the front" no longer hold as written. The maintainer chose two of four ways to carry
relay DMs while Knit is closed: hold the background task iOS grants as Knit leaves the front until the plane has nothing
left to do, and open a short window whenever iOS grants a background refresh. Push wakes through APNs, which would need a
push service the Knit project runs and would link a device token to a phone's conversations, are left out, and so is a
relay sync on Bluetooth's wakes. Relays, and this, stay in debug builds.

- **The drain.** When a full run leaves the front, the plane keeps its open sessions until it is quiet or 20 s have passed
  on its monotonic clock, then pauses. It starts no dial, and the miner pauses at once, so no stamp is searched in the
  background. `PauseTask` is held until the plane settles; if iOS runs it out first, its expiry pauses the plane. A DM
  sent just before the phone is locked goes up before Knit is suspended.
- **The window.** A `BGAppRefreshTask` iOS grants opens a window of at most 25 s once the mesh runs: on a cold launch iOS
  makes for the refresh the mesh starts after the refresh's handler, and a window on a stopped mesh does nothing, so the
  run waits for the start and ends as failed if the mesh never starts. The plane dials each relay once, holds the miner,
  retries no failed dial, and pauses when it is quiet or its time is up. A refresh's end pauses only the window it
  opened, never a drain the user began by leaving the front. A run has 27 s from the handler, under the 30 s iOS grants:
  the window never runs into its last 5 s, which go to the session's hand-on of what arrived, notifications among it. The
  content filter's model loads as the run starts, beside the window, since a suspended Knit holds none of it and a cold
  load outlasted a 3 s hand-on in the 2026-12-06 trial; the run lets the model go before it ends, since no timer runs in
  a suspended process. Each run asks for the next no sooner than 15 minutes
  on; iOS decides when, often hours apart, and never runs one after a force-quit, with Background App Refresh off or in
  Low Power Mode. A run judges the gate only once the environment runs: one that finds it closed withdraws the ask, and a
  launch still waiting for the first unlock ends the refresh as failed and asks again.
- **Quiet** is the heal's own owed work, not the cached fold: every relay has no dial in flight, or a ready session with
  every subscription answered, no round or step running, nothing owed a listing, no dirty scope unless parked or waiting
  on a stamp, no request pending and nothing queued or being sent. Steady states that never converge on a connection
  read quiet, since the frame stays in custody; Bluetooth churn near busy Pixels re-dirties scopes, so such drains often
  run to their cap.
- **The deadline decides at every spool entry**, not only at the timer: a tick, a socket open, a dial's completion, an
  inbound frame, a relay added, or the end of an old socket's task that a dial waits for, past it, pauses the plane first,
  and a dial that completes past it is closed with nothing sent. An expiry
  ends iOS's task as soon as it has sent the pause, so Knit can be suspended mid-drain; a Bluetooth wake after it still
  opens no relay connection.
- **A return to the front takes a drain or window over** without redialling an open session: idle relays dial at once,
  floored by their `Retry-After` and early-end floors, relays in backoff keep it, and the miner resumes.
- **Only the scene and iOS's refresh move the spool.** A Bluetooth wake, a restoration relaunch and a cold launch iOS
  makes for a refresh start it paused. A refresh never tells the links Knit's place, so it restarts no seeking spell (ADR
  2026-10.mueg). A cold refresh launch is a new background start of the Bluetooth plane, with a fresh spell of its own,
  and a drain's sightings can spend up to two of a lonely phone's eight seek wakes.
- **What a spool sees** now includes when Knit connects while closed, with the phone's IP address each time: over a night
  that can trace the networks a phone moved through. The consent sheet says so, and its words moved to version 2
  (`RelayBook.consentVersion`), so every earlier consent is void and the switch asks again.
- **The build.** The `fetch` mode and the refresh's identifier go into the Debug product's Info.plist alone, from a
  Debug-only script in `App/project.yml`; `App/Info.plist` stays the store build's. `RelayBackgroundRefresh`, which
  registers the refresh, is `#if DEBUG`. `check.sh xcode` fails a Debug build without the keys, and `check.sh release` a
  store build whose background modes are anything but Bluetooth's two, or that lists a task identifier, or whose binary
  holds the registration line, the identifier, `BGTaskScheduler` or `BGAppRefreshTaskRequest`.
- **Counts.** `status`'s `spool` key counts each drain and window and how it ended: quiet, timed out, taken over by the
  front (`runsUpgraded`) or cut by a pause or a stop (`runsCut`). The log's `spool runs:` line carries counts alone.
- **What keeps it true:** `SpoolRunPlaneTests`, `SpoolRunMeshTests` and `SpoolWindowMeshTests` for the plane;
  `SpoolLifecycleTests`, `MeshPhasesTests`, `RelayRefreshTests`, `SessionHandOnTests` and `RelayConsentVersionTests` for
  the app half; and the trials in `.agents/context/spool.md`'s "What G3a owes".

**Amended 2026-12-07 (G6b: relays in a TestFlight beta, at the maintainer's request):** the title's "in debug builds until
approved" has one exception. The maintainer asked for a TestFlight build, 1.2.1 build 11, with Internet relays on,
post-quantum still off and the blinded advert still on. It is built from `feat/relay-beta`, which `main` does not take, so
no App Store build carries relays until the maintainer approves the plane for the store.

- **One gate in the build.** Every relay path that was `#if DEBUG` is now `#if KNIT_RELAYS`: the relay settings, the
  consent sheet and invites, `KeychainRelayStore`, the relay list in `DefaultsPreferences`, the background refresh and all
  of `KnitSpoolNet`. `Package.swift` defines `KNIT_RELAYS` for `Knit` and `KnitSpoolNet` alone, and on `feat/relay-beta`
  in every configuration. A build without relays in Release would define it for Debug alone
  (`.define("KNIT_RELAYS", .when(configuration: .debug))`). `InternetRelays(buildCarriesRelays:)` takes the flag.
- **What stays a debug build's.** The demo's relays (`demoWithRelays`), the cleartext `ws://` dial in both of its layers
  (`URLSessionSpoolSocketFactory.dialsCleartext` and `AcceptedSpoolURL`), the bridge, the launch arguments, and
  Diagnostics' test identities. `liveWithRelays` takes an optional replacer and the Release arm passes `nil`, so a Release
  build offers no minting. The first plan moved the minter into Release with the relays, and both design reviews caught
  it: one tap would have overwritten a tester's identity.
- **Opt-in, as on Android.** `public-1` is seeded with the switch off until the person consents, as Android's
  `spoolEnabled` is off until set. DMs alone, between confirmed sessions alone.
- **The build.** `App/Info.plist` lists `fetch` beside Bluetooth's two modes, and the refresh's identifier, for every
  configuration, and the Debug-only script is gone. `check.sh xcode` and `check.sh release` require exactly those three
  modes and that identifier. `check.sh release` requires every relay marker in the binary and still fails every other
  debug marker and post-quantum's debug default. The four marker lines now end "in this build". The defaults key
  `debug.spool.relays` keeps its name, so a lab phone's list survives.
- **Before external testers.** The privacy policy and `SECURITY.md` must say who runs `public-1`, that relays are opt-in
  and carry DMs alone, and that the relay can tell which two phones share a conversation, since both members subscribe
  the same scope id. They must also say how long it keeps sealed copies and addresses, and that the background refresh
  connects while Knit is closed. A Release build has no bridge and logs warnings alone, so the trials before the external
  group read the OS and the Pixel: the update relaunch over build 10, the gate closed, and the gate open with a drain and
  a natural refresh. G3a's owed expiry, cold refresh launch and refresh before first unlock run on a Debug build with
  `-blind on`, where Knit's own lines exist.
- **Left for the store.** The thread header's "Messages travel through phones in between", which says nothing of relays;
  whether `PrivacyInfo.xcprivacy` declares collected data once `public-1`'s retention is known; the App Privacy label;
  the consent sheet naming the conversation id both phones share, a copy change paired with knit-next; a guard that
  refuses a store submission of a binary holding the relay markers; and `/r` in getknit.app's association file.
- **What keeps it true:** `RelayBuildGateTests` (formerly `SpoolNetIsolationTests`), `check.sh release`, and
  `InternetRelaysTests`' shut gate for a build that carries no relays.

**Amended 2026-12-09 (relays in the store build, at the maintainer's request):** the maintainer approved the plane for the
App Store. They ran the TestFlight trials by hand and saw them pass, the privacy policy now covers the iPhone's relays and
the refresh while Knit is closed, and 1.2.1 build 11, as uploaded from `feat/relay-beta-10`, went to App Review. `main`
took the flip the same day by fast-forward to `1a5f026d`, the same change built on `main`, so `KNIT_RELAYS` is set in every
configuration there and the next store version keeps relays. Relays stay opt-in: `public-1` is seeded with the switch off.
Of the items left for the store above:

- **The privacy manifest and the App Privacy label stay "no data collected"** (the maintainer's reading of Apple's App
  Privacy definitions). Apple counts data as collected when it is stored "in a readable form" past the request.
  `public-1` holds sealed copies it can't open. A connection's source address arrives with its packets rather than as
  data the app sends, and the proxy's fixed-size log of masked addresses is the kind of short operational record a
  messaging service keeps against abuse. Signal's label, read 2026-12-09, declares only a phone number, not linked to
  the user, for a service that also queues sealed messages and surely keeps some such record. A readable field reaching
  `public-1`, or a log that keeps whole addresses or keeps them longer, reopens the label.
- **Left for a later version:** the thread header's "Messages travel through phones in between", the consent sheet naming
  the conversation id both phones share (paired with knit-next) and `/r` in getknit.app's association file. The guard
  against submitting a relay binary is moot.
