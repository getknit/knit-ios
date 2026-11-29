public import KnitCrypto
public import KnitWire

extension Mesh {
    /// Pins a contact card's key, from a link or a scanned code (``MeshEngine/addContact(_:from:unblock:)``, ADR
    /// 2026-10.tpr5).
    public func addContact(_ card: ContactCard.Card, from source: ContactSource, unblock: Bool) -> ContactAdded {
        let added = engine.addContact(card, from: source, unblock: unblock)
        spool.markTableDirty()
        settle()
        return added
    }

    /// Marks `peer` verified from a code the user scanned on their profile, and sends them the request to add us back as an
    /// add does (``MeshEngine/verifyFromScan(_:)``, ADR 2026-11.a25p).
    public func verifyFromScan(_ peer: NodeId) {
        engine.verifyFromScan(peer)
        spool.markTableDirty()
        settle()
    }

    /// Dismisses `peer`'s contact request, so the intro that raised it never raises it again
    /// (``MeshEngine/dismissContactRequest(_:)``, ADR 2026-11.a25p).
    public func dismissContactRequest(_ peer: NodeId) {
        engine.dismissContactRequest(peer)
        spool.markTableDirty()
        settle()
    }

    /// Our own contact card, signed now (``MeshEngine/ownContactLink()``).
    public func ownContactLink() -> ContactCard.Links? {
        engine.ownContactLink()
    }
}
