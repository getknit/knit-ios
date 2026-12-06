import KnitStore
import KnitWire

/// Fetching `pqkeys` frames on demand (the `pqxdh` contract, §5, revisions 1, 4, 6 and 8; ADR 2026-12.w2fp, phase 2b):
/// the wants ``KeyExchange/pqWants`` holds, raised from the pin columns, asked of the author or a `CAP_PQ` neighbour, and
/// the answers a `keyreq`'s `pq` draws from us in every mode. Nothing here asks unless post-quantum is on; serving needs
/// no mode, since an off build keeps frames to serve (§2).
extension MeshEngine {
    // MARK: Wanting

    /// Checks whether we want `peer`'s `pqkeys` frame, and holds the want if so (contract §5): after a profile pins, after a
    /// `pqkeys` frame pins (its profile may name a newer one), at heal and at link-up, each a ``PqKeyWants/Reason/keepSet``
    /// raise. With post-quantum on, a want is held for a peer in the keep set whose pinned profile carries `CAP_PQ`
    /// (`pqCapable`, never `capabilities & .pq`) when ``wantedPqVersion(_:now:)`` names a version.
    ///
    /// ``PqKeyWants/Reason/refusedClassicalInit`` is revision 8's one exception, which phase 3's refusal raises: a pinned
    /// peer we are not ready toward, whether or not it is in the keep set (outside it, a pinned stranger is not locked under
    /// revision 10, yet its want is held), under the same table, cap, cooldown and expiry, its share of the table bounded
    /// (``PqKeyWants/maxStrangerWants``).
    ///
    /// Reads the pin columns alone, in a unit of its own, never whether a frame is kept to serve, so the pool's eviction
    /// cannot start a want loop (the blobs design pass). A read that fails raises nothing; the next hook tries again. The
    /// ask goes at the next pass (``askDuePqKeys()``), past the want's grace, never here.
    func wantPqKeys(of peer: NodeId) {
        wantPqKeys(of: peer, reason: .keepSet)
    }

    /// ``wantPqKeys(of:)`` for `reason`: revision 8's refusal raises its one want here.
    func wantPqKeys(of peer: NodeId, reason: PqKeyWants.Reason) {
        guard postQuantum.isOn, peer != nodeId else {
            return
        }
        let wall = clock.wallMilliseconds()
        let read = stores.transactor.atomically { () -> Int64?? in
            guard case .row(let quantum) = stores.peers.postQuantum(of: peer) else {
                return .some(nil)
            }
            switch reason {
            case .keepSet:
                guard quantum.capable, inPqKeepSet(peer, blocked: stores.blocks.blockedNodeIds()) else {
                    return .some(nil)
                }
            case .refusedClassicalInit:
                guard quantum.isPinned, !stores.blocks.blockedNodeIds().contains(peer) else {
                    return .some(nil)
                }
            }
            return .some(Self.wantedPqVersion(quantum, now: wall))
        }
        switch read {
        case .committed(let found?), .joined(let found?):
            holdPqWant(peer, atLeast: found, reason: reason)
        case .committed(nil), .joined(nil), .abandoned, .failed:
            return
        }
    }

    /// Checks every peer in the keep set for a `pqkeys` frame we want, at the heal (contract §5): the keep set's candidates
    /// (the direct contacts and the members of the groups we hold), each read as ``inPqKeepSet(_:blocked:)`` reads it and
    /// only once its sticky `pqCapable` is set and a version is wanted, all in one unit. A unit that fails raises nothing.
    func wantPqKeysAtHeal() {
        guard postQuantum.isOn else {
            return
        }
        let wall = clock.wallMilliseconds()
        let read = stores.transactor.atomically { () -> [(NodeId, Int64)]? in
            let blocked = stores.blocks.blockedNodeIds()
            let known = Acquaintances(reading: self)
            var candidates = DirectContacts.candidates(accepted: known.accepted, verified: known.verified, authored: known.authored)
            for group in stores.groups.groups() where !group.hasLeft {
                candidates.formUnion(group.members.compactMap(NodeId.init))
            }
            var wanted: [(NodeId, Int64)] = []
            for peer in candidates.sorted() where peer != nodeId && !blocked.contains(peer) {
                guard case .row(let quantum) = stores.peers.postQuantum(of: peer), quantum.capable,
                    let version = Self.wantedPqVersion(quantum, now: wall), isAccepted(peer, known, blocked: blocked)
                else {
                    continue
                }
                wanted.append((peer, version))
            }
            return wanted
        }
        guard case .committed(let wanted) = read else {
            return
        }
        for (peer, version) in wanted {
            holdPqWant(peer, atLeast: version, reason: .keepSet)
        }
    }

    /// `peer`'s `pqkeys` frame at `version` was pinned: its wants at or below the version are met (``PqKeyWants/satisfied(_:version:)``).
    func pqSatisfied(_ peer: NodeId, version: Int64) {
        keyExchange.pqWants.satisfied(peer, version: version)
    }

