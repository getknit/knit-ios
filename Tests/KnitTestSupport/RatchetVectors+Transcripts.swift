extension RatchetVectors {
    /// One scripted transcript (the file's `transcriptFormat`): the parties, every value each one's engine draws, in
    /// order, and the steps. The `group` section's transcripts are ``GroupTranscript``s.
    public struct Transcript: Decodable, Sendable {
        /// Its name.
        public let name: String
        /// What it shows.
        public let note: String
        /// Each party, by name.
        public let parties: [String: TranscriptParty]
        /// Each party's draws, in the order its engine takes them.
        public let draws: [String: [TranscriptDraw]]
        /// The steps, in order.
        public let steps: [TranscriptStep]
        /// Whether knit-next's `InboundPipelineTest` replays it through the real pipeline (stage 3b's and `carol`'s).
        public let pipelineReplay: Bool? // swiftlint:disable:this discouraged_optional_boolean - absent in the file means its default
        /// Rows the receiver holds before it starts.
        public let fixtures: TranscriptFixtures?
        /// The group a group-addressed negative is addressed to, by party name.
        public let groupMembers: [String]?
        /// What a `negative` case is when it is no transcript: `encapsulationKey` (revision 20), or `nil` for a transcript.
        public let kind: String?
        /// The case itself, when `kind` is `encapsulationKey`; it then has no parties, draws or steps.
        public let encapsulationKey: EncapsulationKeyCase?
    }

    /// Rows a pipeline replay's receiver holds before it starts.
    public struct TranscriptFixtures: Decodable, Sendable {
        /// Bob's own DMs to Alice: what her receipts and reactions name.
        public let bobSent: [TranscriptSentMessage]?
    }

    /// One DM a party sent, by id.
    public struct TranscriptSentMessage: Decodable, Sendable {
        /// Its frame id.
        public let id: String
        /// Who sent it, by party name.
        public let sender: String
        /// To whom, by party name.
        public let recipient: String
    }

    /// What the pipeline does with a frame that opened (`applies`): exactly these, and nothing else.
    public struct TranscriptApplies: Decodable, Sendable {
        /// The message row it stores.
        public let message: TranscriptMessage?
        /// The receipts it records.
        public let receipts: [TranscriptReceipt]?
        /// The reaction it applies.
        public let reaction: TranscriptReaction?
        /// The presentation a sealed profile writes.
        public let profile: TranscriptProfile?
        /// Whether the receiver acknowledges the frame.
        public let acksBack: Bool
        /// In `carol`, the index of the seal step that is the receiver's tick.
        public let tickStep: Int?
    }

    /// A stored message.
    public struct TranscriptMessage: Decodable, Sendable {
        /// Its id.
        public let id: String
        /// Its text.
        public let body: String
    }

    /// A recorded receipt.
    public struct TranscriptReceipt: Decodable, Sendable {
        /// The acknowledged message's id.
        public let id: String
        /// Who acknowledged it, by party name.
        public let acker: String
    }

    /// An applied reaction.
    public struct TranscriptReaction: Decodable, Sendable {
        /// The message reacted to.
        public let messageId: String
        /// Who reacted, by party name.
        public let reactor: String
        /// The emoji, or `nil` for a retraction.
        public let emoji: String?
        /// The last-writer-wins clock: the frame's `sentAt`.
        public let at: Int64
    }

    /// A sealed profile's presentation.
    public struct TranscriptProfile: Decodable, Sendable {
        /// Whose, by party name.
        public let of: String
        /// The name.
        public let name: String
        /// The status.
        public let status: String
        /// The avatar's hash.
        public let avatarHash: String?
        /// The profile's version.
        public let version: Int64
        /// Whether the sender is open to chat.
        public let openToChat: Bool
    }

    /// One party: an identity, the prekeys it holds privately, and the peer prekey it seals against.
    public struct TranscriptParty: Decodable, Sendable {
        /// Its entry in `identities`.
        public let identity: String
        /// Its node id.
        public let nodeId: String
        /// The prekeys it holds, by name in `profiles.prekeys`.
        public let holdsPrekeys: [String]
        /// The prekey it pins for each peer, by name in `profiles.prekeys`.
        public let pins: [String: String]
        /// The KEM prekeys it holds, by name (`transcriptFormat.pq`): `bobKem1` and `aliceKem1`, each `kpkid` 1.
        public let holdsKemPrekeys: [String]?
        /// The peers it is ready toward at the start, with the KEM prekey it holds for each; a later `pinKem` step makes
        /// it ready toward another.
        public let kemPins: [String: String]?
    }

    /// One injected value: an X25519 pair (`keyPair`, `priv` from `fixtureBytes(32, seed)`), a v2 IV (`iv`), a group
    /// epoch seed (`groupSeed`, `fixtureBytes(32, seed)`), or one ML-KEM-1024 encapsulation (`kem`, its `kct` and `secret`
    /// handed back from the encapsulation seam, since this port cannot seed one). v3 draws no IV.
    public struct TranscriptDraw: Decodable, Sendable {
        /// Its place in the party's plan.
        public let index: Int
        /// The fixture seed.
        public let seed: Int
        /// `keyPair`, `iv`, `groupSeed` or `kem`.
        public let kind: String
        /// A pair's private scalar.
        public let priv: String?
        /// A pair's public value.
        public let pub: String?
        /// An IV's 12 bytes.
        public let iv: String?
        /// A group seed's 32 bytes.
        public let groupSeed: String?
        /// SHA-256 of the encapsulation key a `kem` draw encapsulated to.
        public let ekSha256: String?
        /// The ciphertext a `kem` draw produced.
        public let kct: String?
        /// The shared secret a `kem` draw produced.
        public let secret: String?
    }

    /// One step. Which fields it carries depends on `op`: `seal`, `open`, `advance`, and stage 3b's `reset` and `skip`.
    /// Only what the engine's and the session layer's replays read is modelled: not the signed `wire`, the pipeline's
    /// drop flags or `applies`.
    public struct TranscriptStep: Decodable, Sendable {
        /// Its index.
        public let step: Int
        /// Who acts, by party name.
        public let actor: String
        /// The step's kind.
        public let op: String
        /// The other party: the recipient of a seal, the sender of an opened frame.
        public let peer: String
        /// The actor's clock.
        public let now: Int64
        /// A seal's pinned peer prekey, by name.
        public let peerPrekey: String?
        /// The indices of the actor's draws a seal or reset used.
        public let drawsUsed: [Int]?
        /// A seal's plaintext, encoded for its scheme.
        public let plaintext: String?
        /// The frame's id.
        public let frameId: String?
        /// The frame's `sentAt`.
        public let sentAt: Int64?
        /// The v1 header, the AAD, as text.
        public let aadText: String?
        /// The same, as bytes.
        public let aad: String?
        /// The envelope's version: 2 or 3.
        public let version: Int?
        /// The ratchet header.
        public let header: TranscriptHeader?
        /// The envelope's nonce: 12 bytes for v2, empty for v3.
        public let nonce: String?
        /// The ciphertext followed by its tag.
        public let ct: String?
        /// The envelope's CBOR.
        public let encEnvelope: String?
        /// An open's frame, by the index of the step that sealed it.
        public let opens: Int?
        /// What a negative case changed in that frame, or `nil` for the frame as sealed.
        public let mutation: String?
        /// Where an open is decided: `engine`, or `pipeline` above it.
        public let layer: String?
        /// An open's outcome: `OPENED`, an `OpenOutcome.Failed` name, or `REFUSED` above the engine.
        public let expect: String?
        /// The drop the pipeline records, or `nil`.
        public let drop: String?
        /// An advance's count of unlisted v3 seals.
        public let count: Int?
        /// The send index an advance starts from.
        public let fromN: Int?
        /// A reset's plan: `REROOT`, `MARK`, `DECLINED` or `NO_PREKEY`.
        public let result: String?
        /// Why a reset was asked for: `ON_DEMAND`, `UNREADABLE` or `AFTER_WIPE`.
        public let cause: String?
        /// Why a reset was declined.
        public let reason: String?
        /// The field and floor that decided a reset's plan.
        public let decidedBy: String?
        /// The floors the actor's session layer held in memory for its peer as the step began (stage 3b).
        public let floorsBefore: TranscriptFloors?
        /// The actor's state for its peer after the step.
        public let state: TranscriptState?
        /// The signed `WireEnvelope` carrying the frame, as hex: what a pipeline replay delivers.
        public let wire: String?
        /// `false` on a frame in the unsigned point-to-point form; absent means signed.
        public let signed: Bool? // swiftlint:disable:this discouraged_optional_boolean - absent in the file means its default
        /// What the pipeline does with an open that succeeded.
        public let applies: TranscriptApplies?
        /// Whether the drop feeds the reset heuristic.
        public let resetTriggering: Bool? // swiftlint:disable:this discouraged_optional_boolean - absent in the file means its default
        /// Whether a port must record that exact drop, or only refuse the frame the same way.
        public let dropNormative: Bool? // swiftlint:disable:this discouraged_optional_boolean - absent in the file means its default
        /// The group a group-addressed negative names.
        public let groupId: String?
        /// The seal step whose message a re-seal after a reset seals again under its own id and `sentAt` (stage 3b).
        public let resealOf: Int?
        /// In `carol`, `true` on a seal the sealing party's own pipeline makes in answer to the open before it (its
        /// `sealDmReceipt` tick), not one its user sends: checked through that open, never sealed on its own.
        public let sealedByPipeline: Bool? // swiftlint:disable:this discouraged_optional_boolean - absent in the file means false
        /// A v4 seal's or re-root's peer KEM prekey, by name.
        public let peerKemPrekey: String?
        /// A `pinKem` step's KEM prekey, by name: from it on the actor is ready toward the peer, and has locked it.
        public let kemPrekey: String?
        /// A `pinKem` step's KEM prekey id.
        public let kpkid: Int?
        /// A re-root's offered plaintext, `CTL_PQ_ROOT`.
        public let plaintextOffered: String?
        /// What a re-root sealed: the offered plaintext, or `CTL_SESSION_RESET` over the actor's own pending classical reset.
        public let plaintextSealed: String?
        /// Whether a re-root asks the peer to re-seal its unacked day, as a reset does.
        public let reSealsWindow: Bool? // swiftlint:disable:this discouraged_optional_boolean - absent in the file means false
        /// On a `reset` step, `true` where the peer's stored profile carries `CAP_PQ` (`transcriptFormat.pq.fields`), so the
        /// reset keeps eras as a re-root does (the `pqxdh` contract, §9, revisions 22 and 25, F1).
        public let pqCapable: Bool? // swiftlint:disable:this discouraged_optional_boolean - absent in the file means false

        private enum CodingKeys: String, CodingKey {
            case step = "step"
            case actor = "actor"
            case op = "op"
            case peer = "peer"
            case now = "now"
            case peerPrekey = "peerPrekey"
            case drawsUsed = "drawsUsed"
            case plaintext = "plaintext"
            case frameId = "frameId"
            case sentAt = "sentAt"
            case aadText = "aadText"
            case aad = "aad"
            case version = "v"
            case header = "header"
            case nonce = "nonce"
            case ct = "ct"
            case encEnvelope = "encEnvelope"
            case opens = "opens"
            case mutation = "mutation"
            case layer = "layer"
            case expect = "expect"
            case drop = "drop"
            case count = "count"
            case fromN = "fromN"
            case result = "result"
            case cause = "cause"
            case reason = "reason"
            case decidedBy = "decidedBy"
            case floorsBefore = "floorsBefore"
            case state = "state"
            case wire = "wire"
            case signed = "signed"
            case applies = "applies"
            case resetTriggering = "resetTriggering"
            case dropNormative = "dropNormative"
            case groupId = "groupId"
            case resealOf = "resealOf"
            case sealedByPipeline = "sealedByPipeline"
            case peerKemPrekey = "peerKemPrekey"
            case kemPrekey = "kemPrekey"
            case kpkid = "kpkid"
            case plaintextOffered = "plaintextOffered"
            case plaintextSealed = "plaintextSealed"
            case reSealsWindow = "reSealsWindow"
            case pqCapable = "pqCapable"
        }
    }

    /// The in-memory floors a session layer holds for one peer (`floorsBefore`), `nil` where it holds none. A restart
    /// forgets all four.
    public struct TranscriptFloors: Decodable, Sendable, Equatable {
        /// When it last adopted a replacement from the peer, or lost a race to it.
        public let lastReplacementAt: Int64?
        /// When the peer answered its own init.
        public let confirmedAt: Int64?
        /// When it last sealed a reset, held for a peer with no session row.
        public let lastResetSentAtInMemory: Int64?
        /// How many distinct undecryptable frame ids it holds.
        public let undecryptableIds: Int

        /// Floors as a replay holds them.
        public init(lastReplacementAt: Int64?, confirmedAt: Int64?, lastResetSentAtInMemory: Int64?, undecryptableIds: Int) {
            self.lastReplacementAt = lastReplacementAt
            self.confirmedAt = confirmedAt
            self.lastResetSentAtInMemory = lastResetSentAtInMemory
            self.undecryptableIds = undecryptableIds
        }
    }

    /// A ratchet header as a step lists it.
    public struct TranscriptHeader: Decodable, Sendable {
        /// The sender's epoch.
        public let se: Int
        /// The sender's epoch key.
        public let ek: String
        /// The receiver's epoch the sender's is based on, 0 for its prekey.
        public let pe: Int
        /// The chain index.
        public let n: Int
        /// The flags.
        public let flags: Int
        /// The init, while the sender's session is unconfirmed.
        public let initial: Init?

        private enum CodingKeys: String, CodingKey {
            case se = "se"
            case ek = "ek"
            case pe = "pe"
            case n = "n"
            case flags = "flags"
            case initial = "init"
        }
    }
}
