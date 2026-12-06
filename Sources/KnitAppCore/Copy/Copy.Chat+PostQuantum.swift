import Foundation

extension Copy.Chat {
    /// A DM's post-quantum root (ADR 2026-12.w2fp, the `pqxdh` contract): on once both phones carry it and every iPhone
    /// among them runs iOS 26 or later, with the boundary named once: an earlier iOS keeps today's encryption.
    public static var encryptionPostQuantum: String {
        NSLocalizedString(
            "chat.encryption.post-quantum",
            bundle: .main,
            value: """
                A future version of Knit will switch this chat to post-quantum keys once both phones are up to date and \
                every iPhone among them runs iOS 26 or later. From then on, someone who records it can't read it later \
                with a quantum computer. An iPhone on an earlier iOS will keep today's encryption.
                """,
            comment: """
                Encryption sheet: a future version switches a DM between up-to-date phones to post-quantum keys, except \
                where an iPhone runs an iOS before 26
                """
        )
    }
}
