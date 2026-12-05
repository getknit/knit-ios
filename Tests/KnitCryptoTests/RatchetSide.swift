import Foundation
import KnitWire
import Testing

@testable import KnitCrypto

/// A sealed DM frame as the engine tests pass it around: the header, the carried nonce (`nil` for v3) and the
/// ciphertext (`Frame`, `RatchetEngineTest.kt:22-27`).
struct RatchetFrame {
    var header: RatchetHeader
    var nonce: [UInt8]?
    var ct: [UInt8]
    /// The scheme the seal took, or `nil` for a frame built by hand, read as v2 with a nonce and v3 without.
    var scheme: DmScheme?

    /// The scheme an open reads it as.
    var openedAs: DmScheme { scheme ?? (nonce == nil ? .compact : .named) }
}

/// One device in a two-party engine test (`Side`, `RatchetEngineTest.kt:29-140`): an identity, a signed prekey, and the
/// rows the session layer will own, applied with `RatchetRepository`'s rules (``RatchetRows``). The first side of a pair
/// holds its peer and the second links back weakly, so a test that keeps the first keeps both, with no cycle to leak.
final class RatchetSide {
    static let aad = Array("id|sender|1700000000000|thread".utf8)

    let nodeId: NodeId
    let identity: IdentityKeys
    private(set) var prekey: SignedPrekey
    /// Prekeys this side rotated away from, by id: kept, as the ring keeps the last four (`retiredSpks`,
    /// `RatchetEngineTest.kt:38-47` at `4f3cd995`).
    private(set) var retiredPrekeys: [Int: SignedPrekey] = [:]
    let engine: RatchetEngine
    /// Whether an init naming our prekey finds its private half; `false` plays a prekey pruned since.
    var prekeyResolvable = true
    var rows = RatchetRows()
    private var heldPeer: RatchetSide?
    private weak var linkedPeer: RatchetSide?
    private(set) var lastDelta: RatchetEngine.OpenDelta?
    /// Our ML-KEM-1024 prekey, once minted (``mintKem(id:)``), and those rotated away from, by `kpkid`.
    private(set) var kem: KemPrekey?
    private(set) var retiredKems: [Int: KemPrekey] = [:]
    /// Whether a v4 init's `kpkid` finds our KEM prekey; `false` plays one rotated out since.
    var kemResolvable = true
    /// Whether the peer is locked here (the `pqxdh` contract, §8): its classical inits are refused.
    var peerLocked = false

    init(_ nodeId: NodeId, engine: RatchetEngine = RatchetEngine()) throws {
        self.nodeId = nodeId
        identity = IdentityKeys.generate()
        prekey = try SignedPrekey.mint(id: 1, signedBy: identity, createdAt: RatchetEngineTests.now)
        self.engine = engine
    }

    /// The weekly rotation: a new current prekey under the next id, the old one still resolvable (`rotatePrekey`).
    func rotatePrekey() throws {
        retiredPrekeys[prekey.id] = prekey
        prekey = try SignedPrekey.mint(id: prekey.id + 1, signedBy: identity, createdAt: RatchetEngineTests.now)
    }

    /// A fresh ML-KEM-1024 prekey under `id`, the old one still resolvable, as the ring keeps five (the `pqxdh` contract, §3).
    func mintKem(id: Int = 1) throws {
        if let kem {
            retiredKems[kem.id] = kem
        }
        kem = try KemPrekey.mint(id: id, seed: PostQuantumCrypto.newKemSeed(), signedBy: identity, createdAt: RatchetEngineTests.now)
    }

    /// Our KEM prekey `kpkid` names, as the ring resolves a v4 init's.
    func kem(named kpkid: Int) -> KemPrekey? {
        guard kemResolvable else {
            return nil
        }
        return kem?.id == kpkid ? kem : retiredKems[kpkid]
    }

    /// The peer's KEM prekey as an init encapsulates to it, while it has one.
    var peerKem: RatchetEngine.PeerKemKey? {
        other.kem.map { RatchetEngine.PeerKemKey(id: $0.id, publicKey: $0.publicKey) }
    }

    /// Our prekey `pkid` names, the current one or one rotated away from, as the ring resolves an init's.
    func prekey(named pkid: Int) -> SignedPrekey? {
        pkid == prekey.id ? prekey : retiredPrekeys[pkid]
    }

    var session: RatchetEngine.SessionState? {
        get { rows.session }
        set { rows.session = newValue }
    }

    /// The epoch numbers we hold a receive chain for, whatever root derived them.
    var recvNumbers: Set<Int> { Set(rows.chains.keys.map(\.epoch)) }

    var other: RatchetSide {
        guard let peer = heldPeer ?? linkedPeer else {
            preconditionFailure("pair() links both sides, and the test holds the first")
        }
        return peer
    }

    /// Talks to `peer`, keeping it alive.
    func hold(_ peer: RatchetSide) {
        heldPeer = peer
    }

    /// The peer's prekey, verified against its bundle, as the profile pipeline pins it.
    var peerPrekey: PeerPrekey {
        guard let verified = PeerPrekey(verifying: other.prekey.info, signedBy: other.identity.bundle) else {
            preconditionFailure("a minted prekey verifies against its own identity")
        }
        return verified
    }

