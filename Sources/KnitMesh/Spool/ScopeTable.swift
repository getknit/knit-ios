import KnitWire

/// Which DM scopes the plane spends on, and at which relays (ADR 2026-11.adrq, amended 2026-11-16; Kotlin's
/// `ScopeRegistry.reconcile`, `ScopeRegistry.kt` at `0832b8462`, the DM half, which has neither gate nor cap). Pure: the
/// engine reads its stores and calls ``updated(dmScopes:accepted:blocked:recent:relays:pqPeers:)``.
///
/// - **Consent.** A peer is in only when the person accepted it (`accepted`: an accepted or authored DM thread, or a
///   verified contact, as the stores persist them) and has not blocked it. Group membership, a confirmed session and a
///   peer's message alone never count. The pair still meets: the peer's pushes wait at the spool, inside its 48 h, until
///   the person accepts.
/// - **Per scope, never per frame.** A scope is subscribed whole or not at all, so its local fold stays the spool's.
/// - **A cap.** At most ``maxPeers`` peers, ranked by this phone's own record of activity with each (`recent`), never a
///   peer's `sentAt`, which the peer writes. Live scopes come before retiring ones, but for the retiring scope our own
///   unanswered reset rides (``SpoolScope/resetInit``), which goes right after its peer's live scope: the peer reads only
///   that one until it adopts the reset, so a cap must never keep the new scope and drop it (this port's own order;
///   Kotlin has no cap). A spool's `maxScopes` is not read here: each session holds its own `sub`s to its own spool's
///   cap, in this order, the pending pair both or neither (``ScopeHeal/syncSubscriptions(_:now:)``), so one spool's cap
///   costs no other relay a scope.
/// - **No change on a failed read.** `nil` for `dmScopes`, `accepted`, `blocked` or `pqPeers` keeps the table as it stands
///   (``Update/unchanged``), never an empty one that would drop every subscription on a passing store error.
///
/// Relays are named by ``SpoolRelayHandle``, never by URL. Every relay carries every scope: this port has no homes.
internal struct ScopeTable: Sendable, Equatable {
    /// The most peers with scopes (P3's design pass, ADR 2026-11.adrq).
    static let maxPeers = 128

    /// What a reconcile came to.
    enum Update: Sendable, Equatable {
        /// The table moved.
        case table(ScopeTable)
        /// It stands as it was: an input could not be read, or nothing changed.
        case unchanged
    }

    /// The scopes, live ones by rank first, each followed by its retiring scope when our pending reset rides it, then the
    /// other retiring ones by rank.
    private(set) var scopes: [SpoolScope] = []
    /// The relays every scope rides, in handle order.
    private(set) var relays: [SpoolRelayHandle] = []

    /// The scope ids, for a heal loop's `adopt`.
    var ids: Set<SpoolID> { Set(scopes.map(\.id)) }

    /// The table these inputs make, or ``Update/unchanged``.
    ///
    /// `accepted` is the person's direct contacts before blocks (`DirectContacts.candidates`, the facts `Acquaintances`
    /// reads: accepted and authored DM threads and verified peers), the set the presence keys already read; it is never
    /// `Conversations.isAccepted`, whose group branch counts a group's senders. `blocked` holds every blocked node id,
    /// the device-tag blocks resolved to ids. `recent` is this phone's last activity with each peer (a message sent or
    /// received, by our clock); a peer with none ranks last, ties broken by node id. `pqPeers` are the peers whose pinned
    /// profile carries `CAP_PQ` (``SpoolScope/peerCarriesPq``, the `pqxdh` contract, §5), `nil` when its read failed.
    func updated( // swiftlint:disable:this function_parameter_count - the table's every input, each read on its own
        dmScopes: [RatchetSessions.DMScopes]?,
        accepted: Set<NodeId>?,
        blocked: Set<NodeId>?,
        recent: [NodeId: Int64],
        relays: [SpoolRelayHandle],
        pqPeers: Set<NodeId>?
    ) -> Update {
        guard let dmScopes, let accepted, let blocked, let pqPeers else {
            return .unchanged
        }
        let consented = dmScopes.filter { accepted.contains($0.peerId) && !blocked.contains($0.peerId) }
        let ranked = consented.sorted { lhs, rhs in
            let left = recent[lhs.peerId] ?? Int64.min
            let right = recent[rhs.peerId] ?? Int64.min
            return left != right ? left > right : lhs.peerId < rhs.peerId
        }
        let kept = ranked.prefix(Self.maxPeers)
        var live: [SpoolScope] = []
        var retiring: [SpoolScope] = []
        for entry in kept {
            // Both of the peer's scopes carry our pending reset's init (`ScopeRegistry.kt:205-206`).
            let reset = entry.pendingResetInit
            let carriesPq = pqPeers.contains(entry.peerId)
            if let scope = SpoolScope.of(entry.live, peer: entry.peerId, retiring: false, retiringUntil: nil, resetInit: reset) {
                live.append(scope.carryingPq(carriesPq))
            }
            guard let keys = entry.retiring,
                let scope = SpoolScope.of(keys, peer: entry.peerId, retiring: true, retiringUntil: entry.retiringUntil, resetInit: reset)?
                    .carryingPq(carriesPq)
            else {
                continue
            }
            if reset == nil {
                retiring.append(scope)
            } else {
                live.append(scope)
            }
        }
        let next = Self(scopes: Self.unique(live + retiring), relays: Array(Set(relays)).sorted())
        return next == self ? .unchanged : .table(next)
    }

    /// This table without `peer`'s scopes: what a block's turn holds until a read of the blocked set decides.
    func dropping(_ peer: NodeId) -> Self {
        Self(scopes: scopes.filter { $0.peer != peer }, relays: relays)
    }

    /// The scopes with each id once, the first kept: two peers can never derive one id, but a table keyed by id must not
    /// trust that.
    private static func unique(_ scopes: [SpoolScope]) -> [SpoolScope] {
        var seen: Set<SpoolID> = []
        return scopes.filter { seen.insert($0.id).inserted }
    }
}
