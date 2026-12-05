extension Mesh {
    /// What post-quantum's receive did so far (``MeshEngine/postQuantumCounts``): the pins and refusals both phones report
    /// under one name each (the `pqxdh` contract, §10), and this port's door and churn refusals.
    public var postQuantumCounts: PostQuantumCounts { engine.postQuantumCounts }
}
