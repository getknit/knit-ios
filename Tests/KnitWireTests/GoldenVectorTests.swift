import KnitTestSupport
import KnitWire
import Testing

/// knit-next's `GoldenVectorTest` fixtures, byte for byte.
///
/// Every fixture must round-trip through the generic codec, which proves the kotlinx profile: definite lengths,
/// shortest integers, keys kept in order. The types this build models must also encode a Swift copy of the
/// Kotlin fixture to the same bytes, and decode the bytes back to it.
@Suite struct GoldenVectorTests {
    @Test(arguments: GoldenVectors.names)
    func everyVectorRoundTripsThroughTheGenericCodec(name: String) throws {
        let bytes = GoldenVectors.bytes(name)
        let item = try CBOR.decode(bytes)
        #expect(item.encoded == bytes, "\(name) did not re-encode to its pinned bytes")
    }

    @Test func thereAreNinetyFourVectors() {
        // A new fixture in knit-next needs a typed test here when this build models its type. The 94th, `keyReqContentPq`,
        // was taken ahead of the pin by the `pqxdh` change, alone of `feat/pqxdh`'s copy (`.agents/context/knit-next.md`).
        #expect(GoldenVectors.names.count == 94)
    }

    /// knit-next's fixtures for what this build does not model yet, taken at `9c3d487b`: calls (knit-next ADR
    /// 2026-10.3tee), supporter badges (knit-next ADR 2026-10.r99s), short videos, and a blob request's `fastOnly` (knit-ios
    /// #8); and at `e63f15f4`: a message's formatting (knit-next ADR 2026-10.p95v) and a scope's spool config (ctl 7). Each
    /// decodes to the type this build has, the new fields checked as kotlinx types them and dropped, so a newer Android's
    /// frame is read, never refused, and one Android refuses is refused here too (knit-ios #14, ``TypedKeysTests``).
    /// `chatContentVideo` now drops only its `video`: its `attachmentSize` is modelled since knit-ios #7, and is checked in
    /// ``ChatContentSizeTests``. A blob request's `pull` and `until` are modelled since ADR 2026-10.8hek, and are typed
    /// fixtures below. The commons posts only round-trip, since only a spool carries one (knit-ios #11). At `cad69c77b`:
    /// a chat's declared languages (`lang`, `reads`; knit-next `e427941fd`), typed and dropped here (knit-ios #43). A
    /// presence key's ctl 11 (knit-next ADR 2026-11.xp6d) is modelled since knit-ios #42, and is a typed fixture below. A
    /// direct link's `LinkSignal` only round-trips, since only a spool's signal lane carries one.
    @Test func whatThisBuildDoesNotModelStillDecodes() throws {
        #expect(try BlobRequestContent(decoding: GoldenVectors.bytes("blobReqContentFastOnly")) == BlobRequestContent(hash: "h1"))
        #expect(try ProfilePayload(decoding: GoldenVectors.bytes("profilePayloadBadges")).name == "Ann")
        for name in GoldenVectors.names where name.hasPrefix("messageContentCall") {
            #expect(try MessageContent(decoding: GoldenVectors.bytes(name)).ctl == 10, "\(name)")
        }
        _ = try MessageContent(decoding: GoldenVectors.bytes("messageContentVideo"))
        _ = try ChatContent(decoding: GoldenVectors.bytes("chatContentVideo"))
        for name in ["messageContentV2ProfileBadges", "messageContentV2Video"] {
            #expect(MessageContentV2.decode(GoldenVectors.bytes(name)) != nil, "\(name)")
        }
        let styled = try ChatContent(decoding: GoldenVectors.bytes("chatContentStyles"))
        #expect(styled.body.hasPrefix("Bold and italic"))
        #expect(styled == ChatContent(body: styled.body))
        #expect(try MessageContent(decoding: GoldenVectors.bytes("messageContentStyles")) == MessageContent(body: styled.body))
        #expect(MessageContentV2.decode(GoldenVectors.bytes("messageContentV2Styles")) == MessageContent(body: styled.body))
        for name in ["messageContentScopeConfigDm", "messageContentScopeConfigGroup"] {
            #expect(try MessageContent(decoding: GoldenVectors.bytes(name)).ctl == 7, "\(name)")
        }
        #expect(try ChatContent(decoding: GoldenVectors.bytes("chatContentLang")) == ChatContent(body: "hola"))
        #expect(try MessageContent(decoding: GoldenVectors.bytes("messageContentLang")) == MessageContent(body: "hola"))
        #expect(MessageContentV2.decode(GoldenVectors.bytes("messageContentV2Lang")) == MessageContent(body: "hola"))
    }

