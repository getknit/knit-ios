---
id: "2026-11.ra3t"
slug: the-iphone-shows-and-sets
title: "The iPhone shows and sets a group's photo as Android does"
date: 2026-11-23
topics: [groups, blobs, app]
---

# ADR 2026-11.ra3t — The iPhone shows and sets a group's photo as Android does

Status: Accepted (2026-11-23)

**Context:** Knit for Android lets any member set a group's photo from Group info, and every member then draws it in
place of the member cluster. On the iPhone, a group's `photoHash` and `photoUpdatedAt` arrived and won last-writer-wins
(`GroupRoster.photoWins`, ADR 2026-09.n393), and every frame we sent repeated them. But nothing fetched, kept, showed or
set the photo. ADR 2026-10.nh55 item 3 had planned "shown, never set". On 2026-11-23 the maintainer asked for both
halves, in every build, with no way to remove a photo, since Android has none.

What Android does, read at the pin `f018bc8ce`, which holds #282 (`905aa6370`), and knit-next ADRs 2026-09.nxcq,
2026-11.qu98, 2026-10.9rh6 and 2026-09.gdhp:

- **The photo.** It is a key-less 256-pixel JPEG at quality 90, its metadata stripped by the profile photo's codec, and
  named by its SHA-256. It is pulled one hop at a time and never pushed. Its hash and its own clock ride in the clear on
  every group frame's `GroupInfo`. A missing hash means "no change", never "clear".
- **Two hashes per row.** `photoHash` is the photo the group decided on. It is taken at once and goes on the wire.
  `photoShownHash` is the photo that is drawn, and it follows the decided photo once the bytes are here.
- **Setting.** Any member may set one. The pick is screened whatever the Content filtering toggle says, stored,
  decided and shown at once, and announced with an empty-payload `groupupdate`. The setter writes no line.
- **Fetching.** A group's photo is fetched under the 1 MiB face ceiling, and only once the group is accepted. The
  deciding frame's sender counts toward acceptance. The row is the durable want, asked again at start, at link-up and
  every 60 s.
- **The line.** `gphoto:<gid>:<hash>`, kind 5, empty body. It is written on any change to an existing row's decided
  photo, none to a photo included, and never at first sight. It carries the frame's clamped `sentAt`, is credited to
  the frame's sender, and is upserted.

**Decision:** port all of it, at parity on the air. The design pass found six blocking gaps where copying Android
literally would harm the iPhone (crypto, blobs and security reviewers, 2026-11-23). Where this port differs, the
difference is local state only: no wire byte, no custody rule and nothing paired.

1. **Schema v28 (`v28-group-photo-shown`) adds `photoShownHash`, backfilled NULL.** Android's v18 copied `photoHash`
   into it. This phone has never held a group photo's bytes, so a NULL makes every decided photo it never pulled read
   "decided, not shown", and the first re-arm fetches each one.
2. **A group's photo is named only for an accepted group we have not left, within the ceiling.** Android keeps a photo
   any group row names (`countByPhotoHash`), left groups included, and shows bytes it holds. The iPhone has an echo
   budget and a sweep that Android lacks (ADR 2026-10.7kxj), and being named exempts a blob from both. Naming a
   stranger's group's photo would let anyone who lists us in a group pin a file of up to 8 MiB for good, and draw their
   picture in Requests before the user accepted (ADR 2026-10.vzem).

   So `blobsTheRowsName` names a group's decided and shown photos under three conditions: the group is one that
   `conversationsNamed` accepts, it was not left, and the hash passes `peerPhotoNamesBlob`'s rule. The shown photo
   moves to the decided one only for an accepted group whose bytes pass `isAdoptablePhoto`; otherwise the photo is
   declined as a profile photo would be (ADR 2026-10.r88m). This also stops a blob over 1 MiB, held because a message
   or an echo named it, from being drawn as a face.

   The deciding frame's sender counts toward acceptance for the fetch alone, as Android's `settleGroupPhotoBlobs` counts
   it, and only for the frame that moved the decision; a frame that repeats it reads the stored rows. The shown photo
   reads the stored rows' acceptance, the same test as the naming, so a photo shown is always a photo named. A contact's
   group where nobody has posted yet fetches its photo at once and shows it once a post or the user's accept makes the
   group accepted, fetching it again then if the sweep took the unnamed bytes meanwhile. The re-arm asks for an accepted
   group's decided photo whenever its bytes are missing, even when it equals the shown one, since a request's bytes may
   have been swept before the accept. Kotlin asks only while the two differ. Withdrawing a blocked peer's photo, or a
   room photo past the strangers' bound, spares a hash an accepted group decides, so the group's want is not cancelled
   and asked again every 60 s.
