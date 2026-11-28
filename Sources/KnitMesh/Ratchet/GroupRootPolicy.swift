import KnitCrypto
public import KnitStore
public import KnitWire

/// The shared group root's rules (`GroupRootPolicy`, knit-next `mesh/spool/GroupRootPolicy.kt:31-172` at `989abec66`;
/// `docs/SPOOL_PROTOCOL.md` §3.2): the order lineages resolve by, who mints and when, what may be adopted, and the rotation.
/// Pure: no store, no clock and no randomness of its own, so every convergence rule is testable against fixtures. A fresh
/// root comes from ``ScopeCrypto/newGroupRoot()``, the system's generator, never the engine's injected one.
///
/// **Minting is damped, adoption is not.** Several members ending their grace at once is normal, and the `(version,
/// minter)` order collapses the lineages; refusing a strictly newer root would leave this phone gossiping one everyone
/// else ignores, so nothing here rate-limits an adoption (C-3.2-13). The send side bounds the chatter.
///
/// **Order is Kotlin's `String` order, by UTF-16 code unit.** `isNewer` (`:81`) compares minters with `>` and
/// `preferredMinter` (`:91`) takes `minOrNull()`, both UTF-16 on the JVM. A minter is the sender's unsigned claim and a
/// founding roster's members are unchecked text (`GroupInfo.members`; only the founder parses as a node id), so neither
/// is sure to be base32, where UTF-8 bytes and UTF-16 units agree: two members that start `U+FFFF` and `U+10000` sort one
/// way by units and the other by bytes, and an order by bytes would leave iPhones and Androids on two roots for good. So
/// order compares `utf16`, as ``GroupId/derive(_:)`` sorts, and equality and roster membership compare bytes
/// (``ExactKey``, ADR 2026-09.jc2x), which for valid text is what Kotlin's `==` and `in` decide.
///
/// **The version ceiling** (16, and a jump of at most 8 per adoption) is Kotlin's as it is. The minter is unsigned, so a
/// member can name another founding member as the minter of a root it made, and spend the versions up to the ceiling,
/// after which no departure re-mints: the spec accepts it as a residual (§3.2, C-3.2-11's rationale).
public enum GroupRootPolicy {
    /// How long a member that is not the preferred minter waits for a gossiped root before it mints its own
    /// (`MINT_GRACE_MS`, `:49`; §12).
    public static let mintGraceMilliseconds: Int64 = 21_600_000
    /// How long a rotated-away lineage stays derivable, as a DM's previous root does (`DRAIN_MS`, `:52`; §3.3).
    public static let drainMilliseconds: Int64 = 172_800_000
    /// The adoption and mint ceiling (`MAX_ROOT_VERSION`, `:59`): one mint and at most seven departures fit a roster of
    /// eight twice over.
    public static let maxRootVersion = 16
    /// The most one adoption may move the version (`MAX_ROOT_VERSION_JUMP`, `:62`): a phone that missed every departure of
    /// a full roster still fits.
    public static let maxRootVersionJump = 8

    /// Whether `(version, minter)` is strictly newer than what `held` holds (`isNewer`, `:75-82`): the version as a number,
    /// then the minter by UTF-16 code unit. Anything is newer than a row holding no root, or none.
    public static func isNewer(version: Int, minter: String, than held: GroupRootRecord?) -> Bool {
        guard let held, held.root != nil else {
            return true
        }
        return version > held.version || (version == held.version && held.minter.utf16.lexicographicallyPrecedes(minter.utf16))
    }

    /// Who mints without waiting (`preferredMinter`, `:88-91`): `createdBy`, the founding creator, while it is among
    /// `members`, else the smallest of `members` by UTF-16 code unit; `nil` for no members. Membership compares bytes.
    public static func preferredMinter(createdBy: String, members: [String]) -> String? {
        if members.contains(where: { ExactKey($0) == ExactKey(createdBy) }) {
            return createdBy
        }
        return members.min { $0.utf16.lexicographicallyPrecedes($1.utf16) }
    }

