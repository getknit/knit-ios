import KnitCrypto
import KnitStore
import KnitWire
import Testing

@testable import KnitMesh

/// A group's photo in the roster's rules (ADR 2026-11.ra3t): the shown photo no frame touches, the decided photo a frame
/// moves and reports, and the status line that move earns (`groupPhotoDecision` and the notices after it,
/// `InboundPipeline.kt:3625-3641` and `:3839-3871` at knit-next `f018bc8ce`).
@Suite struct GroupRosterPhotoTests {
    private let alice = TestPeer(seed: 1).nodeId
    private let bob = TestPeer(seed: 2).nodeId
    private let carol = TestPeer(seed: 3).nodeId

    private let first = hash("a")
    private let second = hash("b")
    private let shown = hash("c")

    private static func hash(_ digit: Character) -> BlobHash {
        BlobHash(String(repeating: digit, count: BlobHash.length)) ?? .empty
    }

    /// The group Bob, Carol and Alice share, as we hold it, with the photo `photo` decided at `clock` and `shown` drawn.
    private func held(photo: BlobHash? = nil, clock: Int64? = nil, shown: BlobHash? = nil) -> GroupRecord {
        let members = [bob, carol, alice].map(\.string)
        return GroupRecord(
            id: GroupId.derive(members),
            createdBy: bob.string,
            createdAt: 10,
            photoHash: photo?.string,
            photoUpdatedAt: clock,
            photoShownHash: shown,
            roster: members.map { GroupMember(nodeId: $0) }
        )
    }

    /// The roster's frame carrying `photo` at `clock`.
    private func frame(photo: String?, clock: Int64?) -> GroupInfo {
        let members = [bob, carol, alice].map(\.string)
        return GroupInfo(id: GroupId.derive(members), members: members, createdBy: bob.string, photoHash: photo, photoUpdatedAt: clock)
    }

    private func reconcile(
        _ info: GroupInfo, from sender: NodeId, at sentAt: Int64 = 500, existing: GroupRecord?, keepsTies: Bool = false
    ) throws -> Accepted {
        let verdict = GroupRoster(me: alice, maxClock: .max, keepsTies: keepsTies).reconcile(
            info, from: sender, at: sentAt, existing: existing)
        guard case .accepted(let group, let notices, let decided) = verdict else {
            Issue.record("expected an accepted roster, got \(verdict)")
            throw PhotoTestError.notAccepted
        }
        return Accepted(group: group, notices: notices, decided: decided)
    }

    /// What ``reconcile(_:from:at:existing:keepsTies:)`` accepted.
    private struct Accepted {
        let group: GroupRecord
        let notices: [MessageRecord]
        let decided: BlobHash?
    }

    private func photoLines(_ notices: [MessageRecord]) -> [MessageRecord] {
        notices.filter { $0.kind == .groupPhoto }
    }

    @Test func noFrameLiveOrReplayedMovesOrWipesTheShownPhoto() throws {
        let pinned = held(photo: first, clock: 100, shown: shown)
        for keepsTies in [false, true] {
            for info in [frame(photo: nil, clock: nil), frame(photo: second.string, clock: 200), frame(photo: first.string, clock: 100)] {
                let group = try reconcile(info, from: bob, existing: pinned, keepsTies: keepsTies).group
                #expect(group.photoShownHash == shown, "keepsTies \(keepsTies), \(String(describing: info.photoHash))")
            }
        }
        let fresh = try reconcile(frame(photo: second.string, clock: 200), from: bob, existing: nil).group
        #expect(fresh.photoShownHash == nil, "a first sight shows nothing: the bytes are not here")
    }

    @Test func aMoveOfTheDecidedPhotoIsReportedAtFirstSightToo() throws {
        let fresh = try reconcile(frame(photo: first.string, clock: 100), from: bob, existing: nil)
        #expect(fresh.group.photoHash == first.string && fresh.decided == first)
        #expect(photoLines(fresh.notices).isEmpty && fresh.notices.map(\.kind) == [.groupCreated], "never a line at first sight")
        let pinned = held(photo: first, clock: 100)
        #expect(try reconcile(frame(photo: second.string, clock: 200), from: bob, existing: pinned).decided == second)
        #expect(try reconcile(frame(photo: first.string, clock: 300), from: bob, existing: pinned).decided == nil, "re-asserted")
        #expect(try reconcile(frame(photo: second.string, clock: 99), from: bob, existing: pinned).decided == nil, "older")
        #expect(try reconcile(frame(photo: nil, clock: nil), from: bob, existing: pinned).decided == nil)
        let garbled = try reconcile(frame(photo: "not hex", clock: 200), from: bob, existing: pinned)
        #expect(garbled.group.photoHash == "not hex" && garbled.decided == nil, "decided and repeated, never reported")
    }

    @Test func anyDecidedChangeOfAHeldRowWritesOneLineAtTheFramesClock() throws {
        let bare = held()
        let fromNone = try reconcile(frame(photo: first.string, clock: 100), from: carol, at: 700, existing: bare).notices
        let line = StatusNotices.groupPhotoChanged(bare.id, by: carol, to: first, at: 700)
        #expect(photoLines(fromNone) == [line], "none to a photo, credited to the sender, at sentAt and not the photo's clock")
        let pinned = held(photo: first, clock: 100)
        let replaced = try reconcile(frame(photo: second.string, clock: 200), from: bob, at: 800, existing: pinned).notices
        #expect(photoLines(replaced) == [StatusNotices.groupPhotoChanged(pinned.id, by: bob, to: second, at: 800)])
        #expect(photoLines(replaced).first?.id == "gphoto:\(pinned.id):\(second)")
    }

    @Test func noLineForTheSamePhotoAHashThatIsNotOneOrOurOwnFrame() throws {
        let pinned = held(photo: first, clock: 100)
        #expect(photoLines(try reconcile(frame(photo: first.string, clock: 900), from: bob, existing: pinned).notices).isEmpty)
        let garbled = try reconcile(frame(photo: "NOT-HEX", clock: 200), from: bob, existing: pinned)
        #expect(garbled.group.photoHash == "NOT-HEX" && photoLines(garbled.notices).isEmpty)
        let upper = first.string.uppercased()
        #expect(photoLines(try reconcile(frame(photo: upper, clock: 200), from: bob, existing: pinned).notices).isEmpty)
        let ours = try reconcile(frame(photo: second.string, clock: 200), from: alice, existing: pinned)
        #expect(ours.group.photoHash == second.string && ours.decided == second)
        #expect(ours.notices.isEmpty, "a line credited to us would make the thread read as ours")
    }

    /// A replay's tie keeps the row (phase P7a), so a photo taken at its first verdict writes no second line when its frame
    /// comes again from our custody.
    @Test func aReplayOfAPhotoAlreadyTakenWritesNoLine() throws {
        let bare = held()
        let info = frame(photo: first.string, clock: 100)
        let taken = try reconcile(info, from: bob, existing: bare)
        #expect(photoLines(taken.notices).count == 1)
        let replayed = try reconcile(info, from: bob, existing: taken.group, keepsTies: true)
        #expect(replayed.group == taken.group && replayed.notices.isEmpty && replayed.decided == nil)
    }
}

private enum PhotoTestError: Error {
    case notAccepted
}
