import KnitWire
import Testing

@testable import KnitMesh

/// A blinding iPhone beside a clear one in a store iPhone's configuration (`LinkRig.iPhone()`: the gate shut, the switch
/// off, as 1.0.1 and 1.1.0 ship, both of which read a blinding iPhone's payload since `032e57e` and `fc56ab2`), each hearing
/// the other's GATT payload: what the store build that blinds (ADR 2026-11.prsp, phase 8) meets in every iPhone already out.
/// The clear one either holds the blinding one's presence key, a direct contact, or does not and holds its tag under a
/// handle. "Who dials" on forms (``AdvertOrder/iDial(_:_:)``) has the blinding side dial whatever the ids' order, the
/// clear side dial a tag only by its head start or by seeking, and a blinding responder admit a clear dialer it has not
/// sighted.
@Suite struct BlindClearPairTests {
    /// A blinding iPhone and a clear one, listening, the clear one holding the blinding one's key when `contact`, and the
    /// blinding one's id above the clear one's when `blindingAbove`.
    static func pair(
        blindingAbove: Bool, contact: Bool, blindingInBackground: Bool = false, clearInBackground: Bool = false
    ) throws -> (blinding: LinkRig, clear: LinkRig) {
        let keys = FakeKeys()
        let (blindingId, clearId) = blindingAbove ? (LinkRig.high, LinkRig.low) : (LinkRig.low, LinkRig.high)
        let blinding = LinkRig.blindingIPhone(blindingId, keys: keys, background: blindingInBackground)
        let clear = LinkRig.iPhone(clearId, background: clearInBackground)
        _ = clear.handle(.listening(psm: LinkRig.psm))
        #expect(clear.aired?.blinded == false && clear.aired?.advertised == clearId, "the clear one airs its id")
        #expect(blinding.airedTag != nil, "the blinding one airs a tag")
        if contact {
            let key = try #require(keys.key).key
            clear.links.listPresenceKeys([blindingId: [key]])
        }
        return (blinding, clear)
    }

    @Test(arguments: [true, false], [true, false])
    func theBlindingIPhoneDialsAClearOneEitherWayRoundAndTheyCrossASlotEdgeWithNoRedial(blindingAbove: Bool, contact: Bool) throws {
        let (blinding, clear) = try Self.pair(blindingAbove: blindingAbove, contact: contact)
        var tags = Set([blinding.airedTag].compactMap(\.self))
        BlindWriterPairTests.hearEachOther(blinding, clear, for: 12_000)
        // A blinding phone dials every clear advert; a clear one never dials a tag by the order, and its head start is 12 s off.
        #expect(clear.radio.dials.isEmpty)
        let dial = try #require(blinding.radio.dials.last)
        #expect(dial.address == RadioAddress("addr-two"))
        if contact {
            #expect(clear.links.aliasCounters.resolvedByKey > 0, "its key names the tag")
        } else {
            #expect(clear.links.aliasCounters.resolvedByKey == 0, "a stranger's tag, held under a handle")
        }
        let pipe = RigPipe.dial(blinding, dial.channel, to: clear, on: ChannelID(90))
        #expect(blinding.links.neighbors.map(\.nodeId) == [clear.links.localId])
        #expect(clear.links.neighbors.map(\.nodeId) == [blinding.links.localId])
        #expect(blinding.links.linksProven == 1 && clear.links.linksProven == 1)
        #expect(blinding.links.writerCounters.refusedLegacy == 0, "the clear iPhone's HELLO reads tags")
        // Past the clear one's head start, linked: nobody dials.
        BlindWriterPairTests.hearEachOther(blinding, clear, for: 30_000)
        #expect(clear.radio.dials.isEmpty)
        #expect(blinding.radio.dials.count == 1)

        // The lead: the blinding one announces its coming tag over the link, and the clear one takes it; the clear one
        // announces nothing.
        let edge = blinding.edge
        pipe.advance(edge - AdvertRotation.leadMilliseconds - blinding.wall)
        #expect(blinding.links.writerCounters.tagNextAnnounced == 1)
        #expect(clear.links.aliasCounters.tagNextTaken == 1)
        #expect(clear.links.writerCounters.tagNextAnnounced == 0)
        pipe.advance(edge - blinding.wall)
        #expect(blinding.links.writerCounters.rotationsBySlot == 1)
        #expect(clear.links.writerCounters.rotationsBySlot == 0)
        tags.formUnion([blinding.airedTag].compactMap(\.self))
        #expect(tags.count == 2, "a new tag past the edge")
        #expect(clear.aired?.advertised == clear.links.localId, "the clear one still airs its id")
        // The clear one hears the new tag: its key or the announcement names it, so nobody dials.
        let (byKey, byClaim) = (clear.links.aliasCounters.resolvedByKey, clear.links.aliasCounters.resolvedByClaim)
        BlindWriterPairTests.hearEachOther(blinding, clear, for: 40_000)
        #expect(clear.radio.dials.isEmpty)
        #expect(blinding.radio.dials.count == 1)
        #expect(blinding.links.neighbors.count == 1 && clear.links.neighbors.count == 1)
        if contact {
            #expect(clear.links.aliasCounters.resolvedByKey > byKey, "its key names the new tag too")
        } else {
            #expect(clear.links.aliasCounters.resolvedByClaim > byClaim, "the announcement made the new tag the link's claim")
        }
        #expect(!namesATag(blinding.log, tags))
        #expect(!namesATag(clear.log, tags))
    }

