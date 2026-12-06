import KnitCrypto
import KnitStore
public import KnitWire

extension MeshEngine {
    /// What post-quantum's receive did so far, what its key recovery asked, served and refused (phase 2b), and how many
    /// sessions took a post-quantum root (phase 3).
    public var postQuantumCounts: PostQuantumCounts {
        var counts = postQuantumState.counts
        counts.pqKeysAsked = keyExchange.pqAsked
        counts.pqKeysServed = keyExchange.pqServed
        counts.pqKeysAnswersSkipped = keyExchange.pqSkipped
        counts.pqKeysWantsRefused = keyExchange.pqWants.refused
        counts.pqRoots = ratchet.pqRoots
        return counts
    }

    // MARK: The door

    /// ``refusesOversizeProfile(type:id:signedCount:)`` and ``refusesOversizePqKeys(type:id:signedCount:)`` together: each type's cap on its
    /// `signed`, read before anything decodes the payload.
    func refusesOversize(_ frame: InboundFrame) -> Bool {
        refusesOversize(type: frame.envelope.type, id: frame.envelope.id, signedCount: frame.wire.signed.count)
    }

    /// The per-type door cap over a frame's type, id and `signed` length: what every door that takes a `pqkeys` frame asks
    /// first, the radios' (``deliver(_:from:)``), the spool's and the serve path's.
    func refusesOversize(type: FrameType, id: String, signedCount length: Int) -> Bool {
        refusesOversizeProfile(type: type, id: id, signedCount: length) || refusesOversizePqKeys(type: type, id: id, signedCount: length)
    }

    /// Whether a frame is a `pqkeys` frame whose `signed` is longer than ``PqKeysContent/maxSignedBytes``
    /// (`MAX_PQKEYS_SIGNED_BYTES`, the `pqxdh` contract, §4): refused before decode, as an oversized profile is
    /// (`InboundPipeline.kt:1584-1591`), counted in ``PostQuantumCounts/pqKeysDoorRefused`` and still relayed. Exactly the
    /// cap is taken. Logged with the id's first characters and the length, never the payload.
    func refusesOversizePqKeys(type: FrameType, id: String, signedCount length: Int) -> Bool {
        guard type == .pqkeys, length > PqKeysContent.maxSignedBytes else {
            return false
        }
        postQuantumState.counts.pqKeysDoorRefused += 1
        log.log(.debug, "mesh refused \(id.prefix(CustodySync.idCharacters)) (pqkeys): \(length) signed bytes over the cap")
        return true
    }

    // MARK: Receiving

    /// What a `pqkeys` frame's read found: the frame is not above the watermark, or the sender's pinned key and
    /// post-quantum columns.
    private enum PqKeysRead {
        case stale
        /// No pinned row or key for the sender.
        case unknown
        case fresh(bundle: PublicKeyBundle, quantum: PeerPostQuantum)
    }