    /// The lowest `pqkeys` version we want of a peer whose pin columns are `quantum`, at `now` on the wall clock, or `nil`
    /// for none (contract §5, revision 1): its pinned profile's `pqv` (0 when it carried none) when we hold no KEM prekey of
    /// it or hold one below that `pqv`, and the next after the held one, or the `pqv` if larger, when the held one is past
    /// ``PqKeyWants/prekeyMaxAgeMilliseconds`` by its version (§7), so a holder of the frame we have is never asked for it.
    /// A `pqv` more than 5 minutes past `now` wants nothing until our clock passes it, as a `pqkeys` version that far ahead
    /// is refused (§4 step 4).
    static func wantedPqVersion(_ quantum: PeerPostQuantum, now: Int64) -> Int64? {
        let (limit, overflow) = now.addingReportingOverflow(WireProtocol.maxFutureSkewMilliseconds)
        guard overflow || quantum.pqv <= limit else {
            return nil
        }
        guard quantum.kem != nil, quantum.version >= quantum.pqv else {
            return quantum.pqv
        }
        let (age, under) = now.subtractingReportingOverflow(quantum.version)
        guard !under, age > PqKeyWants.prekeyMaxAgeMilliseconds, quantum.version < Int64.max else {
            return nil
        }
        return max(quantum.pqv, quantum.version + 1)
    }

    /// Holds a want in the table, at the monotonic clock, and logs a refusal of a full table with the peer's id alone.
    private func holdPqWant(_ peer: NodeId, atLeast version: Int64, reason: PqKeyWants.Reason) {
        if keyExchange.pqWants.want(peer, atLeast: version, reason: reason, now: clock.monotonicMilliseconds()) == .refused {
            log.log(.debug, "mesh pqkeys want for \(peer) refused: the table is full")
        }
    }

    // MARK: Asking

    /// Sends the `pqkeys` asks due now (``PqKeyWants/plan(me:linked:kept:others:keepSet:now:)``): each to its author while linked,
    /// and to one `CAP_PQ` neighbour more per ask once the author is unlinked or has had its two, those in our keep set
    /// first, as signed point-to-point `keyreq`s with `nodeIds` empty and at most ``KeyRequestContent/maxPqWants`` wants
    /// each. Run at link-up, at each 60 s re-offer and at heal, after the wants are raised; the cooldown is each want's, so
    /// a pass that comes early asks nothing again.
    ///
    /// First, in one unit with the neighbours' `pqCapable` and keep set, every want is pruned to the reasons that still hold
    /// (``prunePqWants(_:)``), so nothing asks for a peer blocked or no longer accepted since. A unit that fails asks
    /// nothing: a failed read of the block list must never ask for a blocked peer. A blocked neighbour is never asked.
    func askDuePqKeys() {
        guard postQuantum.isOn, !keyExchange.pqWants.peers.isEmpty else {
            return
        }
        let neighbors = neighborIds
        let read = stores.transactor.atomically { () -> PqAskInputs? in
            let holds = pqWantHolds()
            var kept: [NodeId] = []
            var others: [NodeId] = []
            for neighbor in neighbors where !holds.blocked.contains(neighbor) {
                guard case .row(let quantum) = stores.peers.postQuantum(of: neighbor), quantum.capable else {
                    continue
                }
                if isAccepted(neighbor, holds.known, blocked: holds.blocked) {
                    kept.append(neighbor)
                } else {
                    others.append(neighbor)
                }
            }
            return PqAskInputs(holds: holds, kept: kept, others: others)
        }
        guard case .committed(let found) = read else {
            return
        }
        prunePqWants(found.holds)
        guard !neighbors.isEmpty else {
            return
        }
        let asks = keyExchange.pqWants.plan(
            me: nodeId,
            linked: Set(neighbors),
            kept: found.kept,
            others: found.others,
            keepSet: found.holds.keepSet,
            now: clock.monotonicMilliseconds()
        )
        for (target, wants) in asks.sorted(by: { $0.key < $1.key }) {
            for start in stride(from: 0, to: wants.count, by: KeyRequestContent.maxPqWants) {
                let chunk = Array(wants[start..<min(start + KeyRequestContent.maxPqWants, wants.count)])
                let request = RelayEnvelope(
                    type: .keyRequest,
                    id: newFrameId(),
                    senderId: nodeId.string,
                    payload: KeyRequestContent(nodeIds: [], pq: chunk).encoded
                )
                if let wire = sign(request, relay: false) {
                    transport.send(wire, to: target)
                    keyExchange.pqAsked += chunk.count
                }
            }
        }
    }

    /// What one ask's pass reads in its unit: what the wants' reasons are judged against, and the `CAP_PQ` neighbours,
    /// those in our keep set apart from the rest.
    private struct PqAskInputs {
        let holds: PqWantHolds
        let kept: [NodeId]
        let others: [NodeId]
    }

    /// What a want's reasons are judged against: the block list and the acquaintances, read together.
    struct PqWantHolds {
        let blocked: Set<NodeId>
        let known: Acquaintances
        /// The wanted peers still in the keep set (``inPqKeepSet(_:blocked:)``).
        let keepSet: Set<NodeId>
    }

