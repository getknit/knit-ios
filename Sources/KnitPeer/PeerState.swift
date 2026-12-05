import Foundation
public import KnitCrypto
public import KnitStore
import KnitSync
public import KnitWire

/// A peer's state directory: its identity and its ratchet prekeys in `identity` (mode 0600, in a 0700 directory) and
/// its own profile in `profile.json`, including the version and publish stamp. Keeping those two across restarts
/// matters: Android keeps the newest version it saw, so a peer that forgot its version would publish edits nobody took.
///
/// Everything else, custody, peers and messages, lives in memory and starts empty.
public struct PeerState: Sendable {
    /// The directory.
    public let directory: String

    /// The state in `directory`.
    public init(directory: String) {
        self.directory = directory
    }

    /// Where the private keys live.
    public var identity: FileSecretStore {
        FileSecretStore(path: directory + "/identity")
    }

    /// The stored identity, made and kept first if there is none.
    public func loadIdentity() throws(SecretStoreError) -> IdentityKeys.Loaded {
        try IdentityKeys.load(from: identity)
    }

    /// The ratchet prekeys `keys` keeps beside it in `identity`, read without writing anything: load the identity first
    /// (ADR 2026-10.5sk9). Its KEM prekeys are read under `postQuantumGate`, the node's own.
    public func loadPrekeys(for keys: IdentityKeys, postQuantumGate: PostQuantumGate = .system) throws(SecretStoreError) -> PrekeyRing {
        try PrekeyRing.load(for: keys, from: identity, postQuantumGate: postQuantumGate)
    }

    /// Why a start was refused before its node was made.
    public enum StartRefusal: Error, Equatable, CustomStringConvertible {
        /// `--no-ratchet` on an identity that published post-quantum keys, which peers hold pinned and locked (the `pqxdh`
        /// contract, §2), or whose item cannot say whether it did.
        case ratchetOffAfterPublishing
        /// The identity's item could not be read.
        case store(SecretStoreError)

        /// What knit-peer prints as it refuses to start.
        public var description: String {
            switch self {
            case .ratchetOffAfterPublishing:
                "--no-ratchet is refused: this identity published post-quantum keys, and peers hold them pinned"
            case .store(let error):
                "cannot load the prekeys: \(error)"
            }
        }
    }

    /// The prekeys the node runs with: the ring `keys` keeps under `gate`, with the ratchet on, or none. `--no-ratchet` is refused once
    /// the identity published post-quantum keys: knit-peer pins nothing that outlives a run, so what it published decides.
    public func ratchetPrekeys(for keys: IdentityKeys, ratchet: Bool, gate: PostQuantumGate) throws(StartRefusal) -> PrekeyRing? {
        let ring: PrekeyRing
        do {
            ring = try loadPrekeys(for: keys, postQuantumGate: gate)
        } catch {
            throw .store(error)
        }
        guard ratchet || ring.pqPublished == .never else {
            throw .ratchetOffAfterPublishing
        }
        return ratchet ? ring : nil
    }

    /// Keeps `keys` as this peer's identity, and forgets the old identity's profile clocks with it. The name and the
    /// photo stay, the photo still kept in `avatar.jpg`.
    public func replaceIdentity(with keys: IdentityKeys) throws(SecretStoreError) {
        try identity.write(keys.storedForm)
        let profile = profileStore()
        let old = profile.load()
        profile.save(OwnProfile(name: old.name, avatarHash: old.avatarHash))
    }

    /// The own profile, kept in `profile.json`, and the frame it was last published as in `profile-frame`.
    public func profileStore() -> FileOwnProfileStore {
        FileOwnProfileStore(
            path: directory + "/profile.json", framePath: directory + "/profile-frame", pqKeysPath: directory + "/pqkeys-frame")
    }

    /// Our own photo, kept in `avatar.jpg` beside the profile that names it, since the peer's blobs live in memory and
    /// it must still serve the hash `profile.json` advertises after a restart (ADR 2026-10.nh55).
    public var avatarPath: String { directory + "/avatar.jpg" }
}

/// An ``OwnProfileStore`` in one JSON file, rewritten atomically on every save. A file that is missing or does not
/// parse reads as a fresh profile.
///
/// The kept frame (ADR 2026-11.xfcq) lives in a second file, as the wire's own envelope around its signature and signed
/// bytes (``WireEnvelope``), so the bytes are read back as they were written, never through a JSON coder. A file that is
/// missing or does not decode reads as none kept, and one that cannot be read as ``KeptProfileFrame/unreadable``. knit-peer
/// keeps custody in memory, so every start after the first finds the kept frame and no custody row.
public final class FileOwnProfileStore: OwnProfileStore {
    private struct Stored: Codable {
        var name: String
        var status: String
        var openToChat: Bool
        var version: Int64
        var publishedAt: Int64
        /// Absent in a file from before photos, which reads as none.
        var avatarHash: String?
        /// The ratchet prekey the publish carries; absent in a file from before prekeys, or when it carries none.
        var prekeyId: Int?
        /// The capabilities the publish carries; absent in a file from before they were recorded, which a start reads as a
        /// change and publishes again as an edit.
        var capabilities: Int64?
        /// The `pqv` the publish carries; absent in a file from before post-quantum, or when it carries none.
        var pqv: Int64?
    }