    /// A blinding iPhone that has not heard the clear one (its payload unread, say) leaves the dial to the clear one's head
    /// start, the 12 s dwell and 12 s more: the clear one dials the tag, and the blinding one, which has not sighted it,
    /// admits it whatever the order.
    @Test(arguments: [true, false])
    func aClearIPhoneDialsABlindingOneItHearsAloneAfterItsHeadStart(contact: Bool) throws {
        let (blinding, clear) = try Self.pair(blindingAbove: false, contact: contact)
        let heard = try #require(blinding.sightingOfItsPayload(at: "addr-blinding"))
        _ = clear.hear(heard, for: 22_000)
        #expect(clear.radio.dials.isEmpty, "inside the head start")
        _ = clear.hear(heard, for: 6000)
        let dial = try #require(clear.radio.dials.last)
        #expect(dial.address == RadioAddress("addr-blinding"))
        #expect(clear.log.all.contains { $0.contains("link head start over for") })
        _ = RigPipe.dial(clear, dial.channel, to: blinding, on: ChannelID(91))
        #expect(clear.links.neighbors.map(\.nodeId) == [blinding.links.localId])
        #expect(blinding.links.neighbors.map(\.nodeId) == [clear.links.localId])
        #expect(blinding.links.linksProven == 1 && clear.links.linksProven == 1)
        #expect(blinding.links.writerCounters.refusedLegacy == 0)
        #expect(!namesATag(clear.log, [blinding.airedTag].compactMap(\.self)))
    }

    /// One of the two in the background with no link: it seeks, hears the other at the front (its UUID in the main advert),
    /// and dials on one sighting whatever the order (ADR 2026-10.mueg). The one at the front cannot hear it, its UUID in the
    /// overflow area, so it has not sighted the dialer and admits it.
    @Test(arguments: [true, false], [true, false])
    func aSeekingIPhoneInTheBackgroundDialsTheOtherAndIsAdmitted(blindingInBackground: Bool, contact: Bool) throws {
        let (blinding, clear) = try Self.pair(
            blindingAbove: false, contact: contact, blindingInBackground: blindingInBackground, clearInBackground: !blindingInBackground)
        let (seeker, front) = blindingInBackground ? (blinding, clear) : (clear, blinding)
        let heard = try #require(front.sightingOfItsPayload(at: "addr-front"))
        _ = seeker.handle(.sighted(heard))
        let dial = try #require(seeker.radio.dials.last, "seeking dials on one sighting")
        #expect(dial.address == RadioAddress("addr-front"))
        _ = RigPipe.dial(seeker, dial.channel, to: front, on: ChannelID(92))
        #expect(seeker.links.neighbors.map(\.nodeId) == [front.links.localId])
        #expect(front.links.neighbors.map(\.nodeId) == [seeker.links.localId])
        #expect(blinding.links.linksProven == 1 && clear.links.linksProven == 1)
        #expect(front.radio.dials.isEmpty)
        #expect(!namesATag(clear.log, [blinding.airedTag].compactMap(\.self)))
        #expect(!namesATag(blinding.log, [blinding.airedTag].compactMap(\.self)))
    }
}
