---
id: "2026-11.6rgb"
slug: a-shared-location-is-a
title: "A shared location is a geo: token in the words, as on Android"
date: 2026-11-29
topics: [messages, ui, privacy, interop]
---

# ADR 2026-11.6rgb — A shared location is a geo: token in the words, as on Android

Status: Accepted (2026-11-29)

**Context:** Knit for Android lets a user send their position into a chat (knit-next `267b29f5e`, its ADR 2026-09.tss4).
The location files are the same at the pin, `f018bc8ce`, and at knit-next's HEAD on 2026-11-29.

- **The carrier is the words.** The position is an RFC 5870 `geo:` token, `geo:37.421998,-122.084000;u=12`, on the
  last line of the ordinary body. No `MessageContent` field, attachment, capability bit or schema column carries it,
  and nothing is fetched. A build that predates it shows a line of text.
- **There is no map.** The card shows the coordinates and the radius. A tap opens a maps app, and no tile is fetched.
- **Each share is one pin.** There is no live location and no place picker.

The iPhone could not send one. It drew a received one as raw words in the bubble, the chat list, notifications and
reply quotes, a difference ADR 2026-10.mn29 lists. It ported only `GeoUri.strip`, as `GeoTokens`, so the content
filter reads the words without the position (ADR 2026-10.e4kz).

**Decision:** the iPhone reads and writes Android's token, in three phases. The maintainer settled the gate and the
entry point on 2026-11-29: the receive half ships in every build, and the send half stays in debug builds until a
Pixel trial and their approval, as link previews started (ADR 2026-11.hcvg). "Send your location" sits in a ⋯ menu in
the thread's toolbar, as it sits in Android's overflow.

- **P1, the text form** (`Sources/KnitWire/Payload/GeoUri.swift` and its `+Format` and `+Grammar` extensions,
  `GeoPoint.swift`):
  - It ports all of `GeoUri.kt` that this build uses: `label`, `format`, `coordinates`, `parse`, `find`, `strip` and
    `describe`. It lives in KnitWire because the body's text form is cross-platform law, and KnitStore's reply
    quotes need it.
  - `GeoTokens` is gone, and `TextScreening` reads `GeoUri.strip`.
- **ART's rules, not Swift's or the desktop JDK's** (ADR 2026-10.7uyt). `GeoUri.GRAMMAR` runs on ICU there, so the
  token is matched by hand over Unicode scalars, the code points ICU walks.
  - A Swift `Regex` compares grapheme clusters, so `?` with a combining mark after it would stop being `\?`.
  - Tokens split at `TextLimits.isKotlinWhitespace`. The query's `\S` and `describe`'s `\s+` are
    `TextLimits.isJavaRegexWhitespace`. `describe` collapses before it trims, as Android does, which differs from
    `normalizeSingleLine` on U+0085.
  - `lines()` cuts at CRLF, LF and CR. The 96-unit cap counts UTF-16 units.
  - The altitude takes any `Nd` digit, as ICU's `\d` does, since nothing reads it as a number. The coordinates and the
    radius take ASCII digits only, since Kotlin's `toDoubleOrNull` refuses others and the token with them.
  - The case-insensitive literals fold as ICU folds them, so `ſ` (U+017F) stands for `s` in `crs=wgs84`.
  - A radius past Kotlin's `Int` saturates there, as `Double.toInt()` does. Swift's `Int(_:)` would trap on a peer's
    `;u=` and ninety digits.
- **`format` rounds as Java's `Formatter` does:** half-up on the shortest decimal digits, where `String(format:)`
  rounds the binary value. `5e-7` writes `0.000001`, where `printf` writes `0.000000`. It refuses a coordinate that is
  not a finite number, where Android would write `NaN`.
- **A point prints no coordinates.** `GeoPoint`'s `description`, `debugDescription` and mirror are redacted, so a log
  line, an error or a crash text that interpolates one leaks no place.
