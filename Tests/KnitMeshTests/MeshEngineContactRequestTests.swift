import Foundation
import KnitCrypto
import KnitStore
import KnitSync
import KnitTestSupport
import KnitWire
import Testing

@testable import KnitMesh

/// A contact request on the iPhone that was added (ADR 2026-11.a25p; the `one-sided-adds` contract §4 and §5), with
/// Android's session layer as the phone that added us (``AndroidPeer``): a marked intro from someone we have not accepted
/// raises one request, held answerless until the user adds them; an unmarked init, an accepted or blocked sender, a
/// re-send and a dismissed init raise none; a new init replaces a standing request silently; and only the live era's init
/// is ever recorded.
@Suite struct MeshEngineContactRequestTests {
    private let me = TestPeer(seed: 1)
    private let alice = TestPeer(seed: 2)
    private let carol = TestPeer(seed: 3)
    private static let hour: Int64 = 3_600_000
    private var now: Int64 { EngineFixture.start }

    /// The iPhone with the switch on and our profile at version 3, so the fan-out has something to send, and Alice an Android
    /// phone pinned at version 1 with her prekey and the bits, not accepted.
    private func rig(stores: MeshStores = Self.stores(), keychain: KeptSecretStore? = nil) throws -> (EngineFixture, AndroidPeer) {
        let fixture = try EngineFixture.ratcheting(me, stores: stores, keychain: keychain)
        let android = try AndroidPeer(alice)
        fixture.deliver(try android.profile(publishedAt: now, version: 1), from: alice)
        _ = fixture.engine.drainEvents()
        fixture.transport.clear()
        return (fixture, android)
    }

    /// Fresh stores with our profile at version 3.
    private static func stores() -> MeshStores {
        .inMemory(ownProfile: OwnProfile(name: "Me", version: 3))
    }

    /// Alice's sealed profile, marked as a contact request when `marked`.
    private func intro(marked: Bool = true, version: Int64 = 4) -> MessageContent {
        let payload = ProfilePayload(name: "Alice", status: "", version: version, contactRequest: marked)
        return MessageContent(body: "", ctl: MessageContent.Control.profile, pr: payload)
    }

    /// The init `frame` carries.
    private func initEph(of frame: TestFrame) throws -> [UInt8] {
        try #require(try ChatContent(decoding: frame.envelope.payload).enc?.ratchet?.initial).eph
    }

    /// Every chat of ours addressed to Alice.
    private func toAlice(_ fixture: EngineFixture) -> [Written] {
        EngineFixture.once(fixture.transport.written(.chat)).filter { $0.envelope.recipientId == alice.nodeId.string }
    }

    private func requested(_ fixture: EngineFixture) -> Int {
        fixture.engine.drainEvents().filter { $0 == .contactRequested(alice.nodeId) }.count
    }

    // MARK: Recording

    /// The contract's marked case: one request with the init, announced once, and nothing of ours on the air toward Alice,
    /// neither the answer nor the heal's fan-out (the quiet responder, knit-next #290). A re-send of the same intro changes
    /// nothing and announces nothing. The user's accept clears it and answers at once, which confirms Alice.
    @Test func aMarkedIntroRaisesOneRequestHeldAnswerlessUntilTheUserAccepts() throws {
        let (fixture, android) = try rig()
        let prekey = try fixture.ourPrekey()
        let first = try android.dm(intro(), to: me, prekey: prekey, id: frameIdOf("intro-1"), sentAt: now, v3: true)
        fixture.deliver(first, from: android)
        let request = try #require(fixture.stores.contactRequests.request(of: alice.nodeId))
        #expect(request.initEph == (try initEph(of: first)) && request.firstSeenAt == now)
        #expect(requested(fixture) == 1)
        #expect(toAlice(fixture).isEmpty, "no answer")
        #expect(fixture.stores.peers.peer(alice.nodeId)?.name == "Alice", "the presentation still applies")

        let again = try android.dm(intro(), to: me, prekey: prekey, id: frameIdOf("intro-2"), sentAt: now + 1, v3: true)
        fixture.deliver(again, from: android)
        #expect(fixture.stores.contactRequests.request(of: alice.nodeId) == request, "a re-send changes nothing")
        #expect(fixture.stores.contactRequests.request(of: alice.nodeId)?.replaced == false, "an honest re-send never marks it")
        #expect(requested(fixture) == 0)
        fixture.advance(MeshConfiguration().healMilliseconds)
        #expect(toAlice(fixture).isEmpty, "the fan-out spares the quiet responder")
        #expect(android.session(with: me)?.confirmed == false)

        fixture.engine.accept(alice.nodeId.string)
        #expect(fixture.stores.contactRequests.request(of: alice.nodeId) == nil)
        let answers = fixture.answers(to: android)
        #expect(answers.count == 1, "answered at once")
        #expect(android.peek(try #require(answers.first), from: me)?.pr?.contactRequest == false, "an answer is never marked")
        #expect(plaintext(try android.open(try #require(answers.first), from: me, now: now)) != nil)
        #expect(android.session(with: me)?.confirmed == true)
    }

