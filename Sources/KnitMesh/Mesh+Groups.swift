public import KnitStore

// A group's photo (ADR 2026-11.ra3t), apart so `Mesh` stays inside the lint's length.
extension Mesh {
    /// Sets a group's photo and floods the change (``MeshEngine/setGroupPhoto(_:jpeg:)``).
    @discardableResult
    public func setGroupPhoto(_ groupId: String, jpeg: [UInt8]) -> GroupRecord? {
        defer { settle() }
        return engine.setGroupPhoto(groupId, jpeg: jpeg)
    }
}
