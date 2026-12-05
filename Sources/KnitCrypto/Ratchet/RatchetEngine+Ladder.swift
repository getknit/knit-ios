public import KnitWire

extension RatchetEngine {
    /// One frame's way down the ladder (`Ladder`, `:378-492`): three passes over the root candidates, each candidate
    /// leaving at the first pass that holds something of its own, namely its stored skipped key for `(se, n)`, else its
    /// live chain for `se`, else a fresh derivation. Only one root can open a frame, so the order changes the cost and
    /// never the result; this one lets an old era's frame drain on its own stored chain before any DH is paid for it.
    struct Ladder {
        let context: OpenContext
        let resolved: ResolvedSession
        let header: RatchetHeader
        /// The envelope's scheme, which says how the header is bound and the nonce made.
        let scheme: DmScheme
        /// The carried v2 IV, or `nil` for v3 and v4.
        let nonce: [UInt8]?
        let ct: [UInt8]
        let aad: [UInt8]
        let now: Int64
        // What the passes found, for the verdict; only the ladder sets them, and they start false.
        /// A candidate's live chain had spent the index.
        var consumed = false
        /// A candidate's key resolved and the AEAD refused.
        var aeadFailed = false
        /// X25519 refused the header's `ek`.
        var badHeader = false
        /// The base the header names is not one we hold.
        var epochGone = false

        /// The outcome (`climb`, `:392-411`). A resolution that purges reads nothing stored: every row describes the
        /// era it just left, and the resolving frame must reach the fresh derivation that records the new one. A stored
        /// rung would skip that: a late race remnant's read banks a skipped key under the very root a flagged reset
        /// then asks us to adopt, and opening the reset on it would leave the replacement without its DH base.
        ///
        /// Kotlin trusts the caller to pass only the header's chains and keys; this also checks their `se` and `n`, so
        /// a wider list never opens a frame on another epoch's chain.
        mutating func climb() -> OpenOutcome {
            let rows = resolved.purge ? [] : context.recvEpochs.filter { $0.epoch == header.se }
            let keys = resolved.purge ? [] : context.skippedKeys.filter { $0.epoch == header.se && $0.index == header.n }
            var left = Self.distinctByTag(resolved.candidates)
            for candidate in left {
                guard let key = keys.first(where: { $0.rootTag == candidate.tag }) else {
                    continue
                }
                left.removeAll { $0.tag == candidate.tag }
                if let opened = openSkipped(candidate, key: key, row: rows.first { $0.rootTag == candidate.tag }) {
                    return .opened(opened)
                }
            }
            for candidate in left {
                guard let row = rows.first(where: { $0.rootTag == candidate.tag }) else {
                    continue
                }
                left.removeAll { $0.tag == candidate.tag }
                if let opened = openLive(candidate, row: row) {
                    return .opened(opened)
                }
            }
            if let opened = openFresh(left) {
                return .opened(opened)
            }
            return .failed(verdict())
        }

        /// Each tag once, the first candidate holding it kept (`distinctBy { it.tag }`, `:399`).
        private static func distinctByTag(_ candidates: [RootCandidate]) -> [RootCandidate] {
            var seen = Set<Int64>()
            return candidates.filter { seen.insert($0.tag).inserted }
        }

        /// The candidate's stored key for `(se, n)`; a failure means the frame is not this root's (`openSkipped`,
        /// `:414-432`; knit-next `RatchetEngine.kt:507-529` at `f018bc8ce`). It moves no era, and touches only the chain
        /// row's clock, unless the candidate reclaims our own init, which moves the era there too.
        private mutating func openSkipped(_ candidate: RootCandidate, key: SkippedKey, row: RecvEpoch?) -> OpenOutcome.Opened? {
            guard let plaintext = decrypt(with: key.messageKey) else {
                aeadFailed = true
                return nil
            }
            var touched = row
            touched?.lastUsedAt = now
            let reclaims = candidate.reclaimsAt != nil
            var delta = OpenDelta(
                session: settle(candidate, eraEffects: false),
                recvEpoch: touched,
                skippedInserts: [],
                consumedSkippedTag: candidate.tag,
                purgePeerRecvState: reclaims,
                keepRecvTag: reclaims ? candidate.tag : nil,
                reclaimed: reclaims,
                openedRootTag: candidate.tag,
                adoptedPqRoot: candidate.active && resolved.adoptsPqInit
            )
            delta.abandonedOwnInitAt = resolved.abandonedOwnInitAt
            delta.abandonedOwnRootTag = resolved.abandonedOwnRootTag
            delta.abandonedOwnReset = candidate.active && resolved.abandonedOwnReset
            return OpenOutcome.Opened(plaintext: plaintext, delta: delta)
        }

