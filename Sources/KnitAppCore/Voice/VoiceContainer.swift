/// The containers a voice note's bytes are opened as, read from the bytes before any of Apple's parsers sees them (ADR
/// 2026-11.9847). A note's bytes are a peer's and are decoded with no tap, on arrival and at launch, so AudioToolbox and
/// `AVAudioPlayer` are handed only what starts as one of these, with the type named, never left to guess among every
/// format they parse. Anything else is a note that doesn't open: no length, no waveform and no sound, as bytes that fail
/// to decode already are.
public enum VoiceContainer: Sendable, Equatable {
    /// AAC in ADTS, as both apps record a note (knit-next ADR 034): the bytes open on an ADTS sync word.
    case adts
    /// An MPEG-4 audio file, as an `.m4a` someone picked on Android: an ISO base media `ftyp` box with an audio brand.
    case mpeg4

    /// An ADTS header's first two bytes: the first, and the second's sync bits and layer, which is always 0.
    private static let syncBytes = 2
    private static let syncHigh: UInt8 = 0xFF
    private static let syncLowAndLayerMask: UInt8 = 0xF6
    private static let syncLowAndLayer: UInt8 = 0xF0
    /// Where an `ftyp` box's type and major brand sit: after its four-byte size.
    private static let boxType = 4..<8
    private static let majorBrand = 8..<12
    private static let ftyp = Array("ftyp".utf8)
    /// The major brands an audio file written as MPEG-4 carries.
    private static let audioBrands: Set<[UInt8]> = Set(["M4A ", "M4B ", "mp41", "mp42", "isom", "iso2"].map { Array($0.utf8) })

    /// The container `bytes` open as, or `nil` for any other.
    public static func of(_ bytes: [UInt8]) -> Self? {
        if bytes.count >= syncBytes, bytes[0] == syncHigh, bytes[1] & syncLowAndLayerMask == syncLowAndLayer {
            return .adts
        }
        if bytes.count >= majorBrand.upperBound, Array(bytes[boxType]) == ftyp, audioBrands.contains(Array(bytes[majorBrand])) {
            return .mpeg4
        }
        return nil
    }
}
