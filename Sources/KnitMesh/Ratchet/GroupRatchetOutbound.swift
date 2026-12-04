import KnitCrypto
import KnitStore
import KnitWire

/// The group form's send rules above its engine, pure (`sealGroupRatchet`, `groupRatchetEligible`, `distributeGroupSeed`,
/// `flushPendingGroupKeysFor`, `redistributeGroupKey`, `groupKeyPayload` and `seedSendFloorOpen` in knit-next's
/// `MeshManager.kt`, and `rejoinRekeyDue` in `InboundPipeline.kt`, at `cbf2a487`): which form one of our group frames takes,
/// whom a minted seed goes to and what it carries, when an unacknowledged seed is sent again, and the two floors held in
/// memory that bound the re-sends and the rekeys. ``MeshEngine``'s group send arm applies them (ADR 2026-10.5sk9, phase
/// P6b).
internal enum GroupRatchetOutbound {
    /// One seed re-send per group, member and pairwise root at most this often (`SEED_RESEND_FLOOR_MS`,
    /// `MeshManager.kt:3496`): every receiver in the field holds the same floor.
    static let seedResendMilliseconds: Int64 = 900_000
    /// The cap of the seed re-send's back-off, 8 h, which sits under custody's 24 h, so a live copy always waits in custody
    /// for a member who comes back (the `quiet-ticks` contract §3, revision 4; ADR 2026-12.a4f2).
    static let seedResendCapMilliseconds: Int64 = 28_800_000
    /// How many doublings of ``seedResendMilliseconds`` reach ``seedResendCapMilliseconds``: 15 × 2⁵ = 480 min.
    private static let seedResendDoublings = 5

    /// The floor after the `sends`-th unacknowledged send of one seed to one member under one root: 15 min after the first,
    /// doubling to 30, 60, 120 and 240, then capped at 480 (`min(15 × 2^(n-1), 480)` min; the `quiet-ticks` contract §3,
    /// revision 4; ADR 2026-12.a4f2), the curve Android's cleartext tick retry uses (knit-next `AckSync.kt:656-705`). A
    /// member that never acknowledges, a quiet one or one that is gone, so costs our custody one live copy per floor, where
    /// a flat 15 min held up to 96 a day per group and member against custody's quota. `sends` below 1 reads as 1.
    static func seedFloorMilliseconds(afterSends sends: Int) -> Int64 {
        // Five doublings reach the cap; counting no further keeps the shift in range however long a member stays silent.
        let doublings = min(max(sends, 1) - 1, seedResendDoublings)
        return min(seedResendMilliseconds << doublings, seedResendCapMilliseconds)
    }
    /// One rejoin rekey per group and member at most this often (`REJOIN_REKEY_FLOOR_MS`, `InboundPipeline.kt:3687`), so a
    /// member flipping leave and rejoin cannot make every other member mint and fan seeds out on each turn.
    static let rejoinRekeyMilliseconds: Int64 = 3_600_000

    /// The form one of our group frames takes (`sealEnvelopeFor`'s group arm, `MeshManager.kt:1304-1306`).
    enum Form: Equatable {
        /// The group form: every other member can read it, and a minted seed goes to each of these.
        case groupForm([GroupSeedTarget])
        /// v1, its key wrapped to each of these bundles: the members a pinned bundle names, the rest `unkeyed`.
        case staticKeys([NodeId: PublicKeyBundle], unkeyed: [NodeId])

        /// The bundles a v1 seal of this frame wraps to, the group form's members' included, for its fallback.
        var bundles: [NodeId: PublicKeyBundle] {
            switch self {
            case .groupForm(let targets):
                Dictionary(uniqueKeysWithValues: targets.map { ($0.member, $0.bundle) })
            case .staticKeys(let bundles, _):
                bundles
            }
        }
    }

    /// One member of a group as a send reads it: the node id its roster entry parses as, `nil` for one that does not,
    /// which no key is ever pinned for, and the row pinned for it.
    struct Member {
        let nodeId: NodeId?
        let row: PeerRecord?
    }

    /// The members of `group` a frame of ours goes to: its effective roster but `me`, by their bytes, in roster order
    /// (`group.members.filter { it != me }`, `MeshManager.kt:1325`).
    static func others(in group: GroupRecord, me: NodeId) -> [String] {
        let mine = ExactKey(me.string)
        return group.members.filter { ExactKey($0) != mine }
    }