        /// The candidate's live chain for `se` (`openLive`, `:435-446`): an index below its cursor is spent under this
        /// root, and one at or above it advances the chain, banking the keys it skips.
        private mutating func openLive(_ candidate: RootCandidate, row: RecvEpoch) -> OpenOutcome.Opened? {
            guard header.n >= row.next else {
                consumed = true
                return nil
            }
            guard let opened = finishOpen(candidate, chainKey: row.chainKey, next: row.next, eraEffects: false) else {
                aeadFailed = true
                return nil
            }
            return opened
        }

        /// A new epoch derivation under each candidate that holds nothing stored for the frame, one DH shared between
        /// them (`openFresh`, `:449-475`). The base is our prekey the init names for `pe = 0` (``initBase()``), else our epoch
        /// `pe`.
        /// X25519 refusing the `ek` is `BAD_HEADER`, where Tink's throw is caught (`:456-460`), and never `AEAD_FAIL`;
        /// swift-crypto and CryptoKit give zeros where Tink throws, which ``RatchetCrypto/dh(_:_:)`` refuses.
        private mutating func openFresh(_ candidates: [RootCandidate]) -> OpenOutcome.Opened? {
            guard !candidates.isEmpty else {
                return nil
            }
            guard let basePrivateKey = header.pe == 0 ? initBase() : context.ownBasePrivateKey else {
                epochGone = true
                return nil
            }
            guard let shared = try? RatchetCrypto.dh(basePrivateKey, header.ek) else {
                badHeader = true
                return nil
            }
            for candidate in candidates {
                let keys = RatchetCrypto.deriveEpoch(
                    sessionRoot: candidate.root,
                    dhShared: shared,
                    senderIsInitiator: candidate.senderIsInitiator,
                    senderEpoch: header.se,
                    baseEpoch: header.pe
                )
                if let opened = finishOpen(candidate, chainKey: keys.chainKey, next: 0, eraEffects: candidate.active) {
                    return opened
                }
                aeadFailed = true
            }
            return nil
        }

        /// The `pe = 0` base: our X25519 prekey the init names, while the init is one this phone could answer, both halves
        /// held, or is the one the resolved session is anchored on (the `pqxdh` contract, §6, revision 13). Only an anchored
        /// v4 init outlives its KEM prekey; any other whose `kpkid` is not held reads `EPOCH_GONE`, never a derivation under
        /// the roots held that would fail as `AEAD_FAIL`.
        private func initBase() -> [UInt8]? {
            guard let initial = header.initial,
                resolved.session.peerInitEphPub == initial.eph || context.responderKeys(for: initial) != nil
            else {
                return nil
            }
            return context.prekeyForInit?.privateKey
        }

