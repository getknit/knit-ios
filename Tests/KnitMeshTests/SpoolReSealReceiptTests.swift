import KnitCrypto
import KnitStore
import KnitTestSupport
import KnitWire
import Testing

@testable import KnitMesh

/// The relay's ✓✓ for a peer's re-seal (ADR 2026-11.adrq, P9b): the spool's door proves a copy the sender's re-seal of a
/// DM whose row we hold (``MeshEngine/provesReSeal(_:claimed:held:)``), custody holding the id live under other bytes from
/// that sender, and the exists-gate then acknowledges it as a re-delivery, bounded per era by the re-ack ledger as a radio
/// copy is. Knit for Android acknowledges every spool copy at the exists-gate (`InboundPipeline.kt:1849-1869` at knit-next
/// `989abec66`); the port's proof stands in for its persisted accounted set. Alice, an Android phone with a confirmed
/// session, signs her frames (``AndroidPeer``); the iPhone's engine is the near side.
@Suite struct SpoolReSealReceiptTests {
    let me: TestPeer
    let alice: TestPeer
    let relay = SpoolRelayHandle(number: 1)
    let secondRelay = SpoolRelayHandle(number: 2)
    typealias Settlement = ScopeHeal.Settlement
    var now: Int64 { EngineFixture.start }
    static let minute: Int64 = 60_000
    static let hour: Int64 = 60 * minute

    init() {
        let pair = [TestPeer(seed: 1), TestPeer(seed: 2)].sorted { $0.nodeId < $1.nodeId }
        me = pair[0]
        alice = pair[1]
    }

    /// The iPhone, Alice, our prekey, and a DM of hers, X, which the iPhone holds when `heard` (otherwise a DM before it),
    /// one receipt sealed in the first era, with the session confirmed at her end so her reset re-roots.
    struct Pair {
        let iphone: EngineFixture
        let android: AndroidPeer
        let prekey: PeerPrekey
        let id: String
        let original: TestFrame
        let stores: MeshStores
        let keychain: KeptSecretStore
    }

    func pair(heard: Bool = true, stores: MeshStores = .inMemory()) throws -> Pair {
        let keychain = KeptSecretStore(me.keys.storedForm)
        let iphone = try EngineFixture.ratcheting(me, stores: stores, keychain: keychain)
        let android = try AndroidPeer(alice)
        try iphone.pin(android)
        let prekey = try iphone.ourPrekey()
        let id = frameIdOf("resealed")
        let original = try android.dm("hello", to: me, prekey: prekey, id: id, sentAt: now)
        if heard {
            iphone.deliver(original, from: android)
            #expect(iphone.stores.messages.message(id)?.body == "hello")
            #expect(iphone.stores.custody.frame(id, now: iphone.clock.wallMilliseconds())?.signed == original.wire.signed)
        } else {
            iphone.deliver(try android.dm("before", to: me, prekey: prekey, id: frameIdOf("before"), sentAt: now), from: android)
        }
        #expect(iphone.engine.receipts.receiptsSealed == 1, "our receipt in the first era")
        let ours = try #require(iphone.engine.sendDirectMessage("hi", to: alice.nodeId))
        let written = try #require(iphone.transport.written(.chat).last { $0.envelope.id == ours.id })
        #expect(plaintext(try android.open(written, from: me, now: now + 1)) != nil)
        #expect(android.session(with: me)?.confirmed == true)
        return Pair(iphone: iphone, android: android, prekey: prekey, id: id, original: original, stores: stores, keychain: keychain)
    }

    /// Alice resets at the iPhone's clock, by radio; answers the new root's tag.
    func reset(_ pair: Pair) throws -> Int64 {
        let firstTag = pair.iphone.engine.ratchet.rootTag(of: alice.nodeId)
        let stamp = pair.iphone.clock.wallMilliseconds()
        pair.iphone.deliver(try pair.android.resetDm(to: me, prekey: pair.prekey, id: frameIdOf("reset"), at: stamp), from: pair.android)
        let newTag = try #require(pair.iphone.engine.ratchet.rootTag(of: alice.nodeId))
        #expect(newTag != firstTag, "her reset adopted: a new era")
        return newTag
    }

    /// Alice's re-seal of the DM under its own id in the era her reset started, at `at`.
    func reSeal(_ pair: Pair, at: Int64) throws -> TestFrame {
        try pair.android.dm(MessageContent(body: "hello"), to: me, prekey: pair.prekey, id: pair.id, sentAt: now, now: at)
    }

