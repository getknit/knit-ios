import KnitWire
import Testing

/// The `pqxdh` contract's additive wire (§1, §4, §5 and §6, revision 1): the new bit, frame type, envelope version and ctl,
/// `PqKeysContent`, `PqInit`, `ProfileContent.pqv` and `KeyRequestContent.pq`, each against golden bytes computed apart
/// from this codec, written in the contract's order and only when present, and read leniently. No existing golden moves.
@Suite struct PostQuantumWireTests {
    private let version: Int64 = 1_700_000_000_000

    @Test func theNamesAreTheContractsAndThePqBitIsInNothingWeSendToday() {
        #expect(Capabilities.pq.rawValue == 0x100_0000)
        #expect(!Capabilities.local.contains(.pq) && !Capabilities.ratchetSuite.contains(.pq))
        #expect(Capabilities.local.hex == "1c015f", "the HELLO's and advert's bits do not move")
        #expect(FrameType.pqkeys.rawValue == "pqkeys")
        #expect(EncEnvelope.Version.pqInit == 4)
        #expect(MessageContent.Control.pqRoot == 14)
        #expect(PqKeysContent.maxSignedBytes == 10_240)
        #expect(KeyRequestContent.maxPqWants == 32)
    }

    @Test func aHelloNeverCarriesThePqBit() throws {
        let node = try #require(NodeId(bytes: [UInt8](repeating: 1, count: NodeId.byteCount)))
        let hello = Hello(nodeId: node.string)
        #expect(!hello.capabilities.contains(.pq))
        #expect(hello.payload == Array("\(node)|1|1c015f".utf8))
    }

    @Test func pqkeysIsNeitherCustodialNorParked() {
        #expect(!FrameType.pqkeys.isCustodial)
        #expect(!FrameType.pqkeys.isReplayable)
        #expect(!FrameType.pqkeys.isUnsignedPointToPoint)
    }

    @Test func pqkeysTakesACanonicalFrameIdAndNoOtherShape() throws {
        let sender = try #require(NodeId(bytes: [UInt8](repeating: 2, count: NodeId.byteCount))).string
        func envelope(_ id: String) -> RelayEnvelope {
            RelayEnvelope(type: .pqkeys, id: id, senderId: sender, sentAt: version, payload: [])
        }
        let canonical = FrameId.text(for: [UInt8](repeating: 3, count: FrameId.byteCount))
        #expect(canonical.utf8.count == 22)
        #expect(FrameId.admits(envelope(canonical)))
        #expect(!FrameId.admits(envelope(FrameId.profileId(sender: sender, publishedAt: version))))
        #expect(!FrameId.admits(envelope(canonical + "A")))
        #expect(!FrameId.admits(envelope(String(canonical.dropLast()))))
    }

    @Test func pqKeysContentIsWrittenInTheContractsOrder() throws {
        let content = PqKeysContent(
            version: version, kem: PqPrekey(id: 1, pub: [1, 2, 3], sig: [4, 5]), idk: PqIdentity(pub: [6], sig: [7, 8]))
        let golden =
            "a36776657273696f6e1b0000018bcfe56800636b656da3626964016370756243010203637369674204056369646ba263707562410663736967420708"
        #expect(Hex.encode(content.encoded) == golden)
        #expect(try PqKeysContent(decoding: try #require(Hex.decode(golden))) == content)
    }