    /// Starts a session, post-quantum when `pq` and the peer has a KEM prekey.
    func initiate(now: Int64, pq: Bool = false) throws {
        let initiation = try engine.initiate(
            peerId: other.nodeId,
            identity: identity,
            peerIdentity: other.identity.bundle,
            peerPrekey: peerPrekey,
            peerKem: pq ? peerKem : nil,
            now: now
        )
        rows.commitSend(initiation.session, newLocalEpoch: initiation.epoch)
    }

    func seal(_ plain: String, now: Int64, force: Bool = false, v3: Bool = false, resetFlag: Bool = false) throws -> RatchetFrame {
        let state = try #require(session)
        let bytes = Array(plain.utf8)
        let sealed = try engine.seal(
            state,
            plaintext: SealPlaintext(named: bytes, compact: v3 ? bytes : nil),
            aad: Self.aad,
            peerPrekey: peerPrekey,
            now: now,
            forceNewEpoch: force,
            resetFlag: resetFlag
        )
        let result = try #require(sealed)
        rows.commitSend(result.session, newLocalEpoch: result.newLocalEpoch)
        return RatchetFrame(header: result.header, nonce: result.nonce, ct: result.ct, scheme: result.scheme)
    }

    func open(
        _ frame: RatchetFrame,
        now: Int64,
        resetRequested: Bool = false,
        allowReplacement: Bool = true,
        allowEraChange: Bool = true,
        initAnsweredBefore: Bool = false,
        predatesSession: Bool = false,
        sealedSinceLostRace: Bool = false
    ) throws -> RatchetEngine.OpenOutcome {
        let header = frame.header
        var context = RatchetEngine.OpenContext(
            selfNodeId: nodeId,
            peerId: other.nodeId,
            session: session,
            recvEpochs: rows.chains(for: header),
            skippedKeys: rows.skippedKeys(for: header),
            ownBasePrivateKey: rows.ownBasePrivateKey(for: header),
            identity: identity,
            peerIdentity: other.identity.bundle,
            prekeyForInit: header.initial.flatMap { initial in prekeyResolvable ? prekey(named: initial.pkid) : nil },
            kemPrekeyForInit: header.initial?.pq.flatMap { kem(named: $0.kpkid) },
            allowReplacement: allowReplacement,
            resetRequested: resetRequested,
            allowEraChange: allowEraChange,
            initAnsweredBefore: initAnsweredBefore,
            predatesSession: predatesSession,
            sealedSinceLostRace: sealedSinceLostRace
        )
        context.peerLocked = peerLocked
        let outcome = try engine.open(
            context, header: header, scheme: frame.openedAs, nonce: frame.nonce, ct: frame.ct, aad: Self.aad, now: now)
        if let opened = outcome.opened {
            lastDelta = opened.delta
            rows.apply(opened.delta, se: header.se, n: header.n)
        }
        return outcome
    }

    /// A reset of ours, minted as `RatchetSessions.reRoot` mints one: a fresh initiation that keeps the old root draining
    /// as `prevRoot`, our receive state purged, and our numbering restarted at 1, its epoch replacing the dead era's key
    /// of that number (knit-next ADR 027). The peer opens it with `resetRequested`; what we seal after it carries the
    /// same init, unflagged.
    ///
    /// `afterEpoch` numbers it past an old era's epochs, as a reset toward a post-quantum peer does (the `pqxdh` contract, §9,
    /// revision 22, F1).
    func reset(now: Int64, pq: Bool = false, afterEpoch: Int = 0) throws -> RatchetFrame {
        let old = session
        let initiation = try engine.initiate(
            peerId: other.nodeId,
            identity: identity,
            peerIdentity: other.identity.bundle,
            peerPrekey: peerPrekey,
            peerKem: pq ? peerKem : nil,
            afterEpoch: afterEpoch,
            now: now
        )
        var state = initiation.session
        state.prevRoot = old?.root
        state.prevRootWeAreInitiator = old?.weAreInitiator ?? false
        state.pq.previousPostQuantum = old?.pq.postQuantum ?? false
        state.prevRootExpiresAt = old == nil ? 0 : now + RatchetEngine.previousRootMilliseconds
        state.lastResetSentAt = now
        rows.commitSend(state, newLocalEpoch: initiation.epoch)
        rows.purgeReceiveState()
        return try seal("reset", now: now, resetFlag: true)
    }

    /// A wipe: every ratchet row gone, the identity and its prekeys kept.
    func wipe() {
        rows = RatchetRows()
    }
}

extension RatchetSide {
    /// Two linked sides; the first sorts before the second, as Kotlin's `aaaaaaaa` and `bbbbbbbb` do.
    static func pair(
        _ first: Character = "a",
        _ second: Character = "b",
        engine: RatchetEngine = RatchetEngine()
    ) throws -> (RatchetSide, RatchetSide) {
        let one = try RatchetSide(.repeating(first), engine: engine)
        let two = try RatchetSide(.repeating(second), engine: engine)
        one.hold(two)
        two.linkedPeer = one
        return (one, two)
    }
}

/// The plaintext an opened outcome carries, as text, or a failed expectation.
func text(_ outcome: RatchetEngine.OpenOutcome, sourceLocation: SourceLocation = #_sourceLocation) throws -> String {
    let opened = try #require(outcome.opened, "expected the frame to open, got \(outcome.vectorName)", sourceLocation: sourceLocation)
    return try #require(String(bytes: opened.plaintext, encoding: .utf8), sourceLocation: sourceLocation)
}
