---
id: "2026-11.j45a"
slug: link-previews-and-sending-a
title: "Link previews and sending a location ship in the store build"
date: 2026-11-30
topics: [store, privacy, network, ui]
---

# ADR 2026-11.j45a — Link previews and sending a location ship in the store build

Status: Accepted (2026-11-30)

**Context:** two features were built "in debug builds until approved".

- **Link previews** (ADR 2026-11.hcvg): the sender's phone fetches a link's page and picture and sends a card. The
  receive half drew Android's cards, and the send half fetched with the setting on. A release build drew no card,
  showed no setting and signed `0x1C015F`.
- **Sending a location** (ADR 2026-11.6rgb, P3): the thread's ⋯ menu stages the phone's position as a `geo:` token.
  The receive half has shipped since 2026-11-29. A release build had no menu, no CoreLocation code and no location key.

Both passed their Pixel trials in debug builds. The blinded advert writer (ADR 2026-11.prsp) was the third
debug-only feature the maintainer weighed. It stays debug-only, for the reasons below.

**Decision:** the maintainer approved link previews and sending a location for the store on 2026-11-30. Every build
hands the session both, with the choices below. The gates open as voice notes' did (ADR 2026-11.9847).

- **Location.**
  - `AppEnvironment.locationSharing` returns the bundle in every build. Its log line is gone, and with it `check.sh
    release`'s marker.
  - `DeviceLocation` compiles in every build. `DemoLocation`, the fixed point under `-demoLocation`, stays debug-only, and
    the factory picks it inside `#if DEBUG`.
  - `NSLocationWhenInUseUsageDescription` moves from `App/project.yml`'s Debug configuration to `App/Info.plist`, in
    `Copy.System.locationUsage`'s words. `CopyTests` holds the two equal, and fails if `project.yml` sets the key again.
  - The two disclosure answers are kept as `locationConsented` and `locationRoomConsented` in every build. Debug builds
    kept them under `debug.location.consented…`, which the release gate greps for. Nothing reads the old keys, so a
    debug install sees the disclosure once more. Debug and Release are separate apps, so a store install never had
    them.
- **Link previews.**
  - `AppEnvironment.linkPreviews` builds the service in every build, and the five files under
    `Sources/Knit/LinkPreviews/` lose their `DEBUG` fence. The app signs `0x1C055F` with the prekey and `0x1C040F`
    without.
  - The setting stays off by default, as Android's is, after Content filtering. Nothing connects over IP until it is on
    and a link rests in a draft.
  - The footer now says the fetch runs as you type or paste the link, before you tap Send. The old "When your message
    has a link" read as "when I send", while `LinkComposer` fetches 600 ms after the draft rests.
  - **One URLSession per request.** `URLSessionTransport` kept one ephemeral session for the process, whose reused
    connections could let a site previewed twice, on Wi-Fi and later on cellular, tie both addresses to one phone. Each
    GET now makes its own session and invalidates it when the hop ends, and separate sessions share no connection pool.
    That costs a handshake a hop, at most about eight for a card. Android's shared OkHttp client keeps the reuse.
    Whether CFNetwork keeps TLS session tickets for the whole process, past a session, is unmeasured; a capture below
    is owed, and this paragraph narrows if it shows a resumed ticket.
  - **A hop that can't say where it connected is refused** (`PreviewWalk.walk`). hcvg judged the address the transport
    connected to again, but let a hop with no address through, which is what a late or missing metrics callback gives.
    A rebinding site's LAN reply could then reach a card, and so the walk now fails closed (security-reviewer,
    2026-11-30). The first device trial (2026-12-01) found every redirect refused that way: a hop the walk won't read,
    cancelled after its head, reported no address within the 2 s wait. So `URLSessionTransport` drains such a body,
    up to 64 KiB, and lets the task end on its own. A body past that bound is cut and refused, and its refusal reads
    as `address` whatever the status, which a trial grepping reasons should know. Removing the drain as dead work would
    refuse every redirect again.
  - **No challenge is answered.** The hop's delegate leaves server trust to the system and turns down every other
    challenge, so a hop never offers a credential, and a `Negotiate` challenge goes unanswered. Whether that keeps a
    managed phone's single sign-on out is unmeasured, since the lab phone is unmanaged. It does not stop CFNetwork
    sending a 401's request twice: on the lab iPhone, with and without the delegate, the second request was identical
    and carried no credential (two Cloudflare ray ids; one `curl` made one). So a name that rebinds to a LAN host
    answering 401 gets two requests there, not one.
