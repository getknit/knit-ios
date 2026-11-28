import KnitTestSupport
import KnitWire
import Testing

/// The ratchet's payloads inside a sealed ``MessageContent``: the group key's distribution, request and ack (`gk`), its
/// seeds, the spool's root it may carry, and the sealed profile update (`pr`), against knit-next's fixtures and kotlinx's
/// rules (`Wire.kt:598-709`).
@Suite struct SealedPayloadTests {
    private let seed = GroupSeed(epoch: 3, seed: fixtureBytes(32, seed: 7), mintedAt: 1234)
    private let root = GroupRootPayload(root: fixtureBytes(32, seed: 13), version: 2, minter: "aa")

    private func entry(_ key: String, _ value: CBOR) -> CBOR.Entry {
        CBOR.Entry(key: .text(key), value: value)
    }

    /// A root takes kotlinx's rules (`Wire.kt:738-743`, `:766-772`): a key inside it this build does not know is dropped,
    /// and the root goes back out as its three fields alone, in their order, as Android re-encodes it. The pinned
    /// distributions that carry one are in `GoldenVectorTests`' typed list.
    @Test func aRootDropsAKeyItDoesNotKnow() throws {
        guard case .map(let fields) = root.cbor else {
            Issue.record("a root is a map")
            return
        }
        let grown = CBOR.map([entry("scope", .unsigned(1))] + fields + [entry("later", .text("x"))])
        let payload = try GroupKeyPayload(cbor: .map([entry("groupId", .text("g-1")), entry("gr", grown)]))
        #expect(payload.gr == root)
        #expect(payload.cbor == .map([entry("groupId", .text("g-1")), entry("gr", root.cbor)]))
    }

    /// A root of the wrong length still reads: refusing it is the root policy's, as on Android, not the decoder's.
    @Test func aRootOfTheWrongLengthStillReads() throws {
        let short = GroupRootPayload(root: fixtureBytes(31, seed: 13), version: 2, minter: "aa")
        #expect(try GroupKeyPayload(decoding: GroupKeyPayload(groupId: "g-1", gr: short).encoded).gr == short)
    }

    /// A root and a seed are secrets: their descriptions name the version and minter, the epoch and mint, and nothing
    /// reflects or prints their bytes, nor those of a payload that carries them.
    @Test func noRootOrSeedBytesArePrinted() {
        let payload = GroupKeyPayload(groupId: "g-1", keys: [seed], gr: root)
        #expect(String(describing: root) == "GroupRootPayload(version: 2, minter: aa)")
        #expect(String(describing: seed) == "GroupSeed(epoch: 3, mintedAt: 1234)")
        #expect(Mirror(reflecting: root).children.isEmpty && Mirror(reflecting: seed).children.isEmpty)
        var dumped = ""
        dump(payload, to: &dumped)
        for text in [String(describing: payload), String(reflecting: payload), "\(payload)", dumped] {
            for secret in [root.root, seed.seed] {
                #expect(!text.contains(Hex.encode(secret)))
                #expect(!text.contains(secret.map(String.init).joined(separator: ", ")))
            }
        }
    }

    /// kotlinx types `gr`, so a root of the wrong shape fails the whole payload there, and here.
    @Test func aRootOfTheWrongShapeFailsThePayload() throws {
        let textRoot = CBOR.map([entry("root", .text("r")), entry("version", .unsigned(2)), entry("minter", .text("aa"))])
        #expect(throws: WireDecodingError.invalidValue(type: "GroupRootPayload", field: "root")) {
            try GroupKeyPayload(cbor: .map([entry("groupId", .text("g-1")), entry("gr", textRoot)]))
        }
        #expect(throws: WireDecodingError.notAMap(type: "GroupRootPayload")) {
            try GroupKeyPayload(cbor: .map([entry("groupId", .text("g-1")), entry("gr", .unsigned(1))]))
        }
        // `null` is no root at all.
        #expect(try GroupKeyPayload(cbor: .map([entry("groupId", .text("g-1")), entry("gr", .null)])).gr == nil)
    }

    /// A request carries the group alone and an ack its epoch: `keys` stays off the wire while empty, and has no `null`.
    @Test func aRequestAndAnAckCarryNoKeys() throws {
        #expect(GroupKeyPayload(groupId: "g-1").cbor == .map([entry("groupId", .text("g-1"))]))
        let ack = GroupKeyPayload(groupId: "g-1", ackEpoch: 3)
        #expect(try GroupKeyPayload(decoding: ack.encoded) == ack)
        #expect(throws: WireDecodingError.unexpectedNull(type: "GroupKeyPayload", field: "keys")) {
            try GroupKeyPayload(cbor: .map([entry("groupId", .text("g-1")), entry("keys", .null)]))
        }
        #expect(throws: WireDecodingError.missingField(type: "GroupSeed", field: "mintedAt")) {
            try GroupSeed(cbor: .map([entry("epoch", .unsigned(1)), entry("seed", .bytes([1]))]))
        }
    }

    /// A profile update's name and status have no default; its version and open-to-chat flag do.
    @Test func aProfileUpdateNeedsANameAndAStatus() throws {
        #expect(throws: WireDecodingError.missingField(type: "ProfilePayload", field: "status")) {
            try ProfilePayload(cbor: .map([entry("name", .text("Ann"))]))
        }
        let minimal = try ProfilePayload(cbor: .map([entry("name", .text("Ann")), entry("status", .text(""))]))
        #expect(minimal == ProfilePayload(name: "Ann", status: ""))
        #expect(minimal.version == 0)
        #expect(!minimal.openToChat)
    }

    /// The named plaintext types both payloads, as kotlinx does, so one it cannot read fails the content. This build
    /// used to keep them raw; no build seals either under v1, where a ctl never rides.
    @Test func aSealedPlaintextReadsItsPayloadsTyped() throws {
        let distribution = MessageContent(body: "", ctl: MessageContent.Control.groupKey, gk: GroupKeyPayload(groupId: "g-1", keys: [seed]))
        #expect(try MessageContent(decoding: distribution.encoded) == distribution)
        let update = MessageContent(
            body: "", ctl: MessageContent.Control.profile, pr: ProfilePayload(name: "Ann", status: "out", version: 5))
        #expect(try MessageContent(decoding: update.encoded) == update)

        #expect(throws: WireDecodingError.notAMap(type: "GroupKeyPayload")) {
            try MessageContent(cbor: .map([entry("body", .text("")), entry("ctl", .unsigned(2)), entry("gk", .unsigned(5))]))
        }
        // `A0` is kotlinx's null mark, so it reads as no payload; an empty map in a longer form is a payload with no name.
        #expect(try MessageContent(cbor: .map([entry("body", .text("")), entry("ctl", .unsigned(8)), entry("pr", .map([]))])).pr == nil)
        #expect(throws: WireDecodingError.missingField(type: "ProfilePayload", field: "name")) {
            try MessageContent(cbor: .map([entry("body", .text("")), entry("ctl", .unsigned(8)), entry("pr", .longFormEmptyMap)]))
        }
    }
}
