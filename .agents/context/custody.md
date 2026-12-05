# Routing, custody and sync

How knit-next floods, deduplicates, carries and back-fills frames at the pinned commit, and the paired change
mirrored ahead of it (ADR 2026-11.3jry). The numbers here are cross-platform law, not tuning knobs. Below the row cap,
if the iPhone bounds its carried set differently from Android, the two never agree on what each is missing. At the
cap stores differ by design, and the shared rounds, memo and back-off are what keep that from re-sending frames at every
exchange. The `blobs-owner` reads it before it writes and the `blobs-reviewer` before it judges
(`.agents/rules/owners.md`).

## Flooding

`MeshRouter.kt` and `SeenSet.kt`, in order, for a frame arriving over a link:

1. **Id shape:** a frame whose id is not the shape its type is minted with is dropped as `NONCANONICAL_ID`, before
   the meter and the seen check: never marked seen, metered or relayed (`FrameId.admits`, `MeshRouter.kt:96-99`;
   knit-next ADR 2026-10.9qr4). This port's door is `Router.admit` (ADR 2026-10.h7xw).
2. **Ingress budget, room posts only:** a burst of 240, then 30 a minute per link (`IngressBudget.kt`). A
   refused post is not marked seen, so it comes back later.
3. **SeenSet:** keyed by `RelayEnvelope.id`, a 10-minute window, LRU of 4096. A repeat is dropped here.
4. **Deliver locally,** if the frame verifies.
5. **Schedule the relay**, under the rules below.

The relay rules:

- wait 0–150 ms of random jitter (injected, so tests can pin it);
- cancel once the frame has been heard from 2 distinct neighbours;
- send to every neighbour except those it was heard from;
- relay only while `hops < min(ttl, 8)`, rewriting `ttl` and `hops` and passing `sig` and `signed`
  verbatim.

Our own frames go out at once and are marked seen. A `relay = false` frame is never flooded. The one
exception is a DM-form chat addressed to a peer we hold a live link to, which we hand on that one hop
(ADR 2026-09.wkbk). A frame that does not verify, or whose type we don't know, is still relayed; it is just
not delivered.