    /// The form a frame to `members`, read once, takes with the switch at `ratchet` (`sealGroupRatchet` and
    /// `groupRatchetEligible`, `MeshManager.kt:1319-1353`): the group form only when there is at least one member and every
    /// one of them has a pinned bundle, a profile carrying `CAP_RATCHET` and a valid prekey, since the seed rides the DM
    /// ratchet; otherwise v1 to the bundles pinned, which every build reads, re-evaluated at every send. A member whose id
    /// does not parse keeps the group v1 and is skipped from the wraps, as the v1 seal has always skipped it, and a
    /// member with no bundle is unkeyed, for a key request. A member whose identity key X25519 refuses, a low-order point
    /// a forged profile published, keeps the group v1 too and is skipped from the wraps, since no seed and no wrap could
    /// ever reach it, while the rest still get the post (`groupRatchetEligible` and `recipientBundles`, knit-next
    /// `MeshManager.kt:1552-1562`, `:2284-2306` at `4f3cd995`, #172); its key is pinned, so it is no key request's. A
    /// blocked member is a member like any other: blocking is presentation (ADR 2026-10.5wgg), and withholding a seed
    /// would show the block.
    static func form(of members: [Member], ratchet: Bool) -> Form {
        var bundles: [NodeId: PublicKeyBundle] = [:]
        var unkeyed: [NodeId] = []
        var targets: [GroupSeedTarget] = []
        var eligible = ratchet && !members.isEmpty
        for member in members {
            guard let nodeId = member.nodeId else {
                eligible = false
                continue
            }
            guard let row = member.row, let bundle = PublicKeyBundle(encoded: row.publicKey) else {
                unkeyed.append(nodeId)
                eligible = false
                continue
            }
            guard bundle.hasUsableAgreementKey else {
                eligible = false
                continue
            }
            bundles[nodeId] = bundle
            let prekey = RatchetOutbound.pinnedPrekey(of: row, signedBy: bundle)
            if Capabilities(rawValue: row.capabilities ?? 0).contains(.ratchet), let prekey {
                targets.append(GroupSeedTarget(member: nodeId, bundle: bundle, prekey: prekey))
            } else {
                eligible = false
            }
        }
        return eligible ? .groupForm(targets) : .staticKeys(bundles, unkeyed: unkeyed)
    }

    /// Whom a re-sent seed goes to, from the row pinned for `member` (`sendSeedDm`, `MeshManager.kt:1388-1393`): any pinned
    /// bundle, with its verified prekey when one is pinned, and no capability asked for, as Kotlin asks none there. With no
    /// session and no prekey the DM ratchet refuses before any key moves, and nothing goes.
    static func seedTarget(_ member: NodeId, row: PeerRecord?) -> GroupSeedTarget? {
        guard let row, let bundle = PublicKeyBundle(encoded: row.publicKey) else {
            return nil
        }
        return GroupSeedTarget(member: member, bundle: bundle, prekey: RatchetOutbound.pinnedPrekey(of: row, signedBy: bundle))
    }

    /// The `CTL_GROUP_KEY` plaintext carrying `keys` for `group` (`groupKeyPayload`, `MeshManager.kt:1500-1515`): always the
    /// group's founding roster beside them (spec C-3.2-16), so a member holding no row pins the group from the seed, and
    /// never a root (`gr`), which this port does not send (ADR 2026-10.5sk9). Always the named layout: a ctl with `gk` has no
    /// compact form, and a seed is v2.
    static func seed(_ keys: [GroupSeed], of group: GroupRecord) -> MessageContent {
        let payload = GroupKeyPayload(groupId: group.id, keys: keys, group: founding(group))
        return MessageContent(body: "", ctl: MessageContent.Control.groupKey, gk: payload)
    }

    /// The roster half of the frames' self-describing roster (`toFoundingInfo`, `GroupEntity.kt:87`): the founding set, the
    /// creator and the name, never the photo, which is a blob that rides the group's own frames.
    static func founding(_ group: GroupRecord) -> GroupInfo {
        var info = group.info
        info.photoHash = nil
        info.photoUpdatedAt = nil
        return info
    }

    /// The seed a member is owed again, or `nil` (`flushPendingGroupKeysFor`'s seed half, `MeshManager.kt:1452`): our
    /// newest retained seed when the outbox says the member never acknowledged it, or always under `force`, which only a
    /// peer's reset passes, since the reset means the ack predates the wipe it just recovered from. Never one when we hold
    /// no live send chain, a retired one included, which has no seed to serve.
    static func seedOwed(newest: GroupSeed?, outbox: GroupKeySendRecord?, force: Bool) -> GroupSeed? {
        guard let newest else {
            return nil
        }
        let acknowledged = outbox.map { $0.ackedEpoch >= newest.epoch } ?? false
        return force || !acknowledged ? newest : nil
    }
}

/// The two floors our group sends hold in memory, as Kotlin holds them, which die with the process (phase P6b): the
/// seed re-send floor per group and member (`lastSeedSendAt`, `MeshManager.kt:1412-1421`), backing off per
/// unacknowledged send from 15 min to 8 h and dropping back to 15 min on the member's ack of the stamped seed, its key
/// request, a new epoch of ours, a new pairwise root or the member's reset (the `quiet-ticks` contract §3, revision 5;
/// ADR 2026-12.a4f2), so a restart starts again at 15 min, and the rejoin rekey floor per group and member
/// (`lastRejoinRekeyAt`, `InboundPipeline.kt:2305-2321`). Both run on our monotonic clock, as this port's other floors
/// in memory do, where Kotlin reads its wall clock; and both move only once the unit that acted on them commits,
/// where Kotlin stamps them as it checks.
internal struct GroupSendFloors {
    /// A group and one of its members: the group by its bytes (ADR 2026-09.jc2x).
    struct Key: Hashable {
        let group: ExactKey
        let member: NodeId