    /// The version this phone should mint at `now`, or `nil` for nothing to do (`mintDue`, `:103-122`): 1 when no root is
    /// held, `version + 1` when a departure stamped a re-mint due, and nothing above ``maxRootVersion``. The preferred
    /// minter mints at once; anyone else waits ``mintGraceMilliseconds`` from the stamp that started the wait,
    /// `firstEligibleAt` for a first mint and `remintDueAt` for a re-mint. An unstamped wait never elapses, so the caller
    /// stamps (``GroupRootStore/markEligible(_:at:)``) before it asks, and a restart never starts a fresh lineage.
    ///
    /// The caller owns the gates: the plane on, the group held and not left, and every other member ratchet-capable.
    public static func mintDue(_ state: GroupRootRecord?, ours: String, preferredMinter: String?, now: Int64) -> Int? {
        let holdsRoot = state?.root != nil
        let version: Int
        if !holdsRoot {
            version = 1
        } else if let state, state.remintDueAt > 0, state.version < maxRootVersion {
            version = state.version + 1
        } else {
            return nil
        }
        let waitingSince = (holdsRoot ? state?.remintDueAt : state?.firstEligibleAt) ?? 0
        // Kotlin's `waitingSince > 0 && now - waitingSince >= grace`; a subtraction that overflows is a `now` far before
        // the stamp, which has not waited at all.
        let (waited, overflowed) = now.subtractingReportingOverflow(waitingSince)
        let graceElapsed = waitingSince > 0 && !overflowed && waited >= mintGraceMilliseconds
        let preferred = preferredMinter.map { ExactKey($0) == ExactKey(ours) } ?? false
        return preferred || graceElapsed ? version : nil
    }

    /// Whether a gossiped root may be adopted over `held` (`adoptable`, `:133-144`): 32 bytes, a version in
    /// 1…``maxRootVersion`` and at most ``maxRootVersionJump`` past the one held, a minter in `foundingRoster` (the group's
    /// members and departed, by bytes), and strictly newer (``isNewer(version:minter:than:)``). A row holding no root holds
    /// version 0. Without the roster check a member would win every tie for good by naming a minter that sorts last and
    /// belongs to nobody.
    ///
    /// The sender's gate (the group held and not left, the sender a member) is the caller's, as the seed path's is.
    public static func adoptable(_ offered: GroupRootPayload, foundingRoster: Set<ExactKey>, held: GroupRootRecord?) -> Bool {
        guard offered.root.count == ScopeCrypto.groupRootByteCount, (1...maxRootVersion).contains(offered.version) else {
            return false
        }
        var heldVersion = 0
        if let held, held.root != nil {
            heldVersion = held.version
        }
        // Kotlin's `version > heldVersion + MAX_ROOT_VERSION_JUMP`, turned round so a stored version near `Int.max` cannot
        // overflow: the offered version is already in 1…16.
        guard offered.version - maxRootVersionJump <= heldVersion, foundingRoster.contains(ExactKey(offered.minter)) else {
            return false
        }
        return isNewer(version: offered.version, minter: offered.minter, than: held)
    }

    /// The row after adopting or minting `new` (`rotated`, `:151-171`): a held root becomes the draining lineage until
    /// `now + ``drainMilliseconds``` on our clock, replacing any lineage still draining, so one drains at a time; the
    /// re-mint owed is discharged; and `firstEligibleAt` is kept, or set to `now` on a fresh row. Kotlin takes the root,
    /// version and minter apart; an adoption passes the root it offered, and a mint the one it made.
    public static func rotated(_ state: GroupRootRecord?, groupId: String, to new: GroupRootPayload, now: Int64) -> GroupRootRecord {
        let outgoing = state?.root == nil ? nil : state
        let (drainEnd, overflowed) = now.addingReportingOverflow(drainMilliseconds)
        let firstEligibleAt = state.map(\.firstEligibleAt).flatMap { $0 > 0 ? $0 : nil } ?? now
        return GroupRootRecord(
            groupId: groupId,
            root: new.root,
            version: new.version,
            minter: new.minter,
            prevRoot: outgoing?.root,
            prevVersion: outgoing?.version ?? 0,
            prevExpiresAt: outgoing == nil ? 0 : (overflowed ? .max : drainEnd),
            firstEligibleAt: firstEligibleAt,
            remintDueAt: 0
        )
    }
}
