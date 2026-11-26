import KnitCrypto
import KnitMesh
import KnitStore
import KnitWire

// What a line carries, its voice note above all, apart from `DemoSeed.swift` only to keep that enum under the lint's length.
extension DemoSeed {
    /// What `line` carries: its photo or its voice note, kept in the blob store, or one on its way or still owed, whose
    /// bytes nobody keeps.
    static func attachment(
        of line: DemoCast.Line,
        snapshots: [DemoSnapshot: [UInt8]],
        sound: (DemoCast.Voice) -> [UInt8]?,
        in stores: MeshStores,
        at now: Int64
    ) -> MessageAttachment? {
        if let voice = line.voice {
            return note(voice, of: line, bytes: sound(voice), in: stores, at: now)
        }
        guard line.arriving != nil else {
            return photo(line.photo.flatMap { snapshots[$0] }, in: stores, at: now)
        }
        return MessageAttachment(hash: arrivingHash(of: line.id), mime: "image/jpeg")
    }

    /// What a line carrying `voice` carries: `bytes`, kept in the blob store, or a note whose bytes nobody keeps, on its
    /// way or owed (knit-next ADR 034). Without the bytes, as on Linux, a held note carries nothing.
    static func note(
        _ voice: DemoCast.Voice, of line: DemoCast.Line, bytes: [UInt8]?, in stores: MeshStores, at now: Int64
    ) -> MessageAttachment? {
        switch voice {
        case .held, .spoken:
            bytes.map { bytes in
                let hash = BlobHash(of: bytes)
                stores.blobs.insert(bytes, hash: hash, mime: VoiceAudio.mime, storedAt: now)
                return MessageAttachment(hash: hash, mime: VoiceAudio.mime)
            }
        case .owed:
            MessageAttachment(hash: arrivingHash(of: line.id), mime: VoiceAudio.mime)
        }
    }

    /// The bytes a note of `voice` holds: `clip` for the demo's, what `speech` makes for a sample's, and none for one owed.
    static func sound(
        clip: [UInt8]?, speech: @escaping (DemoSpeech) -> [UInt8]?
    ) -> (DemoCast.Voice) -> [UInt8]? {
        { voice in
            switch voice {
            case .held:
                clip
            case .spoken(let spoken):
                speech(spoken)
            case .owed:
                nil
            }
        }
    }
}