        init(_ group: String, _ member: NodeId) {
            self.group = ExactKey(group)
            self.member = member
        }
    }

    /// When a seed last went to a member, the fingerprint of the pairwise root it went under, `nil` for none (the root's
    /// tag, never the root, ``RatchetCrypto/rootTag(_:)``), the epoch of the newest seed it carried, and how many sends of
    /// that epoch under that root went unacknowledged in a row, which sets the next floor
    /// (``GroupRatchetOutbound/seedFloorMilliseconds(afterSends:)``).
    struct SeedSend: Equatable {
        let at: Int64
        let root: Int64?
        let epoch: Int
        var sends: Int
    }

    private(set) var seeds: [Key: SeedSend] = [:]
    private(set) var rejoins: [Key: Int64] = [:]

    /// Whether a seed of `epoch` may go to `member` in `group` at `now`, the pairwise root we hold with it now fingerprinted
    /// as `root` (`seedSendFloorOpen`, `MeshManager.kt:1829-1849`, ADR 2026-09.qerd): a seed sent under a root the member has
    /// since left is one it can never open, so it never holds back the one that replaces it, and a seed of a new epoch is
    /// a first send too; under an unchanged root and epoch, once the back-off's floor has passed, forced or not: 15 min
    /// after the first unacknowledged send, doubling per send to the 8 h cap
    /// (``GroupRatchetOutbound/seedFloorMilliseconds(afterSends:)``; the `quiet-ticks` contract §3, revision 4; ADR
    /// 2026-12.a4f2).
    func seedMayGo(in group: String, to member: NodeId, root: Int64?, epoch: Int, now: Int64) -> Bool {
        guard let last = seeds[Key(group, member)], last.root == root, last.epoch == epoch else {
            return true
        }
        return now &- last.at >= GroupRatchetOutbound.seedFloorMilliseconds(afterSends: last.sends)
    }

    /// Stamps a seed's send to `member` in `group` at `now`, under the root fingerprinted as `root`, its newest seed of
    /// `epoch`: one more unacknowledged send under the same root and epoch, else the first.
    mutating func seedWent(in group: String, to member: NodeId, root: Int64?, epoch: Int, now: Int64) {
        let key = Key(group, member)
        let sends = seeds[key].map { $0.root == root && $0.epoch == epoch ? $0.sends + 1 : 1 } ?? 1
        seeds[key] = SeedSend(at: now, root: root, epoch: epoch, sends: sends)
    }

    /// `member` acknowledged `epoch` of our seeds in `group`: its back-off drops to the first floor, 15 min from the last
    /// send, only when that ack covers the epoch the floor was stamped with. An ack of an older epoch, a late one or a
    /// member's on purpose, leaves the newest seed unacknowledged and the back-off where it was, so it can't hold the
    /// floor at 15 min (ADR 2026-12.a4f2). Moved only once the unit that recorded the ack commits.
    mutating func seedAcked(in group: String, by member: NodeId, epoch: Int) {
        let key = Key(group, member)
        guard let stamped = seeds[key], epoch >= stamped.epoch else {
            return
        }
        seeds[key]?.sends = 1
    }

    /// `member`'s key request for `group` committed: its back-off there drops to the first floor, so our answer waits no
    /// more than 15 min from the last send, as before the back-off. A key request is sealed only once the member is no
    /// longer quiet toward us, so it shows the member wants the seed (the `quiet-ticks` contract §3, revision 5; ADR
    /// 2026-12.a4f2). A member that keeps asking holds us at that floor, as any member could before the back-off.
    mutating func seedRequested(in group: String, by member: NodeId) {
        seeds[Key(group, member)]?.sends = 1
    }

    /// `member` reset its session with us: its back-off drops to the first floor in every group, ahead of the forced re-send
    /// its reset calls for, which still meets that floor.
    mutating func seedsReset(by member: NodeId) {
        for key in seeds.keys where key.member == member {
            seeds[key]?.sends = 1
        }
    }

    /// Whether `member`'s rejoin of `group` at `now` retires our send chains (`rejoinRekeyDue`, `InboundPipeline.kt:2310-2321`):
    /// the first, and then one per ``GroupRatchetOutbound/rejoinRekeyMilliseconds``. The rejoin itself always lands.
    func rekeyDue(in group: String, for member: NodeId, now: Int64) -> Bool {
        rejoins[Key(group, member)].map { now &- $0 >= GroupRatchetOutbound.rejoinRekeyMilliseconds } ?? true
    }

    /// Stamps a rejoin rekey of `member`'s in `group` at `now`.
    mutating func rekeyed(in group: String, for member: NodeId, now: Int64) {
        rejoins[Key(group, member)] = now
    }
}

/// One member a seed of ours goes to (phase P6b): the bundle pinned for it, whose node id keys the DM session, and its verified
/// prekey, if one is pinned, so a seed starts a session where none is held.
internal struct GroupSeedTarget: Equatable {
    let member: NodeId
    let bundle: PublicKeyBundle
    let prekey: PeerPrekey?
}