    /// A verified `pqkeys` frame (the `pqxdh` contract, §4, revision 1), its steps in the contract's order, the cheap checks
    /// first. ``verify(_:)`` ran steps 1 and 2: a frame from an unpinned sender never gets here and asks for no key
    /// (``noKeyRequestTypes``), and one from us verified against our own key and is skipped here, never pinned.
    ///
    /// 3. Lengths and `kem.id`; 4. a version more than 5 minutes past now is refused, never clamped, and one not above the
    /// watermark (with post-quantum on) or the kept frame (off) is ignored. The churn limit next, outside the keep set.
    /// 5. `kem.sig` under the pinned Ed25519 key; 6. the modulus check, ours, never the library's import. With
    /// post-quantum off or undecided, the frame is then kept to serve on those checks alone (§2), never pinned or counted.
    /// 7. The pin; 8. `idk.sig` over bytes rebuilt from the pinned bundle and node id; 9. the pin and the frame, in one unit.
    ///
    /// Reads and writes run in units of their own, the signatures between them, outside any unit. A read that fails drops
    /// the frame uncounted. Answers `false` only when a store unit failed, so the spool's door can leave the frame to a later
    /// pull (phase 2b); every other outcome, a refusal included, answers `true`.
    @discardableResult
    func handlePqKeys(_ wire: WireEnvelope, _ envelope: RelayEnvelope) -> Bool {
        guard let sender = NodeId(envelope.senderId), sender != nodeId else {
            return true
        }
        let id = envelope.id.prefix(CustodySync.idCharacters)
        let now = clock.wallMilliseconds()
        guard let content = Self.pqKeysContent(envelope.payload) else {
            log.log(.debug, "mesh refused pqkeys \(id): malformed")
            return true
        }
        guard Self.versionInRange(content.version, now: now) else {
            postQuantumState.counts.pqKeysVersionRefused += 1
            log.log(.debug, "mesh refused pqkeys \(id): its version is too far from our clock")
            return true
        }
        let on = postQuantum.isOn
        let read = readPqKeys(content, of: sender, on: on)
        guard case .fresh(let bundle, let quantum)? = read else {
            return read != nil
        }
        guard let admission = admitPastChurn(sender) else {
            postQuantumState.counts.pqKeysChurnRefused += 1
            log.log(.debug, "mesh refused pqkeys \(id): its sender is over the churn limit")
            return true
        }
        postQuantumState.counts.pqKeysChecked += 1
        guard Self.kemPrekeyHolds(content, signedBy: bundle) else {
            log.log(.debug, "mesh refused pqkeys \(id): its KEM prekey does not verify")
            return true
        }
        guard on else {
            return keepUnpinnedPqKeys(wire, of: sender, version: content.version, now: now, admission: admission)
        }
        if let pinned = quantum.identityKey, pinned != content.idk.pub {
            postQuantumState.counts.pqPinRefused += 1
            log.log(.warning, "mesh refused pqkeys \(id): another post-quantum key is pinned for its sender")
            return true
        }
        guard Self.identitySignatureHolds(content, of: sender, bundle: bundle) else {
            log.log(.debug, "mesh refused pqkeys \(id): its post-quantum signature does not verify")
            return true
        }
        return pinPqKeys(wire, content, of: sender, now: now, admission: admission)
    }

    /// Step 3, reading no store: the content, its every length and `kem.id` 1 or more. `nil` for anything else.
    static func pqKeysContent(_ payload: [UInt8]) -> PqKeysContent? {
        guard let content = try? PqKeysContent(decoding: payload), hasPqKeysShape(content) else {
            return nil
        }
        return content
    }

    /// Step 4's first half (revisions 1 and 8): a `version` no more than 5 minutes past `now` and no older than
    /// `PQ_PREKEY_MAX_AGE` (28 days, ``PqKeyWants/prekeyMaxAgeMilliseconds``) before it, both refused rather than clamped,
    /// in every mode. An aged frame is never pinned or stored: from a peer whose clock runs that slow it would lock the peer
    /// and never be ready, and the want for its next version would never be met. Overflow-safe at both ends.
    static func versionInRange(_ version: Int64, now: Int64) -> Bool {
        let (limit, ahead) = now.addingReportingOverflow(WireProtocol.maxFutureSkewMilliseconds)
        let (oldest, behind) = now.subtractingReportingOverflow(PqKeyWants.prekeyMaxAgeMilliseconds)
        return (ahead || version <= limit) && (behind || version >= oldest)
    }

    /// Step 4's second half, in a unit of its own: the sender's pinned key and columns, unless `content` is not above the
    /// watermark, which with post-quantum `on` is the pinned version and otherwise the higher of the kept frame's and the
    /// version this process last kept, which outlives the pool's eviction. `nil` when the unit failed or the sender has no row.
    private func readPqKeys(_ content: PqKeysContent, of sender: NodeId, on: Bool) -> PqKeysRead? {
        let read = stores.transactor.atomically { () -> PqKeysRead? in
            guard let row = stores.peers.peer(sender), let bundle = PublicKeyBundle(encoded: row.publicKey),
                case .row(let quantum) = stores.peers.postQuantum(of: sender)
            else {
                return .unknown
            }
            let kept = max(stores.peers.pqKeysFrame(of: sender)?.version ?? 0, postQuantumState.unpinnedVersions.highest(of: sender))
            let watermark = on ? quantum.version : kept
            // Equal to the watermark is taken when no KEM prekey is held for the sender, a re-pin (revision 10).
            let repin = on && quantum.kem == nil && content.version == watermark
            return content.version > watermark || repin ? .fresh(bundle: bundle, quantum: quantum) : .stale
        }
        guard case .committed(let found) = read else {
            return nil
        }
        return found
    }

