import KnitWire

/// Arbitrary text as a message body that may carry a shared location (`GeoUri`, knit-next `GeoUri.kt`), which every phone
/// that receives the message reads before it draws anything. Nothing traps, a radius included. `strip` is idempotent: what
/// it removes leaves only punctuation behind, which cannot spell a token. A body where `find` sees a position loses it to
/// `strip` and names it in `describe`. Sixteen leading bytes, read as two numbers, format into a token that parses back
/// within the half-unit Java's rounding allows. `describe` is not idempotent under Kotlin's own rules (`x\u{85}geo:1,2`
/// collapses into a token), so nothing asserts it.
@_cdecl("LLVMFuzzerTestOneInput")
public func fuzzGeoUri(_ data: UnsafePointer<UInt8>, _ count: Int) -> CInt {
    let bytes = Array(unsafe UnsafeBufferPointer(start: data, count: count))
    if let text = String(validating: bytes, as: UTF8.self) {
        _ = GeoUri.parse(text)
        let found = GeoUri.find(text)
        let stripped = GeoUri.strip(text)
        precondition(GeoUri.strip(stripped).unicodeScalars.elementsEqual(stripped.unicodeScalars), "strip is not idempotent")
        let marker = "\u{E000}"
        let described = GeoUri.describe(text, label: marker)
        if found != nil {
            precondition(!stripped.unicodeScalars.elementsEqual(text.unicodeScalars), "a position strip left in place")
            precondition(described.unicodeScalars.contains("\u{E000}"), "a position describe did not name")
        }
    }
    roundTrip(bytes)
    return 0
}

/// The bytes a latitude and a longitude take, and the radius after them.
private let numberWidth = MemoryLayout<UInt64>.size
private let pointWidth = MemoryLayout<(UInt64, UInt64)>.size
private let radiusWidth = MemoryLayout<UInt32>.size
/// How far a latitude and a longitude reach once clamped.
private let latitudeLimit = 90.0
private let longitudeLimit = 180.0
/// Java rounds the sixth decimal half-up, so a coordinate moves by at most half a unit there, plus the binary's slack.
private let rounding = 5.0001e-7

/// The first sixteen bytes as a latitude and a longitude, and the next four as a radius, through `format` and `parse`.
private func roundTrip(_ bytes: [UInt8]) {
    guard bytes.count >= pointWidth else {
        return
    }
    let number = { (offset: Int) in
        Double(bitPattern: unsafe bytes.withUnsafeBytes { unsafe $0.loadUnaligned(fromByteOffset: offset, as: UInt64.self) })
    }
    let radius =
        bytes.count >= pointWidth + radiusWidth
        ? Int(unsafe bytes.withUnsafeBytes { unsafe $0.loadUnaligned(fromByteOffset: pointWidth, as: Int32.self) }) : nil
    let point = GeoPoint(latitude: number(0), longitude: number(numberWidth), accuracyMetres: radius)
    guard let token = GeoUri.format(point) else {
        precondition(!point.latitude.isFinite || !point.longitude.isFinite, "a finite point did not format")
        return
    }
    guard let back = GeoUri.parse(token) else {
        fatalError("a token format wrote did not parse")
    }
    let latitude = min(max(point.latitude, -latitudeLimit), latitudeLimit)
    let longitude = min(max(point.longitude, -longitudeLimit), longitudeLimit)
    precondition(abs(back.latitude - latitude) <= rounding, "a latitude moved past rounding")
    precondition(abs(back.longitude - longitude) <= rounding, "a longitude moved past rounding")
    precondition(back.accuracyMetres == radius.flatMap { $0 > 0 ? $0 : nil }, "a radius changed on a round trip")
}
