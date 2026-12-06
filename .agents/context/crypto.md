# Identity and end-to-end crypto

How knit-next derives identities and seals DMs at the pinned commit, and how this port follows it (ADR router:
`.agents/memory/decisions.md`). Since the flip it seals with the ratchet (v2, v3 and the group form) toward
every peer whose profile carries it, and v1 toward the rest (ADR 2026-10.b4yk). The ratchet's switch is on by default;
a Debug build's `-ratchet off` and knit-peer's `--no-ratchet` turn it off. The last section is its reference (ADR
2026-10.5sk9). Post-quantum roots a DM session in ML-KEM-1024 as well, between two phones that carry it, any iPhone among them
on iOS 26 or later. It is on by default in Debug builds and knit-peer, off by default in Release builds until a later
order turns them on (revision 43), and stays off below iOS 26 (ADR 2026-12.w2fp; "Post-quantum keys and the lock"). The
`crypto-owner` reads it before it writes and the `crypto-reviewer` before it judges (`.agents/rules/owners.md`).

## Keys

- **X25519 identity key** (`hpkePub`): v1 HPKE, and later the X3DH identity key.
- **Ed25519 signing key** (`sigPub`): every frame signature, and the signed prekey's signature.
- **Signed prekey:** the ratchet's only; it rides `ProfileContent.prekey`. This port publishes none while the
  ratchet's switch is off ("The ratchet", below).
- **ML-KEM-1024 prekey and ML-DSA-87 identity key:** post-quantum's, carried on a `pqkeys` frame, never the profile
  ("Post-quantum keys and the lock", below).

Android keeps the private keys in a file wrapped by AndroidKeyStore, outside the database, so a database
wipe keeps the identity. On iOS they live in the Keychain as `…AfterFirstUnlockThisDeviceOnly`.

## The public key bundle

The wire form, and the pinned form, is standard padded base64 (112 characters) of this exact 84-byte
definite-length CBOR map, `sigPub` first:

```text
A2 66 "sigPub" 58 20 <32 bytes>  67 "hpkePub" 58 20 <32 bytes>
```

It rides `ProfileContent.pubKey`. A peer pins it verbatim, and once pinned it never changes: a different
key for a known node id is refused. Contact cards rebuild the bundle from raw keys, so our encoding must be
byte-identical or a card import fails its id check.

## Node id

```text
nodeId = base32lower_nopad( SHA-256( UTF-8("knit-node-id-v2:" + bundleBase64) )[0..<16] )
```

That is 128 bits in 26 characters of `[a-z2-7]` (RFC 4648 alphabet, lowercase). The hash input is the
base64 text, not the key bytes. The last character is always one of `a e i m q u y 4`, because two
padding bits are zero; a canonical id is one that round-trips. The advert carries the raw 16 bytes.

Goldens: `NodeIdTest` pins `derive("android-id-123") = ffbbh6thbepahqxsv2gqog45m4` and
`derive("") = wnuon3pfxkl6auzh2ngvinfc3i` (arbitrary seed strings). `GoldenVectorTest`'s bundle probe gives
`cswad43wmlont27jr4tyvu63i4`. The contact-card identity (Ed25519 seed `bytes(32, 1)`, X25519 scalar
`bytes(32, 2)`) gives `4cgq2pnhh6p3j3afwsue3chrpi`.

## Signatures

Ed25519 over the `signed` bytes, 64 bytes, no prefix. CryptoKit on Apple platforms randomizes Ed25519
signatures, and swift-crypto on Linux does not. Both verify anywhere, but two consequences follow:

- **Tests verify signatures and never compare them.** A byte comparison passes on Linux and fails on the
  Mac runner.
- **Each frame id is signed exactly once and its bytes are stored.** Re-signing makes a second, different
  set of bytes for the same id, and knit-next's custody treats a frame id as one set of bytes. The ratchet's
  re-seal after a peer's reset is the one exception: it flies live under the original id and never replaces
  custodied bytes (ADR 2026-09.2ved, amended).

## v1 DM sealing

This is what `MessageCrypto.kt` does, and what Android uses toward any peer whose profile lacks
`CAP_RATCHET`.

```text
header = UTF-8("{id}|{senderId}|{sentAt}|{thread}")     thread = the recipient's node id for a DM
K  = 32 random bytes;  iv = 12 random bytes
ct = AES-256-GCM(key K, nonce iv, aad header, plaintext CBOR(MessageContent))   → ciphertext ‖ tag16
wk = HPKE base mode, DHKEM(X25519, HKDF-SHA256) / HKDF-SHA256 / AES-256-GCM,
     recipient hpkePub, info = header, aad = empty, plaintext K                 → enc32 ‖ ct48 (80 bytes)
EncEnvelope { nonce: iv, ct, keys: [{ to: recipientId, wk }] }   (v omitted; keys sorted by `to`)
```

- **Opening** reverses it: find `keys[].to == me`, unwrap K with HPKE, then open the body with the header
  as AAD, decode `MessageContent`, and drop it if its `v > 1`.
- **CryptoKit returns** `AES.GCM.SealedBox` with ciphertext and tag split; the wire wants them joined.
- **The plaintext is named CBOR:** `{"body":"hi"}` is `A1 64 626F6479 62 6869`. `body` is always present.
- **A message with a non-nil `ctl` is machinery.** It is never rendered, notified or acknowledged.
- **Without the recipient's bundle** (no profile yet), a DM waits locally as `pendingKey` and is sealed
  when the profile pins.
- **Android never wraps ctl payloads in v1.** Toward a v1 peer it sends cleartext `receipt` and `reaction`
  frames instead, so the MVP must accept those.

