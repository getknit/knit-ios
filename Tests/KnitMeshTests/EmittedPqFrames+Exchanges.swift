import KnitTestSupport
import KnitWire
import Testing

@testable import KnitCrypto
@testable import KnitMesh

/// ``EmittedPqFrames``' two exchanges between Carol and Alice, each from fresh state.
extension EmittedPqFrames {
    /// The keys both exchanges read: each side's signed prekey and KEM prekey 1, private halves included, and the prekeys
    /// each pins for the other.
    struct Keys {
        let carol: IdentityKeys
        let alice: IdentityKeys
        let aliceSpk: SignedPrekey
        let carolSpk: SignedPrekey
        let aliceKem: KemPrekey
        let carolKem: KemPrekey
        let toAlice: PeerPrekey
        let toCarol: PeerPrekey

        init(carol: IdentityKeys, alice: IdentityKeys) throws {
            self.carol = carol
            self.alice = alice
            aliceSpk = try signedPrekey("aliceSpk1")
            carolSpk = try signedPrekey("carolSpk1")
            aliceKem = try kem("aliceKem1", of: alice)
            carolKem = try kem("carolKem1", of: carol)
            toAlice = try #require(PeerPrekey(verifying: aliceSpk.info, signedBy: alice.bundle))
            toCarol = try #require(PeerPrekey(verifying: carolSpk.info, signedBy: carol.bundle))
        }
    }

    /// What a seal's entry says of it, short of what the seal made.
    struct SealFacts {
        let sender: String
        let recipient: String
        let id: String
        let sentAt: Int64
        let body: String
        let peerPrekey: String
        let peerKemPrekey: String?
        let seeds: [Int]
    }

    /// Both scenarios, from the recorded `kem` draws of `committed` when it holds them, else from fresh encapsulations: the
    /// three frames' wires, keyed by name, and their seals.
    static func exchanges(
        carol: IdentityKeys, alice: IdentityKeys, committed: Section?
    ) throws -> (wires: [String: WireEnvelope], seals: [String: Section.Seal]) {
        let keys = try Keys(carol: carol, alice: alice)
        let first = try carolInitiates(keys, committed: committed)
        let second = try aliceInitiates(keys, committed: committed)
        return (first.wires.merging(second.wires) { lhs, _ in lhs }, first.seals.merging(second.seals) { lhs, _ in lhs })
    }

    /// Carol seals a v4 init to Alice, ready toward aliceKem1; a fresh Alice opens it.
    private static func carolInitiates(
        _ keys: Keys, committed: Section?
    ) throws -> (wires: [String: WireEnvelope], seals: [String: Section.Seal]) {
        let carolSide = try EmittedPqParty(
            keys.carol,
            seeds: carolInitSeeds,
            recorded: committed?.seals[carolInit]?.draws,
            peerKem: RatchetEngine.PeerKemKey(id: keys.aliceKem.id, publicKey: keys.aliceKem.publicKey)
        )
        let sealed = try carolSide.seal(carolInitBody, id: carolInitId, at: carolInitAt, to: keys.alice, prekey: keys.toAlice)
        let facts = SealFacts(
            sender: "carol",
            recipient: "alice",
            id: carolInitId,
            sentAt: carolInitAt,
            body: carolInitBody,
            peerPrekey: "aliceSpk1",
            peerKemPrekey: "aliceKem1",
            seeds: carolInitSeeds
        )
        let entry = try seal(sealed.envelope, facts, kem: carolSide.encapsulations.draws, wire: nil)
        let aliceReader = try EmittedPqParty(keys.alice, seeds: [], recorded: nil, peerKem: nil)
        let read = try aliceReader.open(sealed.frame, from: keys.carol, prekey: keys.aliceSpk, kem: keys.aliceKem)
        #expect(read == MessageContent(body: carolInitBody).encoded, "Alice opens Carol's v4 init")
        return ([carolInit: sealed.frame], [carolInit: entry])
    }