    /// Both ctl 11 fixtures decode to a typed ``PresenceKeyPayload``, padded to 128 bytes with or without the next pair
    /// (`GoldenVectorTest.kt:715-722` at knit-next `cad69c77b`); their re-encoding is ``typedFixtureEncodesToItsPinnedBytes(fixture:)``'s.
    @Test func bothPresenceKeyFixturesDecodeTyped() throws {
        let current = try MessageContent(decoding: GoldenVectors.bytes("messageContentPresenceKey"))
        #expect(current.ctl == MessageContent.Control.presenceKey)
        let pk = try #require(current.pk)
        #expect(pk.generation == 1_793_577_600_000 && pk.key == fixtureBytes(32, seed: 17))
        #expect(pk.nextGeneration == nil && pk.nextKey == nil)
        let next = try #require(try MessageContent(decoding: GoldenVectors.bytes("messageContentPresenceKeyNext")).pk)
        #expect(next.generation == 1_793_577_600_000 && next.nextGeneration == 1_793_577_600_001)
        #expect(next.nextKey == fixtureBytes(32, seed: 18))
        for name in ["messageContentPresenceKey", "messageContentPresenceKeyNext"] {
            let pinned = GoldenVectors.bytes(name)
            #expect(pinned.count == 128, "\(name)")
            #expect(try MessageContent(decoding: pinned).encoded == pinned, "\(name)")
        }
    }

    @Test(arguments: typedFixtures)
    func typedFixtureEncodesToItsPinnedBytes(fixture: TypedFixture) throws {
        let pinned = GoldenVectors.bytes(fixture.name)
        #expect(fixture.encode() == pinned, "\(fixture.name) encoded differently from knit-next")
        #expect(try fixture.decodesToFixture(pinned), "\(fixture.name) did not decode back to the fixture")
    }

    @Test func theEnvelopesDecodeAndReencodeIdentically() throws {
        let wire = GoldenVectors.bytes("wireEnvelope")
        #expect(try WireEnvelope(decoding: wire).encoded == wire)
        let relay = GoldenVectors.bytes("relayEnvelope")
        #expect(try RelayEnvelope(decoding: relay).encoded == relay)
    }
}

/// One Kotlin fixture rebuilt in Swift.
struct TypedFixture: Sendable, CustomTestStringConvertible {
    let name: String
    let encode: @Sendable () -> [UInt8]
    let decodesToFixture: @Sendable ([UInt8]) throws -> Bool

    var testDescription: String { name }

    init<Value: CBORRepresentable & Equatable>(_ name: String, _ value: Value) {
        self.name = name
        encode = { value.encoded }
        decodesToFixture = { bytes in try Value(decoding: bytes) == value }
    }
}

private let initial = RatchetInit(eph: fixtureBytes(32, seed: 7), pkid: 3, at: 1234)
private let prekey = PrekeyInfo(id: 7, pub: fixtureBytes(32, seed: 9), sig: fixtureBytes(64, seed: 11))
private let wrapped = WrappedKey(to: "bob", wk: fixtureBytes(80, seed: 4))
private let loraKey = "oR62IJmFUE0Tgcw0GcypU5ZqUFCQllVBy2snB/BKQA4="
private let profileVersion: Int64 = 1_700_000_000_000
private let loraNode: Int64 = 0xDEAD_BEEF
private let groupSeed = GroupSeed(epoch: 3, seed: fixtureBytes(32, seed: 7), mintedAt: 1234)
private let groupRoot = GroupRootPayload(root: fixtureBytes(32, seed: 13), version: 2, minter: "aa")

