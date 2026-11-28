public import KnitCrypto
import KnitStore
import KnitWire

/// One group's spool scopes (`GroupScopeRoots`, knit-next `mesh/MeshManager.kt:3380-3400`, and the group half of
/// `ScopeRegistry.groupScopes`, `mesh/spool/ScopeRegistry.kt:241-255`, at `989abec66`; `docs/SPOOL_PROTOCOL.md` §3.3), as
/// scope keys rather than roots: the scope of the group's live root, and the scope of the lineage it rotated away from
/// while that one drains.
///
/// The value says nothing of its keys or scope ids, nor of the group they belong to: a description that is its type's
/// name, and an empty mirror, so no log line ties a scope to a group.
public struct GroupScopes: Sendable, CustomStringConvertible, CustomDebugStringConvertible, CustomReflectable {
    /// The group, as its id travels.
    public let groupId: String
    /// The scope of the live root: pulled, and refilled with what the group's frame-set rule admits.
    public let live: ScopeKeys
    /// The scope of the retired lineage while it drains (C-3.3-2): pulled, never refilled. `nil` with none, or once its
    /// drain ended.
    public let retiring: ScopeKeys?
    /// When ``retiring``'s drain ends (`prevExpiresAt`, our clock), `nil` with no retiring scope.
    public let retiringUntil: Int64?
    /// The group's effective members, in roster order: the scope's placement reads them.
    public let members: [String]
    /// The founding roster, the members and the departed in roster order (`foundingRoster`, `MeshManager.kt:3424-3425`):
    /// the frame-set rule vets a frame's sender against it, so a departed member's frames from before it left still ride.
    public let foundingRoster: [String]
    /// ``foundingRoster`` by bytes (ADR 2026-09.jc2x).
    private let founders: Set<ExactKey>

    init(groupId: String, live: ScopeKeys, retiring: ScopeKeys?, retiringUntil: Int64?, members: [String], foundingRoster: [String]) {
        self.groupId = groupId
        self.live = live
        self.retiring = retiring
        self.retiringUntil = retiringUntil
        self.members = members
        self.foundingRoster = foundingRoster
        founders = Set(foundingRoster.map(ExactKey.init))
    }

    /// Whether `sender` is on the founding roster, compared by bytes.
    public func founded(by sender: String) -> Bool {
        founders.contains(ExactKey(sender))
    }

    /// The type's name alone.
    public var description: String { "GroupScopes" }
    /// As ``description``.
    public var debugDescription: String { description }
    /// Nothing: neither a key, a scope id nor the group is reflected.
    public var customMirror: Mirror { Mirror(self, children: [], displayStyle: .struct) }

    /// The scopes of every group held and not left that holds a root, read in a unit of its own (`groupScopeRoots`,
    /// `MeshManager.kt:3384-3400`): the live scope from `root` at `version`, and the retiring one from `prevRoot` at
    /// `prevVersion` while `prevExpiresAt` is past `now`, our clock, since the stamp is ours too. A root row for a group
    /// the group store does not hold, or holds as left, derives nothing; so does a stored root that is not 32 bytes, which
    /// the policy never adopts, where Kotlin's HKDF would take any length. Groups come in the group store's order, by the
    /// bytes of their ids.
    ///
    /// `nil` when a store could not be read, and when asked inside a caller's unit: a caller reads `nil` as "no change"
    /// and keeps the scopes it holds, never as "no scopes", which would drop every group's subscription on a passing
    /// store error.
    static func read(groups: any GroupStore, roots: any GroupRootStore, transactor: any StoreTransactor, now: Int64) -> [Self]? {
        let unit = transactor.atomically { () -> [Self]? in
            var held: [ExactKey: GroupRootRecord] = [:]
            for row in roots.all() where row.root != nil {
                held[ExactKey(row.groupId)] = row
            }
            guard !held.isEmpty else {
                return []
            }
            return groups.groups().compactMap { group -> Self? in
                guard !group.hasLeft, let row = held[ExactKey(group.id)], let root = row.root,
                    let liveScope = ScopeCrypto.groupScope(groupRoot: root, groupId: group.id, rootVersion: row.version)
                else {
                    return nil
                }
                let retiringScope = row.prevRoot.flatMap { prevRoot in
                    row.prevExpiresAt > now
                        ? ScopeCrypto.groupScope(groupRoot: prevRoot, groupId: group.id, rootVersion: row.prevVersion) : nil
                }
                return Self(
                    groupId: group.id,
                    live: liveScope,
                    retiring: retiringScope,
                    retiringUntil: retiringScope == nil ? nil : row.prevExpiresAt,
                    members: group.members,
                    foundingRoster: group.roster.map(\.nodeId)
                )
            }
        }
        guard case .committed(let scopes) = unit else {
            return nil
        }
        return scopes
    }
}

extension MeshEngine {
    /// The group scopes of every group held, not left and holding a root (``GroupScopes/read(groups:roots:transactor:now:)``),
    /// derived here so no root leaves this facade: the spool plane gets scope keys alone. `nil` when a store could not be
    /// read, which keeps the plane's table as it stands.
    public func groupScopes(now: Int64) -> [GroupScopes]? {
        GroupScopes.read(groups: stores.groups, roots: stores.groupRoots, transactor: stores.transactor, now: now)
    }
}
