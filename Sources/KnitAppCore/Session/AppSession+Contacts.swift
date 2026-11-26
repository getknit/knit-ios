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
        if threads().requests.isEmpty {
            await notifier?.withdraw(threadId: NotificationPolicy.requestsThread)
        }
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

    /// Adds the person a contact link or a scanned code names (ADR 2026-10.tpr5). A link accepts their conversation, which
    /// leaves the requests for the list, and takes back the requests notification once none waits.
    public func addContact(_ card: ContactCard.Card, from source: ContactSource, unblock: Bool) async -> ContactAdded {
        let added = await mesh.addContact(card, from: source, unblock: unblock)
        revision += 1
        syncBadge()
        if threads().requests.isEmpty {
            await notifier?.withdraw(threadId: NotificationPolicy.requestsThread)
        }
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
