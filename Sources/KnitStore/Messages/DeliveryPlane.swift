/// The plane a message's first evidence came by (`DeliveryPlane` in knit-next, `data/message/DeliveryPlane.kt:23-46` at
/// `989abec66`): the copy of someone else's message that first reached this phone, or the receipt that first flipped the
/// tick on one of ours (``MessageRecord/receivedVia``). It names the last hop only: a relay before a radio leaves no mark,
/// so a plane other than ``internet`` is no proof a relay was never involved.
///
/// The codes are Android's, frozen, and stored in `messages.receivedVia`; they never leave this phone. This port writes
/// three of them: ``internet`` for a frame pulled from a spool relay, ``bluetooth`` for one off a link, the port's only
/// radio (knit-next ADR 2026-10.e42d names the radio), and ``unknown`` out of our own custody, which keeps no plane. A code
/// this build does not know reads ``unknown`` (``init(code:)``), so one row a newer build wrote never fails a thread.
public enum DeliveryPlane: Int64, Sendable, CaseIterable {
    /// No plane recorded: a row from before the column, a delivery out of our own custody, or a code this build does not know.
    case unknown = 0
    /// A phone radio, which one not recorded (Android's rows from before ADR 2026-10.e42d).
    case nearby = 1
    /// A spool relay: the frame, or the receipt, was pulled off one.
    case internet = 2
    /// A Bluetooth LE link.
    case bluetooth = 3
    /// Wi-Fi Aware, which this port does not run.
    case wifiAware = 4
    /// A Meshtastic board, which this port does not run.
    case loRa = 5
    /// A contact's direct Internet link (knit-next ADR 2026-10.a5yj), which this port does not run.
    case directLink = 6

    /// The plane stored as `code`, or ``unknown`` for a code this build does not know.
    public init(code: Int64) {
        self = Self(rawValue: code) ?? .unknown
    }
}
