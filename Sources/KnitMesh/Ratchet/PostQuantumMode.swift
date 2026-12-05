public import KnitCrypto

/// Whether this build's post-quantum is on (the `pqxdh` contract, §2, revision 1), decided once per engine, at its first read,
/// from inputs the engine supplies: the OS gate, the ratchet's switch, post-quantum's own switch, what the identity's item
/// says it published, and whether this phone has pinned any peer's ML-DSA key.
///
/// - **Off** whenever the gate is shut, the ratchet's switch is off, or the node keeps no prekeys: `CAP_PQ` rides only
///   beside the ratchet's bits, so post-quantum on implies the ratchet on.
/// - **On** with the switch on.
/// - **Kept on** with the switch off, once this identity has published a `pqkeys` frame or pinned a peer's ML-DSA key:
///   peers hold its pin and lock, and would seal v4 to a phone that cannot open it. The engine logs one line.
/// - **Undecided** with the switch off when either input could not be read: never taken for off, so nothing is chosen
///   classical-only on that basis.
///
/// Phase 1 adds the decision and nothing reads it on air. The engine has no pins to count yet, so it passes
/// ``PinnedKeys/noneHeld`` until phase 2 reads them from its store at start.
public enum PostQuantumMode: Sendable, Equatable {
    /// Post-quantum is off: nothing is minted, published, pinned or sealed post-quantum.
    case off
    /// Post-quantum is on: its switch is on.
    case on
    /// Post-quantum stays on with its switch off, for this reason.
    case kept(KeptReason)
    /// The switch is off, and whether post-quantum must stay on could not be read.
    case undecided

    /// Whether this phone holds any peer's ML-DSA key pinned, as its store answered at start.
    public enum PinnedKeys: Sendable, Equatable {
        /// None is pinned.
        case noneHeld
        /// At least one is pinned.
        case held
        /// The store could not say.
        case unreadable
    }

    /// Why post-quantum stays on with its switch off.
    public enum KeptReason: Sendable, Equatable {
        /// This identity published a `pqkeys` frame at this version.
        case published(Int64)
        /// This phone has pinned a peer's ML-DSA key.
        case pinned
    }

    /// Whether post-quantum is on, kept on included. ``undecided`` is not on; a caller that would choose a classical-only
    /// path checks ``isOff`` instead.
    public var isOn: Bool {
        switch self {
        case .on, .kept:
            true
        case .off, .undecided:
            false
        }
    }

    /// Whether post-quantum is known to be off.
    public var isOff: Bool { self == .off }

    /// The mode for these inputs. `published` is the ring's ``PrekeyRing/pqPublished``, or `nil` for a node that keeps no
    /// prekeys; `pinned` is whether any peer's ML-DSA key is pinned.
    public static func decide(
        gateOpen: Bool,
        ratchet: Bool,
        switchOn: Bool,
        published: PrekeyRing.PqPublished?,
        pinned: PinnedKeys
    ) -> Self {
        guard gateOpen, ratchet, let published else {
            return .off
        }
        if switchOn {
            return .on
        }
        if case .version(let version) = published {
            return .kept(.published(version))
        }
        if pinned == .held {
            return .kept(.pinned)
        }
        if published == .unreadable || pinned == .unreadable {
            return .undecided
        }
        return .off
    }
}

extension MeshEngine {
    /// The mode for `configuration` and `ring` as it loaded, logging the one line the contract asks for when post-quantum
    /// stays on with its switch off, or cannot be decided: a version at most, never a key. No peer's ML-DSA key can be
    /// pinned before phase 2 stores them, so the pins read as none until then.
    static func postQuantumMode(_ configuration: MeshConfiguration, ring: PrekeyRing?, log: any KnitLog) -> PostQuantumMode {
        let mode = PostQuantumMode.decide(
            gateOpen: configuration.postQuantumGate.isAvailable(),
            ratchet: configuration.ratchet,
            switchOn: configuration.postQuantum,
            published: ring?.pqPublished,
            pinned: .noneHeld
        )
        switch mode {
        case .kept(.published(let version)):
            log.log(.info, "mesh keeps post-quantum on: this identity published pqkeys version \(version)")
        case .kept(.pinned):
            log.log(.info, "mesh keeps post-quantum on: a peer's post-quantum key is pinned")
        case .undecided:
            log.log(.warning, "mesh could not read whether post-quantum must stay on; it is neither on nor off")
        case .on, .off:
            break
        }
        return mode
    }
}