        /// Nothing opened (`verdict`, `:484-491`). `DUPLICATE` outranks the rest: it is the benign verdict, and a
        /// genuine re-serve of a spent frame also fails under every other candidate, which must not walk the reset
        /// heuristic. It never stops the ladder, though, since a spent index under one root is exactly what an old era's
        /// drained chain shows the new era's frame of the same number (#135). Above it all, `RESET_FLOORED`, which
        /// ``RatchetEngine/open(_:header:nonce:ct:aad:now:)`` decides after the ladder, since its X3DH may throw and this does
        /// not (knit-next `RatchetEngine.kt:575-585` at `f018bc8ce`, its ADR 2026-11.sfms).
        private func verdict() -> OpenOutcome.Failed {
            // A flagged classical init the kind rule refused outranks `DUPLICATE`, as `RESET_FLOORED` does (#251): a reset is
            // never read, so its restarted `se = 1 n = 0` meeting a spent index proves nothing (the `pqxdh` contract, §8,
            // revision 13). Unflagged, it ranks below `DUPLICATE`, so a re-serve of a frame we already read stays benign.
            if resolved.refusedDowngrade, context.resetRequested {
                return .downgradeRefused
            }
            if consumed {
                return .duplicate
            }
            if resolved.refusedDowngrade {
                return .downgradeRefused
            }
            if aeadFailed {
                return .aeadFail
            }
            if badHeader {
                return .badHeader
            }
            return epochGone ? .epochGone : .aeadFail
        }

        /// Advances a chain at `next` to the header's index and opens the frame there (`finishOpen`, `:720-754`; knit-next
        /// `RatchetEngine.kt:866-905` at `f018bc8ce`): the keys it passes are banked as skipped keys, and everything it
        /// stores carries the candidate's tag. A candidate that reclaims purges every other root's receive state.
        private func finishOpen(
            _ candidate: RootCandidate,
            chainKey chainKeyAtNext: [UInt8],
            next: Int,
            eraEffects: Bool
        ) -> OpenOutcome.Opened? {
            let rootTag = candidate.tag
            let reclaims = candidate.reclaimsAt != nil
            var chainKey = chainKeyAtNext
            var skipped: [SkippedKey] = []
            for index in stride(from: next, to: header.n, by: 1) {
                let messageKey = RatchetCrypto.messageKey(chainKey)
                skipped.append(SkippedKey(epoch: header.se, rootTag: rootTag, index: index, messageKey: messageKey, createdAt: now))
                chainKey = RatchetCrypto.nextChainKey(chainKey)
            }
            guard let plaintext = decrypt(with: RatchetCrypto.messageKey(chainKey)) else {
                return nil
            }
            var delta = OpenDelta(
                session: settle(candidate, eraEffects: eraEffects),
                recvEpoch: RecvEpoch(
                    epoch: header.se,
                    rootTag: rootTag,
                    chainKey: RatchetCrypto.nextChainKey(chainKey),
                    next: header.n + 1,
                    lastUsedAt: now
                ),
                skippedInserts: skipped,
                consumedSkippedTag: nil,
                purgePeerRecvState: resolved.purge || reclaims,
                keepRecvTag: reclaims ? rootTag : nil,
                reclaimed: reclaims,
                openedRootTag: rootTag,
                adoptedPqRoot: candidate.active && resolved.adoptsPqInit
            )
            delta.abandonedOwnInitAt = resolved.abandonedOwnInitAt
            delta.abandonedOwnRootTag = resolved.abandonedOwnRootTag
            delta.abandonedOwnReset = candidate.active && resolved.abandonedOwnReset
            return OpenOutcome.Opened(plaintext: plaintext, delta: delta)
        }

        /// The session a frame that opened under `candidate` leaves (`settle`, knit-next `RatchetEngine.kt:907-924` at
        /// `f018bc8ce`): the reclaim and then the era effects, on whichever rung, when the candidate reclaims our own init
        /// (knit-next ADR 2026-10.4mjm, the one exception to pz9g: the root it opened under becomes the active one in the
        /// same delta), else ``touch(_:eraEffects:)`` as the rung decided.
        private func settle(_ candidate: RootCandidate, eraEffects: Bool) -> SessionState {
            guard let ownInitAt = candidate.reclaimsAt else {
                return touch(resolved.session, eraEffects: eraEffects)
            }
            return touch(RatchetEngine.reclaim(resolved.session, root: candidate.root, ownInitAt: ownInitAt, now: now), eraEffects: true)
        }