v1 has no forward secrecy: the same static keys open every message a peer ever sent us. Since the flip (ADR
2026-10.5sk9's P8 amendment) this port takes v1 only toward a peer whose profile carries no ratchet, and in a group
with such a member.

## v1 group sealing and the group id

A v1 group message is sealed the way a DM is, to several people at once (`MeshManager.kt:1159-1179`).
Android seals a group's message with v1 unless every other member's profile carries `CAP_RATCHET` and a
prekey. Every group with an iPhone in it was v1 until the ratchet's flip (ADR 2026-09.n393, ADR 2026-10.b4yk), and one
with an iPhone whose switch is off still is.

```text
header = UTF-8("{id}|{senderId}|{sentAt}|{groupId}")
keys   = one wk per member of the effective roster with a pinned bundle, the sender excepted; sorted by `to`
```

- **The frame** is a `chat` with `relay = true`, no `recipientId`, the roster in the cleartext `group`, and
  `ChatContent{enc}` (`MeshManager.kt:1933-1952`). The body key, the nonce and the wraps work as a DM's do.
- **A member whose key the sender lacks is skipped.** The iPhone also sends a `keyreq` for them. When no
  member has a key yet, the message waits as `pendingKey`, as a DM does; Android stores it as sent and
  never sends it.
- **The sender wraps nothing to itself,** so after a wipe it cannot open its own group messages again.
- **The group id** names the founding set: the members and the departed, the creator among them
  (`Conversations.kt:161`, `groupIdFor`).

  ```text
  canonical = sortedDistinct(members + departed).joined(",")
  groupId   = "g-" + lowercase_hex( SHA-256( UTF-8("knit-group-id-v1:" + canonical) )[0..<12] )
  ```

  Kotlin's `toSortedSet()` sorts in Java `String` order, by UTF-16 code unit, and drops exact duplicates.
  Swift's `String` order and `==` both differ (ADR 2026-09.jc2x), so `GroupId.derive` compares `utf16`.
- **Goldens,** computed in Python from the Kotlin until A5 puts them in `keyed-v1.json`: `[alice, bob,
  carol]` gives `g-0fcb434512afea55af84f0a5`, and `[a, b]` gives `g-0aaf7d9b49f9210774ddcf1d`.
  `[U+FF61, U+1F600]` gives `g-54465e508ab811be30a4eb91`, where scalar order would give
  `g-786c8e7cddfe4cc9ea05e679`.
- **The name, the roster and the photo are not sealed.** Relays read all three: a group's photo is a key-less blob
  that any phone holding the frame can ask for by the hash its roster carries (ADR 2026-11.ra3t). A group message's ticks travel in the clear, as a
  room post's do, toward an author without the ratchet; toward one with it they go as a sealed `CTL_RECEIPT`, even in
  a v1 group (phase P5d, below).

## A photo in a DM or a group

A photo is sealed on its own, and the message carries the key (`AttachmentCrypto.kt`, ADR 2026-10.6cas).

```text
K  = 32 random bytes;  iv = 12 random bytes            a fresh pair for every photo sent
blob = iv ‖ AES-256-GCM(key K, nonce iv, aad empty, plaintext photo) ‖ tag16
hash = lowercase hex SHA-256(blob)                       the name the blob is stored, asked for and served by
MessageContent { body, attachmentHash: hash, attachmentMime, attachmentKey: base64(K) }   sealed as above
ChatContent { enc, attachmentHash: hash }                the hash alone in the clear, for a carrier to pull
```

- **Opening** takes the key from the opened message: split off the 12-byte nonce and the 16-byte tag, and
  open. A wrong key, a bad tag or a blob shorter than 28 bytes opens nothing, as Android answers null.
- **A photo is sealed once,** on both phones (knit-next ADR 2026-10.mptm, ADR 2026-10.f3mv). Sent again, it goes
  under the hash and key it arrived with, so one blob and key may recur across messages and a carrier can see that
  two frames carry one file. A fresh key is drawn only for a picture this phone has not held. The plaintext's
  SHA-256 is kept beside a sealed row (`attachmentPlainHash`, local only), and a key-less frame naming it, from
  someone party to the conversation that copy came through, is held from our own copy rather than pulled. A JPEG
  saved to Photos also gets a name for its bytes without EXIF (`attachmentExiflessHash`), which only a pick ever
  reads, so no frame or `blobreq` can test what we hold by it.
- **The key and the nonce come from the system's generator,** never the injected one, as a message's do.
- **A room post's photo is not sealed:** its blob is the photo, and its hash is the photo's. A sealed DM or group
  message may name such a photo too, with no `attachmentKey`: a room picture Android forwards under its own hash
  (knit-next ADR 2026-10.mptm), and so does this port's. A null key has always meant a plaintext blob, and this
  port shows it as one (`MeshEnginePhotoTests.aSealedMessageMayNameAPhotoWithNoKeyWhichIsThePlaintextBlob`).
- **The goldens:** `AttachmentCryptoTests` pins a blob and its hash at a fixed key and nonce, computed with
  the port itself and checked against Python's `cryptography`, until A7 adds one to `keyed-v1.json`.

## Safety number

```text
digest = SHA-256( UTF-8( sorted(["<idA>|<bundleA>", "<idB>|<bundleB>"]).joined(separator: "\u{0}") ) )
number = digest as 8 big-endian UInt32 values, each mod 100000, zero-padded to 5 digits, space-separated
```

The separator is a raw NUL byte inside the Kotlin string literal at `SafetyNumber.kt:25`. It reads as
nothing in most editors, and `SafetyNumberTest` pins only the format, so the A2 golden is the only check
that catches a port that gets it wrong.

## Verify code

```text
code = "knit-id:v1:" + nodeId + ":" + bundle      // VerifyPayload.kt; always 150 ASCII bytes
```

Each phone draws its own code as a QR code (zxing, error correction L) on a peer's profile and in Add
contact, and the other phone scans it there. The node id ends at the first `:` after the prefix, and the
bundle is the rest, since standard base64 has no `:`. A profile compares a scanned code with the pinned
bundle's text and writes nothing unless both match (`ProfileDetailsViewModel.kt:439-453`, ADR 2026-10.65xx).
Add contact pins the key from a scan when none has pinned, and marks the person verified (ADR 2026-10.tpr5).
Both scanners also read a signed contact card, which no phone draws as a QR code. knit-next pins no vector
for the code: `VerifyPayloadTests` checks keyed-v1 Alice's, computed from the format.

## Contact card

```text
Signed = { body: bstr, sig: bstr }
Body   = { v: 1, id: str, pk: bstr(64), name?: str, sp?: [str], iat: int }
sig    = Ed25519(IK_sign, "knit/card/v1" ‖ body)
```

`docs/CONTACT_CARD.md` and `mesh/crypto/ContactCard.kt` in knit-next (its ADR 042), ported as `ContactCard`
(ADR 2026-10.tpr5). `pk` is `sigPub ‖ hpkePub`, and the card certifies itself: the id must derive from the
bundle rebuilt from `pk`, so that rebuild must be byte-identical to Android's. The signature covers the body
bytes as received, never a re-encoding. The body leaves out nil, empty and default fields, `iat` 0 included,
in declaration order. A card travels as `https://getknit.app/c#<base64url>`, `knit://c/<base64url>` or the
bare base64url string, found anywhere in pasted text, and the legacy `knit-id` code parses as a card with no
name. The name is clamped to 32 UTF-16 units without splitting a surrogate pair, as knit-next does since
`3d587088`. Nothing reads `iat`, so a card can be replayed and forwarded. The goldens are `ContactCardTest`'s
`fullCard` and `minimalCard`, from the contact-card identity above.

Add contact pins from a card without a profile frame (`MeshEngine.addContact`): from a link it pins, accepts
and asks for the key; from a scan it pins verified and sends nothing. Either way it starts from the stored
row, so a pinned peer's prekey and capabilities survive a re-import, and it releases the frames parked for
that sender, which Kotlin leaves for the profile. A DM sent before the profile arrives goes v1.

## A link's proof of its node id

```text
transcript = "knit/link/v1/proof" ‖ role(1) ‖ u32be(len hD) ‖ hD ‖ u32be(len hR) ‖ hR
role       = 0x01 the signer dialed | 0x02 it answered
PROOF      = sigPub(32) ‖ hpkePub(32) ‖ Ed25519(IK_sign, transcript)          (128 bytes, link record tag 8)
```

The `link-hello-proof` contract (knit-next #232, knit-ios #25), ported as `LinkProof`: each side of a link signs both
HELLO payloads as they crossed, the dialer's first whoever signs, each carrying a 16-byte nonce from
`LinkProof.freshNonce()`, never from the mesh's injected generator. Like a card, the proof certifies itself: the id the
HELLO claimed must derive from the bundle rebuilt from the two keys. `LinkProof.verify` checks the length, then the id,
then the signature, and answers `.length`, `.idMismatch` or `.badSignature`; once the length is right an invalid point
can only fail the signature. Which step refuses a non-canonical key or an S at or past L differs between CryptoKit and
swift-crypto, so no test pins it. The transcript starts `k`, a CBOR text head, so it never reads as a frame's signed
map, and its label shares no prefix with the card's or the signed prekey's.

`CAP_LINK_PROOF` (`0x40000`) rides `Capabilities.local`, so the HELLO and every profile we sign carry it. A peer's
signed profile carrying it makes that peer one every link claiming its id must prove; the row gaining it tells the
transport (`MeshTransport.peerProvesItself`, contract R4). So the bit cannot be taken back by an older frame:

- a peer's stored capabilities are written only from a profile no older than its presentation (`profileRecord`), where
  until then a profile fresh only on the prekey's watermark wrote them;
- at start, a profile whose capabilities differ from those its last publish recorded (`OwnProfile.capabilities`,
  schema v21), or records none, is published again as an edit (`republishIfCapabilitiesChanged`), so every profile we
  signed before is strictly older. A never-edited profile is republished at version 0 instead, as the prekey's is.

### The sealed form

```text
ss    = X25519(own ephemeral, peer's KEY_SHARE)                                (all zeros refused: a low-order point)
kD2R  = HKDF-SHA256(ikm = ss, salt = eD ‖ eR, "knit/link/v1/seal/d2r", 32)      kR2D likewise with ".../r2d"
frame = [0x0B][u32be len][AES-256-GCM(k, 00000000 ‖ u64be(n), aad = the 5 header bytes)]    len 17…65,552
v2    = "knit/link/v2/proof" ‖ role(1) ‖ eD(32) ‖ eR(32) ‖ u32be(len hD) ‖ hD ‖ u32be(len hR) ‖ hR
```

The `link-seal` contract (knit-next #286, knit-next ADR 2026-11.8mhs; knit-ios #51, ADR 2026-11.6zhj, which closes
knit-ios #39 for sealed links), ported as `LinkSeal`. Each side of a link opened in the
sealed form writes a fresh ephemeral X25519 key from the system's generator (`LinkSeal.Ephemeral()`), never the mesh's
injected one, as its first record (`KEY_SHARE`, tag 10). `LinkSeal.derive` takes the ephemeral's private half once,
whatever the outcome, and answers a `Session` or a failed seal (`keyShareLength`, `lowOrderPoint`, `spent`). The dialer
seals with `kD2R` and opens with `kR2D`; the responder the reverse. The counter `n` is implicit and per direction, from
0, so a dropped, replayed, reordered or injected frame fails to open; neither side passes frame 2^48. `LinkSealer` and
`LinkOpener` are `Sendable` classes whose counter advances under `KnitSync`'s `Lock`, so even a shared reference never
seals two frames under one nonce, and the first failure poisons either half for good. On a sealed link the PROOF signs
the v2 transcript (`LinkProof.Form.sealed(shares)`); the form is how the channel opened, never what a HELLO claims, and
a v1 signature never verifies as v2 nor the reverse. Nothing prints a key: the ephemeral, the session and both halves
show only their type name in `description`, `debugDescription` and their mirrors.

`CAP_LINK_SEAL` (`0x100000`) rides `Capabilities.local` beside `CAP_LINK_PROOF`, so the HELLO and every profile we sign
carry it; the profile's copy is informational. The advert carries it as `FLAG_LINK_SEAL` (`0x10`) in its flags byte.

Where the halves live: the link manager keeps the opener on the channel and hands the sealer to the radio, whose shared
`LinkOutbox` seals each entry as it leaves the queue, once per frame, caching the ciphertext across partial writes, so
the digest swap of ADR 2026-09.3ch7 acts on plaintext and the counter follows socket order (`ble-transport.md`, "In
this port"). A refusing sealer fails the outbox; the link closes and nothing goes out plain.

What it guarantees, scoped as the contract's revision 3 has it: a listener sees two public keys, then ciphertext, sizes
and timing; a relay can't sit in the middle of a sealed link or write into it; and between phones that hold each
other's profile, or have proven each other this run, it can't downgrade the link, since stripping `CAP_LINK_SEAL` from a
proving HELLO breaks the v2 PROOF and R1 refuses a bit-less claim to a proof-capable id. At a first meeting it can still
pose as an old build to both phones and read the plain, unproven link that results, until R4 closes it.

## A blinded advert's tag

```text
m   = HMAC-SHA256(presenceKey, "knit/advert/v1/slot" (19) ‖ owner (16 raw) ‖ u64be(slot) ‖ u8(restart))   (44 bytes)
tag = CE 73 (90 | m[0] >> 4) ‖ m[1…13]                                                                 (16 bytes)
```

knit-next's `BlindTag` (ADR 2026-11.xp6d and its owner-bound amendment; ADR 2026-11.sv5t), ported as `BlindTag`. A slot
is 15 minutes of wall clock, floored (`slotOf`), four restarts per slot, and a reader's window is its own clock's slot
−32 to +2, 35 slots and 140 tags per key (`window`). The owner is the node id the key is filed under, the signed sender
of the ctl 11 that delivered it, so a key re-sent as someone else's gives that sender's tags, never the owner's. This
port mints no tag, so the API is total: `BlindTag.Expected(key:owner:)` takes a `PresenceKey` (32 bytes, or none) and
answers `nil` for an owner that is not 16 bytes or a restart outside 0..<4, and computes each tag whole with
`HMAC<SHA256>.authenticationCode(for:using:)`. The prefix check is KnitWire's `AdvertForm.hasTagPrefix`. Nothing prints
a key, a MAC or a tag: `PresenceKey`, `BlindTag.Expected`, `BlindTag.Slotted` and KnitWire's `PresenceKeyPayload` hide
them from `description`, `debugDescription` and their mirrors. `BlindTagVectorTests` replays `keyed-v1.json`'s `blind`
section.

## Alias

A blank display name shows an alias. With `d = SHA-256(UTF-8("knit-alias-v2:" + nodeId))`, token t is
`ADVERBS[d[3t]] + ADJECTIVES[d[3t+1]] + NOUNS[d[3t+2]]`, for up to 10 tokens (`identity/Alias.kt`).

- **The word lists** are three sorted, disjoint lists of exactly 256 words in `identity/AliasWords.kt`. The
  SHA-256 of `(adverbs + adjectives + nouns).joined("\n") + "\n"` is
  `3d36fd522087180cef0ccaab6b6f3cc6f28aaf8a72816c44bcc9b778240164ed`.
- **Goldens:** `node123 → OptimallyArtfulFox`, `k3p9xq2a → ThriftilyWoollyOriole`,
  `aaaaaaaa → MindfullyZealousZircon`, `zzzzzzzz → EquallyQuaintMeerkat`.
- **The lists must be ported byte for byte.** If they differ, the two platforms show different names for
  the same person. `scripts/sync-vectors.py` generates `Sources/KnitCrypto/AliasWords.swift` from the Kotlin
  file, and `AliasTests` checks the fingerprint.

## Text limits

Limits count UTF-16 code units (`TextLimits.kt`): display name 32, group name 32, status 100, message 2000,
reaction 32. A name is normalized by trimming with Kotlin's `trim()` and collapsing runs of Java regex `\s` to
one space before it is cut. Both sets are ART's, which knit-next's `ArtTextSemanticsTest` reads on a device: `\s`
is Unicode White_Space, and `isWhitespace` adds `\u{1C}`–`\u{1F}` but not U+0085. U+180E is neither, as on ART
from API 37's mainline module (ADR 2026-10.7uyt). A group name that arrives is only cut, and a blank one never
clears the name held.
Swift must count `utf16`, not `Character`s.

## The Swift port (`KnitCrypto`)

| knit-next | Swift |
| --- | --- |
| `PublicKeyBundle` | `PublicKeyBundle`: `init?(encoded:)`, `init?(signingKey:agreementKey:)`, `nodeId`, `isValidSignature(_:for:)` |
| `NodeId.derive` | `NodeId(deriving:)`, an extension on the `KnitWire` type |
| `IdentityKeyStore` | `IdentityKeys` plus a `SecretStore` (a file for the peer; the Keychain in P6) |
| `IdentityKeyStore`'s prekeys | `PrekeyRing`: `load(for:from:)`, `newest`, `prekey(id:)`, `rotateIfDue(now:)`, `rotate(now:)`; and this port's own `answeredInits`, `answered(_:by:now:)` and `keepAnswered(_:from:now:)` (ADR 2026-10.wcex) |
| `MessageCrypto` | `MessageCrypto.header`, `.seal`, `.open`; `IdentityKeys.signature(for:)` |
| `AttachmentCrypto` | `AttachmentCrypto.seal(_:)`, `.open(_:key:)`, and `BlobHash(of:)` for the blob's name |
| `Conversations.groupIdFor` | `GroupId.derive(_:)` |
| `SafetyNumber`, `Alias`, `DeviceTag` | the same names |
| `LinkProof`, `LinkProver` (knit-next #232) | `LinkProof`: `transcript`, `payload(keys:…)`, `verify`, each over a `LinkProof.Form`, and `freshNonce` |
| `LinkKeys`, the sealed link's key exchange and frames (knit-next #286) | `LinkSeal`: `Ephemeral`, `KeyShares`, `derive(_:peerShare:role:)` into a `Session`; `LinkSealer.seal(_:)`, `LinkOpener.open(sealedPayload:)` |
| `VerifyPayload`, `ContactCard.parseLegacy`'s check | `VerifyPayload.encode`, `.parse`, `Parsed.certifiedNodeId` |
| `ContactCard` (its `Body` and `Signed`), `ContactCards.mint`, `ContactImporter.import` and `AddContactViewModel.onScanned`'s pins, `MeshManager.importContact` | `ContactCard` (`parse`, `looksLikeCard`, `encode`), KnitWire's `ContactCardBody` and `ContactCardSigned`, `MeshEngine.addContact` and `ownContactLink` (ADR 2026-10.tpr5; its intro, ADR 2026-11.a25p) |
| `RatchetEngine` | `RatchetEngine`: `initiate`, `seal`, `open`, over `SessionState`, `OpenContext`, `OpenOutcome` and `OpenDelta` |
| `RatchetSessions` | KnitMesh's `RatchetSessions`: `sealDm`, `open`, `noteUndecryptable`, `retiredBase`, `sealResetDm`, `sweep`, `forget`, `settle`, `confirmedPeers` (`exportedRoots`' filter) and `dmScopes` (`exportedRoots`, as scope keys); the reset's pure rules in `RatchetResetPolicy` (`isRetiredBase` among them) |
| `ScopeCrypto` (the DM half and the group scope), `SpoolPow`, `RatchetCrypto.exportRoot` | `ScopeCrypto`: `dmScope`, `groupScope`, `newGroupRoot`, `seal`, `open`, `blobId`, `digest`, `fnv64`, `digestBytes`, `digestValue`, over `ScopeKeys`; `SpoolPow`: `utcDay`, `reusable`, `digest`, `leadingZeroBits`, `verify`, `mine`; and `RatchetCrypto.exportRoot` ("Spool scopes", below) |
| `InboundPipeline`'s ratchet arm, `sendSessionReset` | `MeshEngine.handleRatchetDirect` and `sendSessionReset`, over `RatchetInbound`'s pure rules; the replay of a failed open in `RatchetReplay` |
| `FlooredResets`, `InboundPipeline.holdFlooredReset` and `dueFlooredResets`, `MeshManager.reopenFlooredResets` and `replayFlooredResetBacklog` | `FlooredResets`; `MeshEngine.holdFlooredReset`, `reopenFlooredResets` and `replayFlooredResetBacklog`; `RatchetSessions.rootGeneration(of:)` and `resetFloorOpen(for:now:)` (phase P9b) |
| `MeshManager.sealEnvelopeFor`'s DM arm, `flushPendingFor`, `resealRecentDmsTo`, `resealSecondPass` | `MeshEngine.sendRatchet`, `flushPendingDirect`, `resealRecentDirectMessages` and `resealSecondPass` (`ResetReseal` records the pass owed), over `RatchetOutbound`'s pure rules; Android's seal counts in `RatchetSealCounts` |
| `InboundPipeline.sealDmReceipt`, `MeshManager.sealDeliveryTick`, `originateDeliveryTick`, `canSealTickTo`, `inlineAcksFor` | `MeshEngine.sendSealedReceipt`, `sealLiveTick`, `originateTick` and `canSealTick` behind `RatchetTickSeals`, and `sendRatchet`'s riders, over `RatchetOutbound.receiptPlan` and `inlineAckRoom` |
| `MeshManager.sendReaction`, `sealDmReaction`, `broadcastSealedProfile`, `currentProfilePayload`, `sendCtlDm`, `sendIntroTo` | `MeshEngine.sendReaction`, `broadcastSealedProfile` (sparing quiet responders, `RatchetSessions.fanOutPeers`), `answerInit` and the intro's `sendIntroIfDue` over `sealControl`, every ctl's one seal, with `RatchetOutbound`'s `reactionTarget`, `profile(of:)` and `answerPlan` |
| `IntroSync`'s answer half (`lastAnswered`, `owed`, `onPeerFrameOpened`, `onProfilePinned`) | `RatchetAnswers`, which `MeshEngine.answerInit` and `answerOwedInit` ask, behind the gate `mayAnswer` (ADR 2026-11.a25p) |
| `IntroSync`'s send half (`want`, `cancel`, `retry`, `settle`, `trySend`), `IntroStore`; the contact requests (`ContactRequests`) | `IntroDriver` and `MeshEngine.wantIntro`, `cancelIntro`, `retryIntros`, `introProfilePinned`, `settleIntro`; `MeshEngine.onAccepted`, `recordContactRequest`, `dismissContactRequest`, `verifyFromScan`; KnitStore's `IntroStore` and `ContactRequestStore`, KnitStoreSQL's `SQLIntroStore` and `SQLContactRequestStore` (schema `v32-contact-requests`), with no pair scope or grace (ADR 2026-11.a25p) |
| `RatchetStore`, `RatchetRepository` | KnitStore's `RatchetStore`, `MemoryRatchetStore` and `RatchetRetention`; KnitStoreSQL's `SQLRatchetStore` (schema v17); `RatchetRecords` maps the rows to the engine's types |
| `GroupRatchetEngine` | `GroupRatchetEngine`: `mint`, `needsNewEpoch`, `seal`, `adoptSeed`, `open`, over `SendChain` (and its `retired()`), `RecvChain`, `SkippedKey`, `OpenContext`, `OpenOutcome` and `OpenDelta` |
| `GroupRatchetSessions` | KnitMesh's `GroupRatchetSessions`: `open`, `adoptSeeds`, `sealGroup`, `currentSeeds`, `markKeySent`, `keySend`, `onKeyAck`, `noteUndecryptable`, `markKeyRequested`, `floors`, `settle` and `sweep` (the receive side calls it since phase P6a2, the send side since P6b) |
| `InboundPipeline`'s group arm, `holdGroupKeyForUnknownGroup`, `pinRosterFromSeed`, `replayHeldGroupKeys`, `adoptGroupSeeds`, `ackGroupSeed`, `maybeRequestGroupKey`; `MeshManager.replayCustodiedGroupFrames`, `replayCustodiedSeedDms` | `MeshEngine.handleGroupRatchet`, `seedAwaitsRoster`, `releaseHeldSeeds`, `adoptGroupSeeds`, `acknowledgeSeeds`, `replayCustodiedGroupFrames` and `replayCustodiedSeedDirectMessages`, over `GroupRatchetInbound`'s pure rules; the park in `PendingGroupKeys`; Android's group counts in `RatchetGroupCounts` |
| `MeshManager.sealEnvelopeFor`'s group arm, `sealGroupRatchet`, `groupRatchetEligible`, `distributeGroupSeed`, `sendSeedDm`, `flushPendingGroupKeysFor`, `redistributeGroupKey`, `seedSendFloorOpen`, `sealGroupReaction`; `InboundPipeline.rejoinRekeyDue`; `GroupRepository`'s ratchet hooks | `MeshEngine.sendGroupRatchet`, `groupSend`, `sealSeed`, `flushPendingGroupKeys`, `redistributeGroupKey`, `sendGroupReaction` and `retryWaitingGroupMessages`, over `GroupRatchetOutbound`'s pure rules and `GroupSendFloors`; the roster's units in `MeshEngine+Groups` |
| `GroupRatchetStore`, `GroupRatchetRepository` | KnitStore's `GroupRatchetStore`, `MemoryGroupRatchetStore` and `GroupRatchetRetention`; KnitStoreSQL's `SQLGroupRatchetStore` (schema v18); `GroupRatchetRecords` maps the rows to the engine's types |

- **Stored keys** are the CBOR map `{signingSeed, agreementScalar}`, two raw 32-byte private keys. The
  ratchet's prekeys join it as a third key, `prekeys`, and the inits our sessions anchored as a fourth, `answered`.
  `PrekeyRing` writes both, and an older build ignores them ("Keys and the signed prekey", below). It also keeps the
  presence keys' generation, `presenceLast`, and post-quantum's `pqPrekeys` and `pqPublished` ("Post-quantum keys and
  the lock"), each written back as stored by a writer that doesn't read it.
  `IdentityKeys.load(from:)` makes a new identity only when the store is empty or holds
  something unreadable. A store that cannot answer throws instead, so a Keychain read before the first unlock
  after a reboot never mints a new node id.
- **Low-order X25519 keys are refused on both seal and open.** RFC 9180 §7.1.4 requires it and Tink does
  it, but swift-crypto and CryptoKit skip the all-zero check on purpose (`X25519Keys_boring.swift`).
  `MessageCrypto` runs one throwaway exchange to find such a key. The bundle itself still parses, as it does
  on Android, so the profile frame is relayed and carried like any other.
- **Where parsing is stricter than knit-next,** the outcome is the same. A bundle whose keys are not 32
  bytes is refused at parse, where Android fails later at verify or seal. A bundle with trailing CBOR bytes
  is refused on both sides: kotlinx-serialization-cbor refuses them too, 1.12.0 as 1.11.0 did (`Cbor.kt:90-94` at
  1.11.0). Base64 padding
  follows `java.util.Base64`: optional, but exact when present.
- **Where the goldens come from:** `KeyedVectorTests` checks knit-next's own identities, signatures, sealed
  DM and safety number (`keyed-v1.json`). The device tag golden and two further safety numbers were
  computed in Python from the Kotlin sources, because knit-next pins no value for them.
- **The ratchet's DM engine** is Kotlin's `RatchetEngine`, pure, with this port's types: our `IdentityKeys`, the
  `SignedPrekey` an init names, the peer's `PublicKeyBundle` and `PeerPrekey`, and `NodeId`s. It differs from Kotlin's
  engine in four ways (ADR 2026-10.5sk9's P4b amendment):
  - Where Tink throws out of Kotlin's engine, it throws `RatchetCryptoError`. The caller refuses that frame with nothing
    committed and nothing counted toward a reset.
  - A carried nonce that is not 12 bytes is `BAD_HEADER`, which Kotlin's pipeline decides before its engine. It reads
    a chain or skipped key only for the header's own `se` and `n`, where Kotlin trusts its caller.
  - Its session keeps no `sendEpochExport`, the epoch's export, reserved for a spool seal version 2 nobody sends. The
    root's export, which DM scopes derive from, is in (`RatchetCrypto.exportRoot`, ADR 2026-11.adrq).
  - `seal` answers `nil` both when a new epoch is due with no base and for a session missing its send chain or,
    unconfirmed, its init, where Kotlin's `checkNotNull` throws. The second is unreachable by construction, so the
    session store's round trip must keep every `SessionState` field. Neither `nil` means "send v1" by itself: a chat
    falls back to v1, a ctl to its cleartext frame, and a seed waits.
- **The group engine** is Kotlin's `GroupRatchetEngine`, pure, and differs from it in four ways (ADR 2026-10.5sk9's
  P6a1 amendment):
  - The group id is a parameter of each call, and no chain carries it or the epoch's `export`, the spool's half.
  - Its seeds come from a seed source and its IVs from an IV source, the system's generator unless a test or a replay
    passes others, as A9's `newIv` seam does. An IV source that is not 12 bytes, only a test's, throws
    `RatchetCryptoError.sealing` out of the seal, where the JVM's GCM seals under any IV that is not empty.
  - `open` reads a chain or a stored key only for the header's own `se` and `n`, and tries the chains newest mint
    first, where Kotlin trusts its caller to pass no others. The outcome is the same.
  - A stored key is spent by its full key, `(group, sender, epoch, mintedAt, index)`: the delta names the mint of the
    key that opened the frame, as the DM delta names its root tag. Kotlin's named the index, and its store deleted every
    mint's key there, so a receiver holding both eras of a wiped sender's epoch lost one frame per index they share,
    as `DUPLICATE` at every re-serve (knit-next #177). knit-next `458c2eee` spends by the full key too
    (`consumedSkippedMintedAt`, `GroupRatchetDao.deleteSkippedKey`), so the two now agree.

  The group form has no shape rule for a carried nonce, as Kotlin's group arm has none: one that is not 12 bytes fails
  as any AEAD refusal does, `AEAD_FAIL` where a chain is held, never `BAD_HEADER`. The JVM's GCM would open a frame
  sealed under an IV of another length, which no Kotlin sender makes, and this port's 12-byte guard refuses it.

### Spool scopes

ADR 2026-11.adrq carries text DMs through knit-next's spools; `.agents/context/spool.md` has the plane. Its crypto is
`KnitCrypto/Scope` and one facade read, ported from knit-next `0832b8462` (`ScopeCrypto.kt`'s DM half, `SpoolPow.kt`,
`RatchetCrypto.kt:204`) and pinned by `spool-v1.json`'s §13 rows and `ratchet-v1.json`'s `exportRoot`:

- **A DM scope** derives from the session root through `RatchetCrypto.exportRoot`, then `ScopeCrypto.dmScope` with
  both node ids sorted as ASCII: a `ScopeKeys` of the scope id, the seal key and the nonce key. `ScopeKeys` has no
  description, no `Codable` and an empty mirror, so no log line shows a key.
- **`RatchetSessions.dmScopes(now:)`** is the only reader, in a unit of its own: per confirmed session, the live scope
  from `root` and, while `prevRootExpiresAt` is past `now`, the retiring one from `prevRoot`. No root or
  `pairwiseRoot` leaves `KnitMesh/Ratchet`. `nil` means a store could not answer, which a caller reads as no change.
  Since phase P9 (2026-11-28) it also takes Kotlin's exception for our own unanswered reset (knit-next ADR 2026-10.j67x's
  rule 1): while `RatchetSessions.pendingResetInit` holds, the pair exports the new root live and the replaced one
  retiring, both carrying the reset's init, and a pending reset whose drain has closed exports nothing at all
  (`ScopeRegistry.kt:192-208`); the slot and race rules it stands on, rules 2 and 3, came in ADR 2026-10.5sk9's P9a. Each scope pair says when its retiring scope's drain ends
  (`retiringUntil`), and `RatchetSessions.generation` moves at every settlement that may move a row's scopes
  (`Settlement.movesScopes`: a replacement adopted, our reset sealed, our init answered, a root, previous root or
  confirmation an open moved, every row forgotten), once the unit commits, so the plane reads `dmScopes` again only after
  the outermost commit (P4a).
- **The seal** is deterministic (§4.3), so two members push one blob. `open` checks the blob's hash, then its length
  (at least 94 bytes, before any slice, where Kotlin leaves a short tag to `doFinal`), the version byte `0x01`, the
  AEAD under `"knit/scope/v1" ‖ scopeId`, and splits 64 bytes of signature from `signed`. Every failure is `nil`.
- **A group scope** (ADR 2026-11.73y4, phases G1.1 and G1.2) derives from the group's own root: `ScopeCrypto.groupScope`
  over `UTF8(groupId ‖ "|") ‖ u32be(version)`, a root of 32 bytes and a version inside `UInt32`, or nothing. A fresh root
  is `ScopeCrypto.newGroupRoot()`, 32 bytes from the system's secure source. `group_roots` (v29) keeps each group's root,
  its draining lineage and its two stamps; `GroupRootPolicy` orders roots by version, then the minter by UTF-16 code
  unit, as the JVM compares strings, while equality and roster membership compare bytes. `MeshEngine.groupScopes(now:)`
  reads a held, unleft group's live scope and, while `prevExpiresAt` is past `now`, its retiring one, in a unit of its
  own, as `dmScopes` does; no root leaves the facade. Nothing calls it, adopts, mints or sends `gr` yet (G1.3 onward).
- **The digest** is FNV-1a-64 over the raw blob ids, XORed; KnitWire's `StoreDigest` folds an id's UTF-8 text and is
  not reused.
- **Proof of work** searches counters ascending from the caller's `from` (Kotlin's `startN`, 0 at first) up to 2^26
  (Kotlin's `POW_BUDGET`, counted from 0 here), and refuses `powBits` outside 0…24. `SpoolPow.mine` answers a `Search`:
  found, exhausted or cancelled, each with `tried`, the counters that call hashed. Its caller's `shouldStop` is asked
  every 65,536 counters from the start, so a stopped search resumes at `from + tried` and answers what one search from 0
  would. Kotlin's `PowMiner` lane cache is not ported.

## The ratchet: v2, v3 and the group form

knit-next's forward secrecy, which this port seals and opens. ADR 2026-10.5sk9 ported all of it dark, behind
`MeshConfiguration.ratchet`, phase by phase, and P8 turned the capability bits on once, at the end, with the switch on
by default. Kotlin lines
in this section are at knit-next `f2be66c5`, which is `ac491f4c` rebased onto `main` with every file cited here
unchanged. The pin has moved past it to `e63f15f4`, where a cited line may sit elsewhere; a line cited at another
commit says so. The DM side is under `mesh/crypto/ratchet/`
(`RatchetCrypto.kt`, `RatchetEngine.kt`, `RatchetSessions.kt`), `data/ratchet/` and
`data/crypto/IdentityKeyStore.kt`. The rest is in `InboundPipeline.kt`, `MeshManager.kt`, `IntroSync.kt`,
`CryptoScheme.kt` and `MessageContentV2.kt`. Where `docs/FORWARD_SECRECY_RATCHET.md` or
`docs/GROUP_FORWARD_SECRECY.md` disagree with the Kotlin, this port follows the Kotlin ("Where the docs lag the
Kotlin", below).

It is an epoch-rekey ratchet with an X3DH bootstrap, not Signal's Double Ratchet: custody leaves permanent holes
that an in-order chain would not survive. The session root never changes, and each epoch derives from it on its own.

### Keys and the signed prekey

- **IK** is the v1 X25519 identity key (`hpkePub`). The bundle, the node id and the safety number do not change.
- **The signed prekey (SPK)** is a fresh X25519 pair:
  - its id is the newest id plus 1, starting at 1;
  - it rotates once the newest is 7 days old, checked at start and on every heal;
  - five private keys are kept, the current one and four more, beside the identity and outside the database
    (`IdentityKeyStore.kt:189-202`, `:273-276`).
  - A rotation republishes the profile with a version bump (`MeshManager.kt:996-1003`).
- **Signed bytes:** `"knit/dm/v2/spk" ‖ u32be(id) ‖ pub`, 50 bytes, signed with the identity's Ed25519 key
  (`RatchetCrypto.kt:171-174`). Tink's Ed25519 is deterministic and CryptoKit's is not, so this port keeps each
  prekey's signature from its mint.
- **On the wire:** `ProfileContent.prekey = {id, pub, sig}`, with a 32-byte `pub` and a 64-byte `sig`. It is
  the eighth field, after `capabilities`. It rides the cleartext profile only, never the sealed `CTL_PROFILE`
  (`Wire.kt:576-581`, `:682-686`).
- **Taking a peer's prekey in** (`InboundPipeline.kt:3281-3368`):
  - verify `sig` against the bundle in the same profile, require a 32-byte `pub`, and require that X25519 takes it
    (`RatchetCrypto.acceptsPublicKey`, knit-next #172, `InboundPipeline.kt:3670-3674` at `4f3cd995`): a low-order
    point's signature verifies, yet every seal against it would be refused. Anything else counts as no prekey, so the
    peer gets v1;
  - the prekey has its own watermark, the profile's `version`;
  - a profile newer on that watermark with no prekey, or a bad one, clears the pin, unless the peer is locked
    ("Post-quantum keys and the lock", below);
  - a profile older on the presentation's watermark and not on the prekey's still moves the prekey, and with it the
    capabilities, device tag and protocol version, which follow any profile not older on both (`:3310-3318`).

  This port does all of it whatever the switch says, since it sends nothing (`PeerRecord.prekey`,
  `prekeyProfileAt`, schema v16).
- **Our own, in this port** (`PrekeyRing`; `MeshEngine.syncPrekey` and `currentProfileEnvelope`):
  - The identity's item grows to `{signingSeed, agreementScalar, prekeys: [{id, priv, createdAt, sig}]}`, newest
    first. Loading never writes, and leaves out of the ring a stored prekey whose key or signature a peer would refuse.
  - A rotation reads the item, checks that the identity in it is this one byte for byte, replaces `prekeys` alone,
    writes and reads back. The ring changes only after all of that, so no profile names a prekey whose private half
    is not stored.
  - The new id is one above the highest id any stored entry names, whether or not the rest of that entry reads, since
    a peer may hold that id under another public value (`MeshManager.kt:1011-1013`). Retention keeps the five highest
    ids this build reads and prunes nothing else: an entry it cannot read is written back as it was stored, and does
    not count toward the five. Android never mints over prekeys it cannot parse (`IdentityKeyStore.kt:136-137`), and
    a `prekeys` value that is not one list is not minted over here either.
  - **A stamp is signed once** (ADR 2026-11.xfcq, after knit-next ADR 2026-11.khhj). The frame we published under the
    current stamp is kept beside our profile, byte for byte (`own_profile_frame`, `OwnProfileStore.keptFrame()` and
    `keep(_:)`). `ownProfile()` answers custody's row, else `signedProfile`, this process's copy, else the kept frame
    once it verifies as ours under this stamp, else a fresh signing. After custody's quota evicts the row, the kept
    bytes go back into custody as they are, so a dropped prekey, a new device tag or CryptoKit's randomized signature
    never makes a second set of bytes under the id. A read of custody, of the kept frame or of our profile's row that
    fails answers no frame, never a fresh signing. `publishEdit` and `republish` sign the stamp they just saved through `signFreshProfile`.
  - `OwnProfile.prekeyId` names the prekey a publish carries, so one stamp is one payload. With the switch on, start
    and every heal mint a due prekey and republish as an edit when the newest differs; with it off, a profile that
    still names one is republished without it.
  - A profile at version 0 has never been edited, and takes no edit for its prekey either. It is republished under a
    new stamp with its version left at 0, so a peer that holds any edit of ours keeps the name and the prekey it has,
    which the ring still holds. The first edit, onboarding's, carries the prekey with the name. A profile the store
    cannot read (`OwnProfileStore.loadIfReadable`) changes nothing.
  - The three bits and the prekey ride the profile together, or neither does: `CAP_RATCHET` promises a published
    prekey. A node with no ring, or whose store refused the first mint, publishes what it would with the switch off.
  - **The inits it answered** ride the same item as a fourth key, `answered: [{peer, eph, at}]` (ADR 2026-10.wcex):
    - `peer` is the node id's 16 bytes, `eph` the init's ephemeral, and `at` our clock when the open that anchored it
      committed;
    - a write reads, checks the identity, replaces `answered` alone, writes and reads back, as a rotation does, and runs
      only after that open's unit commits;
    - each entry is pruned 48 h after its answer, and at most 8 per peer and 256 in all are kept;
    - loading reads them in the prekeys' read, so before the first unlock it throws.

    A reinstall keeps them with the prekeys ("Lifecycle", below).
  - A start that finds prekeys over a profile never published is a reinstall, and mints a fresh one whatever the
    newest one's age, as Android's restore does (`MeshManager.kt:1036-1047`), with no resets at start: the node
    resets a pair when that peer's opener comes back (ADR 2026-10.wcex). Android's restore brings
    the name back and bumps the version. A reinstall here has no name until onboarding publishes one, so its prekey
    rides the republish at version 0: an edit would flood an empty name that every peer takes, and Android would
    write a rename line into every thread with us (`InboundPipeline.kt:1299-1301`).

### Derivations

All HKDF here is HKDF-SHA256 called as Tink calls it: input key material first, then salt (`RatchetCrypto.kt:27`).
The zero salt is 32 zero bytes, and labels are ASCII.

```text
X3DH, initiator          DH1 = X25519(IK_a, SPK_b)   DH2 = X25519(EK_a, IK_b)   DH3 = X25519(EK_a, SPK_b)
X3DH, responder          the same three, from the other side's private keys
root                     HKDF(ikm = 0xFF×32 ‖ DH1 ‖ DH2 ‖ DH3, salt = zero, info = "knit/dm/v2/x3dh", 32)
epoch                    okm = HKDF(ikm = X25519(epoch or base private, the other's public), salt = root,
                                    info = "knit/dm/v2/epoch" ‖ dir ‖ u32be(se) ‖ u32be(pe), 64)
                         chainKey0 = okm[0..<32]; export = okm[32..<64]
message key              mk(n)   = HKDF(ikm = ck(n), salt = zero, info = "knit/dm/v2/mk", 32)
next chain key           ck(n+1) = HKDF(ikm = ck(n), salt = zero, info = "knit/dm/v2/ck", 32)
v3 nonce                 HKDF(ikm = mk(n), salt = zero, info = "knit/dm/v3/nonce" ‖ boundAad, 12)
v3 header binding        "knit/dm/v3/hdr" ‖ u32be(se) ‖ ek ‖ u32be(pe) ‖ u32be(n) ‖ u8(flags)
                           ‖ (no init: 0x00 | init: 0x01 ‖ eph ‖ u32be(pkid) ‖ u64be(at))      60 or 104 bytes
root tag                 HKDF(ikm = root, salt = zero, info = "knit/dm/v2/root-tag", 8), read as a big-endian
                           Int64 and kept locally
export root              HKDF(ikm = root, salt = zero, info = "knit/dm/v2/export/root", 32): the spool's
                           pairwiseRoot, which DM scopes derive from (ADR 2026-11.adrq)
epoch export             "knit/dm/v2/export/epoch": reserved for a spool seal version 2; this port leaves it out
```

- **`dir`** is `'i'` (0x69) when the epoch's sender initiated the session, else `'r'` (0x72)
  (`RatchetCrypto.kt:116-129`).
- **The sender's DH base** is the peer's newest epoch it has seen (`peerBasePub`), or, when `pe = 0`, the SPK its init
  names, which `initiate` records as `peerBasePub` at `peerBaseEpoch` 0 until the peer contributes an epoch (knit-next
  #174, `RatchetEngine.kt:226-250` at `4f3cd995`). A session an older build initiated holds no base: it seals a new
  epoch only while the pinned SPK is still the init's (`RatchetEngine.prekeyBase`), and otherwise the boundary answers
  `nil` and the caller takes its fallback.
- **The receiver's DH base** is our SPK for `init.pkid` when `pe = 0`, and otherwise our own local epoch numbered
  `pe`. The lookup is by number alone (`RatchetEngine.kt:451`, `RatchetSessions.kt:134-140`).
- **No one-time prekeys.** The EK private key is used once for the root and never stored.
- **A new send epoch starts** at any of: no epoch or no chain yet; the peer has contributed a newer epoch; 200
  messages; or 24 h. Its number is the last one plus 1 (`RatchetEngine.kt:300-311`, `:830-859`).

### The envelope

- **v2:** `{v: 2, nonce: 12 random bytes, ct, keys: [], r: {se, ek, pe, n, init?, flags?}}`.
  - The AAD is the v1 header, `"{id}|{senderId}|{sentAt}|{recipientId}"`.
  - `flags` is written onto the header after sealing, so it is not in v2's AAD.
  - `init = {eph, pkid, at}` rides every frame until the session confirms.
- **v3:** the same header, with `nonce` present and empty and `flags` always 0.
  - The AAD is the header string followed by the header binding, and the nonce derives from the message key and
    that AAD.
  - The plaintext is `MessageContentV2`.
- **Header bounds** (`RatchetEngine.kt:346-349`): a frame outside these is `BAD_HEADER`.
  - `se` is in `[1, 2^24]`, `n` in `[0, 199]` and `pe` in `[0, 2^24]`;
  - `ek` is 32 bytes;
  - and `pe ≥ 1` or an init rides.
- **Receive gates** (`InboundPipeline.kt:975-983`, `:1008-1028`):
  - a missing `r`, or a v2/v3 DM addressed to a group, is `BAD_HEADER`;
  - so is a v3 `nonce` that is not empty, or a v2 one that is not 12 bytes;
  - `v > 3` is dropped, counted, and still relayed.
- **Low-order keys.** Tink throws on a low-order public value (`RatchetCrypto.kt:56-60`).
  - A bad `ek` is `BAD_HEADER`.
  - A bad `init.eph` falls to the pipeline's catch-all, which never triggers a reset.
  - CryptoKit returns zeros instead, so this port must refuse an all-zero DH result itself and map it the same way.
    Read as `AEAD_FAIL`, it would trigger a reset Tink never would.

### Plaintexts

- **v2** uses the named `MessageContent`. `body` is required, and a ctl sends `""`.
- **v3** uses `MessageContentV2`, with integer labels. An id or hash is raw bytes, and unknown labels are skipped.

  | Label | Field | Label | Field |
  | --- | --- | --- | --- |
  | 0 | `v`, omitted while 1 | 8 | `ack`, a 16-byte frame id |
  | 1 | `body` | 9 | `acks` |
  | 2 | `mentions` | 10 | `rp` |
  | 3 | `attachmentHash`, 32 bytes | 11 | `pr` |
  | 4 | `attachmentMime` | 12 | reserved (`pad`) |
  | 5 | `attachmentKey` | 13 | reserved (`gk`) |
  | 6 | `replyTo` | 14 | `attachmentName` |
  | 7 | `ctl` | 15 | `attachmentSize` |

  A content the compact codec cannot carry canonically seals as v2 instead: a non-canonical id, hash or key, any
  `gk` or `xf`, or `v ≠ 1` (`MessageContentV2.kt:53-60`, `:102-108`). By `e63f15f4`, Android has added three labels
  this port checks but does not model: 16 (`video`, knit-next ADR 2026-10.hmfe), 17 (the body's styles, knit-next ADR
  2026-10.p95v) and `pr`'s label 8 (badges, knit-next ADR 2026-10.r99s). A wrong type under any of them fails the open
  here, as on Android (knit-ios #14). `cl` and `sc` are named-only, as `gk` and `xf` are, and the named layout checks
  them too. `wire-v1.json` holds twelve `messageContentV2*` fixtures, and the codec models nine; the other three
  decode with their new fields checked and dropped (`GoldenVectorTests`). As kotlinx 1.12.0 does (`97e1747f`),
  `CBORLabeledFields` reads a negative integer key with argument `n` as the label `~n`, the bits of kotlinx's wrapped
  `Long`: `20` (−1) is skipped as an unknown label, and one of huge magnitude wraps to a real one
  (`3B FFFFFFFFFFFFFFEF` reads as 16). No encoder writes one (knit-ios #13).

### Sessions

- **Per peer:**
  - `root`, `confirmed`, `weAreInitiator`, `establishedAt` (our clock exactly when we initiated, else the peer's
    `init.at`);
  - the pending init (`initEphPub`, `initPkid`) and the peer's init anchor (`peerInitEphPub`);
  - `prevRoot` with its role and expiry, and `prevRootOwnInitAt`, set only while it is our own init lost to a race
    (knit-next ADR 2026-10.4mjm; schema `v26-prev-root-own-init`, null on every row an earlier build wrote);
  - the DH base (`peerBasePub`, `peerBaseEpoch`);
  - the send chain (`sendEpoch`, its key pair, `sendChainKey`, `sendCount`, when it started, its base);
  - `highestPeAcked` and `lastResetSentAt`.
- **Four tables:**
  - `ratchet_sessions`;
  - `ratchet_local_epochs` (peer, epoch);
  - `ratchet_recv_epochs` (peer, epoch, root tag);
  - `ratchet_skipped_keys` (peer, epoch, index, root tag).

  Skipped keys are inserted with IGNORE. A local epoch whose number is minted again replaces the dead era's key
  (knit-next ADR 027). This port's schema v17 keeps them as Android's database v21 does, less the session's
  `sendEpochExport` (the epoch's export, which this port leaves out) and `updatedAt` (never read). The root's export
  needs no column: it derives from `root` and `prevRoot` when it is asked for.
- **Retention,** swept at start and then at most hourly (`RatchetRepository.kt:121-157`, `:213-224`):
  - skipped keys are dropped once 48 h old, and the oldest go first past 2,000 in all;
  - receive rows go after 48 h unused;
  - local epochs are ordered by mint time and the newest three always stay. The rest go past 16, at 30 days, or
    once acked and 48 h old.
  - Sessions are never swept.

  The rules are pure code both stores apply (`RatchetRetention`). Android orders the cap's eviction by `createdAt`
  alone and leaves a tie to SQLite; here a tie goes by peer, epoch, index and root tag, so the memory and SQL stores
  evict the same keys. The order is local, and the pair never compares it.

  At rest, a deleted row is zeroed in the next write of its page (`secure_delete`), which reaches the database file
  only at a checkpoint, while the write-ahead log keeps the frames that wrote the key until it is reset and
  overwritten, or truncated. Each sweep's truncating checkpoint does both once it commits, unless a reader holds the
  log then; between sweeps either file can hold a key deleted or replaced since the last one. `secure_delete` does not
  zero an older copy of a row that a page's rebalance left in its unused space, so rarely such a copy outlives the
  sweep, on Android's SQLCipher as here. With the switch on, the engine runs the sweep at start and then hourly, in a
  unit of its own, never inside a DM's; with it off, never (ADR 2026-09.nyya, amended 2026-10-15; ADR 2026-10.5sk9's P5a
  amendment).
- **Bounds and floors** (`RatchetEngine.kt:863-885`, `RatchetSessions.kt:602-631`, `IntroSync.kt:349-358`):

  | Bound | Value |
  | --- | --- |
  | messages per epoch | 200 |
  | epoch number | 2^24 |
  | epoch jump adopted, once anchored | 1,024 |
  | epoch age | 24 h |
  | `prevRoot` drain | 48 h |
  | reset evidence | 3 distinct frame ids, from an LRU of 8 |
  | our heuristic resets | one per 6 h |
  | a stranded tail | 48 h |
  | adopting a replacement | once an hour, or once a minute when `FLAG_RESET` is set |
  | re-sending an intro | 20 h |
  | answering one init again | 60 min |

### Lifecycle

- **First contact.** The first seal with no session runs X3DH against the pinned SPK. The session starts
  unconfirmed, with epoch 1 based on the SPK (`pe = 0`).
- **The responder** establishes a confirmed session from the init, and anchors on its `eph`.
- **An initiator confirms** on an open that moves the era, when `pe ≥ 1` names an epoch whose private key we hold.
- **Races.** When both sides initiate, the init from the smaller node id wins, compared as ASCII and never by clock
  (`RatchetEngine.kt:653-705`).
  - The loser adopts the winner's root.
  - The winner stays unconfirmed, keeps sealing against the loser's SPK, and reads the loser's root read-only.
  - The loser's late opening DM gets a read-only candidate and is never anchored (#83).
  - The loser stamps its own abandoned init (`prevRootOwnInitAt`, its own `establishedAt`, our clock, read before the
    winner's `at` replaces it) and moves back onto it when the peer seals under it as responder, `sentAt` strictly more
    than the skew bound past the session's `establishedAt`, both the peer's clock (knit-next ADR 2026-10.4mjm,
    `RatchetEngine.kt:813-816`, `:926-969` at `f018bc8ce`; phase P9a). The session layer judges the freshness on the raw
    signed stamp (`RatchetSessions.sealedSinceLostRace`), and it holds on every rung. The reclaim restores
    `establishedAt` from the stamp, restarts the DH base and `highestPeAcked`, drops the send chain, drains the left root
    for a fresh 48 h, purges every other root's receive state (`OpenDelta.keepRecvTag`), and stamps the answer floor
    (`confirmedAt`) as an answered init does. Every other write of `prevRoot` clears the stamp. The start's replay may
    reclaim too. A race and then a restore no longer split the pair onto two roots.
- **An open that holds the era** is this port's own (`OpenContext.allowEraChange`, phase P5a), for the start's replay
  out of our own custody: an init the session has not resolved neither races nor replaces it, flagged or not, and the
  frame reads under the roots held, the read-only remnant included. With no session, an init still establishes one.
  Kotlin replays nothing from its own custody, so it has no such open.
- **An init answered before a reinstall** is this port's own too (`OpenContext.initAnsweredBefore`, phase P7h, ADR
  2026-10.wcex). It covers a frame whose init the identity's item keeps but the session held is not anchored on, and
  whose root the session does not drain as `prevRoot`. Such a frame establishes, races and replaces nothing, is read
  under the roots held, and with no session is `NO_SESSION`. This is Kotlin's anchor rule (`RatchetEngine.kt:575-578`
  at `4f3cd995`), carried past the lost session row and keyed by the ephemeral. An init of our draining `prevRoot`
  keeps Kotlin's rules, so it is never answered-before. Since phase P9a that includes j67x's rule 2: in the race branch,
  such an init on a frame whose raw signed `sentAt` is more than the skew bound before our `establishedAt` is read
  under the drained root, read-only, with no remnant and no purge (`OpenContext.predatesSession`,
  `RatchetSessions.predates`, `RatchetEngine.kt:659-668` at `f018bc8ce`); one sealed since still races. And j67x's
  rule 3: a re-root over our own reset, still unanswered and still draining (`RatchetSessions.pendingResetInit`), keeps
  that reset's `prevRoot`, with its role, and restarts its 48 h (`reRoot`, `RatchetSessions.kt:750-786` at `f018bc8ce`).
  So a peer that never got our first reset, and goes on sealing under the original root, is read for the drain.
- **Opening, in three passes, per candidate root:**
  1. the skipped key;
  2. the live chain;
  3. a fresh derivation, with one DH shared across candidates.

  Each candidate stops at the first pass where it holds something of its own.
  - **The verdict** when nothing opens: `RESET_FLOORED`, then `DUPLICATE`, then `AEAD_FAIL`, then `BAD_HEADER`, then
    `EPOCH_GONE`. `RESET_FLOORED` is a flagged init the replacement floor alone refused whose root derives to none the
    session holds, active, `prevRoot` live or past its drain, or a race's other root (knit-next ADR 2026-11.sfms, which
    amends gcrd's ranking; `RatchetEngine.kt:575-603` at `f018bc8ce`). Its one X3DH runs in `RatchetEngine.open` after the
    ladder, which does not throw, so an ephemeral X25519 refuses is a throw, never `AEAD_FAIL` or `DUPLICATE`.
    `DUPLICATE` never stops the ladder early.
  - **A resolution that purges** reads nothing stored.
- **Era effects** apply only on a fresh derivation under the active root (knit-next ADR 2026-09.pz9g): adopting the
  peer's epoch as our base, raising `highestPeAcked`, and confirming an initiator. The one exception is the race
  loser's reclaim (above), on any rung: the root it opened under becomes the active one in the same delta.
- **Receive rows and skipped keys** carry the tag of the root that derived them, and a candidate reads only its own
  (knit-next ADR 2026-10.gcrd).
- **The exists-gate** acknowledges a signed frame whose id is a stored message and never opens it. That is what
  makes deleting spent keys safe under custody's re-serves. A ctl frame has no row, so its re-serves reach the
  ratchet.
- **The reset heuristic** (`InboundPipeline.kt:1816-1900`, `RatchetSessions.kt:295-311`):
  - It counts authenticated `NO_SESSION`, `EPOCH_GONE` and `AEAD_FAIL` only, never `DUPLICATE`, `BAD_HEADER` or
    `RESET_FLOORED`. While a floored reset is held for a peer, a failed frame of that peer's carrying the held init's
    ephemeral is its follow-up and counts nothing either (`explains`, `InboundPipeline.kt:2961-2967`).
  - It needs three distinct ids from the era it would abandon, and 6 h since our last reset.
  - An `EPOCH_GONE` sealed against one of our epochs that retention retired, `pe ≥ 1` below both the lowest local epoch
    number we hold and `highestPeAcked`, is doomed and never counts (knit-next ADR 2026-10.9wvr,
    `RatchetResetPolicy.isRetiredBase`, read in `noteUndecryptable`'s own unit, which logs `mesh reset gate: … retired
    epoch`). A hole, a `pe` past our newest and `pe = 0` still count, and our own reset zeroes the ack, which turns the
    rule off until the peer seals under the new root. So a reset's re-seal no longer recovers a DM late behind live
    traffic on a cap-retired base, a cost knit-next accepts (its #180).
  - Each signed reset-triggering failure arms the router's reopen guard (`Router.reopen(_:sender:now:)`, ADR
    2026-11.em74): the id stays unmarked until a copy opens, and the guarded sender's verified DM to us gets 3 tries per
    signature per window for 22 minutes, never relayed and counted toward no reset. The reopen runs on every route,
    ahead of the floored-reset, era and retired-base gates; the unsigned tick and the floored backlog arm none.
  - **A frame a spool served is never evidence** (ADR 2026-11.adrq, P4a), until the deferred reset unit: its route
    carries `RatchetInbound.Route.Source.spool`, `countsTowardReset` is false for it, and `resolvedStale` neither resets
    at once nor calls `unreadable()` for it. The source rides `ratchetReplay.keep` and a seed's wait (`PendingGroupKeys`);
    `PendingInbound` never holds a spool frame, since the spool's door verifies without parking.
- **Reset plans** (knit-next ADR 2026-09.qerd; `RatchetSessions.kt:393-469`):
  - **Re-root:** a fresh init flagged `FLAG_RESET`, numbering again from 1. Over our own unanswered reset, still
    draining, the slot keeps the drained root (j67x's rule 3, above).
  - **Mark:** flag our own init that is still unanswered.
  - **Decline:** inside the peer's 60 s floor.
  - **Decline after a replacement answered** (qerd's 2026-11-01 amendment, phase P9b): `RatchetSessions.replacedAt`,
    in memory, is stamped beside `confirmedAt` when the peer answered an init of ours that replaced a session of its own:
    a reset or a marker, a reclaim, or a race we won (`peerReplacedWith`, `RatchetSessions.kt:642-650`). For a minute from
    it, `RatchetResetPolicy.plan` declines every cause but after-wipe, whatever our role is now, as `replacedInit` ("the
    peer adopted our reset under a minute ago"), after the heuristic's `answeredInit` rule, so a case that rule decides
    keeps the `decidedBy` the vectors pin. A first contact stamps nothing. Only a forget clears it; our own re-root keeps it.
  - **A reset the receiver's floor refused** (knit-next ADR 2026-11.sfms, #251; phase P9b): dropped as
    `DropReason.ratchetResetFloored`, never evidence, and held whole in memory if signed, one per peer, the newest by the
    sender's `sentAt` (`FlooredResets`), with the per-peer root generation read before the open. Any root change since
    (`RatchetSessions.rootGeneration(of:)`: a replacement or race adopted, a reclaim, our re-root, a forget, never the
    global `generation`) drops the hold. The 60-second re-offer re-opens each hold whose floor is open
    (`resetFloorOpen(for:now:)`, the open path's wall clock), verified again, past the router, custody and the flood, as a
    first verdict of its original source, so the adoption's recovery runs. Adopted, it replays the peer's rowless ratchet
    DMs in our custody whose header carries that init, oldest first, as non-evidence
    (`RatchetInbound.Route.mayBeEvidence`). This port's own departure: the start's replay judges the floored predicate
    whatever the dead floor says, under an era the peer opened only (never one we initiated, whose `establishedAt` is our
    clock), and holds such a reset, re-opened as non-evidence, so a restart inside the minute no longer loses it.
    The gate on evidence needs the hold, so a follow-up opened before its reset still counts toward the heuristic; the
    device trials saw all three lead once (knit-ios #59, knit/knit-next#357). The backlog replay runs only after a
    re-open, so a reset held at start that a live copy adopts first leaves its follow-ups unread until the resetter
    seals them again (knit-ios #60). `interop.py iphone-ratchet-floor` runs these on the iPhone.

  A reset is v2, with the plaintext `{"body": "", "ctl": 1}`, but v4 whenever the row's init is post-quantum ("The v4 init
  form", below).
- **After a reset we receive,** we re-seal our unacked DMs of the last 24 h under their original id and `sentAt`,
  keeping an attachment's name and size, and force a group seed flush (`MeshManager.kt:3361-3407`). That re-seal is
  the one exception to "signed once" (ADR 2026-09.2ved, amended): each committed first verdict of a reset from that
  peer within the day signs each DM still unacked once more, with no per-id guard, in Kotlin as here. This port
  re-seals from phase P5b, once the reset's first verdict commits and never from the start's replay, and flushes its group
  seeds from phase P6b, right after the re-seal, forced past the outbox's ack but floored. A floored reset the start's
  replay held gets its first verdict at its re-open, which then re-seals, flushes and answers its init (phase P9b).
- **The re-seal goes out twice** (knit-next ADR 2026-10.dmgw, #171; phase P7f, `ResetReseal`): `ResetReseal` records
  the ids the first pass takes, per peer and in memory, before the first copy leaves. The 60-second re-offer, as its
  first step and whoever is linked, seals once more those still unacked `SeenSet.defaultWindowMilliseconds` + 60 s
  later, on the monotonic clock the router's dedup reads. A later reset of the peer replaces the pass owed. The second
  pass records nothing, so it never re-arms, and a restart inside the window loses it. Each pass costs one chain key per
  DM still unacked.
- **Init answers** (IntroSync's answer half, `IntroSync.kt:185-240`; phase P5e, `MeshEngine+RatchetPresentation.swift`):
  - a frame whose header still carries its sender's init, opened and committed as its first verdict, gets one sealed
    `CTL_PROFILE` at our current version, version 0 included, then none again for that init for 60 min, and a
    reset-marked init gets one more (knit-next #87). The floor is per init, held in memory on our monotonic clock;
  - an init that opened before the peer's prekey and `CAP_RATCHET` pinned is owed an answer, which goes once they pin,
    before the frames parked for it land; a profile without the ratchet forgives it (knit-next `937cf785`);
  - the start's replay answers nothing, as Kotlin answers only in its commit and never re-opens its custody. A frame
    from the era we hold whose first verdict committed drops there as `DUPLICATE`, so none is answered twice; the frames
    that open there and deliver are the ones a failed unit or a closed switch left unread, never answered, and each is
    left to its sender's next frame or to our first frame under the session. A debt owed when the process ends dies with
    it. A store that fails, or a unit a caller opened, sends nothing and keeps the debt owed with no floor. A seal the
    facade could not make drops both, as Kotlin's failed send does;
  - a sealed answer marks the sealed profile's dedupe with the version it carried, which Kotlin's leaves alone, so the
    next heal sends that peer nothing more of it (ADR 2026-10.5sk9's P5e, decided 12);
  - **the gate** (ADR 2026-11.a25p, widened as knit-next ADR 2026-11.sc3w has it at `046b66a05`): an init is answered
    only when its sender is not blocked and its DM is accepted (accepted, verified or written in), or it is on the roster
    of a group we have not left whose thread is accepted (its blocked senders left out), or our session row with it has
    sealed before (`sendEpoch > 0` or we initiated, Kotlin's `neverSealed` negated), marked intro or not, read in units
    that fail closed. At most 256 debts are held, the oldest evicted; an accept that cannot seal yet owes the init for the
    pin; and the start answers every accepted peer whose session is a quiet responder. A held
    answer keeps its debt with no floor until the user accepts the sender (`MeshEngine.onAccepted`, run after the write
    at each accept site): a debt owed in this process is answered; else, on a session we answer and have sealed nothing on
    under its current root (`QuietSession.owesAnswerOnAccept`, `sendChainKey == nil`), our profile goes under the
    answer's gate and stamps the floor; else, with no session and their request standing, an intro is registered, as
    Android's `mayRegister = peer in requesters` does. The fan-out spares a confirmed session we answer and have never
    sealed on, under any root, while its peer is not accepted (`QuietSession.sparedByFanOut`, `sendEpoch == 0`, Android's
    `exports`; knit-next #290). The two predicates differ on purpose;
  - **the intro** (`IntroDriver`, ADR 2026-11.a25p): our sealed profile marked `contactRequest`, gate `.any`, to each
    peer the user added by link or scan, at most 8 pending (oldest dropped), sent once their profile pins `CAP_RATCHET`
    and a prekey, again every 20 h while unconfirmed, settled on confirm and withdrawn for a ratchetless or blocked peer.
    Its last send is persisted (`intro_pending.sentAt`), where Kotlin's is in memory, it leaves the sealed profile's
    dedupe alone, as Kotlin's does, so the first heal after the session confirms seals our current version once, and it
    never expires. A block also drops an answer debt held for the blocked peer;
  - **a contact request** is recorded after the open's commit, in a unit of its own that reads acceptance, blocks and
    dismissals, only from a marked `CTL_PROFILE` whose header init is the one the session it opened under is anchored
    on, never from `.openedStale` or a replaced era. A new init replaces a standing request silently, keeping its
    first-seen stamp and marking it `replaced`, which the cap of 32 drops first; only one raised where none stood emits
    `MeshEvent.contactRequested`. A sealed profile from a sender not accepted applies its name, status and open-to-chat
    but holds the photo fields and wants nothing.

### Control codes

| ctl | Name | Carries | Here |
| --- | --- | --- | --- |
| 1 | session reset | nothing; `flags` bit 0 on the header | handle and send |
| 2 | group key | `gk`: `{groupId, keys: [{epoch, seed, mintedAt}], ackEpoch?, gr?, group?}` | handle and send |
| 3 | group key request | `gk{groupId}` | send when a group frame will not open (P6a2); answer (P6b) |
| 4 | group key ack | `gk{groupId, ackEpoch}` | send and handle (P6a2) |
| 5 | receipt | `ack` and/or `acks`, at most 128 ids, the forged-ack guard | handle and send |
| 6 | reaction | `rp{messageId, emoji?}`; no emoji retracts; last writer wins on `sentAt` | handle in DM and group form; send in DM form (P5e) and group form (P6b) |
| 7 | scope config | `sc`, a spool's relays and bounds, on confirmed sessions only (knit-next `33d83aca`) | unknown here: it advances the chain and does nothing, as Android counts on |
| 8 | profile | `pr{name, status, avatarHash?, version, openToChat, loraNode?, loraKey?, badges?}`, no prekey | handle and send, presentation only; `badges` dropped (knit-ios #10) |
| 9 | transfer | `xf`, only toward `CAP_DIRECT_TRANSFER` | unknown here |
| 10 | call | `cl`, only toward a profile carrying `CAP_CALL` (knit-next ADR 2026-10.3tee) | unknown here |
| 11 | presence key | `pk{g, k, ng?, nk?, p?}`, point to point, padded to 128 bytes, named layout only (knit-next ADR 2026-11.xp6d) | handle (ADR 2026-11.sv5t) and send (ADR 2026-11.prsp): "Presence keys", below |
| 14 | post-quantum root (`CTL_PQ_ROOT`) | nothing; rides the v4 init of a re-root, with `FLAG_RESET` | send on a re-root; on receipt the replacement is all it does ("The v4 init form", above) |

- **A ctl is machinery:** never stored as a message, notified or acknowledged.
- **An unknown code** still commits the chain advance and does nothing else (`InboundPipeline.kt:1191-1196`).
- **A ctl is never v1-wrapped.** Toward a peer without the ratchet, a receipt or reaction falls back to the
  cleartext frame, and a seed has no fallback: the group goes v1.
- **In the group form,** this port applies only ctl 6 (`InboundPipeline.kt:1636-1646`). Android applies ctl 7 there
  too since `33d83aca` (`InboundPipeline.kt:1924-1945` at `e63f15f4`), which this port leaves to the spool.
- **A sealed receipt purges nothing,** anywhere, and a sealed tick is sealed once and re-sent verbatim, only over a
  live link, with a group's batch carried by custody (ADR 2026-09.p6nb, amended twice). A tick to an author we are
  quiet toward is never sealed (ADR 2026-12.a4f2): it goes as the cleartext tick, point to point, and moves nothing.
- **Inline acks** (`CAP_INLINE_ACK`): up to four `acks` ride a plain sealed DM to an author whose profile has
  `0x40`, and are applied in the same commit as the message (`InboundPipeline.kt:1088-1116`). This port sends room
  ticks alone this way, on a DM's first seal, since it has no DM coalescer (phase P5d).

- **Presence keys** (ctl 11, ADR 2026-11.sv5t; knit-next `PresenceKeyPolicy.kt`, `InboundPipeline.kt:1959-1995` at
  `cad69c77b`). Applied at every origin inside the DM open's unit, from any sender with a peer row who is not us, with no
  contact, relay or link check: the listing is the gate. `PresenceKeyPolicy.receive` files them by the era the open
  committed, `OpenDelta.openedRootTag` and `openedUnderActiveRoot` (Kotlin's `OpenedUnder`, the pz9g predicate), never a
  later read of the session: an active-root open under another tag replaces what is held, a drain is ordered against the
  held keys under their own tag and never starts an era, and the three newest generations stay. A refusal (`MALFORMED`,
  `UNKNOWN_SENDER`, `CONFLICT`, `OLDER`) is `DropReason.presenceKeyRefused`, commits the chain's advance, and never feeds
  the reset heuristic. KnitStore's `PresenceKeyStore` keeps them (`MemoryPresenceKeyStore`, KnitStoreSQL's
  `SQLPresenceKeyStore`, schema v22's `peer_presence_keys`). `MeshEngine.feedPresenceKeys`, which `Mesh.settle` runs when
  its revision moved, reads the direct contacts (`DirectContacts`: `Acquaintances` with blocks applied, DM-kind ids
  parsed with `NodeId(_:)`), deletes leavers' keys (at a session's first pass every non-contact's) and lists the rest
  through `MeshTransport.listPresenceKeys`, all in one store unit, doing nothing unless it commits. The sweeps count
  (`PresenceKeyCounts.leavers`) and never log; no line, status or diagnostic carries a key or a tag.
- **Our own presence keys** (ADR 2026-11.prsp; knit-next `PresenceKeyEngine.kt`, `PresenceKeyPolicy.kt:21-213` at
  `cad69c77b`), behind `MeshConfiguration.sendsOwnPresenceKeys`, on in the app in every build and in knit-peer unless
  `--no-presence-keys`. The same pass (`feedPresenceKeys`) settles them in its store unit (`settleOwnKeys`: Android's
  `due`, a week, a day, an hour's slack, `max(last + 1, now)`), in `own_presence_keys` (schema v24), the generation's
  `last` written to the identity's Keychain item (`PrekeyRing.setPresenceLastGeneration`, key `presenceLast`) before the
  row that uses it, and clamped only at a reinstall. Once the unit commits, our current key and the departed set are
  published to the radio (`MeshTransport.ownPresenceKeyChanged`, `PresenceKeySource`), then each linked direct contact whose
  HELLO or pinned profile carries `CAP_BLIND_ADVERT` and `CAP_LINK_PROOF` and whose pinned profile carries `CAP_RATCHET`
  gets one outermost `sealControl(…, confirmedOnly: true)` with no prekey: `RatchetSessions.sealDm`'s `confirmedOnly`
  refuses inside its unit unless the session is confirmed, so a ctl 11 never starts a session or rides our own unanswered
  init or reset. Sealed, the ratchet settles, the in-memory ledger records the generations under the root the seal
  committed (read in its unit), and it goes `relay = false` over `MeshTransport.sendOverProvenLink` alone, never
  custodied, flooded or cast; `hasProvenLink(to:)` is read first, so no chain key is spent toward an unproven link. A
  committed open that leaves a confirmed session on a root the ledger does not name (the answer to our init, a reset's
  adoption) marks the pass owed (`notePresenceRootMoved`). A ledger entry whose link ends within the write-stall bound of
  its queueing is forgotten, so the next link resends. After a unit that held the settle failed, the settle sits out a
  minute, opening no unit unless the listing is due, with the end of the sit-out a deadline. The plaintext is `PresenceKeyFrame`'s, the named `MessageContent` padded to 128 bytes. A block
  withdraws the published key at once; the next pass mints a fresh pair. The trail of decisions logs only where
  `MeshConfiguration.logsPresenceKeyTrail` asks (a debug build, knit-peer); `status.presenceKeys` counts.

### Which scheme a send takes

- **A DM** is sealed with the ratchet when the peer's pinned profile carries `CAP_RATCHET` and a bundle is pinned
  (`MeshManager.kt:1287-1308`). It is v3 when the profile also has `CAP_CRYPTO_V3` and the content encodes
  compactly, and v2 otherwise.
  - `sealDm` returns nothing when there is no session and no prekey, or when a new epoch is due with no base. The DM
    then goes v1, counted.
  - A DM waits only for a bundle (`pendingKey`), so a peer pinned without a prekey gets v1 at once, and that DM is
    never upgraded.
  - In this port the switch comes first: off, nothing takes the ratchet. On, `RatchetOutbound.scheme` makes the choice
    above (phase P5b). Since phase P7f a prekey X25519 refuses is never pinned (above). One pinned before sends the DM
    v1 as `sealDm`'s `nil` does, counted with it as `dmSealedV1Fallback`; Kotlin's facade now maps Tink's throw on it to
    "cannot seal" (#172). A peer whose identity key X25519 refuses gets no v1 wrap either (`MessageCrypto.seal` answers
    `nil` with no wrap left), so its DM waits as `pendingKey`, as in Kotlin.
- **A group message** takes the group form only when every other member has a bundle whose identity key X25519 takes,
  `CAP_RATCHET` and a prekey, and the epoch's seed seals to all of them (`MeshManager.kt:1319-1353`). Any shortfall
  sends that message as v1. A member whose identity key X25519 refuses is left out of the v1 wraps and never asked for
  its key, so the rest still get the post (`recipientBundles`, `groupRatchetEligible`, #172;
  `PublicKeyBundle.hasUsableAgreementKey`).
- **Resets and seeds** are v2, the named layout, but v4 under our own unconfirmed post-quantum init; **the group form**
  is always v2.

### Post-quantum keys and the lock (`pqxdh`)

The `pqxdh` contract (§2 to §5 and §8; ADR 2026-12.w2fp, amended 2026-12-05) gives each identity two more keys and a
frame to carry them. Its default is set when the app is built (revision 43): `LaunchOptions.postQuantumDefault` is on in
a Debug build and off in a Release one (TestFlight and the App Store), which has no run-time switch, until a later order
turns releases on; `check_release_app` pins the Release default by the line logged beside it
(`postQuantumDefaultLine`). knit-peer stays on by default, a lab tool. A Release build whose identity a Debug build
published or pinned under (they share the Keychain identity) stays on by the rule below. `MeshConfiguration.postQuantum`
stays off where a test starts, as the ratchet's does.

- **The mode** (`PostQuantumMode`, decided once in `MeshEngine.init`): `off`, `on`, `kept` or `undecided`. On needs iOS
  26 or macOS 26 (`PostQuantumGate`, injectable, always open on Linux), the switch (`MeshConfiguration.postQuantum`, a
  Debug build's `-pq on|off`, knit-peer's `--pq` and `--no-pq`, on by default in a Debug build and knit-peer, off in a
  Release build) and the ratchet. Below iOS 26 the gate
  stays shut with the switch on: no KEM prekey, no `CAP_PQ`, no `pqkeys`, and v3. Once this identity has published `pqkeys` or pinned
  a peer's ML-DSA key it stays on whatever the switch says, and every mode but `off` runs the ratchet.
- **The ML-DSA-87 identity key is derived, never stored** (`PostQuantumIdentity`): ξ = HKDF(ikm = `signingSeed`, salt
  = 0×32, info = `knit/pq/v1/mldsa87`, L = 32) is its seed. Signing is pure ML-DSA with an empty context, randomized on
  both backends, so a signature is verified, never compared.
- **The KEM prekey** is ML-KEM-1024, kept as its 64-byte seed `d‖z` in the identity's Keychain map under `pqPrekeys`
  (`[{id, seed, createdAt, sig}]`, newest first), beside `pqPublished`, the last `pqkeys` version
  (`PrekeyRing+PostQuantum`). `kpkid` has its own space from 1. A rotation of the X25519 prekey mints one in the same
  write, and five are kept. `sig` is Ed25519 over `"knit/dm/v4/pqspk" ‖ u32be(id) ‖ pub`, kept from the mint. Keys are
  built from the seeds inside the gate, never stored as CryptoKit types, which exist only from iOS 26.
- **The `pqkeys` frame** (`PqKeysContent`, `wire-format.md`) carries `version`, the KEM prekey and the identity key,
  whose signature covers `"knit/pq/v1/pqkeys" ‖ nodeId ‖ sigPub ‖ hpkePub ‖ u64be(version) ‖ u32be(kem.id) ‖ kem.pub`,
  1,687 bytes. It is published on the first mint and on each rotation and at no other time (`ensurePqKeysPublished`,
  `reservePqVersion`), kept with a pending flag in `own_pqkeys_frame`, and flooded once a neighbour is linked.
- **Receiving one** (`handlePqKeys`) runs the contract's nine steps, cheapest first: a pinned sender who isn't us, the
  frame signature, the lengths, the order (5 minutes ahead, 28 days old, the watermark), `kem.sig`, FIPS 203's modulus
  check (`PostQuantumCrypto.acceptsEncapsulationKey`, since CryptoKit on macOS 27 takes a bad key at import), the pin,
  `idk.sig`, then the pin itself. An unpinned sender's frame is dropped with no key request. Off and undecided builds
  keep frames to serve after the cheap checks and pin nothing.
- **The lock** (§8, revision 10). A peer is locked once its ML-DSA key is pinned and it is in the keep set
  (`isAccepted(peer, Acquaintances, blocked:)`). A locked row's ratchet bits and X25519 prekey survive any profile
  (`readProfileRow`; `PeerStore.upsertUnlocked` writes everyone else's), `CAP_PQ` is sticky for every pin, and a
  `pqkeys` frame under another ML-DSA key is refused (`pqPinRefused`). What the lock refuses on the ratchet's side is
  under "The v4 init form", next.

### The v4 init form (`pqxdh`)

A DM session's root may be hybrid, X25519 and ML-KEM-1024 (the `pqxdh` contract, §6 and §7; ADR 2026-12.w2fp).

- **The scheme is the row's.** `RatchetEngine.seal` takes a `SealPlaintext` (the named layout always, the compact one
  when the peer reads v3) and picks a `DmScheme` from the session inside the seal's unit: `.pqInit` (v4, named) while
  our own post-quantum init is unconfirmed, then `.compact` (v3) when offered, else `.named` (v2). No caller picks it.
  `FLAG_RESET` is set on the header before the AEAD (`resetFlag`), since v3 and v4 bind it.
- **Who initiates v4.** `RatchetSessions` takes a `peerKem` reader, built in `MeshEngine.init` over
  `PostQuantumReadiness.kem`: the peer's pinned KEM prekey while post-quantum is on and the `pqkeys` frame it came in is
  no older than 28 days. A session or a re-root started toward a ready peer is v4; a session already held is sealed on
  as it is. Our own pending init is judged in §7's order before after-wipe (revision 37, `RatchetResetPolicy.plan`'s
  `readyKpkid`): a superseded prekey re-roots it, its `pkid` or, while ready, a v4 init's `kpkid`
  (`.initOnARetiredPrekey`); inside our own pending classical reset's floor any cause toward a ready peer is declined
  (`.resetInFlight`); then a classical init toward a ready peer is re-rooted, never marked (`.classicalInitTowardReady`).
- **The row.** `initiate` stores `kpkid` and `kct`, never the secret; the confirm, a race loss, a replacement and a
  reclaim clear them. `postQuantum` and `previousPostQuantum` are set outright at every era change (establish, replace,
  race either way, reclaim's swap, our own re-root, `retirePrevRoot`).
- **The open.** `open(_:header:scheme:...)` refuses a header that does not fit its scheme as `BAD_HEADER` before any key
  work (a v4 without init or `pq`, a `kct` not 1,568 B, a `kpkid` below 1, `pq` on v2 or v3, a nonce on v3 or v4; a v4
  with `keys` is `RatchetInbound.frame`'s). Every root derivation reads `OpenContext.responderKeys(for:)`, so an unknown
  or rotated-out `kpkid` is `EPOCH_GONE`; a decapsulation that throws is the catch-all; a tampered `kct` is `AEAD_FAIL`.
  The session layer checks the header before its stale-init check, which may decapsulate. The `pe = 0` base is the
  X25519 prekey alone only for the init the session is anchored on; any other init needs both halves, or reads
  `EPOCH_GONE`.
- **The kind rule.** In a race a post-quantum init beats a classical one whatever the ids, and a race lost by kind never
  reclaims; a classical init never replaces a post-quantum root (`Failed.downgradeRefused`, uncounted here: above
  `DUPLICATE` when flagged `FLAG_RESET`, below it otherwise). The remnant guard goes by kind first, then by ids
  (contract revision 13), so a post-quantum init over our classical root is never a remnant.
- **Routing.** `RatchetInbound.isDmRatchetForm` is the wire rule (v2, v3, v4: the spool's DM scopes and the replays);
  `opensDirect(_:postQuantum:)` is the routing gate (v4 only when post-quantum is not off). The unsigned door refuses
  any init carrying `pq`.
- **Counted** as `pqRoots` (`RatchetSessions.pqRoots`, `PostQuantumCounts`, `MeshControl`'s status): our mint at its
  seal's commit, the peer's adoption at its open's commit.
- **The target.** `RatchetSessions.pqTarget`, set by `MeshEngine.attachPostQuantumReads`, answers a
  `PostQuantumTarget` inside the seal's unit: `.ready(kem)`, `.waiting` (a locked peer this phone is not ready toward,
  or a read that failed, never classical) or `.classical`. Waiting, a seal with no session answers `waitsForPostQuantum`
  and the DM waits; `sealStatic` never seals v1 to a locked peer; a `pqkeys` pin flushes (`postQuantumPinned`).
- **The lock's refusal.** `OpenContext.peerLocked` (`RatchetSessions.pqLocked`, unreadable counts as locked) refuses a
  classical init with no session, in the race branch and in the replacement, past the anchor, the held roots and the
  staleness check; an init deriving the draining `prevRoot` is exempt. `MeshEngine.downgradeRefused` counts
  `pqDowngradeRefused` once per sender and frame id (`PqCountedRefusals`, revision 37; re-serves and spool copies of a
  new id included) and, for a first verdict that may be evidence, through `RatchetSessions.downgradeEvidence` (era, our
  own pq init, the 6 h floor on `lastUnreadableResetAt`; the pin-time rule is a v1 DM's alone), sends the v4 reset
  through the owed-downgrade path (`oweResetAfterRefusal`), which raises a `refusedClassicalInit` want while not ready
  (asked only while the peer is in the keep set) and keeps the reset owed in `RemnantResets` when it doesn't go. A direct contact is reset at once; roster-only peers share `PqRosterResetBudget` (4 an hour), past which the
  3-frame heuristic decides (`pqRosterResetsDeclined`). A lock that cannot be read leaves the frame for the replay.
  `refusesV1Direct` refuses a locked peer's v1 DM, leaving it for the replay when the lock cannot be read.
- **The re-seals.** `OpenDelta.abandonedOwnInitAt` and `abandonedOwnReset` (the race) drive `resealAbandoned`: the whole
  unacked day after a kind loss or a race over our own pending re-root or reset (won: only while no peer init is
  anchored; lost: over our own re-root or a pending classical reset as §9 defines it, `RatchetEngine.isPendingClassicalReset`,
  whatever the slot holds, revisions 37 and 40), coalesced with a reset ctl in the same frame, and our reset's
  ask again under the adopted root, toward a kept peer alone. A re-root over our own pending classical init re-seals the
  day too (ADR 2026-09.2ved, amended).
- **The re-root.** `RatchetResetPolicy.Cause.pqRoot` with `CTL_PQ_ROOT` (`pqRootPlaintext`), or `CTL_SESSION_RESET` over
  our own pending classical reset, `ResetStamp.pqRoot` stamping `lastResetSentAt` alone; its send epochs number past
  every local epoch still held (`initiate(afterEpoch:)`) and our receive state stays, as a reset toward a peer carrying
  `CAP_PQ` or pinned does (`RatchetSessions.pqPeer`, revision 22's F1), where a classical peer's reset restarts at 1 and
  purges; `resetPlan` declines it over a pq root, inside our pending reset's minute and while the responder's skew wait
  runs. `reRootAtSeal` seals it in a DM's send unit before the DM; `reRootAtOnceIfDue` (smaller id, keep set, a DM in
  7 days, `PqRootPacer`: 4 in flight, 30 an hour, 15 min) runs at a pin, at accept and at the heal, whose sweep covers
  every classical session, confirmed or not (`RatchetSessions.classicalSessionPeers`, Android's tick).
- **Ticks and key requests** start a session as any seal does, v4 toward a ready peer, accepted or not (§7 as written,
  the `quiet-ticks` contract).
- **Revision 22 to 26's repairs** (ADR 2026-12.w2fp, amended). The ✓✓ filed under an abandoned classical init's root
  (`OpenDelta.abandonedOwnRootTag`, `DmReAckLedger.sealedUnder`) are re-sent under the root held now, or wait apart in
  `QuietReAcks` toward a quiet, unaccepted row. While `prevRoot` drains, `RatchetRetention.retiredLocalEpochs` retires
  nothing as acked past (`drainsUntil`). A locked peer's unflagged classical follow-up is read read-only at all three
  refusal sites (`followUpCandidates`); that read or the race remnant's (`OpenDelta.readClassicalRemnant`) makes our own
  v4 `UNREADABLE` reset owed, uncounted, through the refusal's floors (`oweResetAfterRemnant`,
  `sendOwedDowngradeReset`), once per ephemeral and per peer per 6 h, retried at the pin and the heal (`RemnantResets`,
  revision 28; the entry keeps the remnant's id, signed time and init stamp, compared raw and stored clamped, re-runs the gate at each retry and
  settles a day after its newest remnant or by the clock rule, with no root tag, and a re-raise runs at once with its
  declines kept, revisions 29 to 33). `downgradeEvidence`'s own-init gate holds only while
  our v4 init is unconfirmed (revision 30). The reinstalled node's reset toward a `CAP_PQ` peer is held
  (`reinstallResetWaits`) and fires at the pin, an accept, a verify or an unblock toward a kept peer or a group co-member
  (`releaseOwedReset`), never dropped, and always after the remnant's owed v4 reset is retried at the same trigger
  (revision 34). A DM written to the peer is no such trigger (`onAuthoredDm(_:)`, Android's `onAuthoredDm`). A release
  declined for a reason that will clear (`heldResetClears`: the law's three, our own reset in its floor, no usable
  prekey, a failed send or store; and qerd's minute after the peer adopted an init or a reset of ours; not ready or not
  kept is no decline, and drops the retry so the hold waits for a trigger)
  keeps the hold, retried at the next trigger and at each heal past a back-off from 60 s to 6 h (`retryHeldResets`,
  revision 38); a reset of ours that went since the restore ends it before anything is sealed (`restoreDone`), unless
  our pending init names a prekey the peer no longer pins, which §7's first rule re-roots. A counted refusal's
  reset that doesn't go is owed in the same table as a remnant's (`OwedRemnantReset.remnant` false), retried at the pin,
  the heal and before a held restore reset, its era gate run again, and expires a day after its newest refusal.
- **Revision 37's tables.** The KEM prekey rotates on its own 7-day age, in the X25519 rotation's write when both are due
  and never younger (`PrekeyRing.rotateIfDue`; a reinstall's forced rotation mints both). `PqKeysPool` keeps three tiers
  (revision 39): a direct contact's frame (`Acquaintances.knows`) is never evicted; a frame kept only through the
  roster of a group the user accepted (`.roster`, kept and not direct, exactly the keep set's own read) has its own 2 MiB
  tier, oldest first, and stays under the churn limit; the rest is the 256 KiB pool, strangers first (a member of a group
  never accepted among them), then linked peers (`.known`). An evicted debt's one-off want ends with it, and the heal's
  sweep spares only the wants of debts still inside their day. A full `RemnantResets` gives a
  roster-only debt up to a direct contact's, and otherwise evicts the oldest debt of the lowest tier present
  (`OwedRemnantReset.direct`, revision 42). A one-off refused-init want lives while its peer's debt does, past the 30 min
  expiry (`PqKeyWants.sweep(now:owed:)`), and ends with it (`settleOwedReset`). A re-raise keeps the larger stored stamp, and a
  remnant's signed time is stored clamped as a refusal's is. A stranger asking for `pqkeys` is charged its own bucket and
  the strangers' shared one (`PqKeyAnswerBudget`). A re-root carries `CTL_SESSION_RESET` over any pending classical reset of
  ours (`RatchetResetPolicy.isPendingClassicalReset`), whatever the previous-root slot holds.

### The group form

- **Seeds.** Each member mints a random 32-byte seed per group epoch, with no DH (`GroupRatchetCrypto.kt:30-76`):

  ```text
  epoch      okm = HKDF(ikm = seed, salt = zero,
                        info = "knit/group/v1/epoch" ‖ "{groupId}|{senderId}|" ‖ u32be(e), 64)
             chainKey0 = okm[0..<32]; export = okm[32..<64]
  chain      mk = HKDF(ck, zero, "knit/group/v1/mk", 32);  next ck = HKDF(ck, zero, "knit/group/v1/ck", 32)
  ```

- **The frame** is `{v: 2, nonce, ct, keys: [], g: {se, n}}`, with the AAD `"{id}|{senderId}|{sentAt}|{groupId}"`.
- **Seeds travel only as v2 `CTL_GROUP_KEY` DMs**, through an outbox that is the truth, not custody.
  - They are acked with ctl 4, and re-sent no more than every 15 min per group, member and pairwise root, backing off
    while unacked (ADR 2026-12.a4f2).
  - A reset forces the flush.
  - A request (ctl 3) is answered (`MeshManager.kt:1444-1484`).
- **Adoption** goes by `(epoch, mintedAt)`, at most four a day per group and sender
  (`GroupRatchetEngine.kt:204-229`, `GroupRatchetSessions.kt:274`).
  - A seed for a group we don't know pins the roster from `gk.group`, or parks before the commit. The park holds
    1 h, 64 frames, 16 per group.
  - Custody is replayed after an adoption, at a group's first sight, and hourly (`InboundPipeline.kt:1151-1156`,
    `MeshManager.kt:1739-1800`).
- **A send epoch advances** at 200 messages, at 24 h, and on a leave or a rejoin.
- **A retired chain never reuses its epoch number** (knit-next `0f519d71`, knit-next ADR 2026-10.xgwj).
- **This port, as of phase P6b,** has the engine, the store and the facade, receives the group form with the switch on
  (below, "The engine's group arm"), and sends it ("The engine's group send arm"). With the switch off nothing changes,
  on the air or in the stores.
  - The store is `GroupRatchetStore`, schema v18: Android's four `group_*` tables as its database v23 has them,
    `STRICT`, every id a UTF-8 `BLOB`, without `export` and `updatedAt`. Our send chains are keyed by group and epoch,
    a sender's receive chains and skipped keys by group, sender, epoch and mint, and the seed outbox by group and
    member.
  - A retired chain is a row whose seed and chain key are empty and whose count is at the cap, so the next mint numbers
    past it and no re-distribution serves it (`GroupRatchetRetention.retired`). The store's `retireSendChains`,
    `deleteKeySend` and `purgeGroup` run in the roster's units (phase P6b), as Kotlin's `GroupRepository` calls the store
    directly (`GroupRepository.kt:133-134`, `:163`, `:191`, `:211`).
  - Retention is `GroupRatchetRetention`'s, which both stores apply. A skipped key lives 48 h from its creation and a
    receive chain 48 h unused. The group's skipped keys are capped at 2,000 apart from the DM's, oldest first, a tie
    going by group bytes, sender, epoch, mint and index where Android leaves it to SQLite, and the SQL store deletes
    each by the column bytes it read. Our newest send chain always stays, retired or not, and the previous one drains
    48 h past the newest's mint.
  - A wiped sender's two eras both open only at a receiver that adopted the old seed first. One that meets the re-mint's
    seed first refuses the old one as `stale` and drops that era's unopened frames, as A9's `groupRestoreRemint` pins.

### Threading and the store

- **Android** opens in two phases: a peek with no lock feeds moderation, then a commit under the one ratchet mutex,
  inside a database transaction, writes the session and the message row together (`RatchetSessions.kt:166-236`,
  `SessionTransactor.kt`). The transaction is outside and the mutex inside, on every path.
- **This port's engine** is one synchronous actor, and moderation runs after the row is stored, so one phase is
  enough.
  - The store unit is outermost. The ratchet's change commits together with the row, the inline acks, a seed's
    adoption and the rest, or nothing does.
  - On a failure nothing is delivered and nothing is sent. A send persists its advanced chain before the frame
    leaves.
  - In Swift the unit is `StoreTransactor.atomically` on `MeshStores.transactor`: the `KnitDatabase` itself, or a
    `MemoryTransactor` over the memory stores (ADR 2026-10.5sk9's P4a amendment).
  - Any store error fails the unit, a read's as well as a write's, except a blob's file error, which is reported and
    fails nothing. A `nil` or `false` from a blob's bytes inside a unit may only mean doing nothing (as
    `notePlainHash` does), never a decision.
  - Only the outermost unit's `.committed` lets the work after the commit run. A nested unit answers `.joined`, and
    its caller hands that work up through the outer body.
- **The session facade, `RatchetSessions`** (KnitMesh), decides and writes inside one unit per call, and reads the
  store inside it too, so a store that cannot answer fails the unit rather than deciding on its fallback.
  - An open's changes commit with whatever its caller writes in `alongside` (the message row and its inline acks, or a
    ctl's effects), or none do.
  - Each call answers `settled` (its unit committed as the outermost, or changed nothing), `joined` (it ran inside a
    caller's unit: what it made stands, may be sent or delivered, and moves the floors through `settle` only once the
    caller's outermost unit commits) or `failed` (nothing persisted, nothing used, and an inbound frame is kept in
    memory as the copy that failed, and opened again at the next sweep: `RatchetReplay`).
  - Its floors live in memory: the replacements adopted, our init's answer, our resets for a peer with no session row,
    and the heuristic's ids, which compare by their bytes. They die with the process, and each moves only after a
    commit, save that a frame the heuristic counts joins its ids at once, as on Android; only their clearing waits for
    a commit. `sealResetDm`'s decline reads the persisted `lastResetSentAt`.
  - `noteUndecryptable` runs the era gate itself (`InboundPipeline.kt:1835-1856`): a unit that only reads the session
    row, then `isLiveEvidence` on the frame's signed `sentAt`, as it arrived and never clamped, then the ids and the
    6 h floor, from the later of the stamp the unit read and the one held in memory. A unit that fails counts nothing,
    so a store that cannot answer neither lets a frame of an era left behind into the ids nor buys a reset (knit-next
    `d7487392`, `cf447a9b`). Nor does a call inside a caller's unit, whose joined open or reset clears the ids only
    once that unit commits.
  - The init's prekey is looked up by the id the init names, and one under another id counts as none
    (`RatchetSessions.kt:140`).
  - A key X25519 refuses, from a peer's signed prekey or an init's ephemeral, commits nothing and counts toward no
    reset: a seal answers `refusedKey`, and an open `rejected`.
- **The group facade, `GroupRatchetSessions`** (KnitMesh, phase P6a1), runs as `RatchetSessions` does: one unit for each
  call on the store, the store read inside it, joined to a caller's unit when one is open, and `settled`, `joined` or
  `failed`.
  - An open's changes commit with what `alongside` writes, or none do. An open moves no floor.
  - An adoption belongs inside the open of the `CTL_GROUP_KEY` DM that carried it, as Kotlin's `adoptSeeds` runs inside
    the DM's commit (`GroupRatchetSessions.kt:115-118`), and answers `joined` there. Each seed goes by
    `(epoch, mintedAt)` against the newest mint held, so a re-serve is acknowledged again with no chain moved. The roster
    gate is the caller's.
  - A seal reads, mints when the advance rules say, seals and persists in one unit, so the chain is stored before the
    envelope is answered. A minted seed comes back for the caller to distribute, and the outbox rows to record, before
    the frame floods.
  - Its floors live in memory and die with the process, as Kotlin's do (`:36-43`). Fresh adoptions per group and sender
    stop at four a day (`:274`), and that floor moves only once the outermost unit commits, where Kotlin stamps it inside
    the transaction. It reads only what has settled, so the caller settles each DM's open before the next one opens.
  - The key-request heuristic counts three distinct frame ids of the last eight, under a floor of one request an hour
    per group and sender. Its ids join at once, on the drop path outside any unit, as Kotlin's do, behind the 48 h age
    gate on the frame's own signed `sentAt` (`InboundPipeline.kt:1700-1701`). `markKeyRequested` is the caller's, once
    its request's unit commits.
  - Its sweep runs in a unit of its own. The engine runs it beside `RatchetSessions.sweep`, at start and every hour, with
    the switch on, as Android's `sweepKeyRetention` runs both (`MeshManager.kt:988-993`; phase P6a2).
- **The engine's receive arm** (`MeshEngine+RatchetInbound.swift`, phase P5a), with the switch on, takes a DM-form v2 or
  v3 frame addressed to us (`decryptAndDeliverV2`, `InboundPipeline.kt:1008-1104`):
  - It refuses before the engine what Kotlin's pipeline refuses there (`RatchetInbound`): no header, the DM form
    addressed to a group, a v3 nonce that is not empty, a v2 nonce that is not 12 bytes. All are `BAD_HEADER`, and none
    counts.
  - The open's `alongside` decodes the plaintext by version and writes, in the open's unit, the message row with its
    inline acks, or what a ctl applies: receipts under the forged-ack guard, a DM-form reaction, a sealed profile's
    presentation. A plaintext that will not decode, or an unsigned frame that is not a receipt, answers `nil` and
    abandons the open, so the chain index stays unspent, as Kotlin's peek leaves it.
  - Everything that is not a store write waits for the unit's commit (`RatchetArrival`): the events, a refused
    reaction's count, a photo's fetch or local copy, and the acknowledgement, sealed since phase P5d toward an author
    who can read it (below).
  - A typed failure from a signed frame that counts arms the reopen guard (`Router.reopen`, ADR 2026-11.em74) and goes to
    `noteUndecryptable` outside any unit; when the heuristic fires, the reset goes out as Kotlin's `originate` sends a
    frame, signed once, carried in our own custody and flooded, with no row (`sendSessionReset`).
  - A unit that fails counts `storeRefused`. The copy that failed is kept in memory, with the route it came by, and
    opened again at the next sweep (`RatchetReplay`): custody keeps the first bytes stored under an id, which for a
    peer's re-seal after our reset is the seal that could not open, and it lists the id in our digest, so no neighbour
    serves it again. A first verdict's id is also let past the router once, for a copy a neighbour's back-fill brings
    before the sweep. Kotlin replays nothing.
    - A copy goes as soon as any copy of its id opens and commits, whatever its origin (`forget`): a ctl frame never
      has a row, and opened again past an era change it would apply a second time.
    - The sweep decides the rest by the row, read in a unit of its own: a row lets the copy go, so a DM delivered
      before its copy failed, or deleted, is not acknowledged again; a read the store fails keeps the copy; with no row
      it opens. For a ctl frame it does nothing, and only `forget` lets one go, once another copy commits after it was
      kept: a copy kept after its frame had committed, opened past an era change, applies again (the ADR's limits).
    - An id kept twice keeps the later copy, but an unsigned copy never displaces a signed one: an unsigned twin of a
      signed frame is a stripped capture.
    - The copies stop at 1,000 and 4 MiB, a memory bound in custody's and the parking lot's units, oldest dropped
      first. A copy that leaves memory, by the cap or with the process, fares by what custody holds: the frame as it
      came opens at the next start with the era held and its first verdict lost; a re-seal is lost, at Kotlin's level,
      since custody holds only the old seal; a frame custody never stored comes back by back-fill as a first verdict;
      a live-link tick is lost, at Kotlin's level, since its author sends it over the link once and drops it
      (`AckSync.kt:212`, `:648`).
  - At start, every custodied ratchet DM to us with no row is opened again, only to deliver it
    (`RatchetInbound.Origin.startReplay`): its first verdict, if it had one, came before the restart. A failure counts
    under its reason alone, never toward a reset and with no copy past the router, and the open holds the era. It
    applies no reaction (ctl 6) and no profile (ctl 8): both are ordered by a stamp `clampFuture` set at the first
    open, and one first opened from a peer more than five minutes fast would apply again higher and outrank a newer
    one. A ctl frame from the era we hold drops as `DUPLICATE`; one from an era the pair has since left can open again
    under that era's draining root, since leaving it purged the receive state that spent it, for as long as custody
    keeps it (24 h), and there a receipt applied before flips nothing new and a reset's marker applies nothing.
  - A failed unit's frame whose process dies before the sweep loses its first verdict, Kotlin's level. Where custody
    holds it as it came, the start opens it with the era held, so one that would have moved the era waits for a start
    after the peer's next live frame has; a re-seal is lost outright.
  - **A frame whose init a session of ours anchored before a reinstall** fails as `Opening.stale` (phase P7h, ADR
    2026-10.wcex):
    - it counts toward the heuristic only as `NO_SESSION`, so only while no session is held, and lets one copy of its
      id past the router;
    - it is never answered, and neither is a copy that opens read-only (`Opening.openedStale`);
    - at a signed frame's first verdict it calls for our flagged reset at once
      (`RatchetResetPolicy.resetsOnAnsweredInit`) while no session is held, or while the one held is our own unanswered
      init with no reset since it;
    - the reset goes through `sendSessionReset`, which re-roots in the first state and marks the init in the second. The
      peer adopts it in either node-id order, and `lastResetSentAt` is the loop guard.

    An anchored init is kept in the identity's item only once the session anchored on it is no quiet responder
    (`QuietSession.keepsAnchor`, `weAreInitiator || sendChainKey != nil`, the negation of `owesAnswerOnAccept`; ADR
    2026-10.wcex, amended by ADR 2026-11.a25p): judged after every committed open (a reclaim's is kept at once), and kept
    after the outermost commit of the first seal that ends the quiet (`Settlement.keepsAnchor`, `MeshEngine.settleSeal`),
    an answer, a receipt or a seed's ack among them. Each start keeps, in one write, any such anchor the item lacks
    (`keepAnchoredInits`). A quiet responder sealed nothing the peer holds under its init, so a reinstall that lost it
    rebuilds the session fresh from the peer's next copy instead of reading it as a lost session's.
  - Once a reset's first verdict commits, however it opened (a root adopted, a race won or lost, a marker under the
    session held), our unacked DMs to its sender are re-sealed, as Kotlin does (`InboundPipeline.kt:1137-1148`), through
    the send arm below. A kept copy whose unit failed re-seals when the sweep's open of it commits, which is that
    reset's first committed verdict. Never from the start's replay.
- **The engine's group arm** (`MeshEngine+GroupRatchetInbound.swift` and `+GroupRatchetSeeds.swift`, phase P6a2), with the
  switch on (`InboundPipeline.kt:1440-1730`, `MeshManager.kt:1739-1830`):
  - A `CTL_GROUP_KEY` opened in a DM's unit adopts its seeds in that unit, for a group we hold, have not left, and whose
    effective roster has the sender, and only when it carries keys; a root-only one commits the advance alone, its `gr`
    typed and not yet acted on (ADR 2026-11.73y4). Once the unit commits, the facade settles, each DM's open before the next opens, then a
    `CTL_GROUP_KEY_ACK`, always v2, goes in a seal of its own, then the sender's group frames our custody holds open
    again. A `CTL_GROUP_KEY_ACK` moves the outbox's row in its own DM's unit. A key request commits the advance, and its
    first verdict is answered after the commit (phase P6b, below). Seeds and acks apply at every origin, the start's
    replay included: an adoption goes by the sender's own `(epoch, mintedAt)`, never a stamp of ours.
  - The roster gate comes first, inside the open's unit: a seed for a group we hold no row for, or from a sender we hold
    as departed, abandons the open with its chain where it was. At its first verdict it then pins the roster it carries
    through `reconcile`, Kotlin's door with its checks, and opens again on the ordinary path once that row admits the
    sender; otherwise it parks in `PendingGroupKeys` (1 h, 64 seeds, 16 a group, in memory), and a full group takes the
    ordinary path. Any roster that lands releases the parked seeds whose sender it admits, past the router, as they came;
    a departed sender's seed waits for that sender's own rejoin, its clock untouched. At the start's replay such a seed
    is left in custody unopened, since the park is in memory: a group's first sight opens again every ratchet DM our
    custody holds from its effective roster, oldest first, except the seed pinning the row and the seeds just released.
    That replay holds the era, as the start's does, where Kotlin's is a first verdict: a frame from an era the pair has
    left would otherwise apply a reaction or a profile again, re-seal for a reset, or race the session with its old init.
  - A v2 frame addressed to a group opens after its roster's reconcile, in one unit with its message row or, of the
    ctls, a group reaction (6) alone; every other ctl commits the advance. A frame with no group header is
    `GROUP_RATCHET_BAD_HEADER`, and a v3 one stays `RATCHET_BAD_HEADER`. Our own frame, served back after a reinstall,
    drops as `GROUP_RATCHET_NO_KEY` before the open and asks nobody. A group reaction applies at every origin: a key is
    spent by its full key, and a chain is swept only after 48 hours unused, by when every frame it opened has left
    custody, so only a frame's first open applies it.
  - `NO_KEY` and `AEAD_FAIL` feed the key-request heuristic outside any unit, on the frame's signed `sentAt`; when it
    fires, a `CTL_GROUP_KEY_REQ` to a pinned peer with `CAP_RATCHET`, v2, with its prekey where no session is held, goes in
    a seal of its own, and `markKeyRequested` follows its commit. `DUPLICATE` and `BAD_HEADER` never count.
  - A unit that fails counts `storeRefused` and delivers nothing; the frame stays in custody, where the hourly replay of
    every undelivered group frame opens it again. Each replay goes past the router with the frame's row read in a unit of
    its own first, and reads custody without writing it. At start the DM replay runs before the group replay, so a seed
    whose unit failed before a stop adopts, and opens the frames it keys, before they can count as keyless again.
  - `MeshEngine.groupCounts` holds Android's `groupSeedsHeld`, `groupSeedsReplayed`, `groupSeedsAdopted` and
    `groupKeyRequestsSent`, and since P6b `groupSealedRatchet`, `groupSealedV1Fallback` and `groupSeedsSent`. Since P7d the
    control surface's `ratchet` reply carries all seven as `groups` (`Mesh.groupCounts`); per-group state it still does not.
- **The engine's group send arm** (`MeshEngine+GroupRatchetOutbound.swift` and `+GroupRatchetSeedSends.swift`, phase P6b),
  with the switch on (`sealEnvelopeFor`'s group arm, `MeshManager.kt:1304-1515`, `:1838-1849`, `:2227-2247`):
  - The form is all or nothing per frame. The send's unit reads every other member's pinned row once
    (`GroupRatchetOutbound.form`). Only if each has a bundle, `CAP_RATCHET` and a valid prekey does the frame go in the
    group form; otherwise it goes v1 to the bundles that read returned. Every send decides again. A blocked member counts
    like any other.
  - The message's row is saved waiting first. One store unit, the outermost, then holds the group seal and any mint, each
    new seed's DM-ratchet seal to every member with its outbox row (`markKeySent`), every signature, our custody's copy of
    each frame, and the cleared `pendingKey`.
  - The group-form attempt is a unit nested inside it. A seed that will not seal to one member undoes the mint, the
    chain's advance and the seeds already sealed, and the frame goes v1 in the outer unit, counted as
    `groupSealedV1Fallback`. Kotlin keeps the mint and the seeds it already sent.
  - Once the unit commits, the seeds settle and flood, then the frame, then the counts and `.sent`. If the unit fails, the
    row stays waiting, nothing goes on the air, and the heal seals it again (`retryWaitingGroupMessages`).
  - A seed DM is a `CTL_GROUP_KEY`, always in v2's named form. It carries the group's founding roster (`toFoundingInfo`:
    the founding set, the creator and the name, never the photo) and never a root (`gr`). It floods and sits in custody
    like any chat and never makes a row. A first distribution has no floor.
  - Our unacknowledged seed goes again, floored, when the member's profile arrives, at each link-up and at each 60-second
    re-offer (`MeshManager.kt:2467`, `:2521`). After the member's reset's first verdict it goes forced past the outbox's
    ack. A key request's first verdict is answered after its commit with every seed we retain, current and draining, when
    we hold the group, have not left it, and the requester is on its effective roster. The answer never advances the
    epoch. Each re-send is its own unit.
  - The seed floor (`GroupSendFloors`, in memory, on our monotonic clock) is 15 minutes per group and member under one
    pairwise root, fingerprinted by the root's tag, so a seed sent under a root the member has since left holds nothing
    back. Each re-send the member leaves unacked doubles it, 15, 30, 60, 120, 240 and then 480 min at most, and it drops
    back to 15 min on the member's ack of the stamped seed (not a stale ack), its key request, a new epoch of our chain,
    a new root or the member's reset; a new seed's first send goes at once (ADR 2026-12.a4f2, the `quiet-ticks`
    contract's revisions 4 and 5). The floor is stamped once the unit commits, with the root the seed went under; Kotlin
    stamps the root it read before the seal. A seal that cannot be made once the floor is open stamps it too, and a unit
    that fails stamps nothing.
  - A group reaction goes in the group form as `CTL_REACTION` when every other member can read it, with its seed sent as
    for a message. Otherwise it goes as the cleartext frame, counted.
  - The roster's units carry the group form's state (`GroupRepository.kt:108-194`):
    - A departure retires our send chains and drops the leaver's outbox row together with the roster's shrink, so the
      next send mints past the retired epoch for the members who remain.
    - A member's own rejoin retires them too: with the switch on at most once an hour per group and member
      (`rejoinRekeyDue`, held in memory, stamped after the commit), and with it off at every rejoin.
    - Our leave purges the group's state and keeps the retired number (knit-next ADR 2026-10.xgwj).

    The departure's, the rejoin's and the leave's ratchet writes run whatever the switch says: they only ever take key
    material away, and write nothing on a store the switch never wrote to. A unit that fails writes nothing and counts
    `storeRefused` for a frame. A frame whose roster write failed waits in our custody for the start's replay, and with
    the switch on the hourly one: a chat, and since phase P7a a `groupleave` or `groupupdate` too, which Android loses
    (below). The port has no local group delete and never holds an outbox row for itself, so Kotlin's `forgetSelf` has
    nothing to forget here.
  - **Lost roster frames replayed** (phase P7a, a deliberate difference from Kotlin, whose `replayCustodiedGroupFrames`
    reads group chat alone, `MeshManager.kt:1739-1764`). The start's and the hourly replay take our custodied
    `groupleave` and `groupupdate` frames from others in the same pass and order as the chats, past the router, through
    `handleGroupLeave` and `handleGroupUpdate` as `.startReplay`; the instant replay stays chats only. A replay never
    undoes a later state: `GroupRoster.depart` answers nil for a departure already recorded and for a leave no newer
    than its sender's rejoin, a `reconcile` that changes nothing opens no unit, and a leave its sender acted after is
    skipped, the case where the leave was lost and the rejoin left no stamp: their own newer roster-carrying frame in
    our custody (`GroupRoster.outlives`), or their newer message, rename, photo or rejoin row in the thread
    (`GroupRoster.actedAfter`, over `MessageKind.showsMemberActing`, the list retention keeps by; ADR 2026-11.ra3t), which
    outlasts custody's group bucket. Both are checked only for a leave that would
    depart someone, so the pass stays linear for leaves already applied. A replay takes a photo with no clock while
    none is held. A replay counts no block, refusal or undecodable payload again, so
    `status.dropped` does not climb at every start; a blocked sender's leave applies at the first start after the
    unblock, where Android keeps them on the roster. A replayed roster, a group chat's included, keeps the row on a
    tie (`GroupRoster.keepsTies`): a first verdict gives a tied name or photo to the incoming frame as Kotlin does, and a
    replay changes them only for a strictly newer clock, so no start writes a notice for a tie.
- **The engine's send arm** (`MeshEngine+RatchetOutbound.swift`, phase P5b), with the switch on, takes a DM to a peer whose
  pinned profile carries `CAP_RATCHET` and a bundle (`sealEnvelopeFor`, `MeshManager.kt:1267-1308`):
  - One read of the peer's pinned row decides the scheme, and the v1 arm seals to the bundle that read gave. A read
    that fails leaves the DM waiting, and a flush whose read fails leaves every waiting DM waiting: a second read could
    find the row and send a ratchet peer v1, uncounted and never upgraded. Kotlin's read throws when it fails, and
    nothing is sealed (`MeshManager.kt:1290`, `PeerRepository.kt:138`).
  - The row is saved waiting first. One store unit, the outermost, then seals through `sealDm` joined to it, signs the
    frame once, clears `pendingKey` and takes the frame into our own custody. The settlement, the router's mark, the
    transport's send, the count and `.sent` wait for the commit. A frame whose unit committed survives a crash before
    its send when custody keeps it: custody keeps no DM that waited more than a day, none past our 200 newest frames,
    and none past its 1,000 newest.
  - The facade's `unavailable` and `refusedKey` seal the same content v1 to the pinned bundle inside the same unit,
    counted as `dmSealedV1Fallback`. An identity key that v1 refuses too, a low-order point, abandons the unit, and the
    DM waits, as today's v1 send leaves it.
  - A unit that fails leaves the row waiting and nothing on the air, and the heal seals it again
    (`retryWaitingDirectMessages`).
  - A re-seal after a reset takes the same unit under the message's own id and `sentAt`, from its row, and flies live.
    Custody keeps the first bytes stored under an id, so it is carried only where custody lost the original.
  - A re-seal reaches only the nodes it meets live whose router has not seen its id within ten minutes. The reopen is
    the failing peer's alone (a guard since ADR 2026-11.em74, so a stale copy of the original between the passes no
    longer drops the second), a relay that carried the original inside that window drops it, and every custody, the
    peer's included, keeps only the original, as in Kotlin. So the same ids still unacked are sealed once more about
    11 minutes later (phase P7f, knit-next ADR 2026-10.dmgw), which reaches a peer two hops away that the first pass missed
    (`RatchetResealReachTests`). A peer reachable live at neither pass still misses them.
  - The v1 path is as it was, from the same draws, with the switch off and toward a peer without the bit.
- **Our receipts and ticks, sealed** (`MeshEngine+RatchetReceipts.swift`, phase P5d), with the switch on, toward an
  author whose pinned row carries `CAP_RATCHET` and a bundle that decodes, read once (`canSealTickTo`,
  `MeshManager.kt:2066-2069`):
  - Each is a `CTL_RECEIPT` DM to the author under a fresh id and `sentAt` now, compact when its profile reads v3 and
    every id it names is canonical, else v2. A tick names one id in `ack` and a batch in `acks`; a DM's receipt names
    the DM in `ack` and up to eleven room ticks riding it in `acks` (`InboundPipeline.kt:2924-2925`).
  - The live-link tick is signed `relay = false` and never carried; Kotlin sends a v3 one unsigned (ADR 059), and this
    port sends nothing unsigned. The group's escalated batch and the DM's receipt are originated: signed
    `relay = true`, carried in our custody inside the seal's unit, flooded after it.
  - Each seal stands in a store unit of its own, the outermost, `sealDm` joined, answered only after `.committed` and
    settled after. The frame id and the clock are drawn inside it, once the author's row is read; the DM receipt's
    row is read inside it too, so a read that fails fails the unit.
  - A unit that fails or is abandoned, and a facade that cannot seal, write nothing and put nothing sealed on the air:
    the seams answer `nil` or `false`. A DM's receipt then goes cleartext when the store works (an author who cannot
    read one, a facade that cannot seal), and goes not at all when a store failed, as Kotlin's throw sends nothing.
  - A seal asked for inside a caller's unit joins it and puts nothing on the air then, but leaves its chain advance
    in that unit, and for an originated form its custody row. If the outer unit commits, the frame stands in our
    custody unflooded and unmarked and the next exchange serves it; a joined `originateTick` answers `false`, so the
    ledger also keeps its ids as cleartext entries and that tick goes in both forms. No key is used twice. Nothing
    opens a unit around these calls today, and P6's standing rule keeps `acknowledge` out of one.
  - The fallback is the cleartext receipt or tick, never v1. The cleartext receipt purges the DM from our custody;
    the sealed one purges nothing, ours included (ADR 2026-09.p6nb, amended).
  - The counts are Android's `MeshMetrics.Receipts` names, in the control surface's `ratchet` reply beside `seals`:
    `receiptsSealed`, `receiptsSealedFallback`, `receiptsReAckSkipped`, `receiptsHeld` (Android's `onReceiptHeld`),
    `receiptsCustodied` and `receiptsRidden` (`RatchetReceiptCounts`), with this port's own gauge `receiptsHeldNow`, the
    ids held for an answer right now (P9). Each is an aggregate naming no peer.
  - A re-delivered DM to us draws a new sealed receipt only when the one we last sealed for its id was sealed under
    another session root than the one held now, has left our custody (`CustodyStore.frame(_:now:)`, never `contains`),
    or is older than its re-arm floor: 15 min, doubling per same-era re-seal to 4 h (ADR 2026-10.2ehy, knit-next ADR
    2026-10.8hn6). The era is the root tag the seal itself committed under, never a read after it. The memo
    (`DmReAckLedger`) lives in memory and records the DM's own id only, never the room ticks riding it. A skip counts
    `receiptsReAckSkipped`. Only the exists-gate's call is gated: a first delivery, a group or room tick, and the
    cleartext receipt toward an author who cannot read a sealed one go as before.
  - No blocked gate on a tick (`MeshManager.kt:1863-1865`); a blocked sender's DM is never delivered, so it earns no
    receipt at all.
  - **No tick answers an add** (ADR 2026-12.a4f2, knit-ios #66, knit/knit-next#377). A tick seals with gate `.tick`
    (`ControlFrame.tick(relay:)`, `SealGate.tick`), which refuses, as `Sealing.quiet`, a session we are quiet toward:
    we are its responder and have never sealed on it (`QuietSession.sparedByFanOut`), and the author fails the
    acceptance half of `mayAnswer` (`MeshEngine.isAccepted(_:_:blocked:)`, read inside the seal's unit through
    `acceptsUnprompted`). The seams then answer `nil` or `false`, so `AckSync` sends the cleartext tick, point to point,
    and an escalated batch goes over the link instead; nothing in the session moves. The author's own block plays no
    part. A seed ack and a key request take the same gate (`ControlFrame.machinery`) and are not sent; the key request
    spends none of its budget, and the user's Accept of the group sends the held acks at once
    (`onAccepted(conversation:)`). Our own seed re-sends toward such a member (`resendSeeds`, from
    `flushPendingGroupKeys` and `redistributeGroupKey`) are held before their floor; the distribution a post, reaction
    or walkie key starts is not, being the user's own seal. The DM receipt keeps gate `.any`.
  - Room ticks waiting for a ride also ride a DM's first seal toward a peer whose profile carries `CAP_INLINE_ACK`,
    inside the ratchet's plaintext only, at most four within Kotlin's LoRa body budget (`inlineAcksFor`,
    `MeshManager.kt:2004-2026`). A carrier takes them before its unit and, within the same call, says they rode once
    its unit commits with a ratchet seal, or gives them back with their stamps.
  - With the switch off, the seams answer "cannot seal" by themselves, so every receipt and tick is today's.
- **Our reactions, our sealed profile and init answers** (`MeshEngine+RatchetPresentation.swift`, phase P5e), with the switch
  on, each a ctl DM through the one seal every ctl of ours takes (`sealControl`): a unit of its own, the outermost, the
  peer's row read inside it, signed once and carried in our custody inside it, marked and flooded after it commits.
  - A reaction to a message in a DM with a peer whose pinned row carries `CAP_RATCHET` and a bundle goes as a
    `CTL_REACTION` dated by its row's stamp (`sealDmReaction`, `MeshManager.kt:2249-2276`). The room's goes in the clear
    always. A group's goes in the group form when every other member can read it (phase P6b, above). A peer or a group
    that cannot read one, and a seal that cannot be made, get the cleartext frame, counted as `reactionsSealedFallback`; a
    store that fails sends neither, and the row stays applied.
  - Our sealed profile goes beside the cleartext profile to every confirmed session (`RatchetSessions.confirmedPeers`,
    over `RatchetStore.sessionPeerIds`): after each edit of what we present, and at each heal (`broadcastSealedProfile`,
    `:2812-2853`). It is deduped per peer and version in memory, sent to nobody at version 0, and carries our photo's
    hash beside the seal in the clear, the hash alone (`sendCtlDm`, `:2901-2951`). Two things mark the dedupe that
    Kotlin's leaves alone, deliberate differences, since the iPhone relaunches to restore Bluetooth (ADR 2026-10.mueg):
    the start seeds it with our version for every confirmed session (`seedSealedProfileVersions`), so a relaunch re-sends
    nothing, and a sealed answer marks it. A photo's edit queues the photo's push on every link before the fan-out, as
    Kotlin's `broadcastProfile` pushes before `broadcastSealedProfile` runs (`:2787`, `:2687-2688`).
  - The answer an init is owed is the same sealed profile (`sendIntroTo`, `:2877-2889`), above in "Lifecycle".
  - The counts are `MeshMetrics.Seals`' `reactionsSealed` and `reactionsSealedFallback`, and `MeshMetrics.Keys`'
    `introsAnswered`, in the `ratchet` reply's `seals` and `answers`. `dmSealedV3` stays the DMs'.
  - A9's replays turn the answers off (`presentation.answersInits`, internal), since the file comes from Kotlin's pipeline
    alone, which wires no answer (`InboundPipeline.kt:206`).
  - With the switch off, a reaction is today's cleartext frame from the same draws, and nothing is sealed or answered.

### The promise behind the bits

- **`CAP_RATCHET` (0x10):**
  - the open path above, races and replacement included;
  - ctl 1 to 6 and 8 handled, a key request (3) answered;
  - the reset heuristic and plans;
  - init answers;
  - the group form received and sent in full, its seeds distributed, re-sent and answered for;
  - our prekey published, signed, rotated and kept.
- **`CAP_INLINE_ACK` (0x40):** inline `acks` applied in the message's commit.
- **`CAP_CRYPTO_V3` (0x100):**
  - v3 opened;
  - the unsigned live-link tick admitted. It must be a `relay = false` DM-form chat to us from a pinned peer. It is
    checked ahead of the exists-gate, must open as a v3 `CTL_RECEIPT` before anything commits, and is never
    custodied and never counted toward a reset (`InboundPipeline.kt:592-598`, `:1739-1768`).
- **`CAP_PQ` (0x1000000)** (the `pqxdh` contract, §5): v4 opened and sealed, ctl 14, our `pqkeys` published and served,
  and the downgrade lock kept. It rides the signed profile alone, beside the ratchet's bits and exactly while the
  profile carries `pqv`, so with post-quantum on the app signs `0x11C055F`. It is never in `local`, a HELLO or an
  advert, and a peer that pinned it keeps it, sticky.
- **Android reads these bits from the pinned profile alone** (`CryptoScheme.kt:11-13`). That is why the dark phases
  could carry them on a Debug build's profile while the HELLO and the advert stayed `0xF`, and why the profile is what
  the switch gates: off, it carries neither the bits nor a prekey (P8), only `local` without them (`0x1C000F` since
  knit-next #286, `0xC000F` from ADR 2026-11.sv5t, `0x4000F` from knit-ios #25 until then). The bits for what the build
  draws (`MeshConfiguration.drawnCapabilities`, `CAP_LINK_PREVIEW` in the app, ADR 2026-11.hcvg, ADR 2026-11.j45a) ride the
  profile either way, so the app signs `0x1C055F` with the prekey and `0x1C040F` without.

### What this port leaves out

- **The group root's gossip, adoption and mint.** `gr` is typed as kotlinx types it (ADR 2026-11.73y4), and nothing
  sends, adopts or mints it yet; its cost stays bounded (ADR 2026-10.5sk9). The root's export is in, for DM scopes (ADR
  2026-11.adrq), and the group root's store, policy and scope are in, unwired ("Spool scopes" above).
- **The intro's pair scope and grace** (`IntroSync`'s `grace`, `pairPeers`): this port has no pair scope (ADR
  2026-11.a25p, which ported the rest of the send half that ADR 2026-10.tpr5 deferred).
- **`CTL_TRANSFER`.**
- **Unsigned tick sends:** a signed tick costs 64 bytes and verifies the normal way.
- **The LoRa and spool tick paths.**

### Where the docs lag the Kotlin

This port follows the Kotlin in each case, and each one is a doc fix owed to knit-next.

- **Numbering:** a reset restarts our own epoch numbering at 1, not only a wipe; since the `pqxdh` contract's revision
  22, only toward a classical peer (F1).
- **Replacement floors:** 60 min unflagged and 60 s with `FLAG_RESET`, both held in memory, not one an hour.
- **`DUPLICATE`** never triggers a reset (knit-next ADR 024 over ADR 023).
- **The era gate** is knit-next ADR 026's.
- **The sweep** runs at most hourly.
- **Timing of the 48 h rules:** a local epoch's 48 h counts from its mint, and skipped keys age from creation.
- **Prekey pins:** an invalid prekey also clears the pin, and the watermark is the profile `version`, not `sentAt`.
- **`flags`** is read whether or not an init rides.
- **Race candidates:** a race rebuilds the candidate list rather than adding to it.
- **The 6 h reset floor** applies to the heuristic alone.

This section once said to port one rule as it is and report rather than fix it: a session left unconfirmed past 24 h
or 200 frames based its next epoch on a rotated prekey while its init still named the old `pkid`. That was
knit-next #174, fixed in `458c2eee`, and this port follows the fix from phase P7f (above, "Derivations").

### Vectors

`wire-v1.json` pins only the ratchet's shapes. The keyed answers come from companion change A9:
knit-next's `vectors/ratchet-v1.json`, synced into `Tests/Vectors/` at each pin, last at `f018bc8ce`; its bytes last moved in
`3e3e044c` (`.agents/context/knit-next.md`). Since `1b5e72fa` an initiator's state holds the
prekey its init names as `peerBasePub` at `peerBaseEpoch` 0 (#174); no frame byte moved. Each section serves one phase:

- `kats`, the known answers for each derivation above, which `RatchetVectorTests` checks. Its `export` entry is marked
  non-normative: `exportRoot` is checked, for the spool's DM scopes, and the two epoch exports are skipped;
- `profiles`, signed ratchet profiles and the prekey pins Android's own pipeline made of them, which
  `RatchetProfileVectorTests` delivers to one engine in the file's order;
- `dm` and `negative`, scripted DM transcripts with a state digest after each step, and the refusals, for the DM
  engine and its wiring. The file's `transcriptFormat` describes every step. `RatchetTranscriptTests` replays at the
  engine every transcript the engine alone can, and names the rest. Its store follows knit-next's `MemoryRatchetStore`
  and its digest `TranscriptJson.state` (`RatchetTranscript.kt:136-232`, `TranscriptJson.kt:40-130` on the A9 branch).
  `RatchetTranscriptSessionTests` replays the six that need the session layer through `RatchetSessions` (the races,
  the late loser, the re-root, the era gate and the reset plans), checking each step's floors held in memory and the
  rule that decided a plan. `RatchetPipelineVectorTests` replays the control plane (`ctlPlane`, as Bob) and the
  pipeline's own refusals through a whole engine's inbound path, each open's drop, `applies` and state.
  `RatchetSendVectorTests` sends every seal of Alice's that the pipeline makes by its own rules through her engine, byte
  for byte, the re-seal included, and runs the re-seal pair through two engines;
- `group`, the group form's six transcripts. `RatchetGroupTranscriptTests` replays each at the engine alone, every
  seal byte for byte and every state digest. `RatchetGroupVectorTests` replays each through both parties' session layers,
  `RatchetSessions` for the seed DMs and `GroupRatchetSessions` for the group frames, over memory and SQL stores, with
  the outbox and the heuristic's verdicts. The file's `groupSeal.minted` is always `null`: A9's `GroupTranscript.kt:205`
  writes the seed and then overwrites it, since `JsonObjectBuilder.put` answers the previous value. So the replays
  read a mint from the seal's `groupSeed` draw, and the generator's fix is owed to knit-next;
- `carol`, Carol, the iPhone, in races and first contacts with Alice and with Bob. Every opener is v3, and
  `RatchetTranscriptTests` replays them at the engine, Carol's seals byte for byte. `RatchetCarolVectorTests` delivers
  every frame Carol opens through her engine's inbound path, against the state and floors Android's own pipeline left.
  Her DMs go through her engine's send path, and her ticks are the sealed receipts her engine makes as it opens,
  byte for byte, under the frame ids Kotlin's pipeline minted (phase P5d). The `dm` replays list no receiver's
  ack-back, so while an engine opens a plain DM there, the peer's row reads as a build without the ratchet.

A10 adds this port's own ratchet frames to `ios-emitted-v1.json`, for knit-next's `IosEmittedVectorTest` to open
(phase P7b, ADR 2026-10.5sk9's amendment). Carol's engine makes them with the switch on, from fixed draws through the
injected sources (`MeshEngine`'s internal initializer takes both engines), so each one is rebuilt and compared below
its signature. The file's `ratchet` section lists the prekeys, Carol's draws, Bob's one seal and each reader's steps.
`EmittedVectorTests`, in `KnitMeshTests`, checks that the frames are current, and opens them through `AndroidPeer` and
`GroupFormReader`. Carol's v1 profile keeps a literal `0xF`, so the flip moves no committed frame.

The `pqxdh` entries arrive with Android's handoff and are not synced yet: `ratchet-v1.json`'s `kats.mlkem1024`,
`kats.mldsa87`, `kats.pqxdh`, the `dmV4` transcript (its re-root pins the epoch numbering) and seven negatives, and
`keyed-v1.json`'s `alicePqKeys`, `aliceProfilePq` and rejects. Neither backend seeds an encapsulation or an ML-DSA
signature, so the replays feed the recorded values through seams. Carol's `pqkeys`, profile and v4 init then join
`ios-emitted-v1.json`.