    func pulled(_ frame: TestFrame, into fixture: EngineFixture, from relay: SpoolRelayHandle? = nil) throws -> Settlement {
        let candidate = try SpoolCandidates.candidate(frame, for: me, with: alice, now: fixture.clock.wallMilliseconds())
        return fixture.engine.receiveFromSpool(candidate, relay: relay ?? self.relay)
    }

    func cleartextReceipts(_ fixture: EngineFixture) -> Int {
        fixture.transport.written(.receipt).count
    }

    /// The peer's re-seal of X, custody here holding the original, reaches the iPhone by the spool alone after her reset,
    /// past the router's window, and earns exactly one receipt, under the new root, sealed.
    @Test func aReSealAfterAResetEarnsOneReceiptUnderTheNewRootOverTheRelay() throws {
        let pair = try pair()
        pair.iphone.clock.advance(SeenSetWindow.milliseconds)
        let newTag = try reset(pair)
        let copy = try reSeal(pair, at: pair.iphone.clock.wallMilliseconds() + 1)
        #expect(copy.wire.signed != pair.original.wire.signed, "a re-seal: other bytes under the id")
        #expect(try pulled(copy, into: pair.iphone) == .delivered(keptLive: true))
        #expect(pair.iphone.engine.receipts.receiptsSealed == 2, "one receipt for the new era")
        let entry = pair.iphone.engine.reAcks.entry(pair.id, author: alice.nodeId.string)
        #expect(entry?.rootTag == newTag && entry?.step == 0)
        #expect(cleartextReceipts(pair.iphone) == 0)
        #expect(
            pair.iphone.stores.custody.frame(pair.id, now: pair.iphone.clock.wallMilliseconds())?.signed == pair.original.wire.signed,
            "custody keeps the first bytes")
        #expect(pair.iphone.stores.messages.messages(in: alice.nodeId.string).count == 2, "hers delivered once, beside ours")
    }

    /// A second relay's copy of the re-seal, past the router's ten-minute window and inside the receipt's 15-minute floor,
    /// earns none: the ledger already answers it in this era.
    @Test func aSecondRelaysCopyOfTheReSealEarnsNone() throws {
        let pair = try pair()
        pair.iphone.clock.advance(SeenSetWindow.milliseconds)
        _ = try reset(pair)
        let copy = try reSeal(pair, at: pair.iphone.clock.wallMilliseconds() + 1)
        _ = try pulled(copy, into: pair.iphone)
        #expect(pair.iphone.engine.receipts.receiptsSealed == 2)
        pair.iphone.clock.advance(SeenSetWindow.milliseconds + Self.minute)
        #expect(SeenSetWindow.milliseconds + Self.minute < DmReAckLedger.floorMilliseconds)
        #expect(try pulled(copy, into: pair.iphone, from: secondRelay) == .delivered(keptLive: true))
        #expect(pair.iphone.engine.receipts.receiptsSealed == 2, "no second receipt in the era")
        #expect(pair.iphone.engine.receipts.receiptsReAckSkipped == 1)
    }

    /// The original heard first, then her reset and the re-seal by the spool inside the router's window, as a copy the
    /// router already saw: exactly one receipt for the re-seal, the new era's.
    @Test func theOriginalHeardFirstThenTheReSealByTheSpoolInsideTheWindowEarnsOneReceipt() throws {
        let pair = try pair()
        pair.iphone.clock.advance(2 * Self.minute)
        let newTag = try reset(pair)
        let copy = try reSeal(pair, at: pair.iphone.clock.wallMilliseconds() + 1)
        #expect(try pulled(copy, into: pair.iphone) == .delivered(keptLive: true))
        #expect(pair.iphone.engine.spoolInbound.counts.duplicates == 1, "the router had seen the id")
        #expect(pair.iphone.engine.receipts.receiptsSealed == 2)
        #expect(pair.iphone.engine.reAcks.entry(pair.id, author: alice.nodeId.string)?.rootTag == newTag)
        #expect(cleartextReceipts(pair.iphone) == 0)
    }

    /// The other order: the re-seal reaches the iPhone first, by the spool, as a first delivery, and earns its receipt;
    /// the original, by the spool inside the window, then earns none, the era's receipt standing.
    @Test func theReSealFirstThenTheOriginalByTheSpoolEarnsOneReceipt() throws {
        let pair = try pair(heard: false)
        pair.iphone.clock.advance(SeenSetWindow.milliseconds)
        let newTag = try reset(pair)
        let copy = try reSeal(pair, at: pair.iphone.clock.wallMilliseconds() + 1)
        _ = try pulled(copy, into: pair.iphone)
        #expect(pair.iphone.stores.messages.message(pair.id)?.body == "hello")
        #expect(pair.iphone.engine.receipts.receiptsSealed == 2, "the first delivery's receipt")
        pair.iphone.clock.advance(2 * Self.minute)
        #expect(try pulled(pair.original, into: pair.iphone) == .delivered(keptLive: true))
        #expect(pair.iphone.engine.spoolInbound.counts.duplicates == 1)
        #expect(pair.iphone.engine.receipts.receiptsSealed == 2, "the original earns none")
        #expect(pair.iphone.engine.receipts.receiptsReAckSkipped == 1, "the era's receipt answers it")
        #expect(pair.iphone.engine.reAcks.entry(pair.id, author: alice.nodeId.string)?.rootTag == newTag)
        #expect(cleartextReceipts(pair.iphone) == 0)
    }

    /// The original's own bytes re-pulled after a cold launch are our own history served back, custody holding those very
    /// bytes: no receipt. The re-seal's bytes re-pulled after the launch earn at most one receipt per re-sealed DM per
    /// relay per launch, past the ledger's floor, until custody drops the original, the ledger being memory: the cost ADR
    /// 2026-11.adrq records.
    @Test func aColdLaunchsRePullEarnsNoneForTheOriginalAndAtMostOneForTheReSeal() throws {
        let pair = try pair()
        pair.iphone.clock.advance(SeenSetWindow.milliseconds)
        _ = try reset(pair)
        let copy = try reSeal(pair, at: pair.iphone.clock.wallMilliseconds() + 1)
        _ = try pulled(copy, into: pair.iphone)
        #expect(pair.iphone.engine.receipts.receiptsSealed == 2)

        let wall = pair.iphone.clock.wallMilliseconds() + Self.hour
        let launched = try EngineFixture.ratcheting(me, stores: pair.stores, keychain: pair.keychain, wall: wall)
        let base = launched.engine.receipts.receiptsSealed
        #expect(try pulled(pair.original, into: launched) == .delivered(keptLive: true))
        #expect(launched.engine.receipts.receiptsSealed == base, "the original's bytes earn nothing")
        #expect(try pulled(copy, into: launched) == .delivered(keptLive: true))
        #expect(launched.engine.receipts.receiptsSealed == base + 1, "the re-seal's earn one more in this launch")
        launched.clock.advance(SeenSetWindow.milliseconds + Self.minute)
        _ = try pulled(copy, into: launched, from: secondRelay)
        #expect(launched.engine.receipts.receiptsSealed == base + 1, "and only one")
        #expect(cleartextReceipts(launched) == 0)
    }

    /// The proof needs custody's copy: a re-seal of a DM custody no longer holds live earns no ✓✓ over the relay (P4a's
    /// limit, narrowed), and a radio copy still does.
    @Test func aReSealOfADmCustodyNoLongerHoldsEarnsNoneOverTheRelay() throws {
        let pair = try pair()
        pair.iphone.clock.advance(CustodyLimits().ttlMilliseconds + Self.minute)
        #expect(pair.iphone.stores.custody.frame(pair.id, now: pair.iphone.clock.wallMilliseconds()) == nil, "custody let it go")
        _ = try reset(pair)
        let copy = try reSeal(pair, at: pair.iphone.clock.wallMilliseconds() + 1)
        _ = try pulled(copy, into: pair.iphone)
        #expect(pair.iphone.engine.receipts.receiptsSealed == 1, "no receipt over the relay")
        pair.iphone.clock.advance(SeenSetWindow.milliseconds + Self.minute)
        pair.iphone.deliver(copy, from: pair.android)
        #expect(pair.iphone.engine.receipts.receiptsSealed == 2, "a radio copy earns the era's")
    }

    /// The proof reads the row it settles and custody's copy beside it: a copy whose signer is not the sender of the row
    /// and of custody's copy earns nothing.
    @Test func theReSealProofReadsTheRowItSettles() throws {
        let pair = try pair()
        let ours = try #require(pair.iphone.engine.sendDirectMessage("mine", to: alice.nodeId))
        #expect(pair.iphone.stores.custody.frame(ours.id, now: pair.iphone.clock.wallMilliseconds()) != nil)
        let sealed = pair.iphone.engine.receipts.receiptsSealed
        let frame = try pair.android.dm(MessageContent(body: "x"), to: me, prekey: pair.prekey, id: ours.id, sentAt: now, now: now + 2)
        #expect(try pulled(frame, into: pair.iphone) == .delivered(keptLive: true))
        #expect(pair.iphone.engine.receipts.receiptsSealed == sealed)
        #expect(cleartextReceipts(pair.iphone) == 0)
        #expect(pair.iphone.stores.messages.message(ours.id)?.body == "mine")
    }
}