        /// One AEAD attempt with `key` (`decryptWith`, `:811-823`). v3 and v4 carry no nonce: the header is bound into the
        /// AAD and the nonce derives from the very key being tried, so every rung and every candidate derives its own, and a
        /// stored skipped key, all a skipped row keeps, still opens. v4 binds its 140-byte header, the init's KEM half with
        /// it, under its own labels (the `pqxdh` contract, §6), so a `kct` changed in flight fails here as `AEAD_FAIL`.
        private func decrypt(with key: [UInt8]) -> [UInt8]? {
            switch scheme {
            case .named:
                guard let nonce else {
                    return nil
                }
                return RatchetCrypto.open(ct, key: key, nonce: nonce, aad: aad)
            case .compact:
                let boundAad = aad + RatchetCrypto.headerBindingBytes(header)
                let derived = RatchetCrypto.messageNonce(messageKey: key, aad: boundAad)
                return RatchetCrypto.open(ct, key: key, nonce: derived, aad: boundAad)
            case .pqInit:
                // The engine's header check admits a v4 frame only with both, so neither is missing here.
                guard let initial = header.initial, let pq = initial.pq else {
                    return nil
                }
                let boundAad = aad + RatchetCrypto.headerBindingBytesV4(header, initial: initial, pq: pq)
                let derived = RatchetCrypto.messageNonceV4(messageKey: key, aad: boundAad)
                return RatchetCrypto.open(ct, key: key, nonce: derived, aad: boundAad)
            }
        }

        /// After an open (`touch`, `:765-794`). The era effects, only when the frame derived a fresh epoch under the
        /// active root: adopt the peer's newest epoch as our next DH base, raise `highestPeAcked`, and confirm an
        /// initiator once the peer seals against an epoch of ours, which drops the init from our frames. The gate is what
        /// #87 needed: a frame drained under the `prevRoot` our reset kept names an old-era epoch of ours, whose key
        /// survives, and used to confirm the replacement, so our next frame dropped the init and a peer that had not yet
        /// seen the reset could not read it. Retiring an expired `prevRoot` is calendar, not era, and always runs.
        private func touch(_ session: SessionState, eraEffects: Bool) -> SessionState {
            guard eraEffects else {
                return RatchetEngine.retirePrevRoot(session, now: now)
            }
            var touched = session
            // Damped: a peer that jumps its own numbering, buggy or hostile, would otherwise pin our base where no later
            // epoch passes the `>` test, and healing would never fire again. An unanchored session takes anything under
            // the ceiling, since after a replacement our anchor is 0 while the peer's numbering climbs on. Refusing to
            // adopt never drops the frame: we keep the older base, and the peer's eventual EPOCH_GONE resets the pair.
            let anchored = touched.peerBaseEpoch >= 1
            if header.se > touched.peerBaseEpoch, !anchored || header.se <= touched.peerBaseEpoch + RatchetEngine.maxEpochJump {
                touched.peerBasePub = header.ek
                touched.peerBaseEpoch = header.se
            }
            if header.pe > touched.highestPeAcked {
                touched.highestPeAcked = header.pe
            }
            let peerHoldsOurEpoch = header.pe >= 1 && context.ownBasePrivateKey != nil
            if !touched.confirmed, touched.weAreInitiator, peerHoldsOurEpoch {
                touched.confirmed = true
                touched.initEphPub = nil
                // The init's KEM half goes with it: the row never rebuilds a confirmed init (the `pqxdh` contract, §6).
                touched.pq.kpkid = nil
                touched.pq.kct = nil
            }
            return RatchetEngine.retirePrevRoot(touched, now: now)
        }
    }

    /// Drops a `prevRoot` whose drain has run out (`retirePrevRoot`, `:796-804`), and with it any stamp that named it our
    /// own init (knit-next `RatchetEngine.kt:1011-1019` at `f018bc8ce`) and its post-quantum kind (the `pqxdh` contract, §6).
    static func retirePrevRoot(_ session: SessionState, now: Int64) -> SessionState {
        guard session.prevRoot != nil, session.prevRootExpiresAt <= now else {
            return session
        }
        var retired = session
        retired.prevRoot = nil
        retired.prevRootExpiresAt = 0
        retired.prevRootOwnInitAt = nil
        retired.pq.previousPostQuantum = false
        return retired
    }
}