    /// An unmarked init (an older Android build's intro, a first DM) raises no request, and is not answered either.
    @Test func anUnmarkedInitRaisesNoRequestAndIsHeld() throws {
        let (fixture, android) = try rig()
        let prekey = try fixture.ourPrekey()
        fixture.deliver(try android.dm(intro(marked: false), to: me, prekey: prekey, id: frameIdOf("plain-1"), sentAt: now), from: android)
        fixture.deliver(try android.dm("hi", to: me, prekey: prekey, id: frameIdOf("dm-1"), sentAt: now + 1), from: android)
        #expect(fixture.stores.contactRequests.requests().isEmpty && requested(fixture) == 0)
        #expect(fixture.answers(to: android).isEmpty, "no answer, though the DM is acknowledged")
        #expect(fixture.sealedReceipts(to: android).count == 1, "the DM's receipt still goes, which confirms Alice")
    }

    /// An accepted sender raises no request and is answered as before; a blocked one raises none and gets nothing.
    @Test func anAcceptedOrBlockedSenderRaisesNoRequest() throws {
        let (fixture, android) = try rig()
        let prekey = try fixture.ourPrekey()
        fixture.befriend(alice)
        fixture.deliver(try android.dm(intro(), to: me, prekey: prekey, id: frameIdOf("intro-1"), sentAt: now, v3: true), from: android)
        #expect(fixture.stores.contactRequests.requests().isEmpty && requested(fixture) == 0)
        #expect(fixture.answers(to: android).count == 1, "accepted, answered")

        let (blocking, other) = try rig()
        blocking.engine.block(alice.nodeId)
        blocking.deliver(
            try other.dm(intro(), to: me, prekey: try blocking.ourPrekey(), id: frameIdOf("intro-2"), sentAt: now, v3: true), from: other)
        #expect(blocking.stores.contactRequests.requests().isEmpty && blocking.answers(to: other).isEmpty)
    }

    /// A block clears a standing request and drops the answer held for it (the security pass's finding 4).
    @Test func aBlockClearsAStandingRequest() throws {
        let (fixture, android) = try rig()
        fixture.deliver(
            try android.dm(intro(), to: me, prekey: try fixture.ourPrekey(), id: frameIdOf("intro-1"), sentAt: now, v3: true), from: android
        )
        #expect(fixture.stores.contactRequests.request(of: alice.nodeId) != nil)
        fixture.engine.block(alice.nodeId)
        #expect(fixture.stores.contactRequests.request(of: alice.nodeId) == nil)
        #expect(fixture.answers(to: android).isEmpty, "a block answers nothing")
        #expect(fixture.engine.presentation.answers.takeDebt(of: alice.nodeId) == nil, "and drops the answer held")
    }

