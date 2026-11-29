public import KnitCrypto
public import KnitMesh
public import KnitWire

// Accepting people: a request, a verify and Add contact (ADR 2026-10.tpr5), apart from the class only to keep its body
// inside the lint's length. Each reads the voice notes of the thread it accepts, which nothing read until then (ADR
// 2026-11.9847).
extension AppSession {
    /// Accepts a message request, and takes back the requests notification once none waits.
    public func accept(_ conversationId: String) async {
        await mesh.accept(conversationId)
        revision += 1
        syncBadge()
        await withdrawRequestsIfNoneWait()
        await describeVoice(in: conversationId)
    }

    /// Marks a peer verified, or not.
    public func setVerified(_ peer: NodeId, _ verified: Bool) async {
        await mesh.setVerified(peer, verified)
        revision += 1
        // Verifying a stranger accepts their DM, which leaves the requests for the list.
        syncBadge()
        if verified {
            await describeVoice(in: peer.string)
        }
    }

    /// Marks `peer` verified from a scan of their code that matched on their profile, and sends them a request to add us
    /// back (ADR 2026-11.a25p): a verify accepts their DM, as ``setVerified(_:_:)`` does.
    public func verifyFromScan(_ peer: NodeId) async {
        await mesh.verifyFromScan(peer)
        revision += 1
        syncBadge()
        await withdrawRequestsIfNoneWait()
        await describeVoice(in: peer.string)
    }

    /// Dismisses `peer`'s request to be added back (ADR 2026-11.a25p): it leaves Requests, and the same add never raises it
    /// again. Nothing is sent, and they are not blocked. Takes back the requests notification once none waits.
    public func dismissContactRequest(_ peer: NodeId) async {
        await mesh.dismissContactRequest(peer)
        revision += 1
        await withdrawRequestsIfNoneWait()
    }

    /// Takes back the requests notification once no request waits.
    func withdrawRequestsIfNoneWait() async {
        if threads().requests.isEmpty {
            await notifier?.withdraw(threadId: NotificationPolicy.requestsThread)
        }
    }

    /// Adds the person a contact link or a scanned code names (ADR 2026-10.tpr5), and sends them a request to add us back
    /// (ADR 2026-11.a25p). A link accepts their conversation and a scan verifies them, either of which leaves the requests
    /// for the list, and takes back the requests notification once none waits.
    public func addContact(_ card: ContactCard.Card, from source: ContactSource, unblock: Bool) async -> ContactAdded {
        let added = await mesh.addContact(card, from: source, unblock: unblock)
        revision += 1
        syncBadge()
        await withdrawRequestsIfNoneWait()
        if case .added(let person) = added {
            await describeVoice(in: person.string)
        }
        return added
    }

    /// Our contact link, signed now, or `nil` when it could not be.
    public func ownContactLink() async -> ContactCard.Links? {
        await mesh.ownContactLink()
    }
}