    private static let fileMode = 0o600

    /// The file's path.
    public let path: String
    /// The kept frame's file, or `nil` for a store that keeps none on disk and holds it in memory alone.
    public let framePath: String?
    private let cached: Lock<OwnProfile>
    private let frame: Lock<KeptProfileFrame>
    /// Our `pqkeys` frame's file, or `nil` for a store that holds it in memory alone (the `pqxdh` contract, §4).
    public let pqKeysPath: String?
    private let pqKeys = Lock<KeptPqKeys>(.absent)
    /// Whether our `pqkeys` frame waits for its first flood, mirrored by a `.pending` file beside it so a restart keeps it.
    private let pqPending = Lock(false)
    /// Why the last save failed, if it did; the peer logs it.
    public var lastError: String? { failure.withLock { $0 } }
    private let failure = Lock<String?>(nil)

    /// The store at `path`, with its kept frame at `framePath` and our `pqkeys` frame at `pqKeysPath`, each read once now.
    public init(path: String, framePath: String? = nil, pqKeysPath: String? = nil) {
        self.path = path
        self.framePath = framePath
        self.pqKeysPath = pqKeysPath
        frame = Lock(.absent)
        let stored = FileManager.default.contents(atPath: path).flatMap { try? JSONDecoder().decode(Stored.self, from: $0) }
        let profile = stored.map { saved in
            OwnProfile(
                name: saved.name,
                status: saved.status,
                openToChat: saved.openToChat,
                version: saved.version,
                publishedAt: saved.publishedAt,
                avatarHash: saved.avatarHash.flatMap(BlobHash.init),
                prekeyId: saved.prekeyId,
                capabilities: saved.capabilities.map(Capabilities.init(rawValue:)),
                pqv: saved.pqv
            )
        }
        cached = Lock(profile ?? OwnProfile())
        if let framePath {
            let read = readFrame(at: framePath)
            frame.withLock { $0 = read }
        }
        if let pqKeysPath {
            let read = readPqKeys(at: pqKeysPath)
            pqKeys.withLock { $0 = read }
            let pending = FileManager.default.fileExists(atPath: pqKeysPath + Self.pendingSuffix)
            pqPending.withLock { $0 = pending }
        }
    }

    public func load() -> OwnProfile {
        cached.withLock { $0 }
    }

    /// Always the profile held: the file was read once, when the store was made, and one that did not parse is a fresh
    /// profile by design.
    public func loadIfReadable() -> OwnProfile? {
        load()
    }

    public func save(_ profile: OwnProfile) {
        cached.withLock { $0 = profile }
        let stored = Stored(
            name: profile.name,
            status: profile.status,
            openToChat: profile.openToChat,
            version: profile.version,
            publishedAt: profile.publishedAt,
            avatarHash: profile.avatarHash?.string,
            prekeyId: profile.prekeyId,
            capabilities: profile.capabilities?.rawValue,
            pqv: profile.pqv
        )
        do {
            let encoder = JSONEncoder()
            encoder.outputFormatting = [.sortedKeys, .prettyPrinted]
            let url = URL(fileURLWithPath: path)
            try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
            try encoder.encode(stored).write(to: url, options: .atomic)
            try FileManager.default.setAttributes([.posixPermissions: Self.fileMode], ofItemAtPath: path)
            failure.withLock { $0 = nil }
        } catch {
            failure.withLock { $0 = "cannot write \(path): \(error)" }
        }
    }

    /// The kept frame as last read or kept. A file that could not be read is read again at each call until it reads, so a
    /// passing fault does not leave the peer without its frame for the rest of the run.
    public func keptFrame() -> KeptProfileFrame {
        guard let framePath, frame.withLock({ $0 }) == .unreadable else {
            return frame.withLock { $0 }
        }
        let reread = readFrame(at: framePath)
        frame.withLock { $0 = reread }
        return reread
    }

    /// Writes the frame's file atomically, mode 0600, or removes it for `nil`, and only then holds the answer in memory: a
    /// write that failed keeps what the file still holds.
    @discardableResult
    public func keep(_ frame: WireEnvelope?) -> Bool {
        let kept = frame.map { KeptProfileFrame.kept(WireEnvelope(sig: $0.sig, signed: $0.signed)) } ?? .absent
        guard let framePath else {
            self.frame.withLock { $0 = kept }
            return true
        }
        do {
            let url = URL(fileURLWithPath: framePath)
            if case .kept(let wire) = kept {
                try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
                try Data(wire.encoded).write(to: url, options: .atomic)
                try FileManager.default.setAttributes([.posixPermissions: Self.fileMode], ofItemAtPath: framePath)
            } else if FileManager.default.fileExists(atPath: framePath) {
                try FileManager.default.removeItem(at: url)
            }
        } catch {
            failure.withLock { $0 = "cannot write \(framePath): \(error)" }
            return false
        }
        self.frame.withLock { $0 = kept }
        return true
    }

