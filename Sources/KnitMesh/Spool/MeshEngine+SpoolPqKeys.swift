import KnitStore
import KnitWire

/// Our `pqkeys` frame on the spool (the `pqxdh` contract, §5, "The spool", revisions 3 and 5; ADR 2026-12.w2fp, phase
/// 2b). A scope keeps a frame 48 h and our publishes come 7 days apart, and the outward guard (C-9.2-1,
/// ``ScopeFrames/deadOnArrival(_:ttl:now:)``) and the spool's tombstones refuse the old bytes past their age, with no
/// exemption. So a round carries one wrapper instead: the current frame's content, byte for byte, in a fresh frame under a
/// new canonical id, `sentAt` and Ed25519 signature. Its `version` and both inner signatures are the publish's, so it is
/// no publish: a member that holds the frame ignores it as an equal version, and one that does not pins it.
///
/// One wrapper serves every scope and every relay, persisted beside our frame (``OwnProfileStore/keptPqKeysWrapper()``),
/// never per scope nor in memory alone, which would mint a new id per scope and per restart and pile stale 9 kB blobs
/// toward each scope's frame cap. Key requests and the flood keep serving the original.
extension MeshEngine {
    /// Our `pqkeys` frame's current spool wrapper as a carried frame, for a round that starts at `now` on the wall clock,
    /// or `nil` when none rides: post-quantum is off, or we keep no frame, or the wrapper could not be kept. Run inside the
    /// round's custody unit, before anything pushes. The wrapper kept is current while its `sentAt` is after `now` less
    /// ``ScopeFrames/pqWrapperMilliseconds`` and not dated ahead, and it wraps the frame kept now; otherwise a new one is
    /// signed once and kept, only while the frame kept is still the one wrapped, before it is answered. A read or a write
    /// that fails here fails the unit, so the round is skipped, never run without what custody holds.
    func spoolPqKeysWrapper(now: Int64) -> CarriedFrame? {
        guard postQuantum.isOn, case .kept(let frame, let version) = stores.ownProfile.keptPqKeys(),
            let original = try? RelayEnvelope(decoding: frame.signed), original.type == .pqkeys
        else {
            return nil
        }
        if let current = currentPqKeysWrapper(of: original, now: now) {
            return current
        }
        let envelope = RelayEnvelope(type: .pqkeys, id: newFrameId(), senderId: nodeId.string, sentAt: now, payload: original.payload)
        guard let wire = sign(envelope, relay: true), wire.signed.count <= PqKeysContent.maxSignedBytes,
            stores.ownProfile.keepPqKeysWrapper(wire, sentAt: now, ofVersion: version)
        else {
            log.log(.warning, "spool kept no pqkeys wrapper: it could not be signed or kept")
            return nil
        }
        log.log(.info, "spool wrapped pqkeys version \(version) again")
        return CarriedFrame(envelope: envelope, sig: wire.sig, signed: wire.signed)
    }

    /// The wrapper kept, while it is current at `now`: sent after `now` less ``ScopeFrames/pqWrapperMilliseconds`` and no
    /// more than 5 minutes past `now` (revision 10: one dated ahead, as after the clock stepped back, is wrapped again), and
    /// wrapping `original`'s content byte for byte. `nil` otherwise, or when none is kept.
    private func currentPqKeysWrapper(of original: RelayEnvelope, now: Int64) -> CarriedFrame? {
        guard case .kept(let wrapper, let sentAt) = stores.ownProfile.keptPqKeysWrapper(),
            let envelope = try? RelayEnvelope(decoding: wrapper.signed), envelope.type == .pqkeys, envelope.payload == original.payload
        else {
            return nil
        }
        let (due, overflow) = now.subtractingReportingOverflow(ScopeFrames.pqWrapperMilliseconds)
        let (ahead, past) = now.addingReportingOverflow(WireProtocol.maxFutureSkewMilliseconds)
        let current = (overflow || sentAt > due) && (past || sentAt <= ahead)
        return current ? CarriedFrame(envelope: envelope, sig: wrapper.sig, signed: wrapper.signed) : nil
    }
}
