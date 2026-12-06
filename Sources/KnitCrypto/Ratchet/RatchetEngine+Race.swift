import KnitWire

extension RatchetEngine {
    /// Both sides initiated (`resolveRace`, `:653-705`): the init whose initiator has the smaller node id wins, on both
    /// ends. The loser adopts the winner's root, keeps its own draining as `prevRoot` and purges the receive state of the
    /// era it leaves: two peers resetting each other race with restarted numbering, and the purge drops rows nothing will
    /// read (knit-next ADR 2026-10.gcrd). The winner keeps its root and its rows, reads the loser's pre-adoption frames
    /// under the loser's root without ever taking their epoch as its DH base, and stays on the loser's prekey with its
    /// init attached until the loser answers under the winning root. Each side lists the root it holds first.
    ///
    /// Kind beats ids (the `pqxdh` contract, §8): a post-quantum init beats a classical one whatever the ids, and between two
    /// of one kind the smaller node id wins, as ever. Both sides read the same two kinds off the two inits, so they pick
    /// alike; our own pending init is the active root here, so its kind is the row's. A race lost by kind never reclaims: the
    /// winner holds a post-quantum init toward us and never adopts our classical one, and moving back onto it would be a
    /// downgrade. Each side's post-quantum flags are set from the two inits, the root's and the drained one's, and the
    /// loser's pending KEM half goes, since it is confirmed now.
    func resolveRace(
        _ context: OpenContext,
        session: SessionState,
        initial: RatchetInit,
        now: Int64
    ) throws(RatchetCryptoError) -> ResolvedSession? {
        guard let keys = context.responderKeys(for: initial) else {
            return nil
        }
        let peerRoot = try respond(context, keys: keys, initial: initial)
        let (ours, theirs) = (session.pq.postQuantum, initial.pq != nil)
        let byKind = ours != theirs
        var resolved = session
        resolved.prevRootExpiresAt = now &+ Self.previousRootMilliseconds
        resolved.peerInitEphPub = initial.eph
        if byKind ? theirs : session.peerId < context.selfNodeId {
            // We lose: adopt the winner's root, as its responder, and leave our own draining.
            resolved.confirmed = true
            resolved.weAreInitiator = false
            resolved.root = peerRoot
            resolved.prevRoot = session.root
            resolved.prevRootWeAreInitiator = true
            // The root we leave is our own init, never answered: the one root a peer that adopted it can still seal under.
            // Its own stamp, ours (knit-next ADR 026), read before the line below takes the winner's
            // (`RatchetEngine.kt:813-816` at `f018bc8ce`, knit-next ADR 2026-10.4mjm). Lost by kind, nobody adopts it.
            resolved.prevRootOwnInitAt = byKind ? nil : session.establishedAt
            resolved.establishedAt = initial.at
            resolved.sendEpochPub = nil
            resolved.sendChainKey = nil
            resolved.pq = PqSession(postQuantum: theirs, previousPostQuantum: ours)
            var lost = ResolvedSession(
                session: resolved,
                candidates: [
                    RootCandidate(root: peerRoot, senderIsInitiator: true, active: true),
                    RootCandidate(root: session.root, senderIsInitiator: false, active: false),
                ],
                purge: true
            )
            lost.adoptsPqInit = theirs
            // Our DMs under the classical init we abandon went to a peer that refused them (contract §8, revision 1), and a
            // race lost over our own pending re-root, or a pending classical reset as §9 defines it, re-seals whatever the
            // previous-root slot holds (revisions 11, 37 and 40): an earlier race may have kept that init and re-sealed into
            // the very root we now leave, and a restore's after-wipe mark on a first contact counts.
            let ownReset = Self.ownPendingReRoot(session) || Self.isPendingClassicalReset(session)
            lost.abandonedOwnInitAt = ownReset ? 0 : (theirs && !ours ? session.establishedAt : nil)
            lost.abandonedOwnReset = theirs && !ours && session.lastResetSentAt > 0 && session.lastResetSentAt >= session.establishedAt
            // The ✓✓ we sealed under our own classical init rode it to a peer that may have refused them unread, and nothing
            // of the peer's re-sends them (revision 22, F2): named by that root, never by a stamp, whenever the DMs are re-sealed
            // too (Android's `abandonedOwnRootTag`). A v4 init of ours names none: lost by ids, the winner reads it.
            lost.abandonedOwnRootTag = !ours && lost.abandonedOwnInitAt != nil ? RatchetCrypto.rootTag(session.root) : nil
            return lost
        }
        // We win: keep our root, read the loser's draining, and anchor its init. The loser's root is never ours to reclaim.
        resolved.prevRoot = peerRoot
        resolved.prevRootWeAreInitiator = false
        resolved.prevRootOwnInitAt = nil
        resolved.pq.previousPostQuantum = theirs
        var won = ResolvedSession(
            session: resolved,
            candidates: [
                RootCandidate(root: session.root, senderIsInitiator: false, active: true),
                RootCandidate(root: peerRoot, senderIsInitiator: true, active: false),
            ],
            purge: false
        )
        // Won, a race over our own pending re-root or reset still drops its drained root from the slot (revision 11), and
        // re-seals only while no peer init is anchored (revision 37): once one resolved, the slot holds that peer's root and
        // the re-seal already went, so a second win's would be pure cost (Android's `keepReSeals`).
        won.abandonedOwnInitAt = Self.crossesOwnReRoot(session, now: now) && session.peerInitEphPub == nil ? 0 : nil
        return won
    }

