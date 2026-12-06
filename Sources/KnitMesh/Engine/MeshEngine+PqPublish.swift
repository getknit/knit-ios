import KnitCrypto
import KnitStore
import KnitWire

/// Our own `pqkeys` frame (the `pqxdh` contract, §3 and §4; ADR 2026-12.w2fp): the KEM prekey rotates on its own age, in the
/// X25519 rotation's write when both are due,
/// and each new KEM prekey is published once, in a frame signed once, kept before it airs, and named by the `pqv` our next
/// profile carries beside `CAP_PQ`. Nothing here runs unless post-quantum is on (``PostQuantumMode/isOn``).
extension MeshEngine {
    /// Logs what a rotation of the prekeys did on the KEM's side: the KEM prekey minted beside the X25519 one, or why none
    /// was, an id at most, never a key.
    func noteKemRotation(_ rotation: PrekeyRing.Rotation) {
        if let kem = rotation.kemPrekey {
            log.log(.info, "mesh minted kem prekey \(kem.id)")
        }
        if let failure = rotation.kemFailure {
            log.log(.warning, "mesh kept no new kem prekey: \(failure)")
        }
    }

    /// Rotates `ring`, the engine's prekeys, when due, or at once on a `reinstall`, the KEM prekey in the same write while
    /// post-quantum is on, then mints a KEM prekey that is due alone (``mintKemPrekeyIfDue(now:)``). The logs name ids,
    /// never keys.
    func rotatePrekeys(_ ring: PrekeyRing, reinstall: Bool) {
        var ring = ring
        let now = clock.wallMilliseconds()
        do {
            let on = postQuantum.isOn
            if let rotated = try reinstall ? ring.rotate(now: now, postQuantum: on) : ring.rotateIfDue(now: now, postQuantum: on) {
                prekeyRing = ring
                log.log(.info, "mesh minted prekey \(rotated.prekey.id)")
                noteKemRotation(rotated)
            }
        } catch {
            log.log(.warning, "mesh kept no new prekey: \(error)")
        }
        mintKemPrekeyIfDue(now: now)
    }

    /// With post-quantum on, mints a KEM prekey when the identity's item keeps none, or its newest is a rotation old
    /// (``PrekeyRing/mintKemPrekeyIfDue(now:)``): the first launch with post-quantum on, and a KEM prekey that missed its
    /// X25519 prekey's rotation. Run at start and at every heal, after the X25519 prekey's own rotation.
    func mintKemPrekeyIfDue(now: Int64) {
        guard postQuantum.isOn, var ring = prekeyRing else {
            return
        }
        do {
            if let kem = try ring.mintKemPrekeyIfDue(now: now) {
                log.log(.info, "mesh minted kem prekey \(kem.id)")
            }
            prekeyRing = ring
        } catch {
            log.log(.warning, "mesh kept no new kem prekey: \(error)")
        }
    }

    /// The version of our current `pqkeys` frame, publishing it first when the newest KEM prekey has none, or `nil` when
    /// none could be settled, which leaves our profile's `pqv` as it was. With post-quantum off, always `nil`.
    ///
    /// - A frame kept for the newest KEM prekey at the version the identity's item records is current: nothing is signed.
    /// - Otherwise a new frame: the version is reserved in the identity's item (``PrekeyRing/reservePqVersion(atLeast:)``,
    ///   `max(now, published + 1, kept + 1)`), then signed under a fresh canonical id, kept in the database pending its
    ///   flood, and only then flooded, at once if a neighbour is linked and otherwise at the first link-up
    ///   (``floodPendingPqKeys()``). A failure at any step airs nothing, and the next heal signs the next version under
    ///   another id, so no id is ever signed twice. Custody refuses the frame by its type.
    /// - A store that cannot say what we kept or published publishes nothing.
    func ensurePqKeysPublished() -> Int64? {
        guard postQuantum.isOn, configuration.ratchet, let kem = prekeyRing?.newestKemPrekey, let published = prekeyRing?.pqPublished
        else {
            return nil
        }
        let kept = stores.ownProfile.keptPqKeys()
        guard kept != .unreadable, published != .unreadable else {
            log.log(.warning, "mesh published no pqkeys: what we published could not be read")
            return nil
        }
        if case .kept(let frame, let version) = kept, published == .version(version), Self.kemId(of: frame) == kem.id {
            return version
        }
        let keptVersion = if case .kept(_, let version) = kept { version } else { Int64(0) }
        guard keptVersion < Int64.max else {
            return nil
        }
        return publishPqKeys(kem, atLeast: max(clock.wallMilliseconds(), keptVersion + 1))
    }

