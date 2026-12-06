import KnitCrypto
import KnitStore
import KnitWire

extension RatchetSessions {
    /// The reset plan for `held` toward `peer`, its `prekey` pinned and `target` read in the caller's unit: qerd's
    /// (``RatchetResetPolicy/plan(for:prekeyId:now:cause:answeredAt:replacedAt:readyKpkid:)``) from the floors held
    /// here, under the post-quantum rules below.
    func resetPlan( // swiftlint:disable:this function_parameter_count - the row, the peer, its prekey, the target, the cause, now
        for held: RatchetEngine.SessionState?, toward peer: NodeId, prekey: PeerPrekey, target: PostQuantumTarget,
        cause: RatchetResetPolicy.Cause, now: Int64
    ) -> RatchetResetPolicy.Plan {
        let plan = RatchetResetPolicy.plan(
            for: held,
            prekeyId: prekey.id,
            now: now,
            cause: cause,
            answeredAt: confirmedAt[peer],
            replacedAt: replacedAt[peer],
            readyKpkid: target.kem?.id
        )
        return Self.resetPlan(plan, cause: cause, target: target, held: held, now: now)
    }

    /// `plan` under what this phone knows of the peer post-quantum (the `pqxdh` contract, §7 to §9):
    /// - **waiting** (a locked peer this phone is not ready toward): any plan that needs a new init declines, since a new
    ///   classical init never goes to a locked peer; a mark under the session held still goes;
    /// - **the re-root** (``RatchetResetPolicy/Cause/pqRoot``) is owed only over a classical root toward a ready peer, never
    ///   inside the minute over our own reset still unanswered, and, while we hold the classical root as its responder,
    ///   never until our clock passes its `establishedAt`, the peer's, by the skew bound (revision 11); a mark is never one.
    static func resetPlan(
        _ plan: RatchetResetPolicy.Plan, cause: RatchetResetPolicy.Cause, target: PostQuantumTarget, held: RatchetEngine.SessionState?,
        now: Int64
    ) -> RatchetResetPolicy.Plan {
        guard case .decline = plan.action else {
            if cause == .pqRoot {
                guard let held, !held.pq.postQuantum, target.kem != nil else {
                    return plan.declined("no classical session toward a ready peer to re-root")
                }
                let floor = RatchetResetPolicy.resetReplacementMilliseconds
                if RatchetResetPolicy.isPendingClassicalReset(held), now &- held.lastResetSentAt < floor {
                    return plan.declined("our reset is still on its way")
                }
                if !held.weAreInitiator, now <= held.establishedAt &+ WireProtocol.maxFutureSkewMilliseconds {
                    return plan.declined("the classical root's stamp is still ahead of our clock")
                }
                if plan.action == .mark {
                    return plan.declined("a marker is not a re-root")
                }
            }
            if plan.action == .reRoot, target == .waiting {
                return plan.declined("waits for the peer's post-quantum keys")
            }
            return plan
        }
        return plan
    }

    /// Seals `request` under `session` and stores the advanced session, stamped as `stamp` says for a reset, with the epoch
    /// the seal or an initiation minted, inside the caller's unit (`store.commitSend`, `RatchetSessions.kt:259`, `:433`,
    /// `:464`). `nil` when the engine will not seal: a new epoch due with no base, or a session missing its chain or init.
    ///
    /// The request's prekey reaches the engine through ``RatchetEngine/prekeyBase(_:peerPrekey:)``, as every Kotlin seal
    /// site passes it (`sealDm`, `sealResetDm`'s mark, knit-next `RatchetSessions.kt:281`, `:461` at `4f3cd995`,
    /// #174; its re-root passes the fresh session's own prekey, which the rule hands through unchanged): a row an older
    /// build initiated, holding no base, seals a new epoch only while the pinned prekey is still the one its init names,
    /// and otherwise answers `nil`, the caller's fallback.
    func commitSeal(
        _ session: RatchetEngine.SessionState,
        minted: RatchetEngine.LocalEpoch?,
        request: SealRequest,
        stamp: ResetStamp?
    ) throws(RatchetCryptoError) -> RatchetEngine.SealResult? {
        let sealing = try engine.seal(
            session,
            plaintext: request.plaintext,
            aad: request.aad,
            peerPrekey: RatchetEngine.prekeyBase(session, peerPrekey: request.prekey),
            now: request.now,
            resetFlag: stamp != nil
        )
        guard let sealed = sealing else {
            return nil
        }
        var advanced = sealed.session
        switch stamp {
        case .reset(let at):
            // Every reset cause but the re-root starts our own undecryptable floor too (the `pqxdh` contract, §9).
            advanced.lastResetSentAt = at
            advanced.lastUnreadableResetAt = at
        case .pqRoot(let at):
            // A re-root is a `FLAG_RESET` init, so the peer's floor starts and everything reading `lastResetSentAt` reads it,
            // but it is no reset for our own undecryptable heuristic (§9, revision 1).
            advanced.lastResetSentAt = at
        case nil:
            break
        }
        store.commitSend(RatchetRecords.record(advanced), newLocalEpoch: (minted ?? sealed.newLocalEpoch).map { RatchetRecords.record($0) })
        return sealed
    }

    /// How a reset's seal stamps the row: a reset of any cause but the re-root, which stamps both `lastResetSentAt` and our
    /// own undecryptable floor's `lastUnreadableResetAt`, or the post-quantum re-root, which stamps the first alone (the
    /// `pqxdh` contract, §9).
    enum ResetStamp {
        case reset(Int64)
        case pqRoot(Int64)
    }
}
