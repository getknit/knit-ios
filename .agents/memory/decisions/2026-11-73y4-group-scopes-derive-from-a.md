---
id: "2026-11.73y4"
slug: group-scopes-derive-from-a
title: "Group scopes derive from a per-group root, ordered as Android orders it"
date: 2026-11-28
topics: [scope, spool, groups, crypto, interop]
---

# ADR 2026-11.73y4 — Group scopes derive from a per-group root, ordered as Android orders it

Status: Accepted (2026-11-28)

**Context:** a spool relay carries a DM pair's frames under a scope both phones derive from their session's root (ADR
2026-11.adrq). A group has no pairwise root, so knit-next gives each group one of its own: 32 random bytes with a version
and the minter's node id. One member mints it, the others learn it from the `gr` field of `CTL_GROUP_KEY`, and when a
newer root replaces it the old one drains for 48 hours (spec `SPOOL_PROTOCOL.md` §3.2 and §3.3; knit-next
`GroupRootPolicy.kt`, `GroupRootRepository.kt` and the group half of `ScopeCrypto.kt`, read at `989abec66`). Until now
this port decoded `gr`, kept it raw and never sent it (ADR 2026-10.5sk9). Android therefore reads an iPhone in its group
as behind and sends it the root and seeds again, at most once per 15 minutes per member.

The port takes the feature in phases: G1.1 the wire field and the scope's crypto, G1.2 the root's store and the pure
policy, G1.3 adoption and gossip, G1.4 the mint and the re-mint record, G1.5 the plane's group half, G1.6 the trials.
Who mints, which groups earn a scope, and whether a store build sends `gr` wait for the maintainer, before G1.3.

**Decision:** this record covers G1.1 and G1.2. Nothing at runtime sends `gr`, adopts or mints a root, or derives a group
scope yet, and no capability bit, vector or Android behaviour changes.

- **The wire.** `GroupKeyPayload.gr` is a `GroupRootPayload?`: `root` as a byte string, then `version`, then `minter`,
  all three always encoded. It reads as kotlinx reads it (`Wire.kt:738-743`, `:766-772`): unknown keys inside it are
  dropped, `null` or absent means none, a wrong type fails the payload, and a root of the wrong length still reads, for
  the policy to refuse.
- **The scope.** `ScopeCrypto.groupScope(groupRoot:groupId:rootVersion:)` derives the scope id, the seal key and the
  nonce key from `ctx = UTF8(groupId ‖ "|") ‖ u32be(version)` under `knit/scope/v1/group/id` and `knit/scope/v1/seal`.
  Every HKDF is SHA-256 with a salt of 32 zero bytes, as in the DM half. A root that is not 32 bytes, or a version
  outside `UInt32`, derives nothing. The group id is the `String` the port already derives (`GroupId.derive`), and its
  UTF-8 is what Kotlin's `toByteArray()` gives, so the port needs no typed id here. A fresh root comes from
  `ScopeCrypto.newGroupRoot()`: 32 bytes from the system's secure source, never the engine's injected generator.
- **The store.** `group_roots`, migration `v29-group-roots`, keeps one row per group: the root, its version and minter,
  the draining lineage (`prevRoot`, `prevVersion`, `prevExpiresAt`), the grace clock `firstEligibleAt` and the re-mint
  stamp `remintDueAt`, as Kotlin's `GroupRootEntity` does. Ids are UTF-8 BLOBs (ADR 2026-09.nyya), read back byte for
  byte (ADR 2026-09.jc2x). The upsert is one `INSERT … ON CONFLICT … DO UPDATE`, and each stamp is one conditional
  statement, so neither moves once set, inside a unit or out. The re-mint stamp is `max(at, 1)`, so a recorded re-mint
  always reads as owed. A failed read fails its unit. The root is a secret at rest, and no value that holds it prints
  or reflects it: the payload prints its version and minter, the record its versions, whether it holds a root and its
  clocks, and the facade's value its type's name.
- **The policy** (`GroupRootPolicy`, a port of `GroupRootPolicy.kt:31-172`). Roots order by `(version, minter)`: the
  version as a number, the minter by UTF-16 code unit, as the JVM compares strings (`utf16.lexicographicallyPrecedes`).
  Equality, roster membership and "is it us" compare bytes. Bytes and UTF-16 agree on base32 node ids, but a founding
  roster holds unvalidated text and the minter is the sender's unsigned claim. `"\u{FFFF}"` sorts after `"\u{10000}"`
  by UTF-16 code unit and before it by UTF-8 byte, so a byte order could split a group between iPhones and Androids for
  good.
  - `adoptable` needs a 32-byte root, a version in 1…16 and at most 8 above the one held, a minter in the founding
    roster, and a strictly newer `(version, minter)`.
  - `mintDue` lets the preferred minter (the founding creator while a member, else the smallest remaining id) mint at
    once, and anyone else 6 hours after the stamp. Nothing is minted above version 16.
  - `rotated` drains the outgoing root for 48 hours on our clock, one lineage at a time.
  - Every number a peer supplies is range-checked before any arithmetic.
- **The facade.** `MeshEngine.groupScopes(now:)` reads, in a store unit of its own, a live scope for each held group
  that is not left and holds a root, a retiring scope while `prevExpiresAt > now` on our clock, and the founding roster
  (members plus departed). It answers `nil` when its unit does not commit, which the plane reads as no change, as
  `dmScopes` does. It skips a stored root that is not 32 bytes, which no path can store. No root leaves the facade.

The alternatives were to keep `gr` raw, which keeps groups off the relays, or to compare minters by bytes, which the
example above rules out.

**Consequences / limits:**

- A member of the founding roster can burn the version ceiling: the minter is unsigned, a root may jump 8 versions, and
  the ceiling is 16. The spec accepts this as a residual (§3.2, C-3.2-11's rationale), and the port has it as Kotlin
  does.
- The later phases owe:
  - every upsert behind `adoptable` or a mint, so no root of another length is ever stored;
  - a mint committed in its own unit before any `gr` carrying it leaves;
  - the root's `purge` in the unit that purges a group's ratchet state on our own leave or delete, and its `sweep` in
    the ratchet sweep's unit, before that unit's truncating checkpoint, so a cleared root leaves the write-ahead log.
    Until then nothing writes a root;
  - the answer back to members only;
  - the founding creator, passed to `preferredMinter` (knit-ios #64);
  - a root taken only from a sender in the effective roster (C-3.2-9).
- Not decided here: who mints (G1.4), which groups earn a scope and in what order beside DMs (G1.5), and whether a store
  build sends `gr` (G1.3).
- Tests:
  - `GroupRootPolicyTests`: Kotlin's sixteen, the UTF-16 order, and `ratchet-v1.json`'s three `applies.groupRoot` rows
    through `adoptable`;
  - `GroupRootStoreTests` over both stores, `SQLGroupRootStoreTests` and `SchemaTests+V29`;
  - `ScopeVectorTests`' §13 group pins and `ScopeCryptoTests`' reference-HKDF oracle;
  - `GroupScopesTests` and `SealedPayloadTests`.

  The Mac's `test:macos` runs the crypto and SQL ones under CryptoKit and Apple's SQLite.
