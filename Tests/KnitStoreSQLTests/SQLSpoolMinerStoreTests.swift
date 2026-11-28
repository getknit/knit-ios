import Foundation
import GRDB
import KnitStore
import KnitTestSupport
import KnitWire
import Testing

@testable import KnitStoreSQL

/// What only the database shows of the miner's store (ADR 2026-11.adrq, G6a); the rules both stores share are
/// `SpoolMinerStoreTests`'. The engine's empty key reads back empty, a key is its raw bytes, and a row's statements fail
/// the unit they run in.
@Suite struct SQLSpoolMinerStoreTests {
    @Test func everyKeyIsItsRawBytesAndTheEnginesIsEmpty() throws {
        let database = try KnitDatabase.inMemory(failures: recordFailure)
        let store = SQLSpoolMinerStore(database)
        let peer = fixtureNodeId(5)
        store.charge(.engine, 1, wallHour: 7)
        store.charge(.relay(3), 2, wallHour: 7)
        store.charge(.peer(peer), 3, wallHour: 7)
        let rows = try database.writer.read { db in
            try Row.fetchAll(db, sql: "SELECT share, key, typeof(key) AS kind FROM spool_miner_spend ORDER BY share")
                .map { (share: $0["share"] as Int64, key: [UInt8]($0["key"] as Data), kind: $0["kind"] as String) }
        }
        #expect(rows.map(\.kind) == ["blob", "blob", "blob"])
        #expect(rows.map(\.key) == [[], [0, 0, 0, 0, 0, 0, 0, 3], peer.bytes])
        #expect(store.spendRows().map(\.key) == [[], [0, 0, 0, 0, 0, 0, 0, 3], peer.bytes])
    }

    @Test func aRowNoBuildWritesReadsBackAsStoredForTheLoadToJudge() throws {
        let database = try KnitDatabase.inMemory(failures: recordFailure)
        try database.writer.write { db in
            try db.execute(sql: "INSERT INTO spool_miner_spend (share, key, hour, spent) VALUES (9, x'0102', 5, -3)")
            try db.execute(sql: "INSERT INTO spool_miner_stamps (scope, day, counter) VALUES (x'01', 4, 12)")
            try db.execute(sql: "INSERT INTO spool_miner_reached (scope, day, bits, counter) VALUES (x'01', 4, 99, 0)")
        }
        let store = SQLSpoolMinerStore(database)
        #expect(store.spendRows() == [SpoolMinerSpendRow(code: 9, key: [1, 2], hour: 5, spent: -3)])
        #expect(store.stampRows() == [SpoolMinerStampRow(scope: [1], day: 4, counter: 12, bits: nil, exhaustedBits: nil, reached: [99: 0])])
        store.dropSpend(code: 9, key: [1, 2], hour: 5)
        store.dropStamps(scope: [1], day: 4)
        let left = try database.writer.read { db in
            try Int.fetchOne(
                db,
                sql: """
                    SELECT (SELECT count(*) FROM spool_miner_spend) + (SELECT count(*) FROM spool_miner_stamps)
                        + (SELECT count(*) FROM spool_miner_reached)
                    """
            )
        }
        #expect(left == 0)
    }

    @Test func aReadThatFailsInsideAUnitFailsTheUnit() throws {
        let failures = Failures()
        let database = try KnitDatabase.inMemory(failures: failures.record)
        let store = SQLSpoolMinerStore(database)
        store.charge(.engine, 4, wallHour: 1)
        try database.writer.write { db in
            try db.execute(sql: "DROP TABLE spool_miner_reached")
        }
        let outcome = database.atomically { () -> [SpoolMinerStampRow]? in
            store.charge(.engine, 6, wallHour: 1)
            return store.stampRows()
        }
        #expect(outcome == .failed, "an unreadable table never reads as an empty cache")
        #expect(store.spendRows() == [SpoolMinerSpendRow(code: 0, key: [], hour: 1, spent: 4)], "the unit's charge went with it")
        #expect(failures.count == 1)
    }
}