    /// Whether a race over `session` resolves over our own pending re-root or reset whose drained root sits in the slot
    /// (`lastResetSentAt == establishedAt`, a live `prevRoot`; the `pqxdh` contract, §8, revision 11): won or lost, the race
    /// puts another root in the slot, so that root's frames still in flight open nowhere, and our last 24 h of unacked DMs
    /// are sealed again.
    static func crossesOwnReRoot(_ session: SessionState, now: Int64) -> Bool {
        ownPendingReRoot(session) && session.prevRoot != nil && session.prevRootExpiresAt > now
    }

    /// Whether `session` is our own pending classical reset (the `pqxdh` contract, §9, revisions 37 and 40): a classical init
    /// of ours nobody answered, whose `lastResetSentAt` is above 0 and at or after its `establishedAt`, whatever the
    /// previous-root slot holds, so a restore's after-wipe mark on a pending first contact is one. §8's race and §9's
    /// `CTL_SESSION_RESET` substitution read this one predicate.
    public static func isPendingClassicalReset(_ session: SessionState) -> Bool {
        session.weAreInitiator && !session.confirmed && !session.pq.postQuantum && session.lastResetSentAt > 0
            && session.lastResetSentAt >= session.establishedAt
    }

    /// Whether `session` is our own pending re-root or reset: its reset stamp is its init's (`lastResetSentAt ==
    /// establishedAt`; Android's `ownPendingReRoot`).
    static func ownPendingReRoot(_ session: SessionState) -> Bool {
        session.lastResetSentAt > 0 && session.lastResetSentAt == session.establishedAt
    }

    /// The stamp of our own init, lost to a race, when a frame that opens under `session`'s draining `prevRoot` moves us
    /// back onto it, else `nil` (`reclaimsPrevRoot`, knit-next `RatchetEngine.kt:926-938` at `f018bc8ce`, its ADR
    /// 2026-10.4mjm): the slot holds that init (``SessionState/prevRootOwnInitAt``), the peer's role under it is responder,
    /// so it adopted our init, and the frame was sealed after the init we lost to (``OpenContext/sealedSinceLostRace``). Only
    /// a peer that adopted our init can seal under it as responder: a race winner reads the loser's root read-only and never
    /// seals under it. The freshness half keeps out a frame the peer sealed under our init before it left it for the root we
    /// then lost to, its restore's reset say, which would put us back on a root the peer no longer holds.
    static func reclaimsPreviousRoot(_ session: SessionState, _ context: OpenContext) -> Int64? {
        guard session.prevRootWeAreInitiator, context.sealedSinceLostRace else {
            return nil
        }
        return session.prevRootOwnInitAt
    }

    /// Back onto our own init, which the peer has answered (`reclaim`, knit-next `RatchetEngine.kt:940-969` at `f018bc8ce`,
    /// its ADR 2026-10.4mjm): `root`, the `prevRoot` we lost the race on, becomes the active root, held as its confirmed
    /// initiator with its own `establishedAt`, `ownInitAt`, our clock (knit-next ADR 026); the root we had adopted drains as
    /// `prevRoot` for a fresh 48 h, and the stamp goes. The DH base and the acks are claims about the era we leave and start
    /// again, and the frame that reclaims sets them through the era effects; `highestPeAcked` restarts with them, or the
    /// retired-base gate would read the reclaimed era's `EPOCH_GONE`s against the left era's ack. The send chain is dropped,
    /// so the next seal opens a new epoch under the reclaimed root and our numbering stays monotone. The peer's init stays
    /// the anchor, so its re-serves stay inert, and `lastResetSentAt` is untouched: it holds our reset floors. The two roots
    /// swap their post-quantum kinds with their slots, and no init of ours is pending, its KEM half included.
    static func reclaim(_ session: SessionState, root: [UInt8], ownInitAt: Int64, now: Int64) -> SessionState {
        var reclaimed = session
        reclaimed.confirmed = true
        reclaimed.weAreInitiator = true
        reclaimed.root = root
        reclaimed.establishedAt = ownInitAt
        reclaimed.initEphPub = nil
        reclaimed.prevRoot = session.root
        reclaimed.prevRootWeAreInitiator = session.weAreInitiator
        reclaimed.prevRootExpiresAt = now &+ previousRootMilliseconds
        reclaimed.prevRootOwnInitAt = nil
        reclaimed.peerBasePub = nil
        reclaimed.peerBaseEpoch = 0
        reclaimed.highestPeAcked = 0
        reclaimed.sendEpochPub = nil
        reclaimed.sendChainKey = nil
        reclaimed.pq = PqSession(postQuantum: session.pq.previousPostQuantum, previousPostQuantum: session.pq.postQuantum)
        return reclaimed
    }
}