    @Test func everyPqKeysFieldIsRequired() throws {
        let full = try #require(
            Hex.decode(
                "a36776657273696f6e1b0000018bcfe56800636b656da3626964016370756243010203637369674204056369646ba263707562410663736967420708"))
        guard case .map(let entries) = try CBOR.decode(full) else {
            Issue.record("not a map")
            return
        }
        for dropped in entries.indices {
            var less = entries
            less.remove(at: dropped)
            #expect(throws: WireDecodingError.self) { try PqKeysContent(cbor: .map(less)) }
        }
    }

    @Test func aV4InitCarriesItsPostQuantumHalfLastAndAV3InitIsUnchanged() throws {
        let pq = PqInit(kpkid: 2, kct: [9, 10, 11])
        #expect(Hex.encode(pq.encoded) == "a2656b706b696402636b637443090a0b")
        let withPq = RatchetInit(eph: [1, 2], pkid: 3, at: 1234, pq: pq)
        #expect(Hex.encode(withPq.encoded) == "a46365706842010264706b6964036261741904d2627071a2656b706b696402636b637443090a0b")
        let without = RatchetInit(eph: [1, 2], pkid: 3, at: 1234)
        #expect(Hex.encode(without.encoded) == "a36365706842010264706b6964036261741904d2", "a v2 or v3 init's bytes do not move")
        #expect(try RatchetInit(decoding: withPq.encoded) == withPq)
        #expect(try RatchetInit(decoding: without.encoded).pq == nil)
    }

    @Test func aV4EnvelopeWritesItsEmptyNonceAndKeys() throws {
        let initial = RatchetInit(eph: [1, 2], pkid: 3, at: 1234, pq: PqInit(kpkid: 2, kct: [9, 10, 11]))
        let header = RatchetHeader(se: 1, ek: [5], pe: 0, n: 0, initial: initial, flags: RatchetHeader.resetFlag)
        let envelope = EncEnvelope(version: EncEnvelope.Version.pqInit, nonce: [], ct: [0xAA], keys: [], ratchet: header)
        let golden =
            "a5617604656e6f6e63654062637441aa646b657973806172a66273650162656b410562706500616e0064696e6974a46365706842010264706b6964"
            + "036261741904d2627071a2656b706b696402636b637443090a0b65666c61677301"
        #expect(Hex.encode(envelope.encoded) == golden)
        #expect(try EncEnvelope(decoding: try #require(Hex.decode(golden))) == envelope)
    }

    /// The shape refusals are the engine's (contract §6, "Bad headers"), so every frame that decodes and relays today
    /// still does: a short `kct`, a v4 without `pq`, a v3 with it, and a `kpkid` past `Int32.max` all decode.
    @Test func theDecodersStayLenientOnLengthsAndShapes() throws {
        let short = RatchetInit(eph: [1], pkid: 1, at: 1, pq: PqInit(kpkid: 1, kct: [1]))
        #expect(try RatchetInit(decoding: short.encoded) == short)
        let bare = RatchetHeader(se: 1, ek: [5], pe: 0, n: 0, initial: RatchetInit(eph: [1, 2], pkid: 3, at: 1234))
        let v4WithoutPq = EncEnvelope(version: EncEnvelope.Version.pqInit, nonce: [], ct: [], keys: [], ratchet: bare)
        #expect(try EncEnvelope(decoding: v4WithoutPq.encoded) == v4WithoutPq)
        var withPq = bare
        withPq.initial?.pq = PqInit(kpkid: 2, kct: [9])
        let v3WithPq = EncEnvelope(version: EncEnvelope.Version.compactRatchet, nonce: [], ct: [], keys: [], ratchet: withPq)
        #expect(try EncEnvelope(decoding: v3WithPq.encoded) == v3WithPq)
        let wide = CBOR.map([
            CBOR.Entry(key: .text("kpkid"), value: .unsigned(UInt64(UInt32.max))), CBOR.Entry(key: .text("kct"), value: .bytes([])),
        ])
        #expect(try PqInit(cbor: wide).kpkid == -1, "kotlinx wraps an Int up to 2^32 - 1; the open path refuses ids below 1")
        #expect(throws: WireDecodingError.self) {
            try PqInit(cbor: .map([CBOR.Entry(key: .text("kpkid"), value: CBOR(Int64(1)))]))
        }
    }

    @Test func aProfileCarriesPqvLastAndOnlyWhenPresent() throws {
        let profile = ProfileContent(
            name: "Ann", status: "", capabilities: Capabilities.local.union(.pq).rawValue, version: 5, pqv: version)
        let golden = "a5646e616d6563416e6e66737461747573606c6361706162696c69746965731a011c015f6776657273696f6e05637071761b0000018bcfe56800"
        #expect(Hex.encode(profile.encoded) == golden)
        #expect(try ProfileContent(decoding: try #require(Hex.decode(golden))) == profile)
        var plain = profile
        plain.pqv = nil
        #expect(!Hex.encode(plain.encoded).contains("637071761b"), "no pqv key without a value")
        #expect(try ProfileContent(decoding: plain.encoded).pqv == nil)
    }

    @Test func aKeyRequestCarriesPqWantsAfterNodeIds() throws {
        let request = KeyRequestContent(nodeIds: [], pq: [PqWant(nodeId: "a", version: 7), PqWant(nodeId: "b", version: version)])
        let golden = "a2676e6f64654964738062707182a2616e6161617607a2616e616261761b0000018bcfe56800"
        #expect(Hex.encode(request.encoded) == golden, "nodeIds is written, empty")
        #expect(try KeyRequestContent(decoding: try #require(Hex.decode(golden))) == request)
        #expect(Hex.encode(KeyRequestContent(nodeIds: ["a", "b"]).encoded) == "a1676e6f64654964738261616162", "a plain ask is today's")
        #expect(throws: WireDecodingError.self, "a want's fields are both required") {
            try KeyRequestContent(
                cbor: .map([
                    CBOR.Entry(key: .text("nodeIds"), value: .array([])),
                    CBOR.Entry(key: .text("pq"), value: .array([.map([CBOR.Entry(key: .text("n"), value: .text("a"))])])),
                ]))
        }
    }

    @Test func aKeyRequestWritesAndKeepsAtMostThirtyTwoWants() throws {
        let wants = (0..<40).map { PqWant(nodeId: "n\($0)", version: Int64($0)) }
        let request = KeyRequestContent(nodeIds: ["x"], pq: wants)
        let read = try KeyRequestContent(decoding: request.encoded)
        #expect(read.pq == Array(wants.prefix(32)))
        let longList = CBOR.map([
            CBOR.Entry(key: .text("nodeIds"), value: .array([])),
            CBOR.Entry(key: .text("pq"), value: .array(wants.map(\.cbor))),
        ])
        #expect(try KeyRequestContent(cbor: longList).pq == Array(wants.prefix(32)), "a reader keeps the first 32")
        #expect(read.nodeIds == ["x"])
    }
}
