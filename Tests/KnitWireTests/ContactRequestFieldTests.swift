import KnitTestSupport
import KnitWire
import Testing

/// The sealed profile's contact request mark (ADR 2026-11.a25p; the `one-sided-adds` contract §1): `"contactRequest"` in
/// the named layout and label 11 in the compact one, written only as `true`, read as absent when `false` or `null`, and a
/// value of another type refusing the content, as kotlinx refuses a `Boolean?` that is not one. It never rides the
/// cleartext profile.
@Suite struct ContactRequestFieldTests {
    private func entry(_ key: String, _ value: CBOR) -> CBOR.Entry {
        CBOR.Entry(key: .text(key), value: value)
    }

    private func label(_ key: UInt64, _ value: CBOR) -> CBOR.Entry {
        CBOR.Entry(key: .unsigned(key), value: value)
    }

    private var marked: MessageContent {
        MessageContent(body: "", ctl: MessageContent.Control.profile, pr: ProfilePayload(name: "A", status: "", contactRequest: true))
    }

    /// The named layout: last in the profile, after `loraKey`, where kotlinx writes it.
    @Test func theNamedLayoutWritesTheMarkLastAndOnlyWhenSet() throws {
        let name: [UInt8] = [0x64] + Array("name".utf8) + [0x61, 0x41]
        let status: [UInt8] = [0x66] + Array("status".utf8) + [0x60]
        let mark: [UInt8] = [0x6E] + Array("contactRequest".utf8) + [0xF5]
        #expect(ProfilePayload(name: "A", status: "", contactRequest: true).encoded == [0xA3] + name + status + mark)
        #expect(ProfilePayload(name: "A", status: "").encoded == [0xA2] + name + status, "absent while unset")
        let withBoard = ProfilePayload(name: "A", status: "", loraKey: "QUFB", contactRequest: true)
        guard case .map(let fields) = withBoard.cbor else {
            Issue.record("a profile is a map")
            return
        }
        #expect(fields.map(\.key) == [.text("name"), .text("status"), .text("loraKey"), .text("contactRequest")])
        #expect(try MessageContent(decoding: marked.encoded) == marked)
    }

    /// Android's two fixtures for the mark, `messageContentProfileContactRequest` and
    /// `messageContentV2ProfileContactRequest` in knit-next's `vectors/wire-v1.json` at `046b66a05`
    /// (`GoldenVectorTest.kt:691-711`, knit-next ADR 2026-11.sc3w), their bytes copied as they are, inline until the pin
    /// passes the merge: then they move into `Tests/Vectors/wire-v1.json` with the sync, which would bring entries this
    /// build does not model today. Our encoder writes each byte for byte, and reads it back marked.
    @Test func androidsContactRequestFixturesMatchBothWays() throws {
        let profile = ProfilePayload(name: "Ann", status: "hiking", avatarHash: "av1", version: 1700, contactRequest: true)
        let named = MessageContent(body: "", ctl: MessageContent.Control.profile, pr: profile)
        let namedHex =
            "a364626f6479606363746c08627072a5646e616d6563416e6e667374617475736668696b696e676a61766174617248617368636176316776"
            + "657273696f6e1906a46e636f6e7461637452657175657374f5"
        #expect(named.encoded == Hex.decode(namedHex), "messageContentProfileContactRequest")
        let namedBytes = try #require(Hex.decode(namedHex))
        let namedRead = try MessageContent(decoding: namedBytes)
        #expect(namedRead == named && namedRead.pr?.contactRequest == true)

        var compact = named
        compact.pr?.avatarHash = Hex.encode(fixtureBytes(32, seed: 7))
        let compactHex =
            "a207080ba50163416e6e026668696b696e67035820070e151c232a31383f464d545b626970777e858c939aa1a8afb6bdc4cbd2d9e0041906a4"
            + "0bf5"
        #expect(MessageContentV2.encode(compact) == Hex.decode(compactHex), "messageContentV2ProfileContactRequest")
        let compactBytes = try #require(Hex.decode(compactHex))
        let compactRead = try #require(MessageContentV2.decode(compactBytes))
        #expect(compactRead == compact && compactRead.pr?.contactRequest == true)
    }

