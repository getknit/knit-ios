import KnitMesh

extension ControlLines {
    /// Post-quantum's counts as flat status keys (the `pqxdh` contract, §10): `pqKeysPinned` and `pqPinRefused` under the
    /// names Android's `metricsJson` reports, and this port's door and churn refusals and its checks beside them.
    static func fields(of counts: PostQuantumCounts) -> [String: JSONValue] {
        [
            "pqKeysPinned": .int(Int64(counts.pqKeysPinned)),
            "pqPinRefused": .int(Int64(counts.pqPinRefused)),
            "pqKeysDoorRefused": .int(Int64(counts.pqKeysDoorRefused)),
            "pqKeysChurnRefused": .int(Int64(counts.pqKeysChurnRefused)),
            "pqKeysChecked": .int(Int64(counts.pqKeysChecked)),
        ]
    }
}
