import KnitCrypto
import KnitStore
public import KnitWire

extension RatchetSessions {
    /// Whether our own 6 h undecryptable floor is open toward `peer` at `now` (`unreadableFloorOpen`): past the last reset that
    /// started it, the row's `lastUnreadableResetAt`, which every reset cause but the post-quantum re-root writes (the `pqxdh`
    /// contract, §9), or the in-memory twin for a peer with no row.
    func unreadableFloorOpen(_ held: RatchetSessionRecord?, peer: NodeId, now: Int64) -> Bool {
        now &- max(held?.lastUnreadableResetAt ?? 0, lastUnreadableResetAt[peer] ?? 0) >= RatchetResetPolicy.resetMilliseconds
    }

    /// Whether our 6 h undecryptable floor toward `peer` is open at `now` (``unreadableFloorOpen(_:peer:now:)``), its row read
    /// in a unit of its own; a read that fails reads as shut, and the owed reset waits (the `pqxdh` contract, §8, revision 28).
    public func undecryptableFloorOpen(of peer: NodeId, now: Int64) -> Bool {
        let read = transactor.atomically { () -> RatchetSessionRecord?? in .some(store.session(peer)) }
        guard case .committed(let record) = read else {
            return false
        }
        return unreadableFloorOpen(record, peer: peer, now: now)
    }

    /// What a counted downgrade refusal from `peer` may set in motion (the `pqxdh` contract, §8, revisions 1, 11 and 13),
    /// judged on the session held, read in a unit of its own: a frame signed at `sentAt`, the sender's clock, its lock pinned
    /// at `pinnedAt`, our clock.
    public enum DowngradeEvidence: Sendable, Equatable {
        /// It may send our threshold-one reset now.
        case resets
        /// The frame predates the session held (``RatchetResetPolicy/isLiveEvidence(sentAt:session:now:)``): no reset.
        case preEra
        /// We hold our own post-quantum init with the peer, still unconfirmed: the peer adopts it, and a reset on top would only
        /// re-root past it (Android's `meetsOwnInit`, revision 11). Once confirmed the gate no longer holds (revision 30).
        case meetsOwnInit
        /// Our own classical init is pending, the race branch, and the frame was signed before the pin less the skew bound:
        /// the peer's past, re-served (the security design pass).
        case beforePin
        /// Our 6 h undecryptable floor is shut.
        case floored
        /// The store could not be read: nothing moves.
        case unreadable
    }

    /// ``DowngradeEvidence`` for a refusal from `peer` signed at `sentAt`, the lock pinned at `pinnedAt`, at `now`.
    public func downgradeEvidence(from peer: NodeId, sentAt: Int64, pinnedAt: Int64, now: Int64) -> DowngradeEvidence {
        let read = transactor.atomically { () -> RatchetSessionRecord?? in .some(store.session(peer)) }
        guard case .committed(let record) = read else {
            return .unreadable
        }
        if let record {
            let held = RatchetRecords.session(record)
            if !RatchetResetPolicy.isLiveEvidence(sentAt: sentAt, session: held, now: now) {
                return .preEra
            }
            // Only while our own v4 init is unconfirmed (the `pqxdh` contract, §8, revision 30): once confirmed, a refusal
            // falls to the live-evidence check above, or a peer that lost its state and its pin of us, and sent a lone
            // classical reset, would be refused with no reset, and our direction stay dark.
            if held.weAreInitiator, held.pq.postQuantum, !held.confirmed {
                return .meetsOwnInit
            }
            if held.weAreInitiator, !held.confirmed, sentAt < pinnedAt &- WireProtocol.maxFutureSkewMilliseconds {
                return .beforePin
            }
        }
        return unreadableFloorOpen(record, peer: peer, now: now) ? .resets : .floored
    }
}
