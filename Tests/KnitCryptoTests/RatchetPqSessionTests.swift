import KnitStore
import KnitTestSupport
import KnitWire
import Testing

@testable import KnitCrypto
@testable import KnitMesh

/// knit-next's post-quantum DM transcripts (`ratchet-v1.json`'s `dmV4`, the `pqxdh` contract, "Vectors"), replayed through
/// ``RatchetSessions`` as knit-next's `RatchetTranscript` replays them: a v4 opening, a re-root of a classical session with a
/// frame of the old root still on its way, and a re-root over the initiator's own pending classical reset, which a locked
/// peer refused, and a classical reset toward a peer whose profile carries `CAP_PQ`, which keeps the old root's receive
/// state so a frame of that root still in flight opens. Every party is a real facade over a memory store, on the engine
/// ``ReplayParty`` feeds its listed draws, the `kem` draws through the encapsulation seam; it is ready toward, and has
/// locked, each peer its `kemPins` names, and each a later `pinKem` step names. Every seal must give the listed envelope
/// byte for byte, every open the listed outcome and plaintext, and after every step the actor's state must digest to the
/// listed one, its post-quantum half included.
@Suite(.enabled(if: PostQuantumGate.system.isAvailable(), "ML-KEM needs iOS 26 or macOS 26"))
struct RatchetPqSessionTests {
    static let file = RatchetVectors.file
    static let names = file.dmV4.map(\.name)

    @Test(arguments: names) func postQuantumTranscriptReplaysThroughTheSessionLayer(_ name: String) throws {
        var replay = try PqSessionReplay(try #require(Self.file.dmV4.first { $0.name == name }), file: Self.file)
        try replay.run()
    }

    /// Every transcript is one this replay knows, and every step an op it runs, so a sync that adds another fails here until
    /// someone decides how to replay it.
    @Test func everyPostQuantumTranscriptIsReplayed() {
        #expect(Self.names == ["v4Opening", "reRoot", "reRootOverOwnReset", "resetTowardPqPeerKeepsEras"])
        for transcript in Self.file.dmV4 {
            #expect(transcript.steps.allSatisfy { PqSessionReplay.ops.contains($0.op) }, "\(transcript.name)")
            for rule in transcript.steps.compactMap(\.decidedBy) {
                #expect(PqSessionReplay.decidedBy[rule] != nil, "a rule the session layer knows: \(rule)")
            }
        }
    }

    /// The re-root's first send epoch is `max(sendEpoch, highest local epoch held) + 1` (the `pqxdh` contract, §9, revisions
    /// 18 and 21): 3 in both re-roots, past the reset's epoch 1 and the old root's 2 in the second.
    @Test func theReRootsFirstEpochIsNumberedPastEveryLocalEpoch() throws {
        for transcript in Self.file.dmV4 {
            for step in transcript.steps where step.op == "reRoot" {
                let header = try #require(step.header)
                let before = try #require(transcript.steps.last { $0.step < step.step && $0.actor == step.actor && $0.state != nil }?.state)
                let held = max(before.session?.sendEpoch ?? 0, before.localEpochs.map(\.epoch).max() ?? 0)
                #expect(header.se == held + 1 && header.se == 3, "\(transcript.name) step \(step.step)")
            }
        }
    }
}

/// One `dmV4` transcript's run through the session layer.
struct PqSessionReplay {
    /// The ops the post-quantum transcripts use (`transcriptFormat.ops` and `transcriptFormat.pq.ops`).
    static let ops: Set<String> = ["seal", "open", "reset", "pinKem", "reRoot"]

    /// Each `decidedBy` the post-quantum transcripts write, and the rule of ``RatchetResetPolicy`` it names. `noFloor` is a
    /// confirmed session's on-demand reset: no pending init, and no answered-init floor.
    static let decidedBy: [String: RatchetResetPolicy.Plan.Rule] = ["noFloor": .noPendingInit]