    /// The stand-in for Alice seals a v4 init to Carol, ready toward carolKem1; Carol opens it and answers v3 under its root,
    /// and Alice opens the answer.
    private static func aliceInitiates(
        _ keys: Keys, committed: Section?
    ) throws -> (wires: [String: WireEnvelope], seals: [String: Section.Seal]) {
        let aliceSide = try EmittedPqParty(
            keys.alice,
            seeds: aliceInitSeeds,
            recorded: committed?.seals[aliceInit]?.draws,
            peerKem: RatchetEngine.PeerKemKey(id: keys.carolKem.id, publicKey: keys.carolKem.publicKey)
        )
        let sealed = try aliceSide.seal(aliceInitBody, id: aliceInitId, at: aliceInitAt, to: keys.carol, prekey: keys.toCarol)
        // Alice's frame is signed here once: a committed copy with the same signed bytes is kept, its signature as it was.
        let committedWire = committed?.seals[aliceInit]?.wire.flatMap(Hex.decode).flatMap { try? WireEnvelope(decoding: $0) }
        let aliceWire = committedWire.flatMap { $0.signed == sealed.frame.signed ? $0 : nil } ?? sealed.frame
        let initFacts = SealFacts(
            sender: "alice",
            recipient: "carol",
            id: aliceInitId,
            sentAt: aliceInitAt,
            body: aliceInitBody,
            peerPrekey: "carolSpk1",
            peerKemPrekey: "carolKem1",
            seeds: aliceInitSeeds
        )
        let initEntry = try seal(
            sealed.envelope, initFacts, kem: aliceSide.encapsulations.draws, wire: Hex.encode(aliceWire.encoded))

        let carolReader = try EmittedPqParty(keys.carol, seeds: [carolAnswerSeed], recorded: nil, peerKem: nil)
        let opened = try carolReader.open(sealed.frame, from: keys.alice, prekey: keys.carolSpk, kem: keys.carolKem)
        #expect(opened == MessageContent(body: aliceInitBody).encoded, "Carol opens Alice's v4 init")
        let answer = try carolReader.seal(carolAnswerBody, id: carolAnswerId, at: carolAnswerAt, to: keys.alice, prekey: keys.toAlice)
        let answerFacts = SealFacts(
            sender: "carol",
            recipient: "alice",
            id: carolAnswerId,
            sentAt: carolAnswerAt,
            body: carolAnswerBody,
            peerPrekey: "aliceSpk1",
            peerKemPrekey: nil,
            seeds: [carolAnswerSeed]
        )
        let answerEntry = try seal(answer.envelope, answerFacts, kem: [], wire: nil)
        let answered = try aliceSide.open(answer.frame, from: keys.carol, prekey: keys.aliceSpk, kem: keys.aliceKem)
        #expect(answered.flatMap(MessageContentV2.decode)?.body == carolAnswerBody, "Alice opens Carol's answer")
        return ([carolAnswer: answer.frame], [aliceInit: initEntry, carolAnswer: answerEntry])
    }

    /// A seal's entry: its draws in the engine's order (the ephemeral, the encapsulation, the epoch for an init).
    private static func seal(_ envelope: EncEnvelope, _ facts: SealFacts, kem: [Section.Draw], wire: String?) throws -> Section.Seal {
        let content = MessageContent(body: facts.body)
        let v4 = envelope.version == EncEnvelope.Version.pqInit
        let plaintext = v4 ? content.encoded : try #require(MessageContentV2.encode(content))
        var draws = facts.seeds.map(Section.Draw.keyPair)
        if v4 {
            #expect(kem.count == 1 && facts.seeds.count == 2, "an init draws its ephemeral, one encapsulation and its epoch")
            draws.insert(contentsOf: kem, at: 1)
        }
        return Section.Seal(
            sender: facts.sender,
            recipient: facts.recipient,
            id: facts.id,
            sentAt: facts.sentAt,
            body: facts.body,
            version: envelope.version,
            plaintextSchema: v4 ? "MessageContent" : "MessageContentV2",
            plaintext: Hex.encode(plaintext),
            peerPrekey: facts.peerPrekey,
            peerKemPrekey: facts.peerKemPrekey,
            draws: draws,
            wire: wire
        )
    }
}