- **P2, the receive half** (every build), as the security reviewer's design pass revised the plan on 2026-11-29:
  - **The row.** A thread's row carries the location `GeoUri.find` reads (`ChatMessage.position`). The bubble shows
    `shownBody`, the words without the token. Its links, its mentions and the link card's match are measured on those
    words, as Android's `annotateMessageBody(shownBody, …)` is. So none lands on text the reader can't see, and a link
    inside a token's query is no link. Copy takes the body whole.
  - **The card** (`Sources/Knit/Location/`) shows the coordinates and the radius the sender's phone gave. It draws no
    map and fetches nothing, and it hides with the words: one verdict, one reveal, as on Android.
    - A tap opens Maps on a pin named "Shared Location", never the sender's name, since Maps keeps a history that iCloud
      syncs. It asks for no directions. Android names the pin for the sender.
    - When Maps doesn't open, an alert offers to copy the coordinates. Android copies them unasked.
    - Copy writes to this iPhone's clipboard alone, for ten minutes, and so does the bubble's Copy for a body that
      carries a location.
  - **The lines.** Every line that names a message names a location "📍 Location": the chat list, a notification
    (`AttachmentKind.line`), the quote a reply carries (`MessageReply.quoting`) and the engine's rebuilt one
    (`MeshConfiguration.positionLabel`, which knit-peer leaves at Android's English label). The receiver's quote line
    names one too.
  - **MapKit and CoreLocation** stay in `Sources/Knit/Location/`, which `seam_location` enforces.
- **P3, the send half** (a debug build), follows the same plan and is recorded here as it lands. No position,
  `CLLocation` or body reaches a log line, an error or a crash text, and device trials run on a simulated point, never a
  real fix.
- **The alternatives:**
  - **A wire field or an attachment.** Android chose text so an older build shows a line and LoRa carries the position
    in the frame. A field here would break the wire for both.
  - **A Swift `Regex`.** It walks grapheme clusters, as the ART rules above say.
  - **A static map.** It would fetch tiles from Apple and tell Apple the place, and Android draws none.

**Consequences / limits:**

- **Rounding.** Java's digits are `Double.toString`'s, which before JDK 19 could be one digit longer than Swift's
  shortest. On an exact tie the sixth decimal can then differ by one. That is cosmetic, since both sides parse twelve
  decimals.
- **Digits.** The altitude's `Nd` set is Swift's Unicode version, not ART's ICU, so a digit block newer than one of them
  reads differently.
- **The ART-only cases** are a Nd altitude, `ſ` in `crs`, a combining mark after `?` and U+0085 inside the query.
  `GeoUriTests` holds this port's answers. A Pixel 7 trial on 2026-11-30 (Knit for Android 2.13.0-alpha.1, Android 17)
  gave ART's, and they match: for each of these cases, the crafted shapes and a non-BMP altitude digit, Android drew a
  card where this port does and described the body to the same line, character for character. There is no residue.
- **`describe` is not idempotent under Kotlin's own rules:** `x\u{85}geo:1,2` has no token, and collapses into one.
  Nothing should assert otherwise.
- **The guards:**
  - `GeoUriTests` ports every case of knit-next's `GeoUriTest.kt`, and adds the ART cases, the radius trap and the
    redaction.
  - `FuzzGeoUri`: nothing traps, `strip` is idempotent, a position `find` sees is removed and named, and a formatted
    point parses back within rounding.
  - `WordFilterTests` and `TextScreeningTests` keep the filter reading the words without the position.
  - `ChatLocationTests`: the card's row, offsets on the shown words, a link in a query, the lines, a claimed quote, and
    a query's words on no surface, for seven crafted token shapes in a DM and the room. `MessageReplyTests+Locations`
    and `MeshEngineQuoteCheckTests` name a quoted location before the cut, by the reader's label.
  - `MeshEngineLocationTests`: the same crafted shapes reach the room, a DM and a group as sent, without a trap, and a
    quote the engine rebuilds from one names it and holds none of the token.
  - `KnitUITests+Location` walks the `location` demo scene: two cards, a lit mention, no token or query link on screen,
    and the audit.
  - The device trial (2026-11-30, the lab iPhone on a debug build of P2 and a Pixel 7, on Android's demo points, never a
    fix): a Pixel's location drew as a card in a DM, a group and Nearby, and the chat list and a notification named it.
    Quotes verified both ways, and a tap opened Maps on "Shared Location" at the sent point. Thirteen crafted and
    ART-only bodies arrived byte for byte, Knit stayed up, and the two phones agreed on every card and every line.