- **The sample chats** (ADR 2026-11.pydf) are App Review's walk of the store build.
  - **They send a location,** from the phone's real position, through the real disclosure and the system's prompt, so
    a reviewer meets both and sees the card. The sample's radio is `DemoRadio`, which never sights, dials or accepts.
    Its stores are in memory, its log is `SilentLog`, it posts no notification, and `DemoDirector` answers without
    repeating the body. So the position stays in the sample and goes on Leave. Its consent is in `MemoryPreferences`,
    so the disclosures show at every opening. The system's While Using grant is the app's, though: a grant given in the
    sample stands for live Knit, which still shows its own disclosure first.
  - **They get no link previews.** Their banner says nothing you send reaches anyone, and a card's fetch reaches the
    linked site. A reviewer finds the setting in Settings and can try it in the real Nearby room, which always draws
    cards. With no service, the sample also signs no `0x400`, which nobody reads.
- **The release gate** (`check_release_app`, ADR 2026-10.8cy5):
  - It drops five markers: both "on in this debug build" lines, `debug.location.consented`,
    `requestWhenInUseAuthorization` and `CLServiceSession`.
  - It now requires `requestWhenInUseAuthorization` and `CLServiceSession` in the binary. That proves the send half
    shipped, and that such names reach the binary whole.
  - The usage string promises Knit never reads the location in the background, so the binary must not hold
    `requestAlwaysAuthorization`, `CLBackgroundActivitySession`, `allowsBackgroundLocationUpdates` (its getter or its
    setter), `startMonitoringSignificantLocationChanges`, `startMonitoringVisits` or `CLMonitor`. The plist must not hold
    either Always key or a `location` background mode.
  - The plist also may not hold `NSAppTransportSecurity`, since previews fetch over HTTPS alone.
  - Every other marker stays: the bridge, the demo, the ratchet switch, the blinded advert's switch and line, the
    unpublish probe, the spool and the relays.
- **The blinded advert stays debug-only** until a trial with two iPhones. A blinding iPhone has met only Androids and
  knit-peer on hardware, and the lab has one iPhone. A store Android older than 2.12.0 doesn't read its payload and
  never dials it. Store iPhones on 1.0.1 and 1.1.0 already read it; 1.0.0 doesn't. The roadmap keeps what its release
  needs. (Amended 2026-12-02: a blinding Release build, 1.2.1 build 10, goes to TestFlight's open beta, ADR
  2026-11.prsp's Phase 8. The App Store build stays held until the two-iPhone trial. Amended 2026-12-09: the
  maintainer ran the two-iPhone trial and it passed, so the hold is lifted; 1.2.1 build 11 went to App Review blinding.)

The alternative a reader reaches first for is keeping the sample free of real location reads, with a fixed demo point.
App Review would then see the card but never the system's prompt, which is what a new usage string draws its attention
to.

**Consequences / limits:**

- **The privacy answers are unchanged.** `App/PrivacyInfo.xcprivacy` declares no new API, since CoreLocation and
  URLSession are no required-reason APIs, and `StoreDeclarationTests` already scanned these files. "Data Not Collected"
  still holds: a location goes phone to phone, and a card's fetch is the sender's own request to the site, through no
  server of ours. The published privacy policy said the iPhone had neither feature, so it must change before an upload.
- **A new input decoded with no tap.** Before this, a release build fetched card blobs and never opened them. Now
  ImageIO decodes card pictures (JPEG or WebP, at most 128 KiB) from contacts and from Nearby strangers, and the photo
  classifier screens them. The decode is `PhotoDecoder.thumbnail` under the mesh's types and pixel bound, as a photo's
  is, and a request thread's cards wait for an accept. On the sender's side, `CardPictureMaker` decodes a site's
  picture of up to 2 MiB in Knit's own process.
