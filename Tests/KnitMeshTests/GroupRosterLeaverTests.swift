import KnitCrypto
import KnitStore
import KnitWire
import Testing

@testable import KnitMesh

/// A sender who is not a current member on the roster their frame leaves us with changes neither the group's name nor its
/// photo (knit-ios #62, knit-next #363): the frame is reconciled as if it carried neither, and rejoining by their own newer
/// frame is the way back to both.
@Suite struct GroupRosterLeaverTests {
    private typealias Verdict = GroupRoster.Verdict

    private let alice = TestPeer(seed: 1).nodeId
    private let bob = TestPeer(seed: 2).nodeId
    private let carol = TestPeer(seed: 3).nodeId

    private let heldPhoto = BlobHash(of: [1, 1, 1])
    private let carolsPhoto = BlobHash(of: [3, 3, 3])

    /// Bob's group with us, Carol having left at 50, named "Hikers" at 20 and showing `heldPhoto`, decided at 20.
    private var pinned: GroupRecord {
        GroupRecord(
            id: GroupId.derive([bob, alice, carol].map(\.string)),
            name: "Hikers",
            createdBy: bob.string,
            createdAt: 10,
            nameUpdatedAt: 20,
            photoHash: heldPhoto.string,
            photoUpdatedAt: 20,
            photoShownHash: heldPhoto,
            roster: [GroupMember(nodeId: bob.string), GroupMember(nodeId: alice.string)]
                + [GroupMember(nodeId: carol.string, departed: true, leftAt: 50)]
        )
    }

    /// A frame for the pinned group listing `members` and `departed`, naming "Carol's" and `carolsPhoto` at `photoClock`.
    private func frame(_ members: [NodeId], departed: [NodeId] = [], photoClock: Int64) -> GroupInfo {
        GroupInfo(
            id: pinned.id,
            name: "Carol's",
            members: members.map(\.string),
            createdBy: bob.string,
            photoHash: carolsPhoto.string,
            photoUpdatedAt: photoClock,
            departed: departed.isEmpty ? nil : departed.map(\.string)
        )
    }

    private func reconcile(
        _ info: GroupInfo, from sender: NodeId, at sentAt: Int64, existing: GroupRecord?, keepsTies: Bool = false
    ) -> Verdict {
        GroupRoster(me: alice, maxClock: .max, keepsTies: keepsTies).reconcile(info, from: sender, at: sentAt, existing: existing)
    }

    /// What an accepted verdict holds.
    private struct Accepted {
        let group: GroupRecord
        let notices: [MessageRecord]
        let decidedPhoto: BlobHash?
    }

    private func accepted(_ verdict: Verdict) throws -> Accepted {
        guard case .accepted(let group, let notices, let decidedPhoto) = verdict else {
            Issue.record("expected an accepted roster, got \(verdict)")
            throw GroupRosterLeaverTestError.notAccepted
        }
        return Accepted(group: group, notices: notices, decidedPhoto: decidedPhoto)
    }

    /// The name, the photo and their clocks as `pinned` holds them.
    private func keepsNameAndPhoto(_ group: GroupRecord) -> Bool {
        group.name == "Hikers" && group.nameUpdatedAt == 20 && group.photoHash == heldPhoto.string && group.photoUpdatedAt == 20
            && group.photoShownHash == heldPhoto
    }

    @Test func aLeaversFrameListingThemAsDepartedChangesNeitherNameNorPhoto() throws {
        for keepsTies in [false, true] {
            let info = frame([bob, alice], departed: [carol], photoClock: 60)
            let verdict = try accepted(reconcile(info, from: carol, at: 60, existing: pinned, keepsTies: keepsTies))
            #expect(keepsNameAndPhoto(verdict.group), "keepsTies: \(keepsTies)")
            #expect(verdict.notices.isEmpty && verdict.decidedPhoto == nil, "keepsTies: \(keepsTies)")
            #expect(verdict.group.departed == [carol.string])
        }
    }

    /// Listed as a member but stamped before the leave, the frame does not rejoin them, so it is a leaver's frame still.
    @Test func aLeaversFrameFromBeforeTheLeaveChangesNeitherNameNorPhoto() throws {
        let info = frame([bob, carol, alice], photoClock: 45)
        let verdict = try accepted(reconcile(info, from: carol, at: 40, existing: pinned))
        #expect(keepsNameAndPhoto(verdict.group))
        #expect(verdict.notices.isEmpty && verdict.decidedPhoto == nil)
        #expect(verdict.group.departed == [carol.string])
    }

    @Test func aFrameThatRejoinsItsSenderTakesItsNameAndPhoto() throws {
        let info = frame([bob, carol, alice], photoClock: 60)
        let verdict = try accepted(reconcile(info, from: carol, at: 60, existing: pinned))
        #expect(verdict.group.name == "Carol's" && verdict.group.nameUpdatedAt == 60)
        #expect(verdict.group.photoHash == carolsPhoto.string && verdict.group.photoUpdatedAt == 60 && verdict.decidedPhoto == carolsPhoto)
        #expect(verdict.group.photoShownHash == heldPhoto, "shown only once its bytes land")
        #expect(verdict.group.departed.isEmpty)
        #expect(
            verdict.notices == [
                StatusNotices.groupRenamed(pinned.id, by: carol, to: "Carol's", at: 60),
                StatusNotices.groupPhotoChanged(pinned.id, by: carol, to: carolsPhoto, at: 60),
                StatusNotices.memberRejoined(pinned.id, member: carol, at: 60),
            ])
    }

    /// The photo a member set before leaving is anyone's to re-assert: a current member's frame naming it is taken.
    @Test func aCurrentMemberCanReassertTheLeaversPhoto() throws {
        let info = frame([bob, alice], departed: [carol], photoClock: 30)
        let verdict = try accepted(reconcile(info, from: bob, at: 60, existing: pinned))
        #expect(verdict.group.photoHash == carolsPhoto.string && verdict.group.photoUpdatedAt == 30 && verdict.decidedPhoto == carolsPhoto)
        #expect(verdict.group.name == "Carol's")
        #expect(verdict.notices.map(\.senderId) == [bob, bob], "renamed and changed by Bob")
    }

    /// At first sight we have heard no leave: the frame's own `departed` list plays no part, so its sender is current.
    @Test func aFirstSightHearsItsSenderWhateverTheFrameListsThemAs() throws {
        let info = frame([bob, alice], departed: [carol], photoClock: 60)
        let verdict = try accepted(reconcile(info, from: carol, at: 60, existing: nil))
        #expect(verdict.group.name == "Carol's" && verdict.group.photoHash == carolsPhoto.string && verdict.decidedPhoto == carolsPhoto)
    }
}

private enum GroupRosterLeaverTestError: Error {
    case notAccepted
}