    /// Dismiss, then the same init (a re-send): nothing, ever. A new init from Alice (a reinstall) raises a new request,
    /// announced, since none stood.
    @Test func aDismissedInitNeverRaisesAgainAndANewInitDoes() throws {
        let (fixture, android) = try rig()
        let prekey = try fixture.ourPrekey()
        fixture.deliver(try android.dm(intro(), to: me, prekey: prekey, id: frameIdOf("intro-1"), sentAt: now, v3: true), from: android)
        _ = fixture.engine.drainEvents()
        fixture.engine.dismissContactRequest(alice.nodeId)
        #expect(fixture.stores.contactRequests.request(of: alice.nodeId) == nil)
        fixture.deliver(try android.dm(intro(), to: me, prekey: prekey, id: frameIdOf("intro-2"), sentAt: now + 1, v3: true), from: android)
        #expect(fixture.stores.contactRequests.request(of: alice.nodeId) == nil && requested(fixture) == 0, "the same init, dismissed")
        #expect(fixture.answers(to: android).isEmpty, "a dismissal answers nothing")

        fixture.advance(Self.hour + 1)
        let reinstalled = try AndroidPeer(alice)
        let fresh = try reinstalled.dm(
            intro(version: 5), to: me, prekey: prekey, id: frameIdOf("intro-3"), sentAt: now + Self.hour + 1, v3: true)
        fixture.deliver(fresh, from: reinstalled)
        #expect(fixture.stores.contactRequests.request(of: alice.nodeId)?.initEph == (try initEph(of: fresh)))
        #expect(requested(fixture) == 1, "a new init, none standing: announced")
    }

    /// A new init while a request stands replaces it silently, keeping the first-seen stamp and marking the row replaced,
    /// which the cap drops first (Android's `REPLACED` and its security review); a copy
    /// of the replaced era served again opens under the drained root and is never recorded (the crypto pass's live-era
    /// gate), so it neither replaces the newer request nor announces.
    @Test func aNewInitReplacesSilentlyAndAReplacedErasCopyIsNeverRecorded() throws {
        let (fixture, android) = try rig()
        let prekey = try fixture.ourPrekey()
        let old = try android.dm(intro(), to: me, prekey: prekey, id: frameIdOf("intro-1"), sentAt: now, v3: true)
        fixture.deliver(old, from: android)
        _ = fixture.engine.drainEvents()

        fixture.advance(Self.hour + 1)
        let reinstalled = try AndroidPeer(alice)
        let fresh = try reinstalled.dm(
            intro(version: 5), to: me, prekey: prekey, id: frameIdOf("intro-2"), sentAt: now + Self.hour + 1, v3: true)
        fixture.deliver(fresh, from: reinstalled)
        let replaced = try #require(fixture.stores.contactRequests.request(of: alice.nodeId))
        #expect(replaced.initEph == (try initEph(of: fresh)) && replaced.firstSeenAt == now && replaced.replaced)
        #expect(requested(fixture) == 0, "replaced silently")

        let stale = try android.dm(intro(), to: me, prekey: prekey, id: frameIdOf("intro-3"), sentAt: now + 2, v3: true)
        fixture.deliver(stale, from: android)
        fixture.deliverPastRouter(old, from: carol)
        #expect(fixture.stores.contactRequests.request(of: alice.nodeId) == replaced, "the replaced era records nothing")
        #expect(requested(fixture) == 0)
    }

    /// A record reads who is accepted, blocked or dismissed in one unit with its write, so a store that cannot answer
    /// records nothing (the security pass's rule): the request comes with the intro's next copy.
    @Test func aRecordWhoseUnitFailsRecordsNothing() throws {
        let memory = Self.stores()
        let failing = FailingContactRequests(memory.contactRequests, transactor: memory.transactor)
        let (fixture, android) = try rig(stores: memory.replacing(contactRequests: failing))
        let prekey = try fixture.ourPrekey()
        failing.failsReads = true
        fixture.deliver(try android.dm(intro(), to: me, prekey: prekey, id: frameIdOf("intro-1"), sentAt: now, v3: true), from: android)
        #expect(fixture.stores.contactRequests.requests().isEmpty && requested(fixture) == 0)
        failing.failsReads = false
        fixture.deliver(try android.dm(intro(), to: me, prekey: prekey, id: frameIdOf("intro-2"), sentAt: now + 1, v3: true), from: android)
        #expect(fixture.stores.contactRequests.request(of: alice.nodeId) != nil && requested(fixture) == 1, "the next copy records it")
    }

    // MARK: Accepting

