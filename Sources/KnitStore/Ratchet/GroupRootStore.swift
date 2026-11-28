import KnitSync
import KnitWire

/// One group's shared root as stored (`GroupRootState`, knit-next `mesh/spool/GroupRootPolicy.kt:19-29` at `989abec66`;
/// `docs/SPOOL_PROTOCOL.md` §3.2), which the group's spool scope derives from.
///
/// ``root`` is `nil` while the row exists only to hold ``firstEligibleAt``, the mint's grace clock, which must outlive a
/// restart. ``prevRoot`` and ``prevVersion`` are the lineage a rotation retired, derivable until ``prevExpiresAt`` (our
/// clock) so the blobs already pushed under the old scope stay reachable while it drains; they also hold the losing side of
/// two competing first mints. ``remintDueAt`` records that a departure owes a re-mint, and the mint that answers it clears
/// it. Every clock is wall milliseconds, since each one persists.
///
/// The roots are secrets, and the group and the minter say who this phone talks with, so the value shows only its versions,
/// whether it holds a root, and its clocks: a description naming those alone, and an empty mirror, so neither `dump` nor a
/// log line interpolating it can show a root's bytes, the group or the minter.
public struct GroupRootRecord: Sendable, Equatable, CustomStringConvertible, CustomDebugStringConvertible, CustomReflectable {
    /// The group, as its id travels.
    public var groupId: String
    /// The live root, 32 bytes once adopted or minted, or `nil` while the row holds only the grace clock.
    public var root: [UInt8]?
    /// The live root's version, 0 with none.
    public var version: Int
    /// Who minted the live root, as the root's `minter` claimed it; empty with none.
    public var minter: String
    /// The retired lineage's root while it drains, or `nil`.
    public var prevRoot: [UInt8]?
    /// The retired lineage's version, 0 with none.
    public var prevVersion: Int
    /// When the retired lineage stops being derived, on our clock; 0 with none.
    public var prevExpiresAt: Int64
    /// When this phone first became eligible to mint for the group, on our clock; 0 while unstamped.
    public var firstEligibleAt: Int64
    /// When a departure obliged a re-mint; 0 while none is owed.
    public var remintDueAt: Int64

    /// A row, Kotlin's defaults for every field left out: no root, version 0, no minter, no clocks.
    public init(
        groupId: String,
        root: [UInt8]? = nil,
        version: Int = 0,
        minter: String = "",
        prevRoot: [UInt8]? = nil,
        prevVersion: Int = 0,
        prevExpiresAt: Int64 = 0,
        firstEligibleAt: Int64 = 0,
        remintDueAt: Int64 = 0
    ) {
        self.groupId = groupId
        self.root = root
        self.version = version
        self.minter = minter
        self.prevRoot = prevRoot
        self.prevVersion = prevVersion
        self.prevExpiresAt = prevExpiresAt
        self.firstEligibleAt = firstEligibleAt
        self.remintDueAt = remintDueAt
    }

    /// The versions, whether a root is held, and the clocks: never a root, nor the group or the minter, so no log line
    /// shows which groups this phone is in or with whom.
    public var description: String {
        "GroupRootRecord(version: \(version), holdsRoot: \(root != nil), prevVersion: \(prevVersion), "
            + "prevExpiresAt: \(prevExpiresAt), firstEligibleAt: \(firstEligibleAt), remintDueAt: \(remintDueAt))"
    }

    /// As ``description``.
    public var debugDescription: String { description }

    /// Nothing: the roots are never reflected.
    public var customMirror: Mirror { Mirror(self, children: [], displayStyle: .struct) }
}

/// The shared group roots' persistence (`GroupRootStore`, knit-next `mesh/spool/GroupRootStore.kt:14-49`, over
/// `GroupRootRepository` and `GroupRootDao` in `data/ratchet/`, at `989abec66`): one row per group.
///
/// A group is named by its id as it travels, compared by its bytes (ADR 2026-09.jc2x). Like every store here it is
/// synchronous and never throws (ADR 2026-09.nyya): a store that fails answers as if nothing were there and reports the
/// error. The methods are transaction-agnostic, as Kotlin's are, so the caller runs them inside its store unit
/// (``StoreTransactor``) with everything they go with; inside a unit any error, a read's as much as a write's, fails the
/// unit, so no decision is taken on a fallback.
///
/// Roots live outside the spool plane's switch, as on Android (`GroupRootStore.kt:10-12`): only the mint waits on the plane.
public protocol GroupRootStore: AnyObject, Sendable {
    /// `group`'s row, or `nil` when this phone was never eligible for it nor heard its root.
    func find(_ group: String) -> GroupRootRecord?

