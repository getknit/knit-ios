import KnitCrypto
import KnitTestSupport
import KnitWire
import Testing

@testable import KnitMesh

/// The plan's order over our own pending init toward a peer this phone is ready toward (the `pqxdh` contract, §7, revisions
/// 1 and 37): a superseded prekey, either half, re-roots first; then, inside our own pending classical reset's floor, any
/// cause waits; then a classical init is re-rooted, never marked. And §9's pending classical reset, whatever the
/// previous-root slot holds (revision 37).
@Suite struct RatchetResetPolicyPqTests {
    static let now: Int64 = 1_700_000_000_000
    static let minute = RatchetResetPolicy.resetReplacementMilliseconds

    /// Our pending init: `postQuantum` with `kpkid`, or classical, its reset stamped `resetAt`, established at `establishedAt`.
    private func pending(
        postQuantum: Bool, kpkid: Int? = nil, establishedAt: Int64 = Self.now - 1000, resetAt: Int64 = 0, prevRoot: Bool = false
    ) -> RatchetEngine.SessionState {
        var session = RatchetEngine.SessionState(
            peerId: fixtureNodeId(2),
            confirmed: false,
            weAreInitiator: true,
            root: [UInt8](repeating: 1, count: 32),
            establishedAt: establishedAt,
            initPkid: 1
        )
        session.lastResetSentAt = resetAt
        session.pq = RatchetEngine.PqSession(postQuantum: postQuantum, kpkid: kpkid, kct: postQuantum ? [0] : nil)
        if prevRoot {
            session.prevRoot = [UInt8](repeating: 2, count: 32)
        }
        return session
    }

    private func plan(
        _ held: RatchetEngine.SessionState, cause: RatchetResetPolicy.Cause = .onDemand, readyKpkid: Int?, now: Int64 = Self.now
    ) -> RatchetResetPolicy.Plan {
        RatchetResetPolicy.plan(for: held, prekeyId: 1, now: now, cause: cause, answeredAt: nil, replacedAt: nil, readyKpkid: readyKpkid)
    }

    /// A v4 init naming a KEM prekey the peer no longer pins re-roots, whatever the cause, before after-wipe and before the
    /// mark (Android's `initLeft`); one naming the pinned one is marked as before, and not ready, the KEM half reads nothing.
    @Test func aPendingV4InitOnASupersededKemPrekeyReRoots() {
        let v4 = pending(postQuantum: true, kpkid: 1)
        for cause in [RatchetResetPolicy.Cause.onDemand, .unreadable, .afterWipe] {
            #expect(plan(v4, cause: cause, readyKpkid: 2) == .init(action: .reRoot, decidedBy: .initOnARetiredPrekey), "\(cause)")
        }
        #expect(plan(v4, readyKpkid: 1) == .init(action: .mark, decidedBy: .plainInit))
        #expect(plan(v4, readyKpkid: nil) == .init(action: .mark, decidedBy: .plainInit))
    }

    /// Inside our own pending classical reset's floor, a reset of any cause toward a ready peer waits; past it, the classical
    /// init re-roots. A reset from no session (no previous root) counts the same.
    @Test func insideOurClassicalResetsFloorAResetTowardAReadyPeerWaits() {
        let reset = pending(postQuantum: false, establishedAt: Self.now, resetAt: Self.now)
        for cause in [RatchetResetPolicy.Cause.onDemand, .unreadable, .afterWipe, .pqRoot] {
            let inside = plan(reset, cause: cause, readyKpkid: 1, now: Self.now + Self.minute - 1)
            #expect(inside == .init(action: .decline("our reset is still on its way"), decidedBy: .resetInFlight), "\(cause)")
            let past = plan(reset, cause: cause, readyKpkid: 1, now: Self.now + Self.minute)
            #expect(past == .init(action: .reRoot, decidedBy: .classicalInitTowardReady), "\(cause)")
        }
    }

    /// The superseded prekey is judged before the floor: over a reset whose X25519 prekey moved, the re-root goes at once.
    @Test func aSupersededPrekeyIsJudgedBeforeTheFloor() {
        let reset = pending(postQuantum: false, establishedAt: Self.now, resetAt: Self.now)
        let moved = RatchetResetPolicy.plan(
            for: reset, prekeyId: 2, now: Self.now + 1, cause: .onDemand, answeredAt: nil, replacedAt: nil, readyKpkid: 1)
        #expect(moved == .init(action: .reRoot, decidedBy: .initOnARetiredPrekey))
    }

    /// §9's pending classical reset is any classical pending init of ours whose reset stamp is above 0 and at or after its
    /// `establishedAt`, whatever the previous-root slot holds: a reset from no session, or a restore's mark, both count.
    @Test func aPendingClassicalResetIsReadOffTheStampsAlone() {
        #expect(RatchetResetPolicy.isPendingClassicalReset(pending(postQuantum: false, establishedAt: Self.now, resetAt: Self.now)))
        #expect(RatchetResetPolicy.isPendingClassicalReset(pending(postQuantum: false, establishedAt: Self.now, resetAt: Self.now + 5)))
        #expect(
            RatchetResetPolicy.isPendingClassicalReset(
                pending(postQuantum: false, establishedAt: Self.now, resetAt: Self.now, prevRoot: true)))
        #expect(
            !RatchetResetPolicy.isPendingClassicalReset(pending(postQuantum: false, establishedAt: Self.now, resetAt: 0)), "a plain init")
        #expect(!RatchetResetPolicy.isPendingClassicalReset(pending(postQuantum: false, establishedAt: Self.now, resetAt: Self.now - 1)))
        #expect(
            !RatchetResetPolicy.isPendingClassicalReset(pending(postQuantum: true, kpkid: 1, establishedAt: Self.now, resetAt: Self.now)))
    }
}