/// The sealed profile update's fixtures all share these, as `GoldenVectorTest`'s do.
private func profileUpdate(
    status: String = "hiking",
    avatarHash: String? = "av1",
    openToChat: Bool = false,
    loraNode: Int64? = nil,
    loraKey: String? = nil
) -> ProfilePayload {
    ProfilePayload(
        name: "Ann",
        status: status,
        avatarHash: avatarHash,
        version: 1700,
        openToChat: openToChat,
        loraNode: loraNode,
        loraKey: loraKey
    )
}

private func profile(
    capabilities: Int64 = 15,
    prekey: PrekeyInfo? = nil,
    version: Int64? = nil,
    openToChat: Bool = false,
    loraNode: Int64? = nil,
    loraKey: String? = nil
) -> ProfileContent {
    ProfileContent(
        name: "Ann",
        status: "hiking",
        avatarHash: "av1",
        pubKey: "pk1",
        deviceTag: "dt1",
        protoVersion: 1,
        capabilities: capabilities,
        prekey: prekey,
        version: version,
        openToChat: openToChat,
        loraNode: loraNode,
        loraKey: loraKey
    )
}

/// The presence keys' generation (`PRESENCE_GENERATION`, 2026-11-02T00:00:00Z, in `GoldenVectorTest`).
private let presenceGeneration: Int64 = 1_793_577_600_000

/// ctl 11 with one key, padded by 61 zero bytes to 128.
private let presenceKey = PresenceKeyPayload(
    generation: presenceGeneration,
    key: fixtureBytes(32, seed: 17),
    pad: [UInt8](repeating: 0, count: 61)
)

/// ctl 11 with the next pair too, padded by 13 zero bytes to 128.
private let presenceKeyNext = PresenceKeyPayload(
    generation: presenceGeneration,
    key: fixtureBytes(32, seed: 17),
    nextGeneration: presenceGeneration + 1,
    nextKey: fixtureBytes(32, seed: 18),
    pad: [UInt8](repeating: 0, count: 13)
)

