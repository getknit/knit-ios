import KnitWire

/// The ✓✓ ids whose sealed receipt was declined, kept per author until a session the author holds exists
/// (`heldTicks`, knit-next `MeshManager.kt:4374-4400` at `989abec66`, its ADR 2026-10.x9fa and `927eeba98`): a re-ack sealed
/// as an answer only (``RatchetSessions/sealAnswer(to:prekey:plaintext:aad:now:v3:ridesOwnFirstContact:)``) that found no
/// session, or our own reset still unanswered. Without the hold, a decline with the session answered only later lost the
/// sealed ✓✓ for good; a cleartext one in its place would purge the DM from every carrier and is never sent.
///
/// The engine flushes an author's ids, as one answer, once an open from that author commits while the scope generation
/// moved (Kotlin's `rootChanges`: our init answered, a replacement or race adopted), and every author's at every heal
/// (`flushHeldReactions`, `MeshManager.kt:2322`, `:4362-4372`); any sealed receipt or tick that covers an id releases it
/// (`releaseHeldTicks`, `:4402-4412`). In memory, as Kotlin's is: a process that dies first loses the hold, and the next
/// copy of the DM that reaches the exists-gate asks again. At most ``maxPerAuthor`` ids per author, the oldest going first
/// (`MAX_HELD_TICKS`, `:8094-8095`), and at most ``maxTotal`` across every author, this port's own bound (Kotlin's bounds
/// per author only): past it the author holding the most loses its oldest id, ties going to the author whose newest id is
/// newest, as the reopen guard's `makeRoom` picks its sender, so many authors' holds never grow without end and one
/// author's run never evicts another's while it holds the most. Ids compare by their bytes (ADR 2026-09.jc2x), authors by
/// their canonical id.
internal struct HeldTicks: Sendable {
    /// The most ids held per author (`MAX_HELD_TICKS`).
    static let maxPerAuthor = 64
    /// The most ids held across every author: this port's own.
    static let maxTotal = 4096

    /// One id held: the key it compares by, the id, and its place in the order holds were taken.
    private struct Entry: Sendable {
        let key: ExactKey
        let id: String
        let sequence: Int
    }

    /// Per author, the ids held, oldest first.
    private var held: [NodeId: [Entry]] = [:]
    private var total = 0
    private var nextSequence = 0

    /// The authors with an id held, in node id order.
    var authors: [NodeId] {
        held.keys.sorted()
    }

    /// How many ids are held across every author.
    var count: Int { total }

    /// How many ids are held for `author`.
    func count(for author: NodeId) -> Int {
        held[author]?.count ?? 0
    }

    /// Holds `ids` for `author`, after any already held, an id held already keeping its place; past ``maxPerAuthor`` the
    /// author's oldest go (`holdDeclinedTicks`), and past ``maxTotal`` the oldest of the author holding the most.
    mutating func hold(_ ids: [String], for author: NodeId) {
        var list = held[author] ?? []
        for id in ids where !list.contains(where: { $0.key == ExactKey(id) }) {
            list.append(Entry(key: ExactKey(id), id: id, sequence: nextSequence))
            nextSequence += 1
        }
        if list.count > Self.maxPerAuthor {
            list.removeFirst(list.count - Self.maxPerAuthor)
        }
        set(list, for: author)
        while total > Self.maxTotal {
            makeRoom()
        }
    }

    /// Drops `ids` from `author`'s hold: a receipt or tick covering them was just sealed and sent (`releaseHeldTicks`).
    mutating func release(_ ids: [String], for author: NodeId) {
        guard var list = held[author] else {
            return
        }
        let gone = Set(ids.map(ExactKey.init))
        list.removeAll { gone.contains($0.key) }
        set(list, for: author)
    }

    /// Takes `author`'s held ids, oldest first, leaving none (`flushHeldTicks`' detach): the flush holds again what it could
    /// not settle.
    mutating func take(for author: NodeId) -> [String] {
        let list = held[author] ?? []
        set([], for: author)
        return list.map(\.id)
    }

    /// `author`'s hold replaced by `list`, the total kept.
    private mutating func set(_ list: [Entry], for author: NodeId) {
        total += list.count - (held[author]?.count ?? 0)
        held[author] = list.isEmpty ? nil : list
    }

    /// Drops the oldest id of the author holding the most, ties going to the author whose newest id is newest.
    private mutating func makeRoom() {
        let holders = held.compactMap { author, list in list.last.map { (author: author, list: list, newest: $0.sequence) } }
        if let victim = holders.max(by: { ($0.list.count, $0.newest) < ($1.list.count, $1.newest) }) {
            set(Array(victim.list.dropFirst()), for: victim.author)
        }
    }
}