    /// A transcript party and the session layer it runs, ready toward and locking exactly the peers its ``ReplayParty``'s
    /// `kemPins` names, read inside each unit as the engine's reader is.
    final class Party {
        let replay: ReplayParty
        let store = MemoryRatchetStore()
        let sessions: RatchetSessions

        init(_ replay: ReplayParty, names: [NodeId: String]) {
            self.replay = replay
            sessions = RatchetSessions(
                identity: replay.identity,
                store: store,
                transactor: MemoryTransactor(stores: [store]),
                engine: replay.engine
            ) { [replay] peer, _ in
                names[peer].flatMap { replay.kemPins[$0] }.map { .ready($0.key) } ?? .classical
            }
            sessions.pqLocked = { [replay] peer in names[peer].map { replay.kemPins[$0] != nil } ?? false }
        }

        /// What the party's store holds for `peer`, as the engine's rows, digested with the row's `lastUnreadableResetAt`.
        func digest(for peer: Party) -> RatchetStateDigest {
            let records = store.records(of: peer.replay.nodeId)
            var rows = RatchetRows()
            rows.session = records.session.map(RatchetRecords.session)
            for epoch in records.localEpochs {
                rows.localEpochs[epoch.epoch] = RatchetRecords.localEpoch(epoch)
            }
            for chain in records.recvEpochs {
                rows.chains[RatchetRows.ChainKey(epoch: chain.epoch, rootTag: chain.rootTag)] = RatchetRecords.recvEpoch(chain)
            }
            for key in records.skippedKeys {
                rows.skippedKeys[RatchetRows.SkippedKeyId(epoch: key.epoch, index: key.index, rootTag: key.rootTag)] =
                    RatchetRecords.skippedKey(key)
            }
            return RatchetStateDigest(rows, lastUnreadableResetAt: records.session?.lastUnreadableResetAt ?? 0)
        }
    }

    private let transcript: RatchetVectors.Transcript
    private let file: RatchetVectors.File
    private let parties: [String: Party]
    private var sealed: [Int: RatchetSessions.Frame] = [:]

    init(_ transcript: RatchetVectors.Transcript, file: RatchetVectors.File) throws {
        self.transcript = transcript
        self.file = file
        var replays: [String: ReplayParty] = [:]
        for name in transcript.parties.keys {
            replays[name] = try ReplayParty(name, in: transcript, file: file)
        }
        let names = Dictionary(uniqueKeysWithValues: replays.map { ($0.value.nodeId, $0.key) })
        parties = replays.mapValues { Party($0, names: names) }
    }

    mutating func run() throws {
        for step in transcript.steps {
            let actor = try #require(parties[step.actor])
            let peer = try #require(parties[step.peer])
            let label = "\(transcript.name) step \(step.step)"
            switch step.op {
            case "seal":
                try seal(step, actor: actor, peer: peer)
            case "open":
                try open(step, actor: actor, sender: peer)
            case "reset", "reRoot":
                try reset(step, actor: actor, peer: peer)
            case "pinKem":
                let name = try #require(step.kemPrekey)
                let key = try ReplayParty.peerKem(name, file: file)
                #expect(key.id == step.kpkid, "\(label): the KEM prekey's id")
                actor.replay.kemPins[peer.replay.name] = (name, key)
            default:
                Issue.record("\(label): \(step.op) is not the session layer's")
            }
            let stated = try #require(step.state, "\(label) lists a state")
            #expect(stated.of == actor.replay.name && stated.peer == peer.replay.name)
            #expect(actor.digest(for: peer) == RatchetStateDigest(stated), "\(label): the state")
        }
        for party in parties.values {
            #expect(
                party.replay.draws.spent, "\(transcript.name): \(party.replay.name) took \(party.replay.draws.count) of its planned draws")
        }
    }