    /// Every row, ordered by the bytes of their group ids: the scope table's group half reads this.
    func all() -> [GroupRootRecord]

    /// Writes a minted or adopted root over `record`'s group, replacing every other column, `nil` roots included
    /// (`GroupRootDao.upsert`, `GroupRootDao.kt:31-67`; `GroupRootPolicy.rotated` makes the record).
    func upsert(_ record: GroupRootRecord)

    /// Stamps `group`'s grace clock with `at` the first time this phone is eligible to mint for it: a row with no root when
    /// there is none, and nothing once stamped (`markEligible`, `GroupRootRepository.kt:39-49`). A stamp that moved with
    /// every pass would restart the grace each time, and the phone would never mint.
    func markEligible(_ group: String, at: Int64)

    /// Records that a processed departure owes `group` a re-mint (`markRemintDue`, `GroupRootRepository.kt:51-58`): nothing
    /// without a held root, which has nothing to rotate, and nothing once recorded, so a departure processed again cannot
    /// push the deadline back. The stamp is `max(at, 1)`, so a recorded re-mint always reads as owed.
    func markRemintDue(_ group: String, at: Int64)

    /// Drops `group`'s row: our own leave or delete, beside the group ratchet's purge (`purge`, `GroupRepository.kt:209`,
    /// `:230`).
    ///
    /// On the database the deleted row is zeroed in the next write of its page (`secure_delete`), and the write-ahead log
    /// keeps the row's earlier writes, its root included, until the next truncating checkpoint, the ratchet's sweep's (ADR
    /// 2026-09.nyya, amended 2026-10-15).
    func purge(_ group: String)

    /// Clears every retired lineage whose drain ended at or before `now`, leaving the live root and every other column
    /// (`clearDrainedPrevRoots`, `GroupRootDao.kt:73-77`). Its caller runs it in the ratchet sweep's unit, ahead of that
    /// sweep's truncating checkpoint, so a cleared root leaves the write-ahead log with the ratchet's keys.
    func sweep(now: Int64)
}

/// A ``GroupRootStore`` in memory, for knit-peer, the tests and the demo, with `GroupRootRepository`'s rules. Groups are
/// keyed by their ids' bytes (``ExactKey``). It is ``Checkpointing``, so a ``MemoryTransactor`` over it undoes a unit's
/// writes.
public final class MemoryGroupRootStore: GroupRootStore {
    private let rows = Lock<[ExactKey: GroupRootRecord]>([:])

    /// An empty store.
    public init() {
        // Nothing to set up.
    }

    public func find(_ group: String) -> GroupRootRecord? {
        rows.withLock { $0[ExactKey(group)] }
    }

    public func all() -> [GroupRootRecord] {
        rows.withLock { rows in
            rows.sorted { $0.key.bytes.lexicographicallyPrecedes($1.key.bytes) }.map(\.value)
        }
    }

    public func upsert(_ record: GroupRootRecord) {
        rows.withLock { $0[ExactKey(record.groupId)] = record }
    }

    public func markEligible(_ group: String, at: Int64) {
        rows.withLock { rows in
            let key = ExactKey(group)
            guard var row = rows[key] else {
                rows[key] = GroupRootRecord(groupId: group, firstEligibleAt: at)
                return
            }
            if row.firstEligibleAt <= 0 {
                row.firstEligibleAt = at
                rows[key] = row
            }
        }
    }

    public func markRemintDue(_ group: String, at: Int64) {
        rows.withLock { rows in
            let key = ExactKey(group)
            guard var row = rows[key], row.root != nil, row.remintDueAt <= 0 else {
                return
            }
            row.remintDueAt = max(at, 1)
            rows[key] = row
        }
    }

    public func purge(_ group: String) {
        rows.withLock { $0[ExactKey(group)] = nil }
    }

    public func sweep(now: Int64) {
        rows.withLock { rows in
            rows = rows.mapValues { row in
                guard row.prevExpiresAt != 0, row.prevExpiresAt <= now else {
                    return row
                }
                var drained = row
                drained.prevRoot = nil
                drained.prevVersion = 0
                drained.prevExpiresAt = 0
                return drained
            }
        }
    }
}

extension MemoryGroupRootStore: Checkpointing {
    /// Every group's row, together.
    public func checkpoint() -> StoreCheckpoint {
        let held = rows.withLock { $0 }
        return StoreCheckpoint { [self] in rows.withLock { $0 = held } }
    }
}