    /// Steps 5 and 6: `kem.sig` under the sender's pinned Ed25519 key, and our own modulus check of `kem.pub` (revision 2).
    static func kemPrekeyHolds(_ content: PqKeysContent, signedBy bundle: PublicKeyBundle) -> Bool {
        bundle.isValidSignature(content.kem.sig, for: RatchetCrypto.kemPrekeySigningBytes(id: content.kem.id, pub: content.kem.pub))
            && PostQuantumCrypto.acceptsEncapsulationKey(content.kem.pub)
    }

    /// Step 8: `idk.sig` under `idk.pub`, over the bytes rebuilt from `sender`'s node id and its pinned `bundle`.
    static func identitySignatureHolds(_ content: PqKeysContent, of sender: NodeId, bundle: PublicKeyBundle) -> Bool {
        let signed = RatchetCrypto.pqKeysSigningBytes(
            nodeId: sender, bundle: bundle, version: content.version, kemId: content.kem.id, kemPub: content.kem.pub)
        return PostQuantumCrypto.isValidIdentitySignature(content.idk.sig, for: signed, publicKey: content.idk.pub)
    }

    /// How a frame passed the churn limit: by the shared limit, whose slot a failed unit hands back, or as a keep-set sender's.
    enum PqKeysAdmission {
        case churn
        case keepSet
    }

    /// Whether `sender`'s frame passes the churn limit (``PqKeysChurn``): within the sender's interval and the shared
    /// bucket it does, recorded; past either, only from a direct contact (revision 39: a peer kept only through a group
    /// roster, which one hostile contact can mint without bound, stays under the limit), read in a unit of its own and only then,
    /// so the keep set is never read for a frame the limit lets through (the blobs design pass). A unit that fails admits
    /// nothing.
    private func admitPastChurn(_ sender: NodeId) -> PqKeysAdmission? {
        if postQuantumState.churn.admits(sender, now: clock.monotonicMilliseconds()) {
            return .churn
        }
        // swiftlint:disable:next discouraged_optional_boolean - a unit's body answers nil to abandon; this one never does
        let keep = stores.transactor.atomically { () -> Bool? in
            !stores.blocks.blockedNodeIds().contains(sender) && Acquaintances(reading: self).knows(sender)
        }
        return keep == .committed(true) ? .keepSet : nil
    }

    /// Step 9: the ML-DSA key (first time only), the KEM prekey and the watermark, and the frame to serve, in one unit.
    private func pinPqKeys(
        _ wire: WireEnvelope, _ content: PqKeysContent, of sender: NodeId, now: Int64, admission: PqKeysAdmission
    ) -> Bool {
        let kem = PeerKemPrekey(id: content.kem.id, pub: content.kem.pub)
        let unit = stores.transactor.atomically { () -> PqPinOutcome? in
            let outcome = stores.peers.pinPostQuantum(sender, identityKey: content.idk.pub, kem: kem, version: content.version, at: now)
            if outcome == .firstPin || outcome == .renewed {
                stores.peers.keepPqKeys(wire, of: sender, version: content.version, storedAt: now, rank: pqKeysRanking())
            }
            return outcome
        }
        guard case .committed(let outcome) = unit else {
            handBack(admission, of: sender)
            log.log(.debug, "mesh left a pqkeys frame unpinned: a store failed")
            return false
        }
        switch outcome {
        case .firstPin, .renewed:
            if outcome == .firstPin {
                postQuantumState.counts.pqKeysPinned += 1
                log.log(.info, "mesh pinned a post-quantum key at version \(content.version)")
            }
            pqSatisfied(sender, version: content.version)
            // A profile's `pqv` may name a version past this one still.
            wantPqKeys(of: sender)
            // DMs waiting for it go, a reset it owed goes, and a classical session may re-root (the `pqxdh` contract, §8, §9).
            postQuantumPinned(sender)
        case .keyDiffers:
            postQuantumState.counts.pqPinRefused += 1
            log.log(.warning, "mesh refused a pqkeys frame: another post-quantum key is pinned for its sender")
        case .stale, .absent:
            break
        case .failed:
            return false
        }
        return true
    }

