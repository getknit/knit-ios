---
id: "2026-11.6rgb"
slug: a-shared-location-is-a
title: "A shared location is a geo: token in the words, as on Android"
date: 2026-11-29
topics: [messages, ui, privacy, interop]
---

# ADR 2026-11.6rgb — A shared location is a geo: token in the words, as on Android

Status: Accepted (2026-11-29); the send half's debug-only gate superseded by ADR 2026-11.j45a (2026-11-30), which ships it
in every build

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
- **P3, the send half** (a debug build, 2026-11-30), ports Android's composer (`ChatViewModel.kt:2467-2686`). No
  position, `CLLocation` or body reaches a log line, an error or a crash text. A device trial of it launches Knit with
  `-demoLocation` and runs on that fixed point, never a real fix.
  - **The entry point.** A ⋯ menu in the thread's toolbar holds Send Your Location while the composer shows and holds
    no location. The first use on an install opens a disclosure: what goes out, when Knit reads it, and who sees it.
    In a DM or a group that is the chat's members, end-to-end encrypted. In Nearby it is everyone in Bluetooth range,
    unencrypted. Phones keep a room post and carry it for 6 hours, a LoRa board carries it farther, and its signature
    ties it to the sender. Continue sets `AppPreferences.locationConsented` and goes on to the grant. Not now sets
    nothing. Nearby's yes is its own, `locationRoomConsented`, and covers DMs and groups. A yes given in a DM or a group
    never stands for Nearby, which reaches further (security-reviewer, 2026-11-30). Android keeps one answer for both.
  - **The rules** (`LocationFixPolicy`, `LocationFix`) are Android's: good enough at 8 m, a 60 s window, a cached
    reading only if it is 0 to 120 s old, and between two readings, one newer by more than 10 s wins. A reading's
    radius rounds up and saturates as `GeoPoint`'s does. Neither type prints a coordinate.
  - **The composer** (`LocationComposer`, one per `ChatModel`) checks Location Services first, since with them off iOS
    reads Knit's grant as refused. Then it asks for the grant once, seeds from a fresh cached reading, and listens
    until a reading is good enough or the window closes. A refusal stages nothing and offers Settings.
    - Leaving the thread or Knit freezes a window under way, and coming back opens a fresh one. A tile waiting on
      Location Services looks again on the way back from Settings, which Android misses.
    - It is the only reader of `LocationSource.readings()`, and it notes state names alone, never a position.
    - A staged location belongs to its thread, so it never follows the user into another chat.
  - **Sending.** Send before a first reading sends nothing and says so, and the draft stays. Otherwise `AppSession.send`
    takes the position, and `GeoUri.body` lays the words out first and the token on a line of its own. The words are cut
    so the token fits under 2,000 units. A location alone is the token.
  - **The source** (`DeviceLocation`) asks with `requestWhenInUseAuthorization`. It reads under a `CLServiceSession`
    that lasts only while the composer listens, through `CLLocationUpdate.liveUpdates()`. Reduced accuracy is
    Android's coarse grant. There is no `CLBackgroundActivitySession`, Always key or background mode. It logs only
    CoreLocation's error codes. `CrashRedactor` takes a `geo:` token, a coordinate pair or a labelled coordinate out of
    a crash text.
  - **The release gate** follows link previews (ADR 2026-11.hcvg), not the plan's `#if DEBUG` in `KnitAppCore`, which
    ADR 2026-10.8cy5 keeps free of build conditions. The session takes a `LocationSharing` bundle that only a debug
    build hands it (`AppEnvironment.locationSharing`). `DeviceLocation` and `DemoLocation` compile into a debug build
    alone, and so does the disclosure's defaults key. `NSLocationWhenInUseUsageDescription` sits in `App/project.yml`'s
    Debug configuration, in `Copy.System.locationUsage`'s words. `check.sh release` fails a build that holds the key,
    the composition's log line, the defaults key, `requestWhenInUseAuthorization` or `CLServiceSession`. On 2026-11-30
    all four strings were in the Debug build's `Knit.debug.dylib`, and the key in its Info.plist, and none was in the
    Release `Knit`. The sample
    chats get no location. `App/PrivacyInfo.xcprivacy` is unchanged: a location goes phone to phone and is never
    collected (ADR 2026-10.8cy5). That needs another look if a relay or bridge the project runs ever carries room posts.
  - **`-demoLocation`** reads Android's public demo point, good to 5 m, in place of the phone's, for the UI tests and
    a device trial. No test sends the lab's position. A demo offers Send Your Location only under it, so the demo's
    scenes and the store's screenshots show no ⋯ menu the store build lacks. A debug build's live launch always
    offers it.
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
    and the audit. Under `-demoLocation` it walks the send too: the menu, Nearby's disclosure (audited), the staged
    location (audited) and the card the send draws.
  - For P3, `LocationFixPolicyTests` ports `LocationFixPolicyTest.kt`. `LocationComposerTests` and
    `ChatLocationSendingTests` port Android's composer cases against a fake source, and add the iPhone's: Location
    Services before the grant, the return from Settings, a location bound to its thread, and no coordinate in what the
    composer notes. `GeoUriBodyTests`, `LocationLinesStagedTests`, `CopyTests` (the Debug key) and
    `CrashRedactorTests` (a place) cover the rest.
  - The device trial (2026-11-30, the lab iPhone on a debug build of P2 and a Pixel 7, on Android's demo points, never a
    fix): a Pixel's location drew as a card in a DM, a group and Nearby, and the chat list and a notification named it.
    Quotes verified both ways, and a tap opened Maps on "Shared Location" at the sent point. Thirteen crafted and
    ART-only bodies arrived byte for byte, Knit stayed up, and the two phones agreed on every card and every line.
  - The P3 device trial (2026-11-30, the lab iPhone on a debug build of P3 launched with `-demoLocation`, and the same
    Pixel 7) sent nine times: in a DM, a group and Nearby, each a location alone, with words, and with a pasted
    2,000-unit draft. Every body reached the Pixel byte for byte. A long one kept 1,970 units of the draft, a line feed
    and the token, 2,000 in all. The Pixel drew each as a card at 37.421998, -122.084000, accurate to 5 m.
    - The DM showed the chat's disclosure. After that yes, Nearby asked again in its own words, Not now staged nothing,
      and the next tap asked again.
    - Knit never reached CoreLocation: no prompt, no location arrow, no CoreLocation line in its process and no
      authorization request from `locationd`. Its 21,000 log lines held no coordinate and no `geo:` token.
    - Not checked on a device: `DeviceLocation` itself, meaning its prompt and the arrow clearing when the window closes
      or Knit leaves, since a trial of it needs a location the Mac simulates and leaves Knit holding a grant. Also
      unchecked: a Nearby yes standing for a DM, which needs an install with neither answer.