    /// The compact layout: label 11, written only as `true`.
    @Test func theCompactLayoutWritesLabelElevenOnlyWhenSet() throws {
        // { 7: 8, 11: { 1: "A", 2: "", 11: true } }
        #expect(MessageContentV2.encode(marked) == [0xA2, 0x07, 0x08, 0x0B, 0xA3, 0x01, 0x61, 0x41, 0x02, 0x60, 0x0B, 0xF5])
        #expect(marked.sealBytes(v3: true).scheme == EncEnvelope.Version.compactRatchet, "the mark keeps the compact form")
        let unmarked = MessageContent(body: "", ctl: MessageContent.Control.profile, pr: ProfilePayload(name: "A", status: ""))
        #expect(MessageContentV2.encode(unmarked) == [0xA2, 0x07, 0x08, 0x0B, 0xA2, 0x01, 0x61, 0x41, 0x02, 0x60])
        #expect(MessageContentV2.decode(try #require(MessageContentV2.encode(marked))) == marked)
    }

    /// Absent, `null` and `false` read alike, as unset; `true` reads as set; in both layouts.
    @Test(arguments: [(CBOR?.none, false), (.some(.null), false), (.some(.bool(false)), false), (.some(.bool(true)), true)])
    func absentNullAndFalseReadAlike(value: CBOR?, set: Bool) throws {
        let named = try ProfilePayload(
            cbor: .map([entry("name", .text("A")), entry("status", .text(""))] + (value.map { [entry("contactRequest", $0)] } ?? [])))
        #expect(named.contactRequest == set)
        let compact = CBOR.map([
            label(7, .unsigned(8)),
            label(11, .map([label(1, .text("A")), label(2, .text(""))] + (value.map { [label(11, $0)] } ?? []))),
        ])
        let content = try #require(MessageContentV2.decode(compact.encoded))
        #expect(content.pr?.contactRequest == set)
        // A received `false` goes back out as nothing.
        #expect(
            MessageContentV2.encode(content)
                == (set
                    ? MessageContentV2.encode(marked)
                    : MessageContentV2.encode(
                        MessageContent(body: "", ctl: MessageContent.Control.profile, pr: ProfilePayload(name: "A", status: "")))))
    }

    /// Label 11 reads whatever labels 9 and 10 hold, which this build skips as unknown.
    @Test func labelElevenReadsBesideLabelsNineAndTen() {
        let compact = CBOR.map([
            label(7, .unsigned(8)),
            label(
                11,
                .map([
                    label(1, .text("A")), label(2, .text("")), label(9, .text("someday")), label(10, .bytes([1, 2])),
                    label(11, .bool(true)),
                ])),
        ])
        #expect(MessageContentV2.decode(compact.encoded)?.pr?.contactRequest == true)
    }

    /// A value of another type under the mark refuses the content in both layouts, as kotlinx's decode of a `Boolean?` does
    /// (the security pass's pin): the frame drops as undecodable, before the open commits. An empty map is left out: `A0`
    /// is kotlinx's null mark, so it reads as absent, as it does under every other nullable key here.
    @Test(arguments: [CBOR.unsigned(1), .text("true"), .bytes([1]), .array([])])
    func aMarkOfAnotherTypeRefusesTheContent(value: CBOR) {
        #expect(throws: WireDecodingError.self) {
            try ProfilePayload(cbor: .map([entry("name", .text("A")), entry("status", .text("")), entry("contactRequest", value)]))
        }
        let compact = CBOR.map([
            label(7, .unsigned(8)), label(11, .map([label(1, .text("A")), label(2, .text("")), label(11, value)])),
        ])
        #expect(MessageContentV2.decode(compact.encoded) == nil)
    }

    /// The cleartext signed profile never names it: its writer has no such key, and one a peer sends is ignored.
    @Test func theCleartextProfileNeverCarriesIt() {
        let bytes = ProfileContent(name: "A", status: "", pubKey: "key").encoded
        let needle = Array("contactRequest".utf8)
        #expect(!(0...(bytes.count - needle.count)).contains { start in Array(bytes[start..<(start + needle.count)]) == needle })
    }
}