    /// An off or undecided build's keep (contract §2): the frame on its Ed25519 signature, its KEM prekey's and the modulus
    /// check, served but never pinned, counted or asked for.
    private func keepUnpinnedPqKeys(
        _ wire: WireEnvelope, of sender: NodeId, version: Int64, now: Int64, admission: PqKeysAdmission
    ) -> Bool {
        // swiftlint:disable:next discouraged_optional_boolean - a unit's body answers nil to abandon; this one never does
        let unit = stores.transactor.atomically { () -> Bool? in
            stores.peers.keepPqKeys(wire, of: sender, version: version, storedAt: now, rank: pqKeysRanking())
        }
        switch unit {
        case .committed(true):
            postQuantumState.unpinnedVersions.note(sender, version: version)
        case .committed(false):
            log.log(.debug, "mesh kept no pqkeys frame: the pool refused it")
        case .joined, .abandoned, .failed:
            handBack(admission, of: sender)
            return false
        }
        return true
    }

    /// Hands `sender`'s churn admission back when the unit that would have taken its frame failed, so a store's fault never
    /// costs an honest sender its interval (the crypto review).
    private func handBack(_ admission: PqKeysAdmission, of sender: NodeId) {
        if admission == .churn {
            postQuantumState.churn.release(sender)
        }
    }

    /// Whether `peer` is in the keep set (contract §5, revision 4): accepted as quiet-ticks reads it
    /// (``isAccepted(_:_:blocked:)``), and never blocked. A session alone never counts. Only inside a unit.
    func inPqKeepSet(_ peer: NodeId, blocked: Set<NodeId>) -> Bool {
        !blocked.contains(peer) && isAccepted(peer, Acquaintances(reading: self), blocked: blocked)
    }

    /// How the pool ranks a sender (``PqKeysPool``), every store read made at the first call alone, which comes only once
    /// the pool is over its cap: a direct contact (``Acquaintances/knows(_:)``, §8's revision-16 split); then a peer in the
    /// keep set only through the roster of a group the user accepted (revision 39's roster tier, exactly what the keep set
    /// keeps beyond the direct contacts); then a peer linked now; then the rest, a blocked peer and a member of a group
    /// never accepted among them. Only inside a unit.
    func pqKeysRanking() -> (NodeId) -> PqKeysPool.Rank {
        var read: PqRankInputs?
        return { [self] peer in
            let inputs =
                read
                ?? PqRankInputs(
                    blocked: stores.blocks.blockedNodeIds(),
                    known: Acquaintances(reading: self)
                )
            read = inputs
            if inputs.blocked.contains(peer) {
                return .stranger
            }
            if inputs.known.knows(peer) {
                return .keep
            }
            // Kept only through the roster of a group the user accepted (revision 39, the keep set's own read, Android's
            // `serveTier`: kept and not direct). A member of a group not accepted is not kept, and stays in the pool.
            if isAccepted(peer, inputs.known, blocked: inputs.blocked) {
                return .roster
            }
            return transport.isLinked(peer) ? .known : .stranger
        }
    }

    /// What the pool's ranking reads once: the block list and the acquaintances.
    private struct PqRankInputs {
        let blocked: Set<NodeId>
        let known: Acquaintances
    }

    /// An Ed25519 signature's length, `kem.sig`'s.
    static let ed25519SignatureByteCount = 64

    /// Step 3: every length the contract fixes, and `kem.id` 1 or more.
    static func hasPqKeysShape(_ content: PqKeysContent) -> Bool {
        content.kem.id >= 1 && content.kem.pub.count == PostQuantumCrypto.kemPublicKeyByteCount
            && content.kem.sig.count == Self.ed25519SignatureByteCount
            && content.idk.pub.count == PostQuantumCrypto.identityPublicKeyByteCount
            && content.idk.sig.count == PostQuantumCrypto.identitySignatureByteCount
    }
}
