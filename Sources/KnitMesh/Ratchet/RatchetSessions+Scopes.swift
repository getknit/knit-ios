public import KnitCrypto
import KnitStore
public import KnitWire

extension RatchetSessions {
    /// One peer's DM scopes (`ExportedRoots`, knit-next `RatchetSessions.kt:1033-1042` at `989abec66`), as scope keys
    /// rather than roots: the session's live scope, the scope of the root it replaced while that root drains, and, while our
    /// own reset waits for its answer over that root, the reset's init.
    ///
    /// It prints which scopes it holds and nothing of the peer or the init, and reflects nothing, as ``ScopeKeys`` and the
    /// plane's own scope do: no log line puts a node id beside a scope or a reset's ephemeral.
    public struct DMScopes: Sendable, CustomStringConvertible, CustomDebugStringConvertible, CustomReflectable {
        /// The peer.
        public let peerId: NodeId
        /// The scope of the session's root: pulled, and refilled with what the frame-set rule admits.
        public let live: ScopeKeys
        /// The scope of the session's previous root, while it drains (C-3.1-2): pulled, and refilled with nothing but our
        /// own unanswered reset (C-3.1-3, C-3.1-5). `nil` when there is none, or its drain ended.
        public let retiring: ScopeKeys?
        /// When ``retiring``'s drain ends (`prevRootExpiresAt`, our clock), `nil` with no retiring scope: the spool plane
        /// reads the table again then (ADR 2026-11.adrq, P4a).
        public var retiringUntil: Int64?
        /// The public ephemeral of our own reset's X3DH init, still unanswered, over the root ``retiring`` derives from
        /// (``RatchetSessions/pendingResetInit(_:)``, knit-next ADR 2026-10.j67x's rule 1), on both scopes; `nil` for every
        /// other session. Public: every header of the session carries it. It names the one frame of ours the retiring
        /// scope takes, the reset itself, toward the peer still on the replaced root (`Scope.resetInit`, knit-next
        /// `ScopeFrames.kt:30-35`).
        public var pendingResetInit: [UInt8]?

        public var description: String {
            "DMScopes(live\(retiring == nil ? "" : ", retiring")\(pendingResetInit == nil ? "" : ", reset pending"))"
        }

        public var debugDescription: String { description }

        /// Nothing: neither the peer, the keys nor the init is reflected.
        public var customMirror: Mirror { Mirror(self, children: [:]) }
    }

    /// The DM scopes of every session that exports one, read in a unit of its own (`exportedRoots`,
    /// `RatchetSessions.kt:977-989`, and the scope table's `dmScopes`, knit-next `ScopeRegistry.kt:192-208` at `989abec66`;
    /// ADR 2026-11.adrq). Each scope's id and keys are derived here, from the root through
    /// ``RatchetCrypto/exportRoot(_:)`` and our id and the peer's, so no root, `pairwiseRoot` or ratchet state leaves this
    /// facade; the spool plane gets scope keys alone, and our pending reset's public ephemeral.
    ///
    /// A session exports once it is confirmed, or while it is our own reset waiting for its answer over a root it replaced
    /// (``exports(_:)``, spec C-3.1-4). The retiring scope is the `prevRoot` a resolution or our reset kept, while
    /// `prevRootExpiresAt` is past `now`, our clock: the stamp is ours too. Our pending reset exports only beside the root
    /// it replaced: once that drain closes it is any other unconfirmed initiation, and the peer has no entry at all, not even
    /// the live scope, until the answer (`ScopeRegistry.kt:200-203`). While it drains, both scopes carry the reset's init
    /// (`:205-206`).
    ///
    /// `nil` when a store could not be read, and when asked inside a caller's unit. A caller reads `nil` as "no change"
    /// and keeps the scopes it holds; it never reads it as "no scopes", which would drop every subscription on a
    /// passing store error.
    public func dmScopes(now: Int64) -> [DMScopes]? {
        let ours = identity.nodeId
        let unit = transactor.atomically { () -> [DMScopes]? in
            store.sessionPeerIds().compactMap { peer -> DMScopes? in
                guard let record = store.session(peer), Self.exports(record) else {
                    return nil
                }
                let session = RatchetRecords.session(record)
                let pending = Self.pendingResetInit(session)
                let prevRoot = session.prevRoot.flatMap { session.prevRootExpiresAt > now ? $0 : nil }
                if pending != nil, prevRoot == nil {
                    return nil
                }
                let retiring = prevRoot.map { Self.dmScope(of: $0, ours, peer) }
                return DMScopes(
                    peerId: peer,
                    live: Self.dmScope(of: session.root, ours, peer),
                    retiring: retiring,
                    retiringUntil: retiring == nil ? nil : session.prevRootExpiresAt,
                    pendingResetInit: pending
                )
            }
        }
        guard case .committed(let scopes) = unit else {
            return nil
        }
        return scopes
    }

    /// Whether the spool may derive scopes from `session` (`exports`, `RatchetSessions.kt:1099` at `989abec66`): a
    /// confirmed session, or our own reset waiting for its answer over a root it replaced (``pendingResetInit(_:)``,
    /// knit-next ADR 2026-10.j67x's rule 1, on the rules 2 and 3 it stands on, ADR 2026-10.5sk9's P9a amendment). Every
    /// other unconfirmed session, our first-contact init among them, exports nothing: the pair may still be resolving a
    /// race. Nothing else gates it: two phones meet only in a scope both derive.
    static func exports(_ session: RatchetSessionRecord) -> Bool {
        session.confirmed || pendingResetInit(RatchetRecords.session(session)) != nil
    }

    /// A root's DM scope with `peer`.
    private static func dmScope(of root: [UInt8], _ ours: NodeId, _ peer: NodeId) -> ScopeKeys {
        ScopeCrypto.dmScope(pairwiseRoot: RatchetCrypto.exportRoot(root), ours, peer)
    }
}
