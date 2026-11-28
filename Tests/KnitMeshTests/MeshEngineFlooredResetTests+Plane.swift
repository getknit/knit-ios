import KnitStore
import Testing

@testable import KnitMesh

// The plane a floored reset's backlog records (knit-next ADR 2026-10.e42d; ADR 2026-11.adrq, G4), here so
// `MeshEngineFlooredResetTests` stays inside the lint's length.

extension MeshEngineFlooredResetTests {
    /// The backlog the re-open delivers comes out of our own custody, which keeps no plane: each follow-up records unknown,
    /// though each first came off a link. Kotlin's replays record nearby; neither paints a globe.
    @Test func aFlooredResetsBacklogRecordsUnknown() throws {
        let shape = try floored()
        let dms = try followUps(shape)
        #expect(dms.allSatisfy { shape.fixture.stores.messages.message($0) == nil }, "the follow-ups wait on the reset we hold")
        clock(shape, at: 10 * Self.second + Self.minute)
        shape.fixture.engine.reopenFlooredResets()
        for id in dms {
            let row = try #require(shape.fixture.stores.messages.message(id), "the backlog delivered \(id)")
            #expect(row.receivedVia == .unknown)
        }
    }
}