    /// A DM sealed through `RatchetSessions.sealDm`, the layout the step lists offered: the compact one for a v3 step, the
    /// named one otherwise. The row picks the scheme, so a v4 step proves the row's pending v4 init picked it.
    private mutating func seal(_ step: RatchetVectors.TranscriptStep, actor: Party, peer: Party) throws {
        let label = "\(transcript.name) step \(step.step)"
        let pin = try #require(actor.replay.pins[peer.replay.name])
        #expect(pin.name == step.peerPrekey, "\(label): the prekey sealed against")
        #expect(actor.replay.kemPins[peer.replay.name]?.name == step.peerKemPrekey, "\(label): the KEM prekey it is ready toward")
        let aad = try self.aad(step, actor: actor, peer: peer)
        let drawn = actor.replay.draws.count
        let plaintext = hexBytes(try #require(step.plaintext))
        let compact = step.version == EncEnvelope.Version.compactRatchet
        let answer = actor.sessions.sealDm(
            to: peer.replay.identity.bundle,
            prekey: pin.prekey,
            plaintext: SealPlaintext(named: plaintext, compact: compact ? plaintext : nil),
            aad: aad,
            now: step.now
        )
        guard case .settled(.sealed(let envelope, rootTag: _)) = answer else {
            Issue.record("\(label): expected a sealed DM, got \(answer)")
            return
        }
        #expect(Array(drawn..<actor.replay.draws.count) == step.drawsUsed, "\(label): the draws it took")
        try check(envelope, against: step, label: label)
    }

    /// A DM opened through `RatchetSessions.open`, the KEM prekey a v4 init names resolved from what the party holds.
    private func open(_ step: RatchetVectors.TranscriptStep, actor: Party, sender: Party) throws {
        let label = "\(transcript.name) step \(step.step)"
        let version = try #require(step.version)
        let scheme = try #require(DmScheme(envelopeVersion: version))
        let frame = RatchetSessions.Frame(
            header: try #require(step.header).ratchetHeader,
            scheme: scheme,
            nonce: scheme == .named ? hexBytes(try #require(step.nonce)) : nil,
            ct: hexBytes(try #require(step.ct)),
            aad: hexBytes(try #require(step.aad))
        )
        if step.mutation == nil, let made = sealed[try #require(step.opens)] {
            #expect(made == frame, "\(label): the frame as sealed")
        }
        #expect(step.layer == "engine", "\(label): a session-layer open")
        let replay = actor.replay
        let answer = actor.sessions.open(
            frame,
            from: sender.replay.identity.bundle,
            now: step.now,
            sentAt: nil,
            prekeys: { replay.prekey(id: $0) },
            kemPrekeys: { replay.kem(id: $0) },
            alongside: { _ in () }
        )
        switch answer {
        case .settled(.opened(let plaintext, _)):
            #expect(step.expect == "OPENED", "\(label): the outcome")
            #expect(hexString(plaintext) == step.plaintext, "\(label): the plaintext")
        case .settled(.refused(let failure)):
            #expect(RatchetEngine.OpenOutcome.failed(failure).vectorName == step.expect, "\(label): the outcome")
            #expect(step.plaintext == nil)
        default:
            Issue.record("\(label): expected an outcome the engine names, got \(answer)")
        }
    }

    /// A classical reset (`reset`) or a post-quantum re-root (`reRoot`, `RatchetSessions.sealPqReRoot`'s cause), asked of
    /// `RatchetSessions.sealResetDm`: its plan, the rule a reset names, and what it sealed, byte for byte. A re-root offers
    /// `CTL_PQ_ROOT`; over the actor's own pending classical reset it seals `CTL_SESSION_RESET` in its place (revision 18),
    /// which the listed envelope pins.
    private mutating func reset(_ step: RatchetVectors.TranscriptStep, actor: Party, peer: Party) throws {
        let label = "\(transcript.name) step \(step.step)"
        let pin = try #require(actor.replay.pins[peer.replay.name])
        #expect(pin.name == step.peerPrekey, "\(label): the prekey reset against")
        let reRoot = step.op == "reRoot"
        let plaintext = reRoot ? RatchetSessions.pqRootPlaintext : RatchetSessions.resetPlaintext
        if reRoot {
            #expect(step.cause == "PQ_ROOT" && hexString(plaintext) == step.plaintextOffered, "\(label): CTL_PQ_ROOT offered")
            #expect(actor.replay.kemPins[peer.replay.name]?.name == step.peerKemPrekey, "\(label): the KEM prekey it is ready toward")
        } else {
            #expect(step.cause == "ON_DEMAND")
        }
        let aad = try self.aad(step, actor: actor, peer: peer)
        let drawn = actor.replay.draws.count
        // A classical reset toward a post-quantum peer keeps eras as a re-root does (revisions 22 and 25, F1): the engine's
        // `pqPeer` reads the profile's `CAP_PQ` (`transcriptFormat.pq.fields`' `pqCapable`) or a pin of the peer's keys.
        let keepsEras = step.pqCapable == true || actor.replay.kemPins[peer.replay.name] != nil
        actor.sessions.pqPeer = { _ in keepsEras }
        let answer = actor.sessions.sealResetDm(
            to: peer.replay.identity.bundle,
            prekey: pin.prekey,
            plaintext: plaintext,
            aad: aad,
            now: step.now,
            cause: reRoot ? .pqRoot : .onDemand
        )
        #expect(Array(drawn..<actor.replay.draws.count) == step.drawsUsed, "\(label): the draws it took")
        guard case .settled(.sealed(let envelope, let plan)) = answer else {
            Issue.record("\(label): expected a sealed reset, got \(answer)")
            return
        }
        #expect(plan.action == .reRoot && step.result == "REROOT", "\(label): the plan")
        if let rule = step.decidedBy {
            #expect(plan.decidedBy == Self.decidedBy[rule], "\(label): what decided it")
        }
        try check(envelope, against: step, label: label)
        if reRoot {
            // What it sealed, `CTL_PQ_ROOT` or `CTL_SESSION_RESET`: the ciphertext above matched byte for byte, so it is this.
            let sealedPlaintext = try #require(step.plaintextSealed)
            #expect([hexString(plaintext), hexString(RatchetSessions.resetPlaintext)].contains(sealedPlaintext), "\(label): a ctl")
        }
    }

    /// The step's v1 header, the AAD, which the vectors list as bytes.
    private func aad(_ step: RatchetVectors.TranscriptStep, actor: Party, peer: Party) throws -> [UInt8] {
        let aad = MessageCrypto.header(
            id: try #require(step.frameId),
            senderId: actor.replay.nodeId.string,
            sentAt: try #require(step.sentAt),
            thread: peer.replay.nodeId.string
        )
        #expect(hexString(aad) == step.aad, "\(transcript.name) step \(step.step): the v1 header")
        return aad
    }

    /// A sealed envelope against what the step lists, and kept for the open that names it.
    private mutating func check(_ envelope: EncEnvelope, against step: RatchetVectors.TranscriptStep, label: String) throws {
        #expect(envelope.version == step.version, "\(label): the version")
        #expect(envelope.ratchet == (try #require(step.header).ratchetHeader), "\(label): the header")
        #expect(hexString(envelope.nonce) == step.nonce, "\(label): the nonce")
        #expect(hexString(envelope.ct) == step.ct, "\(label): the ciphertext")
        #expect(hexString(envelope.encoded) == step.encEnvelope, "\(label): the envelope")
        let scheme = try #require(DmScheme(envelopeVersion: envelope.version))
        sealed[step.step] = RatchetSessions.Frame(
            header: try #require(envelope.ratchet),
            scheme: scheme,
            nonce: scheme == .named ? envelope.nonce : nil,
            ct: envelope.ct,
            aad: hexBytes(try #require(step.aad))
        )
    }
}