`LinkCrossings` keeps a frame from crossing one Bluetooth link twice. Frames are keyed by the first 8
signature bytes as lowercase hex, or `u:<id>` when unsigned, with a 10-minute window, cleared with the link. Each
link keeps 1024 entries for what we wrote and 1024 for what the link gave us, relayed frames only (a `relay = false`
copy never passed its sender's router), so junk a neighbour sends can evict only its own stamps (ADR 2026-10.f5zs).
Kotlin keeps one memo of 1024 per link.

## Custody

A node carries frames for people who are not in range yet. This is store-and-forward.

- **Entry rule** (`InboundPipeline.kt:319`): `verified && isCustodial && (wire.relay || type == "profile")`.
  A profile served point to point through `keyreq` is custodied. A `relay = false` tick never is. DMs and
  group chat are carried only when encrypted. The block list is never consulted: a block stops a frame at
  delivery only (ADR 2026-10.5wgg, after knit-next's ADR 2026-09.bts9).
- **A group frame is carried only under its own roster** (`ForwardRepository.carriesGroup`, knit-next ADR
  2026-10.7mqm, ADR 2026-10.9e7g). The store refuses a frame naming a group unless `members + departed` derive to the
  group's id and the sender is one of `members`, by bytes. It checks after the byte cap and the two time refusals,
  for every origin, ours included. It is custody's refusal alone: delivery and relay still go through
  `GroupRoster.vet`. A pre-2.3.0 Android frame after a departure lists no `departed`, so custody refuses it while
  delivery takes it.
- **An evicted own profile goes back as the kept bytes** (ADR 2026-11.xfcq, after knit-next ADR 2026-11.khhj). When
  our quota has evicted our current profile's row, the next caller of `ownProfile()` (the start's seed, a link-up's push)
  puts the bytes we kept beside our profile back through `carryOwn`. They go under the same quotas, byte cap and gate as
  any frame of ours, so a full bucket can trim them again at once. Nothing is signed again, and no eviction is taken for
  an edit.
- **Our own frames count too** (ORIGIN_SELF), our profile included, under the same quotas. Android custodies each
  of its own frames before it floods it (`originateWire`, `MeshManager.kt:4016-4031`; knit-next `85baeeb9`, #141), so
  a link raised between the two learns of the frame from the digest exchange. This port's `originate` sends, then
  carries, in one synchronous step behind the engine's actor (ADR 2026-09.gq84), so no link comes up between them.
- **An inbound DM to us is custodied,** then purged by our own cleartext receipt (the self-purge). A sealed receipt,
  ours with the ratchet's switch on toward an author who can read one, purges nothing, ours included: the DM stays in
  our custody, and every carrier's, to its TTL. While our custody holds it, our digest lists it, so no back-fill serves
  it to us, but a copy still reaches us two ways, and each past the router's window earns one more sealed receipt, as
  in Kotlin (`InboundPipeline.kt:1113-1123`). Our quotas may evict it first, and then every holder next to us serves it.
  Or a node that lacks it and links to two holders (a returning phone's or a newcomer's back-fill, or a carrier whose
  quota evicted it) relays the first copy it gets to the other holder before that holder's own copy crosses: a served
  frame floods on (`ForwardSync.kt:14-15`), a serve stamps nothing in the server's seen set, and every node it reaches
  past its router window relays it on, holders included (`MeshEngine.swift:225-237`, `MeshRouter.kt:121-122`). So the
  recipient answers that copy wherever the re-flood finds it, though it still holds the DM.
- **Expiry:** `sentAt + 24 h`, or 6 h for room *chat*. Room receipts, reactions and profiles keep 24 h.
  Frames already dead on arrival, or dated more than 5 minutes ahead, are refused.
- **A byte cap, checked first** (`ForwardRepository.store`, knit-next ADR 2026-10.mqzv, ADR 2026-10.6n48): a frame
  whose `signed` is longer than 61,440 bytes (60 KiB, `maxSignedBytes`) is refused, before every other refusal, for
  every origin. `sig` doesn't count. Exactly the cap is kept. The sweep also deletes every row over the cap, which
  clears rows held from before the upgrade. Those rows are live, so this delete is the one exception to the sweep
  being digest-neutral. Until a node's first sweep after the upgrade, such a row still counts toward its quotas. No
  honest frame either side builds reaches the cap (the sizes are in the ADR), so only a hostile frame is refused. It
  is still delivered and relayed, but never back-filled, and a group or ratchet replay that reads custody never finds
  it.
- **A profile cap, checked second** (ADR 2026-10.r88m, knit-next #234): a profile whose `signed` is longer than 8,192
  bytes (`maxProfileSignedBytes`) is refused, right after the byte cap and before every other refusal, for every
  origin. `sig` doesn't count, exactly the cap is kept, and other types are untouched. A profile over both caps is
  refused as oversize. The sweep also deletes every profile row over the cap, a live delete like the byte cap's. The
  largest honest profile is 949 bytes here and 1,017 on Android.
- **Quotas**, counted over live rows only, applied in this order (`ForwardRepository.insertAndTrim`):
  - 200 per sender
  - 200 per group
  - 200 for the room
  - 1000 overall
- **Eviction order:** the sender, group and room quotas each keep their newest N by `(sentAt ASC, id ASC)`, with
  the ids compared as SQLite BINARY (byte order), and never read the holders below. The 1000 overall evicts one frame
  at a time from the largest sender bucket, recounted after each (`ForwardDao.evictFairest`, knit-next ADR 2026-10.7mqm,
  ADR 2026-10.9e7g): the first by the sender's live count descending, then the frame's holders (capped at
  `spreadMax`, 8) descending, then `sentAt` ascending, then the id's bytes (ADR 2026-11.3jry). Senders count by their
  bytes too. The holders are this node's own carry ledger, read once per write. The frame being written counts the
  peer it came from among its holders, so a frame a full peer serves back ties with the rows the two share and
  evicts itself by `(sentAt, id)`, as it did before. With no holders recorded the order is the old one exactly, and
  two stores below the cap that hold the same frames keep the same ones.
  - **What eviction reads, a peer can read back,** since a digest lists what a store keeps. So nothing in custody
    reads a contact, a sighting or a meeting, and no key joins the order without a security pass (ADR 2026-11.3jry).
  Before `e0cbb842a` the cap took the oldest frame in custody, so five free identities flooding just inside the
  future window evicted every honest frame on every node. A phone on a build from before it still runs that rule, so
  a mixed fleet keeps different sets while the cap binds.
  - **Don't make the room or group trims fair** unless every build moves together. A busy room at its quota is the
    ordinary case, and a fair room trim would split an old node from a new one for good.
  - **What it leaves open:** identities are free, so about 1,000 of them, one frame each, can still wear the honest
    buckets down. So can 200 fresh identities in the room (`IngressBudget` keys on a claimed id), or a member
    flooding their own group. Bounding how fast a link brings in identities is H5, link authentication. The
    byte cap bounds the store at 1,000 × 60 KiB, about 60 MiB, but the replays still read whole rows (paging them
    is knit-next #227 option 3).
- **Staged for the next wire break, and not live** (knit-next `docs/NEXT_WIRE_BREAK.md`). Port neither early:
  - **Item 12** (`8400dd11`): custody for 7 days, with larger quotas, on both platforms in one release. It names
    `CustodyLimits.swift`. The receipt tombstone stays at least the TTL, `PendingInbound`'s 200 follows the per-sender
    quota, everything derived from the TTL moves with it, and a migration restamps `expiresAt` from `sentAt`. The room
    keeps 6 h. Until then, a 7-day node and a 24-hour node never agree on a digest.
  - **Item 11** (`5c7ce27a`): a group's roster, name and photo sealed. The member-only offer it was to drop at that
    break is gone already, with no wire break: both ports offer group frames like room frames (knit-next ADR
    2026-10.hr9f, ADR 2026-10.metv).
- **Early purge:** a cleartext receipt from a DM's recipient removes that DM and tombstones its id for 24 h.
  Sealed receipts purge nothing.
- **A receipt that arrives before its DM vaccinates the DM on arrival** (knit-next ADR 2026-09.adpz, #100). The
  purge needs the DM's recipient, which only the DM names, so every receipt is also remembered as `(ackId,
  acker)` for the tombstone's 24 h, in a set of at most 4096 (`earlyAcks`). A DM that arrives later, whatever its
  origin, is refused and tombstoned if its cleartext `recipientId` is that acker, before it is authenticated. The
  memo is keyed on the acker, so a receipt from anyone else keeps nothing out. It lives in memory, like the
  tombstones, and at start the engine seeds it again from the cleartext receipts custody holds
  (`CustodySync.seedEarlyReceipts`, `MeshEngine.resumeCustody`, ADR 2026-11.adrq's P8d), so a restart does not
  re-admit a DM its recipient's cleartext ✓✓ purged; the tombstones are not seeded, and `admits` tombstones such a DM
  again when it refuses a copy. Android keeps both in memory alone. Two things make this order common. Back-fill serves a third party's mail newest-received first, so a
  receipt goes ahead of an older DM that is not for the asking peer. And a DM's recipient relays it onward like any
  frame, after the jitter, but sends its receipt at once, so its other neighbours hear the receipt first. Before the memo, such a DM was carried to its expiry
  and offered at every exchange to neighbours that refused it: in `iphone-soak` on 2026-09-28 each order left one
  DM behind, and custody never matched (`.agents/context/linux-peer.md`, "What the iPhone's soak showed").

## Sync over a link

- At link-up, and on the 60 s re-offer, each side sends a `DIGEST` record listing every live custody id. The re-offer
  backs off per neighbour: 60 s, doubling to 600 s while our offers draw nothing from it, back to 60 s the moment
  custody keeps a frame from it. A neighbour is due once `now − last offer ≥ interval − 30 s`. The link-up digest is
  never held and counts as an offer. Only the custody digest waits, and the ticks, seeds, key asks and blob steps on the
  same tick keep their own rules (ADR 2026-11.3jry).
- On receiving the peer's `DIGEST`, a node serves the live frames the list omits: at the pin, Android pushes every one
  at once (`ForwardSync.kt:136-163`); after ADR 2026-11.3jry both sides serve them in rounds as the link drains, below. Each
  goes out as a fresh `WireEnvelope` with `ttl = 8` and `hops = 0`, with `sig` and `signed` copied verbatim. Group
  frames go to any peer that lacks them, member or not, as room posts do (knit-next ADR 2026-10.hr9f, `9f53dc34f`).
  A non-member that is never back-filled keeps a smaller bucket for each member, so it holds frames the members
  evicted and serves them back at every exchange.
- **Both answer in rounds as the link drains** (ADR 2026-11.3jry, after ADR 2026-10.f5zs). On Bluetooth a round is
  16,384 bytes as encoded, keys ahead counted. The first pick always goes, and the round stops at the first pick that
  would pass the budget. No clock paces an answer: the first round is cut when the digest arrives, the next as soon as
  the link to that peer holds less than one round unwritten (`MeshTransport.queuedFrameBytes(to:)`: the outbox, plus
  on knit-peer what the BlueZ socket holds, less a streaming file's unwritten records). The engine looks every 100 ms
  while an answer is open or a credit waits. A fixed pace of a round every 2 s came first and was dropped by the
  maintainer's ruling that custody must not cap how fast linked phones sync. The iPhone can't see what CoreBluetooth's
  L2CAP stream holds below the outbox; a device trial put it at about a round (15.9 KB at worst), so it counts its
  outbox alone. knit-peer's socket reading charges about 7.6 times the payload, which makes its line cautious.
  While a file streams to or from the peer, a round carries only the peer's own mail. Each round is cut fresh from `CustodyStore.liveIndex`, which decodes nothing, in four tiers:
  1. profiles, newest received first;
  2. frames whose `recipientId` is the asking peer, oldest `(sentAt, id)` first;
  3. group frames whose own cleartext roster lists the peer, oldest first, read from the roster custody remembered
     when it stored the row (at most 8 members; a larger roster, or a row not classified since a restart, goes to 4);
  4. everything else, newest received first.

  It leaves out the digest's ids, what this answer already released, what arrived from the peer since its digest, the
  memo's ids and whatever crossed the link either way. A release is remembered until a digest at least 20 s after it,
  which forgets it, so a frame lost with the link still up is owed again. An answer keeps the peer's latest digest
  (only the ids we hold) and ends when nothing is left, at link-down, or 120 s after that digest, judged at every look
  before the link is tested. A newer digest replaces the kept one and cuts no round of its own. A peer's digests are
  still metered, a burst of 2 and then one per 30 s. A cut loses under two rounds plus a first pick over the budget,
  and a link that doesn't drain gets nothing more. A newcomer below the cap fills in within one answer, as fast as the
  link writes.
- **The not-kept memo,** on a proven link only (ADR 2026-11.hpmt). An id released to a peer is pending, and not
  released again, until a digest at least 20 s after the release judges it, the link ends, or 600 s pass. A digest that
  lacks it marks it not kept, and it isn't released to that peer for 600 s. A frame addressed to the peer is never
  pending or marked: the answer offers it again at each digest that lacks it, once 20 s have passed since its last
  release, and on a link `LinkCrossings` lets it cross at most once in 10 minutes, unless 1,024 other frames were
  written to that link since. The memo goes at link-down, at most 64 peers are kept, and a linked peer's is never the one
  evicted. On a link that proved nothing, `LinkCrossings` alone keeps a frame from crossing twice in 10 minutes, while it
  remembers the frame: it holds 1,024 writes a link, which a link writing 8 KiB/s makes in about 80 s, so the judging
  delay and the rounds are the bound that always holds. This port's round asks it when the round is cut, so a frame it remembers is never
  released; Android's link drops such a frame after the round released it. Two full stores linked to each other stop
  swapping without end, down to one crossing a frame a lapse; a frame that crosses again at a lapse is
  sometimes kept, which sends that neighbour's re-offer back to 60 s (ADR 2026-11.3jry). One such keep evicts a shared
  row that the peer then serves for the first time, and that row can be kept too, because a hand-off is credited even
  when the full peer evicted the frame on arrival: the peer counts among its holders until a digest from it lacks it.
- **Custody is pushed only in answer to a DIGEST.** A node that sends none gets no back-fill. A node whose digest
  under-reports gets the missing frames again once per 600 s lapse on a proven link, and otherwise once per 10 minutes
  of `LinkCrossings` while the link lasts. An Android build from before ADR 2026-11.3jry still pushes the whole
  difference at once and re-offers every 60 s.
- **A link's writer is first in, first out, on both platforms, but holds at most one digest not yet written**
  (ADR 2026-09.3ch7, knit-next's ADR 2026-09.tjfb). Android queues a back-fill whole; this port queues one round at
  a time. A digest made while an older one still waits takes that one's place, so a slow link writes one current
  digest behind a back-fill, not one per 60 s tick. What the socket already holds goes out as it was: on `hci1` that
  can still be minutes of digests (`.agents/context/linux-peer.md`, "Why the frames were late"). Custody now counts
  it on knit-peer before it cuts a round (`OutboxLevel.belowBytes`), but nothing can take it back. This port's queue
  holds at most 4 MiB per link, and a link whose writes stop for 120 s ends, as on Android (ADR 2026-10.f5zs).

The advert's digest cue is the low 32 bits of an FNV-1a-64 fold (offset `0xCBF29CE484222325`, prime
`0x100000001B3`) over each live id's UTF-8 bytes, XORed across the set. Nothing on BLE reads it, but we
publish it honestly.

## Receipts and ticks

- **Our DM receipt:** type `receipt`, `sentAt = now`, no `recipientId`, `relay = true`, custodied. It is sent
  on a first delivery, and on a repeat only as the 8hn6 ledger allows (ADR 2026-10.2ehy). A repeat's receipt is sealed
  as an answer alone (knit-next `927eeba98`'s `sealAnswer`, ADR 2026-10.5sk9's P9 amendment): during our own
  unanswered reset, or with no session, it is declined, sends no frame, sealed or cleartext, and is held in memory (at
  most 64 ids per author, 4,096 in all), then flushed as ticks of at most twelve ids once an open from that author
  commits while the scopes' generation moved, and at every heal. Meanwhile the DM stays in every custody to its TTL, as
  under a sealed receipt. A relay's copy earns a repeat's receipt only as a proven re-seal (`spool.md`, "No reset
  evidence from a spool"), bounded by the same ledger. With the ratchet's switch on, toward an author whose pinned profile carries
  `CAP_RATCHET` and a bundle, it is instead a sealed `CTL_RECEIPT` chat to the author, flooded and custodied for its
  day like any DM, carrying up to eleven of that author's room ticks; it purges nothing, ours included. A seal the
  facade cannot make sends the cleartext one in its place, and a store that fails sends neither, as Kotlin's throw
  sends neither (phase P5d, `acknowledge` and `sealDmReceipt`, `InboundPipeline.kt:3309-3434`).
- **Room and group ticks:** the cleartext tick is `relay = false`, with no `sentAt` and a fresh id each attempt,
  never custodied, and sent only over a live link. A sealed one is sealed once, with `sentAt` set to now, and every
  send repeats those bytes: over a live link it is `relay = false` and never custodied; escalated, it is originated
  and custodied, as below. A batch or a ride hold that goes over its author's link goes in sealed ticks of at most 64
  ids, since the author applies at most 128 from one tick (knit-next #173, phase P7g). Android sends the cleartext
  tick to a non-ratchet author for up to 24 h, one per link-up. A tick to an author we are quiet toward (someone whose
  phone reached us first, by an add, a group's seed or a tick, on a session we answer and never sealed on, whom we have
  not accepted) is never sealed and never escalated: it goes as the cleartext tick over the author's link (ADR
  2026-12.a4f2).
  The ledger moves a group tick into custody, as one sealed batch, only for an author who can open a sealed one
  (`canSealTickTo`, `MeshManager.kt:2460-2463`; `AckSync.kt`) and whom we are not quiet toward: an iPhone with the
  ratchet's switch on has opened it since P5a. The batch is a DM-form ctl 5 frame that every node carries for 24 h and nothing purges. Ours take the
  sealed form with the ratchet's switch on (phase P5d): P5c ported the ledger that sends it, and P5d's seams seal for
  it.
- **The forged-ack guard:** apply an ack only if the acknowledged message is a room or group message, or if
  the receipt comes from that DM's recipient. At most 128 ids per receipt.
- **There are no read receipts on the wire.** Delivery is the last state a sender sees.

## Key recovery

- **Parking:** a frame from a sender whose key we lack is parked for 2 minutes, at most 512 frames and 4 MiB
  in all, and a carrier's custody quota (200) per sender, so a stranger's whole served backlog parks
  (`PendingInbound.kt`, knit-next ADR 2026-09.9xuu).
- **Serving order:** a digest is answered profiles first, so a newcomer pins each sender's key before that sender's
  chat arrives (`ForwardSync.onDigest`, the same ADR), then the peer's own mail and its groups' frames, then
  everything else newest-received first (ADR 2026-11.3jry).
- **The key ahead of a backlog:** when custody holds no live profile of a sender whose frames the reply
  serves, the reply sends that sender's key first, from the pin store and `relay = false`
  (`ForwardSync.keylessSenders`, knit-next ADR 2026-09.g64k). No key goes to the sender itself, or to a peer
  whose digest lists any of our live frames from that sender: it verified that frame, so it has the key.
- **Asking:** a signed `keyreq` with `relay = false` goes to our neighbours, with a 30-second cooldown.
- **Serving:** a holder answers with the signed profile its pin came from, verbatim and `relay = false`, from
  memory or else from the pin store. Android skips a request for its own id, which is why every node pushes
  its own profile at link-up.
- **The pin store** (`peer_profiles`, this port's schema v2 and knit-next's database v16): each pin keeps the
  signed frame it came from. The newest publish stamp wins, clamped to 5 minutes ahead, and an equal or older
  copy never replaces it. Custody is no substitute. The per-sender quota evicts a chatty sender's profile
  first, since it is their oldest frame, and the TTL takes a departed sender's up to 12 h before their last
  posts. Before the store, a restarted carrier served backlogs nobody could read until they expired, and a
  keyreq for them found nobody to answer it. The rows start empty after an upgrade, so a pin made before one
  gets its proof only when that peer's profile next arrives. The local sweep deletes a proof whose `signed` is
  longer than the profile cap (8,192 bytes, ADR 2026-10.r88m) and keeps the pin, which is then in the state a
  contact card's pin is: no proof to serve until a profile under the cap arrives. The cache in memory holds at
  most 1,024 proofs and refills from the store.
- **`pqkeys` frames** (the `pqxdh` contract, §5; ADR 2026-12.w2fp): never custodial, never in a digest, a custody
  round or `custody-v1.json`, after the `commons` precedent. Every build relays one, and keeps it to serve once it
  passes the cheap checks: the keep set's newest frame of each peer, and a 256 KiB pool for everyone else that evicts
  flood-only strangers first, then peers linked now or on a roster we hold, oldest first, all within 2 MiB
  (`PqKeysPool`, `pqkeys_frames`).
  - **Wants.** With post-quantum on, a phone wants a peer's frame when the peer is in its keep set (accepted, never
    blocked), its pinned profile carries `CAP_PQ` (the sticky `pqCapable`), and the pin columns say it holds none, one
    below the `pqv`, or one older than 28 days; a `pqv` more than 5 minutes ahead waits. The table (`PqKeyWants`) is
    apart from the profile wants: 64 wants, 16 of them for strangers (a refused classical init's one want, revision 8,
    never for a blocked peer). A full table refuses and evicts nothing. A want lasts 30 minutes, which only a raise
    renews, and ends sooner at a pin or once none of its reasons holds (a block, an un-accept, a group left).
  - **Asks.** The first waits 30 s for the flood, the next a cooldown doubling from 30 s to 15 minutes. The author is
    asked while linked; after two asks, or at once when it is unlinked, each ask adds one `CAP_PQ` neighbour, keep-set
    ones first, never a blocked one. The ask is a `keyreq` with `nodeIds` empty and at most 32 `pq` wants.
  - **Answers.** Any build answers from what it holds, the author for its own id, and an asker outside its keep set
    (or on an unproven link) for the holder's own id alone (revisions 10 and 12). It answers only at the version asked
    or above, byte for byte and `relay = false`, and never forwards or remembers an ask, within a 40 KiB bucket
    refilling 1 KiB/s per keep-set asker and one such bucket all other askers share (`PqKeyAnswerBudget`).
  - **The first meeting.** A flood that arrives before its sender's profile pins is dropped, and for the same 10-minute
    seen window the answer to the ask that follows is held three ways: the holder's `crossed` check in `onPqRequest`,
    `LinkManager.send`'s crossing memo, and the asker's own seen set. The pin then lands at the first ask after the
    window, about 17 minutes in, inside the want's life. A narrower fix waits on a Bluetooth review (ADR 2026-12.w2fp).

## Profiles

- **The id is derived from the publish stamp:** `profile-<nodeId>-<publishedAt>`, with `sentAt` equal to the
  stamp.
- **`version` is the edit clock.** An edit sets `version = max(now, previous + 1)` and a fresh stamp, then
  floods. Every 12 h the profile is republished with a fresh stamp and the same version, which keeps it
  inside the 24-hour custody window.
- **Sign once per stamp and reuse the bytes** (ADR 2026-09.qztx), across restarts too: the frame is kept outside custody
  (knit-next ADR 2026-11.khhj; ADR 2026-11.xfcq).
- **On receipt:**
  - pin only when the key derives to `senderId`, and never pin our own;
  - refuse a different key for a pinned id;
  - take presentation fields last-writer-wins on `version ?: sentAt`, clamped to now plus 5 minutes;
  - clamp the name to 32 and the status to 100 UTF-16 units.

## In this port

- **Where it lives:** the router is `KnitMesh/Router/Router.swift`, and the custody rules are
  `KnitStore/Custody/CustodyRules.swift`, which every store applies, with the holders it reads at the cap passed in
  as a `CustodyCarry`. `KnitMesh/Custody/CustodySync.swift` decides what to carry, and `CustodySync+Rounds.swift`
  what each round serves. `CarryLedger` keeps the holders, the rosters and the not-kept memo, `CustodyAnswers` each
  peer's answer, and `ReofferBackoff` each neighbour's re-offer, all in memory (ADR 2026-11.3jry). `KnitMesh/Receipts/`
  owes the room and group ticks: `AckSync` and its holds, its seams in `TickSealing`, and the engine's wiring in
  `MeshEngine+Ticks.swift`. The seams' seals and the
  sealed DM receipt are the ratchet's, in `KnitMesh/Ratchet/MeshEngine+RatchetReceipts.swift`. `KnitMesh/Recovery/`
  holds key requests and parked frames (ADR 2026-09.p6nb), and the `pqkeys` wants and answers (`PqKeyWants`,
  `PqKeyAnswerBudget`, `KeyExchange.onPqRequest`), wired in `Engine/MeshEngine+PqKeyWants.swift` (ADR 2026-12.w2fp).
- **Two stores apply them:** `MemoryCustodyStore` for the Linux peer and the tests, and `SQLCustodyStore`
  (`KnitStoreSQL`) for the app. Both run `CustodyRules` over their live rows and the same `CustodyStoreTests`
  (ADR 2026-09.nyya), and both replay knit-next's `vectors/custody-v1.json` (`CustodyVectorTests`).
- **Both admit a frame through `CustodyRules.admission`:** over the byte cap, then a profile over its cap
  (`isOversizeProfile`, which the memory sweep runs too), then dead on arrival, then past the
  future window, then the group gate (`carriesGroup`, which reads `GroupId.derive`, so `KnitStore` depends on
  `KnitCrypto`). `store` answers a `CustodyStoreResult`, with three fields:
  - `held`: the frame is in custody after its own write, Android's `kept` and the vector's;
  - `changed`: the frame went in or any row went out;
  - the `CustodyRefusal`, if refused.

  `CustodySync.carry` returns `changed`, which bumps the advert's digest cue. One write can evict an older frame and
  then the new one, so "held" alone would leave the cue stale. A roster refusal is counted (`groupCustodyRefused` in
  `stats`, Android's name) and logged as `custody refused <id> from <sender>: roster of <group> is not its own`. A
  byte-cap refusal is counted as `custodyOversizeRefused` (in `stats` too, Android's name) and logged
  with the id, the type and the byte count. The roster counter doesn't move for a frame that is both. A profile-cap
  refusal is counted in `CustodySync.profileOversizeRefusedCount` and logged with the id and the byte count; the engine
  adds its door's count for `profileOversizeRefused`. The engine reads the cap from `CustodyStore.limits`, so the two
  never differ.
- **Ids compare by their bytes** (`ExactKey`), never by Swift's `String` equality (ADR 2026-09.jc2x). That
  includes the sender and group buckets and the ids an eviction removes. The SQL store keeps every id as a
  UTF-8 `BLOB`, which SQLite orders exactly as BINARY orders text, and reads it back with every byte. Before
  2026-10-16 it dropped a leading U+FEFF: our digest listed such a frame without it, a crafted id could stand in for
  the real frame it then named, and the quota's eviction missed the row (ADR 2026-09.jc2x, amended).
- **Android drops that mark,** a custody difference this port keeps on purpose (knit-next #178). knit-next binds ids
  as UTF-16, and SQLite drops a leading U+FEFF there (and byte-swaps the rest after a leading U+FFFE), so on Android
  such an id is one row with its unmarked twin, and its digest lists it unmarked. Dropping it here would port the
  collision. Both platforms now refuse such ids at the door instead (`FrameId.admits`, ADR 2026-10.h7xw), so no new
  row takes one. A row stored before that gate is still served to Android neighbours, which refuse it, at every
  exchange until it expires (24 h at most, 6 h for a room post).
- **The early-receipt memo** is `CustodySync`'s `earlyReceipts`, counted in the `status` footprint as
  `earlyReceipts`. knit-next checks it again after the custody write, for a receipt handled on another dispatcher
  meanwhile; the engine here is synchronous (ADR 2026-09.gq84), so it checks once.
- **Where the iPhone otherwise differs from Android, all of it delivery-side, none of it custody:**
  - a cleartext DM or group message is dropped, not shown;
  - a `blobreq` is never flooded, even one marked `relay = true`, where an Android build before knit-next
    `link-hello-proof` would flood it. Both platforms now take every blob-control type, `blobreq` included, only
    from the neighbour whose link carried it, under that neighbour's id, and drop any other as
    `blobControlNotFromLink` (Android's `BLOB_CONTROL_NOT_FROM_LINK`). A taken one is answered or asked onward as
    Android's `BlobExchange` does (ADR 2026-10.ym9y, amended 2026-11-01);
  - receipts and ticks take the sealed form toward an author who can read one, as Android's do (phase P5d; on by
    default since the flip, ADR 2026-10.b4yk); with the switch off (a Debug build's `-ratchet off`, knit-peer's
    `--no-ratchet`) every receipt and tick, room or group, is cleartext, a ratchet DM's receipt included;
  - an owed tick, sealed or cleartext, goes only over a live link, at link-up, the 60 s re-offer or the heal. Kotlin's
    best-effort re-sends between, on a doubling back-off, ride the fast plane, and a room tick's ride deadline routes
    only to the spool or the fast plane, so a due ride waits for a link or a carrier (ADR 2026-10.5sk9's P5c amendment);
  - with the ratchet's switch on, a DM ratchet frame to us whose store unit failed is opened again at the next sweep
    from the copy that failed, kept in memory, since custody keeps the first bytes stored under an id and a peer's
    re-seal reuses its id; the copy goes once any copy of its id commits, or once the frame's row exists, read inside
    a store unit, so a failed read keeps it; a first verdict's id is let past the router's dedup once, for a copy a
    neighbour's back-fill brings first (ADR 2026-10.5sk9's P5a amendment);
  - at start, every custodied ratchet DM to us with no row is opened again, where Android leaves such a frame to
    expire, and only to deliver it: a failure is counted under its reason, never toward a reset, and lets nothing past
    the router; a ctl frame from the era the pair holds drops as `DUPLICATE`, and one from an era it has since left can
    open again under that era's draining root for as long as custody keeps it, where a reaction or a profile applies
    nothing.
- **A blob stays while a live frame our custody carries names it,** whoever sent the frame: the hash a `chat` frame
  carries in the clear, a room post's photo, a sealed message's beside its seal, or a sealed profile's photo
  (`MeshEngine.carriedBlobs`, ADR 2026-10.5sk9's P7c amendment). It is Kotlin's `forward.countByAttachmentHash`
  (`BlobRepository.kt:128-141`), decoded on demand where Kotlin keeps a column. So a photo of ours that our sealed profiles
  still name is held and served for their day after it changes, and so, whatever our switch, is a peer's replaced photo that
  its sealed profiles we carry still name. Once the last such frame leaves, the next 600 s sweep or start removes it
  (ADR 2026-10.7kxj). Such a blob counts toward the 128 MiB an asker's echoes may hold here.
  A room post whose type the room refuses, or a stranger's room photo past the bound, names nothing (ADR 2026-10.vzem).
  Retention trims request threads and the room as Android does, and tombstones a trimmed row by id alone while a carrier
  could still re-serve it (ADR 2026-10.s64c). Custody, the carry gate and the digest read none of it.
  This port pulls no carried frame's photo (ADR 2026-10.ym9y), so it only keeps bytes it already holds. Delivery-side:
  custody's carry, quotas and digest read nothing of it.
- **Our own ratchet DM is custodied inside its send unit,** with the switch on (ADR 2026-10.5sk9, phase P5b): the seal,
  the cleared wait and our custody's copy commit together, before the frame goes on the air, which is Android's order
  too (`originateWire`, custody first). A re-seal after a peer's reset flies live and is carried only where custody holds
  no bytes under its id, so custody keeps the first bytes stored under an id here as on Android (`ForwardSync.kt:75`).
  A re-seal reaches only the nodes it meets live whose router has not seen its id within ten minutes. The reopen is
  the failing peer's alone (its guard, ADR 2026-11.em74, keeps the id unmarked until a copy opens), a relay that carried the original inside that window drops it, and every custody, the
  peer's included, keeps only the original, as in Kotlin. So the ids still unacked are sealed once more about 11 minutes
  later (phase P7f, knit-next ADR 2026-10.dmgw), which reaches a peer two hops away that the first pass missed
  (`RatchetResealReachTests`); custody still carries only the originals. The unit's one write in memory, a tombstone
  `CustodySync.admits` may set, is idempotent (`StoreTransactor`'s contract), so custody's copy stays in the unit.
- **Group messages carried before groups showed** are delivered at start-up: the engine replays each live
  group `chat` in custody from someone else that has no message row, oldest first, as Android's
  `replayCustodiedGroupFrames` does (`MeshEngine+GroupRatchetInbound.swift`, ADR 2026-09.n393). One already delivered
  is skipped, so it is not ticked again; its row is read in a store unit of its own, and a read that fails skips the
  frame until the next replay. Since ADR 2026-10.5sk9's phase P7a the same pass takes our custodied `groupleave` and
  `groupupdate` frames from others too, where Android's reads group chat alone: one whose roster unit failed is in our
  custody and our digest, so nobody serves it to us again, and only this replay applies it. Applied already, it changes
  nothing and counts nothing. The replay still reads custody and writes nothing to it, and custody, the digest and
  `isCarriable` read no roster.
- **With the ratchet's switch on, the same replay runs twice more** (ADR 2026-10.5sk9, phase P6a2): every hour, as the
  net under the rest (`replayUndeliveredGroupCustody`, `MeshManager.kt:1324`), and at once for one sender's frames in one
  group once that sender's seed is adopted. A group frame that came before its seed is in our custody and our digest, so
  no neighbour serves it again; only these open it. At a group's first sight the ratchet DMs our custody holds from its
  roster open again too, a seed whose park died with the process among them (`replayCustodiedSeedDms`,
  `MeshManager.kt:2181-2216`). Each replay goes past the router, reads custody and writes nothing to it. Custody never
  reads group-ratchet state: a group frame's `NO_KEY`, `AEAD_FAIL`, `BAD_HEADER` or failed unit changes what we deliver,
  never what we carry, and a seed's ack and a key request are ordinary sealed DMs that purge nothing.
- **Our own group form** (ADR 2026-10.5sk9, phase P6b): each seed DM, and the group frame it goes ahead of, is signed
  once and taken into our own custody inside the send's store unit, then flooded once the unit commits, seeds first. A
  seed DM is an ordinary sealed DM, custodied and carried like any other. It never makes a row and is never
  acknowledged, so it purges nothing and every custody keeps it to its TTL. The seed outbox, not custody, records what a
  member holds. A seed the member never acknowledged is sealed again under a fresh id at a link-up, a re-offer, their
  profile, their reset or their key request, floored at 15 minutes per group, member and pairwise root. We hold our own
  re-sends toward a member we are quiet toward (ADR 2026-12.a4f2). A member quiet toward us never acknowledges, so each
  unacked re-send doubles the floor, up to 8 h: linked all day, about 8 custodied copies in the first day per group and
  quiet member, then 3 a day, each counting against our own sender quota (ADR 2026-12.a4f2). A send unit that fails
  writes no custody row and sends nothing.