    /// Reads ``PqWantHolds`` for the wants held now. Only inside a unit.
    private func pqWantHolds() -> PqWantHolds {
        let blocked = stores.blocks.blockedNodeIds()
        let known = Acquaintances(reading: self)
        let keepSet = keyExchange.pqWants.peers.filter { peer in !blocked.contains(peer) && isAccepted(peer, known, blocked: blocked) }
        return PqWantHolds(blocked: blocked, known: known, keepSet: Set(keepSet))
    }

    /// Keeps each want's reasons that still hold (``PqKeyWants/prune(_:)``, the 2b reviews): none for a blocked peer, and
    /// ``PqKeyWants/Reason/keepSet`` only while the peer is in the keep set; revision 8's refused-init want stands while its
    /// peer is not blocked.
    func prunePqWants(_ holds: PqWantHolds) {
        keyExchange.pqWants.prune { peer, reason in
            guard !holds.blocked.contains(peer) else {
                return false
            }
            return reason == .refusedClassicalInit || holds.keepSet.contains(peer)
        }
    }

    /// Prunes the wants now, after a block or a group left, so no later pass asks for a peer they no longer hold for. A
    /// unit that fails prunes nothing here; the next ask's pass prunes or asks nothing.
    func prunePqWantsNow() {
        guard !keyExchange.pqWants.peers.isEmpty else {
            return
        }
        if case .committed(let holds) = stores.transactor.atomically({ () -> PqWantHolds? in pqWantHolds() }) {
            prunePqWants(holds)
        }
    }

    // MARK: Serving

    /// The end of ``handleKeyRequest(_:from:)``: asks every neighbour for the profiles `neighbor` wants that we lack, as
    /// before, then answers its `pqkeys` wants, in every mode (``servePqKeys(_:to:)``, the `pqxdh` contract, §5).
    func finishKeyRequest(asking ids: [NodeId], pqWants: [PqWant]?, from neighbor: NodeId) {
        sendKeyRequests(for: ids, to: neighborIds)
        if let pqWants {
            servePqKeys(pqWants, to: neighbor)
        }
    }

    /// A neighbour's `keyreq` asked for `pqkeys` frames (contract §5, "The answer"), in every mode: our own for our own id
    /// from ``OwnProfileStore/keptPqKeys()`` (the author is the one certain holder), anyone else's from
    /// ``PeerStore/pqKeysFrame(of:)``, each only at the version wanted or more, read in one unit with whether `neighbor` is
    /// in our keep set, which picks its budget (``PqKeyAnswerBudget``). An asker outside our keep set is answered for our
    /// own id alone (revision 10, the maintainer's decision), so a stranger probing guessed ids learns nothing of whose
    /// frames we keep; so is an asker whose link never proved its id (revision 12), whose HELLO id is only a claim. Served
    /// byte for byte in a `relay = false` wrapper to `neighbor`, the link peer and never the request's signer, within the
    /// door's cap and its budget, and not again over a link it already crossed. Nothing is forwarded, recorded or
    /// remembered. A unit that fails serves nothing.
    func servePqKeys(_ wants: [PqWant], to neighbor: NodeId) {
        let wanted = KeyExchange.pqWanted(wants)
        guard !wanted.isEmpty else {
            return
        }
        // On a link that never proved its id, the HELLO's id is a claim alone: a stranger here (revision 12, knit-ios #25).
        let proven = transport.hasProvenLink(to: neighbor)
        let read = stores.transactor.atomically { () -> (held: [NodeId: StoredPqKeysFrame], kept: Bool)? in
            let kept = proven && inPqKeepSet(neighbor, blocked: stores.blocks.blockedNodeIds())
            var held: [NodeId: StoredPqKeysFrame] = [:]
            // A stranger is answered for our own id alone (revision 10): what else we hold would sketch our keep set.
            for (id, version) in wanted where kept || id == nodeId {
                let frame: StoredPqKeysFrame? =
                    if id == nodeId {
                        if case .kept(let own, let ownVersion) = stores.ownProfile.keptPqKeys() {
                            StoredPqKeysFrame(frame: own, version: ownVersion)
                        } else {
                            nil
                        }
                    } else {
                        stores.peers.pqKeysFrame(of: id)
                    }
                if let frame, frame.version >= version {
                    held[id] = frame
                }
            }
            return (held, kept)
        }
        guard case .committed(let found) = read, !found.held.isEmpty else {
            return
        }
        let answer = keyExchange.onPqRequest(
            wants,
            from: neighbor,
            kept: found.kept,
            now: clock.monotonicMilliseconds(),
            held: { found.held[$0] },
            crossed: { transport.hasCrossed($0, to: neighbor) }
        )
        for wire in answer.serve {
            transport.send(wire, to: neighbor)
        }
        keyExchange.pqServed += answer.serve.count
        keyExchange.pqSkipped += answer.skipped
        if answer.skipped > 0 || answer.crossed > 0 || answer.oversize > 0 {
            log.log(
                .debug,
                "mesh pqkeys keyreq from \(neighbor): \(answer.serve.count) served, \(answer.skipped) skipped over the budget, "
                    + "\(answer.crossed) already crossed, \(answer.oversize) over the cap")
        }
    }
}