    /// After a restart the answer owed in memory is gone, and the request is still kept: the user's accept seals our profile
    /// on the session we answer, which has sealed nothing (the crypto pass's session-keyed branch), and stamps the floor so
    /// Alice's next copy of the same init earns nothing more within the hour.
    @Test func anAcceptAfterARestartAnswersOnTheHeldSession() throws {
        let stores = Self.stores()
        let keychain = KeptSecretStore(me.keys.storedForm)
        let (first, android) = try rig(stores: stores, keychain: keychain)
        let prekey = try first.ourPrekey()
        first.deliver(try android.dm(intro(), to: me, prekey: prekey, id: frameIdOf("intro-1"), sentAt: now, v3: true), from: android)
        #expect(first.answers(to: android).isEmpty)

        let restarted = try EngineFixture.ratcheting(me, stores: stores, keychain: keychain, wall: now + 60_000)
        #expect(stores.contactRequests.request(of: alice.nodeId) != nil, "the request was kept")
        restarted.transport.clear()
        restarted.engine.accept(alice.nodeId.string)
        let answers = restarted.answers(to: android)
        #expect(answers.count == 1, "our profile went on the session we answer")
        #expect(plaintext(try android.open(try #require(answers.first), from: me, now: now + 60_000)) != nil)
        #expect(android.session(with: me)?.confirmed == true)
        #expect(stores.contactRequests.request(of: alice.nodeId) == nil)
        restarted.transport.clear()
        restarted.deliver(
            try android.dm(intro(), to: me, prekey: prekey, id: frameIdOf("intro-2"), sentAt: now + 60_001, v3: true), from: android)
        #expect(restarted.answers(to: android).isEmpty, "the floor holds the same init")
    }

    /// With no session held (a restore) and Alice's request standing, the user's accept registers an intro, as an add does:
    /// our marked profile, its init riding, toward a peer whose profile carries the ratchet and a prekey. With no request,
    /// nobody added us, and an accept sends nothing (Android's `mayRegister`).
    @Test func anAcceptWithNoSessionRegistersAnIntroOnlyForAStandingRequest() throws {
        let (fixture, android) = try rig()
        fixture.engine.setVerified(alice.nodeId, true)
        #expect(fixture.stores.intros.pending().isEmpty && toAlice(fixture).isEmpty, "a verify with no request sends nothing")
        fixture.engine.setVerified(alice.nodeId, false)

        fixture.stores.contactRequests.record(
            ContactRequest(peer: alice.nodeId, firstSeenAt: now, initEph: [UInt8](repeating: 5, count: 32)))
        fixture.engine.accept(alice.nodeId.string)
        #expect(fixture.stores.intros.intro(to: alice.nodeId) != nil)
        let sent = try #require(toAlice(fixture).first)
        let content = try #require(android.peek(sent, from: me))
        #expect(content.ctl == MessageContent.Control.profile && content.pr?.contactRequest == true)
        #expect(try ChatContent(decoding: sent.envelope.payload).enc?.ratchet?.initial != nil, "the init rides")
    }
}

/// A contact request store whose reads fail the open unit on demand, as a database that cannot read does.
private final class FailingContactRequests: ContactRequestStore {
    let held: any ContactRequestStore
    let transactor: any StoreTransactor
    private let failing = Lock(false)

    /// Whether a read inside a unit fails it.
    var failsReads: Bool {
        get { failing.withLock { $0 } }
        set { failing.withLock { $0 = newValue } }
    }

    init(_ held: any ContactRequestStore, transactor: any StoreTransactor) {
        self.held = held
        self.transactor = transactor
    }

    private func read() {
        if failsReads {
            (transactor as? MemoryTransactor)?.failCurrentUnit()
        }
    }

    func requests() -> [ContactRequest] { held.requests() }
    func request(of peer: NodeId) -> ContactRequest? {
        read()
        return held.request(of: peer)
    }
    func record(_ request: ContactRequest) { held.record(request) }
    func clear(_ peer: NodeId) { held.clear(peer) }
    func dismiss(_ peer: NodeId, at now: Int64) -> Bool { held.dismiss(peer, at: now) }
    func isDismissed(_ peer: NodeId, initEph: [UInt8]) -> Bool {
        read()
        return held.isDismissed(peer, initEph: initEph)
    }
}