3. **A group's photo follows the 1 MiB face ceiling,** as Android's #282 does. This replaces ADR 2026-10.r88m's
   "group photos keep their ceilings".
4. **Screening is done when the photo is drawn,** as for every other face (ADR 2026-10.rpmq). A flagged group photo
   draws as the member cluster. Android keeps showing the previous photo and records the verdict in the mesh layer,
   but this port's classifier lives in the app, out of the mesh's reach. The two differ only with filtering on and an
   explicit photo.
5. **A `photoHash` that is not a `BlobHash`** (64 lowercase hex characters) is stored and repeated, since the roster
   carries it. It is never wanted, never shown and never given a line, and the control lines print it only as a
   `BlobHash`.
6. **The line is never written when its sender is us,** since a notice credited to us would make the thread read as
   ours and accept it (`conversations(authoredBy:)`). It is never written for a non-`BlobHash` either. A photo line
   counts as the member acting, in `GroupRoster.actedAfter` and `MessageRetention.anchors` together, the way a rename
   does. Kotlin has no such rule, because it replays no leave.
7. **Setting is one store unit.** `setGroupPhoto` inserts the blob, checks that it is held, and saves the row in one
   `atomically` unit. Only once that unit commits does it send the `groupupdate`, release the photos the row stopped
   naming and tell the app. A failed unit leaves the old photo decided and nothing on the air. Copying `renameGroup`'s
   save-then-send would let a member decide a photo nobody holds.
8. **Our set's clock is `max(now, held + 1)`.** Kotlin stamps `now`, so a photo set by a member whose clock runs up to
   five minutes fast outlasts ours at every receiver. `setGroupPhoto` also does nothing for the hash already decided,
   refuses a group that is still a request (so the photo we set is always named), and refuses bytes over 1 MiB or not
   a JPEG.
9. **The echo gate is unchanged.** Android declines to echo a request group's photo (HELD) and caps an echo for an
   accepted group's photo at 1 MiB (PHOTO). Here a neighbour's ask for a group's photo is echoed as any attachment
   is, under the 8 MiB ceiling and charged to the echo budget. That treats requests the way ADR 2026-10.vzem does, by
   budget alone.
10. **No spool upload.** The iPhone's spool carries text DMs alone (ADR 2026-11.adrq).
11. **The cropper publishes when its button is pressed,** as Android's does. Group info has no Save, so the button
    says that it sets the photo.

**Consequences / limits:**

- **A group's photo is not private.** Any phone that relays a group's frames can read its hash and fetch its bytes, as
  it can its name and member list. `SECURITY.md` and `crypto.md` say so.
- **The line can credit the wrong member.** A member who repeats a new photo before the setter's own frame arrives is
  named as the one who changed it. A rename line has the same gap, on both platforms. A follow-up issue fixes it, and a
  second follow-up tightens who may change the photo.
- **A frame replayed from custody can re-clamp a fast photo clock** and win at a later start. For honest clocks the
  margin is at most five minutes, and the gap predates this change (ADR 2026-10.5sk9, P7a).
- **The first pass after the upgrade** asks once for each accepted group's photo, at most 1 MiB each, behind every
  message photo's want.
- **The trap for the next person:** a renderer must read `photoShownHash` and a sender must send `photoHash`, as in
  knit-next ADR 2026-09.nxcq. Naming or showing a group's photo without the acceptance test reopens the stranger's
  pin.
- **Kept true by:**
  - `GroupRosterTests`, `GroupStoreTests` and `SchemaTests` for v28;
  - `MeshEngineGroupTests`' set cases, the fail-closed unit included;
  - a two-engine test in which one engine sets the photo and the other decides it and writes the line;
  - the stranger-group tests: an unasked push is refused, an echoed copy is charged and swept, and Requests draws the
    cluster;
  - the over-ceiling test;
  - `scripts/interop.py iphone-group-photo`.

**Amended 2026-11-26, by ADR 2026-11.pxma (knit-ios #62):** the second follow-up above has landed. A member who left
changes neither the photo nor the name until a frame of their own brings them back. The first follow-up, the line
crediting the frame's sender rather than the photo's setter, is still open.