    /// Our `pqkeys` frame as last read or kept. A file that could not be read is read again at each call until it reads.
    public func keptPqKeys() -> KeptPqKeys {
        guard let pqKeysPath, pqKeys.withLock({ $0 }) == .unreadable else {
            return pqKeys.withLock { $0 }
        }
        let reread = readPqKeys(at: pqKeysPath)
        pqKeys.withLock { $0 = reread }
        return reread
    }

    /// Writes our `pqkeys` frame's file atomically, mode 0600, as the wire's own envelope, and only then holds it in memory.
    /// Its version is read back from the frame's own content.
    @discardableResult
    public func keepPqKeys(_ frame: WireEnvelope, version: Int64) -> Bool {
        let wire = WireEnvelope(sig: frame.sig, signed: frame.signed)
        if let pqKeysPath {
            do {
                let url = URL(fileURLWithPath: pqKeysPath)
                try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
                try Data(wire.encoded).write(to: url, options: .atomic)
                try FileManager.default.setAttributes([.posixPermissions: Self.fileMode], ofItemAtPath: pqKeysPath)
                try Data().write(to: URL(fileURLWithPath: pqKeysPath + Self.pendingSuffix), options: .atomic)
            } catch {
                failure.withLock { $0 = "cannot write \(pqKeysPath): \(error)" }
                return false
            }
        }
        pqKeys.withLock { $0 = .kept(wire, version: version) }
        pqPending.withLock { $0 = true }
        return true
    }

    /// The `.pending` file's suffix, beside our `pqkeys` frame's.
    private static let pendingSuffix = ".pending"

    /// Whether our kept `pqkeys` frame waits for its first flood.
    public func pqKeysFloodPending() -> Bool {
        guard case .kept = keptPqKeys() else {
            return false
        }
        return pqPending.withLock { $0 }
    }

    /// Removes the `.pending` file, only while the frame kept is at `version`, and only then clears the flag in memory.
    @discardableResult
    public func clearPqKeysFloodPending(ofVersion version: Int64) -> Bool {
        guard case .kept(_, version) = keptPqKeys() else {
            return false
        }
        if let pqKeysPath, FileManager.default.fileExists(atPath: pqKeysPath + Self.pendingSuffix) {
            do {
                try FileManager.default.removeItem(atPath: pqKeysPath + Self.pendingSuffix)
            } catch {
                failure.withLock { $0 = "cannot write \(pqKeysPath): \(error)" }
                return false
            }
        }
        pqPending.withLock { $0 = false }
        return true
    }

    /// Our `pqkeys` frame in the file at `path`: none when there is no file or it does not decode as one `pqkeys` frame, and
    /// unreadable when the file is there and cannot be read, noted in ``lastError`` by its path alone, as ``readFrame(at:)``
    /// notes it.
    private func readPqKeys(at path: String) -> KeptPqKeys {
        guard FileManager.default.fileExists(atPath: path) else {
            return .absent
        }
        guard let bytes = FileManager.default.contents(atPath: path) else {
            failure.withLock { $0 = "cannot read \(path)" }
            return .unreadable
        }
        guard let wire = try? WireEnvelope(decoding: [UInt8](bytes)), let envelope = try? RelayEnvelope(decoding: wire.signed),
            envelope.type == .pqkeys, let content = try? PqKeysContent(decoding: envelope.payload)
        else {
            return .absent
        }
        return .kept(WireEnvelope(sig: wire.sig, signed: wire.signed), version: content.version)
    }

    /// The frame in the file at `path`: none when there is no file or it does not decode as one envelope. A file that
    /// cannot be read is noted in ``lastError`` by its path alone, never its bytes.
    private func readFrame(at path: String) -> KeptProfileFrame {
        guard FileManager.default.fileExists(atPath: path) else {
            return .absent
        }
        guard let bytes = FileManager.default.contents(atPath: path) else {
            failure.withLock { $0 = "cannot read \(path)" }
            return .unreadable
        }
        return (try? WireEnvelope(decoding: [UInt8](bytes))).map { .kept(WireEnvelope(sig: $0.sig, signed: $0.signed)) } ?? .absent
    }
}

extension FileOwnProfileStore: Checkpointing {
    /// The profile held. Putting it back rewrites the file, and only when a unit changed the profile, so a unit that is
    /// undone leaves the file as it found it. A peer stopped between a unit's save and its undoing keeps the unit's
    /// profile in the file, as it keeps any save.
    public func checkpoint() -> StoreCheckpoint {
        let held = load()
        let kept = keptFrame()
        let keptPq = keptPqKeys()
        return StoreCheckpoint { [self] in
            if keptPqKeys() != keptPq, case .kept(let wire, let version) = keptPq {
                keepPqKeys(wire, version: version)
            }
            if load() != held {
                save(held)
            }
            if keptFrame() != kept {
                switch kept {
                case .kept(let wire):
                    keep(wire)
                case .absent:
                    keep(nil)
                case .unreadable:
                    break
                }
            }
        }
    }
}
