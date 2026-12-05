/// Whether this platform can run ML-KEM-1024 and ML-DSA-87 at all (the `pqxdh` contract, §2; ADR 2026-12.w2fp).
///
/// On Apple platforms swift-crypto's `Crypto` is CryptoKit, whose post-quantum types start at iOS 26 and macOS 26, and
/// nothing else in the dependency tree reaches them below that (w2fp). On Linux, `Crypto` builds them over its vendored
/// BoringSSL and `#available` is always true, so a test injects ``unavailable`` to play an iPhone on iOS 18 to 25.
///
/// The gate is asked before any post-quantum key is built. No type that exists on every OS keeps a CryptoKit
/// post-quantum key: a key is kept as its seed's bytes, and built inside `@available(iOS 26, macOS 26, *)` code, so a
/// stored key never compiles on Linux and fails only on the Mac.
public struct PostQuantumGate: Sendable {
    /// Whether the primitives are there.
    public let isAvailable: @Sendable () -> Bool

    /// A gate that answers `isAvailable`, a test's.
    @preconcurrency
    public init(isAvailable: @escaping @Sendable () -> Bool) {
        self.isAvailable = isAvailable
    }

    /// The OS's own answer: iOS 26 or macOS 26 and later, and always on Linux.
    public static let system = Self { osHasPostQuantum() }

    /// A gate that is always shut: an iPhone on iOS 18 to 25.
    public static let unavailable = Self { false }

    /// Whether this OS has CryptoKit's ML-KEM and ML-DSA.
    static func osHasPostQuantum() -> Bool {
        if #available(iOS 26, macOS 26, *) {
            return true
        }
        return false
    }
}
