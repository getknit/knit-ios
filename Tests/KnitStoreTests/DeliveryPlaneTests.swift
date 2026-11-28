import KnitStore
import KnitTestSupport
import KnitWire
import Testing

/// The plane a message's first evidence came by, kept by every message store (schema `v30-message-received-via` for the SQL
/// one; knit-next ADR 2026-10.e42d): an insert keeps its first copy's, the receipt that flips our tick records its own, and
/// nothing after either moves it.
@Suite struct DeliveryPlaneTests {
    private static let kinds = RepositoryKind.allCases

    private let me = fixtureNodeId(1)
    private let bob = fixtureNodeId(2)

    /// A DM between us and Bob, `author`'s, that came by `plane`.
    private func message(_ id: String, from author: NodeId, via plane: DeliveryPlane, delivered: Bool = false) -> MessageRecord {
        let ours = author == me
        return MessageRecord(
            id: id,
            senderId: author,
            recipientId: ours ? bob : me,
            conversationId: bob.string,
            body: id,
            sentAt: 1,
            arrivedAt: ours ? nil : 2,
            delivered: delivered,
            receivedVia: plane
        )
    }

    @Test func eachCodeIsAndroidsAndAnyOtherReadsUnknown() {
        // `DeliveryPlane.kt:23-46` at knit-next `989abec66`: the codes are stored, so they are frozen.
        let codes: [DeliveryPlane: Int64] = [
            .unknown: 0, .nearby: 1, .internet: 2, .bluetooth: 3, .wifiAware: 4, .loRa: 5, .directLink: 6,
        ]
        #expect(codes.count == DeliveryPlane.allCases.count)
        for (plane, code) in codes {
            #expect(plane.rawValue == code)
            #expect(DeliveryPlane(code: code) == plane)
        }
        for code: Int64 in [-1, 7, 99, .max, .min] {
            #expect(DeliveryPlane(code: code) == .unknown, "\(code)")
        }
    }

    @Test(arguments: kinds)
    func anInsertKeepsTheFirstCopysPlane(kind: RepositoryKind) throws {
        let store = try kind.make().messages
        #expect(store.insertIfAbsent(message("in", from: bob, via: .internet)))
        #expect(!store.insertIfAbsent(message("in", from: bob, via: .bluetooth)))
        #expect(store.message("in")?.receivedVia == .internet)
        #expect(store.insertIfAbsent(message("radio", from: bob, via: .bluetooth)))
        #expect(store.message("radio")?.receivedVia == .bluetooth)
    }

    @Test(arguments: kinds)
    func theReceiptThatFlipsTheTickRecordsItsPlaneAndALaterOneNothing(kind: RepositoryKind) throws {
        let store = try kind.make().messages
        store.save(message("ours", from: me, via: .unknown))
        #expect(store.markDelivered("ours", via: .internet))
        #expect(!store.markDelivered("ours", via: .bluetooth), "already delivered")
        let held = try #require(store.message("ours"))
        #expect(held.delivered && held.receivedVia == .internet)
    }

    @Test(arguments: kinds)
    func theFlipOverwritesThePlaneOurOwnRowWasStoredWith(kind: RepositoryKind) throws {
        // Our own DM served back to us is stored with the plane it came by and no tick; the receipt that flips it decides.
        let store = try kind.make().messages
        #expect(store.insertIfAbsent(message("ours", from: me, via: .bluetooth)))
        #expect(store.markDelivered("ours", via: .internet))
        #expect(store.message("ours")?.receivedVia == .internet)
    }

    @Test(arguments: kinds)
    func aSaveNeverRewindsThePlaneOfARowHeld(kind: RepositoryKind) throws {
        let store = try kind.make().messages
        store.insertIfAbsent(message("in", from: bob, via: .internet))
        var edited = message("in", from: bob, via: .unknown)
        edited.body = "edited"
        store.save(edited)
        #expect(store.message("in")?.body == "edited")
        #expect(store.message("in")?.receivedVia == .internet, "a save writes every column but the plane")
        store.save(message("ours", from: me, via: .unknown))
        store.markDelivered("ours", via: .internet)
        store.save(message("ours", from: me, via: .bluetooth, delivered: true))
        #expect(store.message("ours")?.receivedVia == .internet)
    }

    @Test(arguments: kinds)
    func aSaveOfANewRowStoresItsPlane(kind: RepositoryKind) throws {
        let store = try kind.make().messages
        store.save(message("in", from: bob, via: .bluetooth))
        #expect(store.message("in")?.receivedVia == .bluetooth)
        #expect(store.message("in") == message("in", from: bob, via: .bluetooth), "every field round-trips")
    }
}
