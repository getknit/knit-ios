public import KnitCrypto
import KnitStore

/// Whether this build's post-quantum is on (the `pqxdh` contract, §2, revision 1), decided once per engine, in its `init`,
/// from inputs the engine supplies: the OS gate, the ratchet's switch, post-quantum's own switch, what the identity's item
/// says it published, and whether this phone has pinned any peer's ML-DSA key, read from its store in a unit.
///
/// - **Off** whenever the gate is shut or the node keeps no prekeys, and with either switch off while nothing was published
///   or pinned: `CAP_PQ` rides only beside the ratchet's bits, so post-quantum on implies the ratchet on.
/// - **On** with both switches on.
/// - **Kept on** with either switch off, once this identity has published a `pqkeys` frame or pinned a peer's ML-DSA key:
///   peers hold its pin and lock, and would seal v4 to a phone that cannot open it. The engine logs one line, and keeps
///   its ratchet on whatever the ratchet's switch says (``keepsRatchetOn``).
/// - **Undecided** when either input could not be read and nothing above decided: never taken for off, so nothing is
///   chosen classical-only on that basis, and the ratchet stays on too, since peers may have locked us.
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

    /// Whether the engine runs its ratchet whatever the ratchet's switch says: in every mode but ``off``. Post-quantum on
    /// implies the ratchet on, a kept mode cannot be turned off, and an undecided one may be a phone peers have locked,
    /// whose DMs would otherwise go as v1 or wait (contract §2 and §8; ADR 2026-12.w2fp).
    public var keepsRatchetOn: Bool { !isOff }

    /// The mode for these inputs. `published` is the ring's ``PrekeyRing/pqPublished``, or `nil` for a node that keeps no
    /// prekeys; `pinned` is whether any peer's ML-DSA key is pinned. What was published or pinned is read before the
    /// ratchet's switch, so turning the ratchet off cannot turn post-quantum off once peers may hold its pin.
    public static func decide(
        gateOpen: Bool,
        ratchet: Bool,
        switchOn: Bool,
        published: PrekeyRing.PqPublished?,
        pinned: PinnedKeys
    ) -> Self {
        guard gateOpen, let published else {
            return .off
        }
        if switchOn, ratchet {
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
    /// Whether this build's post-quantum is on (``PostQuantumMode``), decided once, in `init`.
    var postQuantum: PostQuantumMode { postQuantumState.mode }

    /// The mode for `configuration`, `ring` and the pins `stores` holds, and the configuration the engine keeps: the ratchet
    /// on in every mode but off (``PostQuantumMode/keepsRatchetOn``). Run in `init` before the configuration is kept, the
    /// pins read in the outermost unit, so nothing reads the ratchet's switch before a kept or undecided mode has turned it
    /// on (the `pqxdh` contract, §2; ADR 2026-12.w2fp).
    static func decidePostQuantum(
        _ configuration: MeshConfiguration, ring: PrekeyRing?, stores: MeshStores, log: any KnitLog
    ) -> (mode: PostQuantumMode, configuration: MeshConfiguration) {
        let mode = postQuantumMode(configuration, ring: ring, pinned: pinnedPostQuantumKeys(in: stores), log: log)
        var effective = configuration
        effective.ratchet = configuration.ratchet || mode.keepsRatchetOn
        return (mode, effective)
    }

    /// Whether `stores` holds any peer's ML-DSA key pinned, read in a unit of its own: a unit that does not commit is
    /// ``PostQuantumMode/PinnedKeys/unreadable``, never none. Read in the engine's `init`, the outermost unit, before
    /// anything reads the mode.
    static func pinnedPostQuantumKeys(in stores: MeshStores) -> PostQuantumMode.PinnedKeys {
        // swiftlint:disable:next discouraged_optional_boolean - a unit's body answers nil to abandon; this one never does
        let read = stores.transactor.atomically { () -> Bool? in stores.peers.holdsPostQuantumPin() }
        guard case .committed(let held) = read else {
            return .unreadable
        }
        return held ? .held : .noneHeld
    }

    /// The mode for `configuration`, `ring` as it loaded and `pinned`, logging the one line the contract asks for when
    /// post-quantum stays on with a switch off, or cannot be decided: a version at most, never a key.
    static func postQuantumMode(
        _ configuration: MeshConfiguration, ring: PrekeyRing?, pinned: PostQuantumMode.PinnedKeys, log: any KnitLog
    ) -> PostQuantumMode {
        let mode = PostQuantumMode.decide(
            gateOpen: configuration.postQuantumGate.isAvailable(),
            ratchet: configuration.ratchet,
            switchOn: configuration.postQuantum,
            published: ring?.pqPublished,
            pinned: pinned
        )
        switch mode {
        case .kept(.published(let version)):
            log.log(.info, "mesh keeps post-quantum on: this identity published pqkeys version \(version)")
        case .kept(.pinned):
            log.log(.info, "mesh keeps post-quantum on: a peer's post-quantum key is pinned")
        case .undecided:
            log.log(.warning, "mesh could not read whether post-quantum must stay on; it is neither on nor off, and the ratchet stays on")
        case .on, .off:
            break
        }
        return mode
    }
}
