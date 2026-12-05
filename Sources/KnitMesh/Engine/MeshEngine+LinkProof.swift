import KnitCrypto
import KnitStore
import KnitWire

// What a link's proof needs of the profiles (the `link-hello-proof` contract, knit-ios #25): a peer whose signed profile
// carries ``Capabilities/linkProof`` is one every link claiming its id must prove, so the bit must reach the transport,
// and no older profile may take it back, theirs or ours.
extension MeshEngine {
    // MARK: Our profile

    /// Publishes our profile again as an edit when the capabilities it would carry differ from those our last publish
    /// recorded, or none are recorded, at start (contract §7, knit-ios #25; `republishProfileIfCapabilitiesChanged` in
    /// knit-next). Capabilities change with the build or the ratchet's switch, never through an edit, and a peer writes
    /// our capabilities only from a profile no older than the presentation it holds of us. So without a new version a
    /// profile signed before an upgrade, re-served from custody for a day or replayed by anyone, would land at the same
    /// version and take a new bit such as ``Capabilities/linkProof`` back. With it, every profile from before is strictly
    /// older. A build put back to an older one republishes past the version this left, without the bit, which peers take.
    ///
    /// A profile at version 0 has never been edited, and an edit would flood its empty name at a version every peer takes
    /// (``syncPrekey(atStart:)``), so it is republished under a fresh stamp at version 0 instead, and its first edit, the
    /// onboarding's, outranks the frames from before. A profile the store cannot read now is left for the next start.
    ///
    /// Runs after the prekey's sync, which can change what the profile carries, and before the stale check, which keeps
    /// the version.
    func republishIfCapabilitiesChanged() {
        guard let own = stores.ownProfile.loadIfReadable() else {
            return
        }
        let carried = publishedCapabilities(of: own)
        guard own.capabilities != carried else {
            return
        }
        log.log(.info, "mesh republished our profile: its capabilities are now \(carried.hex)")
        guard own.version != 0 else {
            republish(own, now: clock.wallMilliseconds())
            return
        }
        publishEdit(of: own) { _ in
            // Nothing presented changes: the version, the stamp and the capabilities move.
        }
    }

    /// The capabilities our signed profile carries for `own` (``currentProfileEnvelope(of:)``): the switch's set beside the
    /// prekey `own` names, while the switch is on and the ring still keeps it; otherwise ``Capabilities/local`` without the
    /// ratchet's three bits. What the build draws rides either way (``MeshConfiguration/drawnCapabilities``).
    func publishedCapabilities(of own: OwnProfile) -> Capabilities {
        guard publishedPrekey(of: own) != nil else {
            return Capabilities.local.subtracting(.ratchetSuite).union(configuration.drawnCapabilities)
        }
        // `CAP_PQ` beside the ratchet's bits alone, exactly while the profile carries `pqv` (the `pqxdh` contract, §5).
        return publishedPqv(of: own) == nil ? configuration.capabilities : configuration.capabilities.union(.pq)
    }

    /// The `pqv` our signed profile carries for `own`, and with it `CAP_PQ`: the version of our newest `pqkeys` frame, while
    /// post-quantum is on and the profile carries our prekey. An undecided mode (``PostQuantumMode/undecided``) carries
    /// neither, and peers that hold the bit keep it, since it is sticky there (contract §8).
    func publishedPqv(of own: OwnProfile) -> Int64? {
        postQuantum.isOn && publishedPrekey(of: own) != nil ? own.pqv : nil
    }

    /// The prekey our signed profile carries for `own`: the one it names, with the switch on and the ring still keeping it.
    func publishedPrekey(of own: OwnProfile) -> SignedPrekey? {
        configuration.ratchet ? own.prekeyId.flatMap { prekeyRing?.prekey(id: $0) } : nil
    }

    /// Saves `own`, a publish under a new stamp, with the capabilities that publish carries, which the next start compares.
    func savePublished(_ own: OwnProfile) {
        var own = own
        own.capabilities = publishedCapabilities(of: own)
        stores.ownProfile.save(own)
    }

    // MARK: Their profiles

    /// Writes `record`, the row a cleartext profile leaves its sender with, over `before`, and tells the transport when it
    /// gained ``Capabilities/linkProof``: the bit came under the peer's own signature, so a link claiming the id must prove
    /// it from now on, and the links that claim it unproven go (contract R4; `LinkClaims.profileCapabilities` in
    /// knit-next). A row that keeps the bit, or lacks it, tells nothing.
    ///
    /// A linked peer whose row carries ``Capabilities/blindAdvert`` may be owed our presence keys now: the pass is marked
    /// owed, and runs after this unit, never inside it (`onProfileCapabilities`, `MeshManager.kt:5003-5011` at knit-next
    /// `cad69c77b`; ADR 2026-11.prsp).
    ///
    /// The row and, when `content` carries ``Capabilities/pq``, its sticky bit and `pqv` are written in one unit, whatever
    /// post-quantum's mode, since recording them sends nothing (the `pqxdh` contract, §8); the transport hears only once it
    /// commits. The lock is read in the same unit (``profileLock(of:)``, revision 10): a locked row keeps its ratchet bits
    /// and prekey over the row held then (``keepingLock(_:over:)``); a pinned stranger's is written whole, past the store's
    /// guard, so its profile clears them as any unlocked peer's does. A lock that reads as unreadable writes nothing. Answers
    /// the row as written, or `nil` when the unit failed or was abandoned, which wrote nothing.
    func writeProfileRow(_ drawn: PeerRecord, was before: PeerRecord?, carrying content: ProfileContent) -> PeerRecord? {
        let carriesPq = Capabilities(rawValue: content.capabilities ?? 0).contains(.pq)
        let wrote = stores.transactor.atomically { () -> PeerRecord? in
            guard let lock = profileLock(of: drawn.nodeId) else {
                return nil
            }
            let record = lock == .locked ? Self.keepingLock(drawn, over: stores.peers.peer(drawn.nodeId)) : drawn
            if lock == .pinnedStranger {
                stores.peers.upsertUnlocked(record)
            } else {
                stores.peers.upsert(record)
            }
            if carriesPq {
                stores.peers.notePostQuantumProfile(record.nodeId, pqv: content.pqv ?? 0)
            }
            return record
        }
        guard case .committed(let record) = wrote else {
            log.log(.warning, "mesh left a profile unwritten: the store refused it")
            return nil
        }
        if Self.carriesLinkProof(record.capabilities), !Self.carriesLinkProof(before?.capabilities) {
            transport.peerProvesItself(record.nodeId)
        }
        if asksForPresenceKeys(record.capabilities), transport.isLinked(record.nodeId) {
            notePresenceKeyInputsChanged()
        }
        return record
    }

    /// Whether a row's capabilities carry ``Capabilities/linkProof``; none recorded carries nothing.
    private static func carriesLinkProof(_ capabilities: Int64?) -> Bool {
        capabilities.map { Capabilities(rawValue: $0).contains(.linkProof) } ?? false
    }
}
