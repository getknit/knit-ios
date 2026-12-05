import KnitMesh

extension ControlLines {
    /// Post-quantum's counts as flat status keys (the `pqxdh` contract, §10): `pqRoots`, `pqKeysPinned` and `pqPinRefused` under the
    /// names Android's `metricsJson` reports, and beside them this port's door and churn refusals, its checks, and its key
    /// recovery's asks, answers and refusals.
    static func fields(of counts: PostQuantumCounts) -> [String: JSONValue] {
        [
            "pqRoots": .int(Int64(counts.pqRoots)),
            "pqDowngradeRefused": .int(Int64(counts.pqDowngradeRefused)),
            "pqReRootsSent": .int(Int64(counts.pqReRootsSent)),
            "pqRosterResetsDeclined": .int(Int64(counts.pqRosterResetsDeclined)),
            "pqKeysPinned": .int(Int64(counts.pqKeysPinned)),
            "pqPinRefused": .int(Int64(counts.pqPinRefused)),
            "pqKeysDoorRefused": .int(Int64(counts.pqKeysDoorRefused)),
            "pqKeysChurnRefused": .int(Int64(counts.pqKeysChurnRefused)),
            "pqKeysChecked": .int(Int64(counts.pqKeysChecked)),
            "pqKeysVersionRefused": .int(Int64(counts.pqKeysVersionRefused)),
            "pqKeysAsked": .int(Int64(counts.pqKeysAsked)),
            "pqKeysServed": .int(Int64(counts.pqKeysServed)),
            "pqKeysAnswersSkipped": .int(Int64(counts.pqKeysAnswersSkipped)),
            "pqKeysWantsRefused": .int(Int64(counts.pqKeysWantsRefused)),
        ]
    }
}