- **What a site learns** is in `SECURITY.md`'s known limits: the sender's IP address and when the link was typed, even
  if it is never sent, and, for a card posted in Nearby, which page it was. hcvg's DNS-rebinding residual (a request
  to a LAN address, two if it answers 401) is there too. A store build has no `NSLocalNetworkUsageDescription`. A
  rebinding attempt may therefore draw iOS's Local Network prompt mid-compose. No trial has shown it yet: it needs a
  public rebinding name, a DNS service the maintainer hasn't approved.
- **A location posted in Nearby is unencrypted.** The disclosure says so before the first send, and `SECURITY.md`'s
  Nearby limit names it.
- **The store's screenshots show no ⋯ menu.** The demo scenes offer it only under `-demoLocation`, because the
  scrolling walk taps the room bar's empty end, so the shots lack a toolbar button the store build has.
- **The App Switcher snapshot** can show a position staged in the composer, as it shows any message. No cover screen
  exists yet.
- **The traps:**
  - Reading `-demoLocation` in a release build: `Launch.options()` reads no argument there, and the factory's demo branch
    is `#if DEBUG`.
  - Writing a location key with a `debug.` prefix again: the release gate's markers would stop meaning anything.
  - One `URLSession` kept for the process, for speed.
- **The guards:**
  - `CopyTests.infoPlistAsksForTheLocationWhileInUseInTheCatalogsWords`;
  - `CopyCatalogTests.theSettingSaysTheSiteSeesTheAddressBeforeSend`;
  - `KnitUITests+Sample`: the sample's ⋯ menu in Sam's chat, and no link-preview setting in the sample's Settings where
    the demo's has one;
  - `check.sh release`'s required and refused strings and its plist checks;
  - hcvg's and 6rgb's guards, unchanged.
- **The device trials** (2026-12-01; the lab iPhone, the Mac, and the Pixel 7 on Knit for Android 2.13.0-alpha.1).
  Notes and captures are kept privately. `check.sh release` had passed on 2026-11-30 with the location key and both
  required names in the Release binary, which shows a selector and a class name reach it whole.
  - **Link previews, debug build.** Cards came from apple.com, en.wikipedia.org, github.com and the control page, and
    after the drain from `http://` links and redirect chains. Through the tunnelled hostile server:
    - Refused: a loop past 5 redirects (6 requests), redirects to 127.0.0.1, `169.254.169.254`, `2130706433` and
      `[::1]`, `localtest.me`, and tags past 512 KiB.
    - Bounded: a 600 KiB page and an 8 MiB gzip bomb made cards; a picture past 2 MiB, an SVG, a 60000² declared
      canvas and a malformed picture made cards without one; a stalled and a dripping page timed out about 10 s in.
    - Each request carried `User-Agent: WhatsApp/2`, its `Accept` and `Accept-Language: *`, and no cookie (a
      `Set-Cookie` redirect's next hop sent none) or referer. A 401 went out twice, as above.
  - **Between the phones.** Cards went iPhone to Pixel and Pixel to iPhone in a DM, a group and Nearby, all drawn.
    The trial server's rude-titled card hid behind a tap on the iPhone, a tap on a card opened Safari, and VoiceOver
    read a card in its row. A link shared from Safari was not tried: Knit has no share extension yet.
  - **CoreLocation, debug build,** at Android's demo point simulated from the Mac: Knit's notice, iOS's prompt, While
    Using, the tile, and the send; the arrow showed and cleared. Location Services offered Never, Ask Next Time and
    While Using. Precise off sent iOS's coarsened point, 3.2 km. Knit's log held no coordinate.
  - **A Release build over the dev app.** No bridge answered. With previews off, a pasted link made no request; turned
    on, one walk (page, then picture). Its card and an approximate location reached the Pixel and were drawn, and the
    Pixel's card was drawn on it. The sample's ⋯ menu sent a location, answered with a sample reply, and its Settings
    showed no link previews; the Pixel's neighbours were unchanged after it, so nothing aired. Its log held nothing of
    Knit's own, no host, coordinate or node id.
  - **Skipped by the maintainer:** the ClientHello capture for TLS ticket reuse, and a rebinding trial of the Local
    Network prompt. Both stay open as limits above.