    /// Reserves, signs, keeps and floods a new `pqkeys` frame for `kem`, in that order, and answers its version.
    private func publishPqKeys(_ kem: KemPrekey, atLeast floor: Int64) -> Int64? {
        guard var ring = prekeyRing, let key = postQuantumIdentityKey() else {
            return nil
        }
        let version: Int64
        do {
            version = try ring.reservePqVersion(atLeast: floor)
        } catch {
            log.log(.warning, "mesh published no pqkeys: \(error)")
            return nil
        }
        prekeyRing = ring
        let signed = RatchetCrypto.pqKeysSigningBytes(
            nodeId: nodeId, bundle: identity.bundle, version: version, kemId: kem.id, kemPub: kem.publicKey)
        guard let signature = try? key.signature(for: signed) else {
            log.log(.warning, "mesh published no pqkeys: the post-quantum key would not sign")
            return nil
        }
        let content = PqKeysContent(version: version, kem: kem.info, idk: PqIdentity(pub: key.publicKey, sig: signature))
        let now = clock.wallMilliseconds()
        let envelope = RelayEnvelope(type: .pqkeys, id: newFrameId(), senderId: nodeId.string, sentAt: now, payload: content.encoded)
        guard let wire = sign(envelope, relay: true), wire.signed.count <= PqKeysContent.maxSignedBytes,
            stores.ownProfile.keepPqKeys(wire, version: version)
        else {
            log.log(.warning, "mesh published no pqkeys: the frame could not be kept")
            return nil
        }
        log.log(.info, "mesh published pqkeys version \(version) with kem prekey \(kem.id)")
        floodPendingPqKeys()
        return version
    }

    /// Floods our kept `pqkeys` frame while it is pending (the `pqxdh` contract, §4, revision 9): once a neighbour is linked,
    /// as the stored bytes under the same id, never signed again, then clears the flag. Run at the publish and at every
    /// link-up, so a frame published with nothing linked, or before a restart, goes out at the first link-up after. Once
    /// per process and version: a flag whose clear failed waits for the next process.
    func floodPendingPqKeys() {
        guard postQuantum.isOn, !transport.neighbors.isEmpty, stores.ownProfile.pqKeysFloodPending(),
            case .kept(let frame, let version) = stores.ownProfile.keptPqKeys(), postQuantumState.floodedVersion != version,
            let envelope = try? RelayEnvelope(decoding: frame.signed)
        else {
            return
        }
        postQuantumState.floodedVersion = version
        originate(SignedFrame(wire: WireEnvelope(relay: true, sig: frame.sig, signed: frame.signed), envelope: envelope))
        if !stores.ownProfile.clearPqKeysFloodPending(ofVersion: version) {
            log.log(.warning, "mesh flooded pqkeys version \(version) and could not mark it sent")
        }
    }

    /// Our ML-DSA-87 identity key, derived once from the Ed25519 seed under the configuration's gate (contract §3), or `nil`
    /// where the gate is shut or the derivation failed.
    func postQuantumIdentityKey() -> PostQuantumIdentity? {
        if let key = postQuantumState.identityKey {
            return key
        }
        let key = try? PostQuantumIdentity(of: identity, gate: configuration.postQuantumGate)
        postQuantumState.identityKey = key
        return key
    }

    /// The `kem.id` a kept frame of ours publishes, or `nil` for bytes that do not read as one.
    private static func kemId(of frame: WireEnvelope) -> Int? {
        guard let envelope = try? RelayEnvelope(decoding: frame.signed), envelope.type == .pqkeys,
            let content = try? PqKeysContent(decoding: envelope.payload)
        else {
            return nil
        }
        return content.kem.id
    }
}