let typedFixtures: [TypedFixture] = [
    TypedFixture("messageContentPresenceKey", MessageContent(body: "", ctl: MessageContent.Control.presenceKey, pk: presenceKey)),
    TypedFixture("messageContentPresenceKeyNext", MessageContent(body: "", ctl: MessageContent.Control.presenceKey, pk: presenceKeyNext)),
    TypedFixture(
        "wireEnvelope",
        WireEnvelope(ttl: 7, hops: 3, relay: false, sig: fixtureBytes(64, seed: 1), signed: fixtureBytes(8, seed: 2))
    ),
    TypedFixture("wireEnvelopeUnsigned", WireEnvelope(relay: false, sig: [], signed: fixtureBytes(8, seed: 2))),
    TypedFixture(
        "relayEnvelope",
        RelayEnvelope(
            type: .chat,
            id: "m1",
            senderId: "alice00000000000000000000aa",
            sentAt: 100,
            recipientId: "bob0000000000000000000000bb",
            payload: fixtureBytes(4, seed: 3)
        )
    ),
    TypedFixture(
        "chatContent",
        ChatContent(
            body: "hi there",
            mentions: [Mention(nodeId: "node1", name: "Ann")],
            attachmentHash: "abc123",
            attachmentMime: "image/webp"
        )
    ),
    TypedFixture("profileContent", profile()),
    TypedFixture("profileContentPrekey", profile(capabilities: 31, prekey: prekey)),
    TypedFixture("profileContentVersion", profile(capabilities: 31, prekey: prekey, version: profileVersion)),
    TypedFixture(
        "profileContentOpenToChat",
        profile(capabilities: 31, prekey: prekey, version: profileVersion, openToChat: true)
    ),
    TypedFixture(
        "profileContentLoraNode",
        profile(capabilities: 31, prekey: prekey, version: profileVersion, loraNode: loraNode)
    ),
    TypedFixture(
        "profileContentLoraKey",
        profile(capabilities: 31, prekey: prekey, version: profileVersion, loraNode: loraNode, loraKey: loraKey)
    ),
    TypedFixture(
        "groupInfo",
        GroupInfo(id: "g-1", name: "Team", members: ["a", "b"], createdBy: "a", photoHash: "ph1", photoUpdatedAt: 42)
    ),
    TypedFixture("groupInfoDeparted", GroupInfo(id: "g-1", members: ["a", "b"], createdBy: "a", departed: ["c"])),
    TypedFixture("receiptContent", ReceiptContent(ackId: "m1")),
    TypedFixture("reactionContent", ReactionContent(messageId: "m1", emoji: "👍")),
    TypedFixture("reactionPayload", ReactionContent(messageId: "m1", emoji: "👍")),
    TypedFixture("reactionPayloadRetraction", ReactionContent(messageId: "m1")),
    TypedFixture("groupLeaveContent", GroupLeaveContent(groupId: "g-1")),
    TypedFixture("keyReqContent", KeyRequestContent(nodeIds: ["a", "b"])),
    // The `pqxdh` contract, §5: post-quantum wants after `nodeIds`, which is still written, empty; a want's version 0 is
    // an ordinary one (`GoldenVectorTest.kt:1059-1067` on knit-next's `feat/pqxdh`, its `nodeId(40)` written out).
    TypedFixture(
        "keyReqContentPq",
        KeyRequestContent(
            nodeIds: [], pq: [PqWant(nodeId: "faxtmpkejnjfsydhnz2xza4kse", version: 1_756_100_005_000), PqWant(nodeId: "b", version: 0)])
    ),
    TypedFixture("blobReqContent", BlobRequestContent(hash: "h1")),
    TypedFixture("blobReqContentResumed", BlobRequestContent(hash: "h1", offset: 400_000)),
    // knit-next ADR 2026-10.2drc: a root's ask with its DM's deadline, and an echo's with no budget left.
    TypedFixture("blobReqContentPull", BlobRequestContent(hash: "h1", pull: 3, until: 1_800_000_000_000)),
    TypedFixture("blobReqContentPullSpent", BlobRequestContent(hash: "h1", pull: 0)),
    TypedFixture("blobHaveContent", BlobHaveContent(hashes: ["h1", "h2"])),
    TypedFixture(
        "blobHasContent",
        BlobHasContent(
            items: [
                BlobHasItem(hash: "h1", state: .have, size: 140_948),
                BlobHasItem(hash: "h2", state: .sending, size: 4096),
                BlobHasItem(hash: "h3", state: .fetching),
                BlobHasItem(hash: "h4", state: .notHeld),
            ],
            load: 2,
            re: "q1"
        )
    ),
    TypedFixture(
        "blobHasContentReserved",
        BlobHasContent(items: [BlobHasItem(hash: "h1", state: .partial, size: 1000, held: 400)])
    ),
    // knit-next ADR 2026-10.nsr7: a SENDING answer that says when the asker's copy should land, and a receiver's report.
    TypedFixture(
        "blobHasContentSendingEta",
        BlobHasContent(items: [BlobHasItem(hash: "h1", state: .sending, size: 409_600, eta: 140_000)])
    ),
    TypedFixture("blobProgressContent", BlobProgressContent(hash: "h1", held: 245_760, ms: 13_500)),
    TypedFixture("blobCancelContent", BlobCancelContent(hash: "h1")),
    TypedFixture("typingContent", TypingContent(groupId: "g-1")),
    TypedFixture("mention", Mention(nodeId: "node1", name: "Ann")),
    TypedFixture(
        "replyRef",
        ReplyRef(messageId: "m0", authorId: "a", author: "Ann", snippet: "see you", hasAttachment: true)
    ),
    TypedFixture("wrappedKey", wrapped),
    TypedFixture("encEnvelope", EncEnvelope(nonce: fixtureBytes(12, seed: 5), ct: fixtureBytes(48, seed: 6), keys: [wrapped])),
    TypedFixture(
        "encEnvelopeV2",
        EncEnvelope(
            version: EncEnvelope.Version.ratchet,
            nonce: fixtureBytes(12, seed: 5),
            ct: fixtureBytes(48, seed: 6),
            keys: [],
            ratchet: RatchetHeader(se: 1, ek: fixtureBytes(32, seed: 8), pe: 0, n: 0, initial: initial)
        )
    ),
    TypedFixture(
        "encEnvelopeGroup",
        EncEnvelope(
            version: EncEnvelope.Version.ratchet,
            nonce: fixtureBytes(12, seed: 5),
            ct: fixtureBytes(48, seed: 6),
            keys: [],
            groupRatchet: GroupRatchetHeader(se: 2, n: 57)
        )
    ),
    TypedFixture(
        "encEnvelopeV3",
        EncEnvelope(
            version: EncEnvelope.Version.compactRatchet,
            nonce: [],
            ct: fixtureBytes(48, seed: 6),
            keys: [],
            ratchet: RatchetHeader(se: 2, ek: fixtureBytes(32, seed: 8), pe: 1, n: 5)
        )
    ),
    TypedFixture("ratchetInit", initial),
    TypedFixture(
        "ratchetHeader",
        RatchetHeader(se: 2, ek: fixtureBytes(32, seed: 8), pe: 1, n: 5, initial: initial, flags: RatchetHeader.resetFlag)
    ),
    TypedFixture("prekeyInfo", prekey),
    // The ratchet's sealed payloads (`Wire.kt:598-709`): the group seed and its distribution, the spool's root alone and
    // riding a distribution with the founding roster, and the sealed profile update (ADR 2026-10.5sk9).
    TypedFixture("groupSeed", groupSeed),
    TypedFixture("groupKeyPayload", GroupKeyPayload(groupId: "g-1", keys: [groupSeed])),
    TypedFixture("groupRootPayload", groupRoot),
    TypedFixture("groupKeyPayloadRoot", GroupKeyPayload(groupId: "g-1", gr: groupRoot)),
    TypedFixture(
        "groupKeyPayloadRoster",
        GroupKeyPayload(
            groupId: "g-1",
            keys: [groupSeed],
            gr: groupRoot,
            group: GroupInfo(id: "g-1", name: "Team", members: ["aa", "bb"], createdBy: "aa", departed: ["cc"])
        )
    ),
    TypedFixture("profilePayload", profileUpdate()),
    TypedFixture("profilePayloadNoAvatar", profileUpdate(status: "", avatarHash: nil)),
    TypedFixture("profilePayloadOpenToChat", profileUpdate(openToChat: true)),
    TypedFixture("profilePayloadLoraNode", profileUpdate(loraNode: loraNode)),
    TypedFixture("profilePayloadLoraKey", profileUpdate(loraNode: loraNode, loraKey: loraKey)),
    TypedFixture("messageContentReceipt", MessageContent(body: "", ctl: MessageContent.Control.receipt, ack: "m1")),
    TypedFixture(
        "messageContentReceiptBatch",
        MessageContent(body: "", ctl: MessageContent.Control.receipt, acks: ["m1", "m2"])
    ),
    TypedFixture(
        "messageContentFile",
        MessageContent(
            body: "",
            attachmentHash: Hex.encode(fixtureBytes(32, seed: 4)),
            attachmentMime: "application/pdf",
            attachmentKey: Base64.encode(fixtureBytes(32, seed: 5)),
            attachmentName: "report.pdf",
            attachmentSize: 1_400_000
        )
    ),
    // A link's preview card (`GoldenVectorTest.kt:609-619`): `v` always on the wire, and a text-only card with no
    // picture bytes at all. Encoding to the pinned bytes is the proof Android reads the cards this build writes.
    TypedFixture(
        "linkPreviewBlob",
        LinkPreviewBlob(
            url: "https://example.com/a?b=1",
            title: "Title",
            description: "Desc",
            image: fixtureBytes(8, seed: 12),
            imageMime: "image/webp"
        )
    ),
    TypedFixture("linkPreviewBlobTextOnly", LinkPreviewBlob(url: "https://example.com/", title: "Title")),
]
