import Foundation

extension Copy.Chat {
    /// A DM's post-quantum root (ADR 2026-12.w2fp, the `pqxdh` contract): on once both phones carry it and every iPhone
    /// among them runs iOS 26 or later, with the boundary named once: an earlier iOS keeps today's encryption.
    public static var encryptionPostQuantum: String {
        NSLocalizedString(
            "chat.encryption.post-quantum",
            bundle: .main,
            value: """
                When both phones are up to date and every iPhone among them runs iOS 26 or later, this chat switches to \
                post-quantum keys, so someone who records it from then on can't read it later with a quantum computer. \
                An iPhone on an earlier iOS keeps today's encryption.
                """,
            comment: """
                Encryption sheet: a DM between up-to-date phones switches to post-quantum keys, except where an iPhone \
                runs an iOS before 26
                """
        )
    }
}
