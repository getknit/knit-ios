import KnitStore
import KnitWire

extension MeshEngine {
    /// What the start does with what custody kept before the restart, once, after its sweep: remembers the cleartext
    /// receipts it holds (``seedEarlyReceipts()``), then classifies its group rows for the rounds' third tier.
    func resumeCustody() {
        seedEarlyReceipts()
        classifyCustody()
    }

    /// Seeds custody's early-receipt memo from the cleartext receipts custody holds live at start, read in a store unit of
    /// its own (P8d, ``CustodySync/seedEarlyReceipts(_:now:)``), after the start's sweep, so a receipt that expired while
    /// we were down seeds nothing. It reads the index, as ``classifyCustody()`` does, then the receipts' own frames alone,
    /// at most custody's frame quota of them: no other frame is read whole. A unit that fails seeds nothing and logs the
    /// kind alone: the node then admits as a cold launch did before this rule, and a DM a clear ✓✓ purged may come back
    /// once.
    func seedEarlyReceipts() {
        let wall = clock.wallMilliseconds()
        let read = stores.transactor.atomically { () -> [CarriedFrame]? in
            stores.custody.liveIndex(now: wall).filter { $0.type == .receipt }.compactMap { stores.custody.frame($0.id, now: wall) }
        }
        guard case .committed(let receipts) = read else {
            log.log(.warning, "custody receipts unreadable at start: no early receipt seeded")
            return
        }
        custody.seedEarlyReceipts(receipts, now: wall)
    }
}
