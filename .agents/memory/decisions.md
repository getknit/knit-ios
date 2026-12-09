# Architecture decision records

The load-bearing decisions and *why* they hold. One file each, in
[`decisions/`](decisions/) — this page is the router. Open the file whose
row matches; do not guess from the title alone. Supersede a decision by
writing a new ADR and changing the old one's `Status:` line, never by
deleting it.

**This file is generated. Do not edit it by hand.** Add a decision with
`python3 scripts/adr.py new "<title>" --topics a,b`, write the body,
then `python3 scripts/adr.py index`.

**Ids are minted, not chosen.** A new ADR is `YYYY-MM.suffix`
(`ADR 2026-08.k3f9`) with a random suffix, so parallel branches never take
the same number. Cite an ADR by its id, exactly as its heading spells it.

| ADR | Decision | Topics |
| --- | --- | --- |
| [2026-09.2ved](decisions/2026-09-2ved-knit-next-s-code-and.md) | knit-next's code and golden vectors are the wire contract | interop, wire, testing |
| [2026-09.5ftc](decisions/2026-09-5ftc-a-headless-linux-peer-on.md) | a headless Linux peer on hci1 is the first interop rig | interop, ble, testing |
| [2026-09.5phg](decisions/2026-09-5phg-knit-for-ios-is-gpl.md) | Knit for iOS is GPL-3.0-or-later with an App Store exception | license, legal |
| [2026-09.5vbh](decisions/2026-09-5vbh-xtool-builds-with-the-compiling.md) | xtool builds with the compiling toolchain's clang headers | toolchain, build |
| [2026-09.6es2](decisions/2026-09-6es2-one-linkmanager-owns-dialing-and.md) | one LinkManager owns dialing and admission for every radio | ble, transport, interop |
| [2026-09.d3jv](decisions/2026-09-d3jv-the-darwin-sdk-stays-on.md) | the Darwin SDK stays on this machine | ci, toolchain, legal |
| [2026-09.gq84](decisions/2026-09-gq84-the-mesh-engine-is-a.md) | the mesh engine is a synchronous state machine behind one actor | architecture, concurrency, testing |
| [2026-09.jc2x](decisions/2026-09-jc2x-wire-ids-compare-by-their.md) | wire ids compare by their bytes, never by Swift string equality | wire, mesh, security |
| [2026-09.jgs6](decisions/2026-09-jgs6-each-quality-gate-blocks-from.md) | each quality gate blocks from the commit that gives it work | tooling, ci, testing |
| [2026-09.p6nb](decisions/2026-09-p6nb-the-iphone-relays-and-carries.md) | the iPhone relays and carries custody under Android's quotas | custody, mesh, interop |
| [2026-09.qsd9](decisions/2026-09-qsd9-dms-seal-with-v1-static.md) | DMs seal with v1 static keys until the ratchet lands | crypto, dm, interop |
| [2026-09.txqp](decisions/2026-09-txqp-ios-18-is-the-floor.md) | iOS 18 is the floor and the bundle id is app.getknit.knit | platform, build |
| [2026-09.wde9](decisions/2026-09-wde9-the-protocol-core-is-platform.md) | the protocol core is platform-free Swift that builds and tests on Linux | architecture, build, testing |
| [2026-09.xzpt](decisions/2026-09-xzpt-an-iphone-is-found-through.md) | an iPhone is found through a read-only GATT payload under 0xFE30 | ble, wire, interop |
| [2026-09.zwdp](decisions/2026-09-zwdp-knit-for-ios-meshes-over.md) | Knit for iOS meshes over Bluetooth LE only | scope, transport, ble |
| [2026-09.kwa8](decisions/2026-09-kwa8-a-debug-build-takes-knit.md) | a debug build takes knit-peer's commands over USB | interop, testing, app |
| [2026-09.nyya](decisions/2026-09-nyya-the-store-is-grdb-on.md) | the store is GRDB on SQLite under Data Protection, and SQLCipher waits | store, storage, interop |
| [2026-09.tkww](decisions/2026-09-tkww-a-reinstall-keeps-the-keychain.md) | a reinstall keeps the Keychain identity and republishes its profile | identity, storage, app |
| [2026-09.ycza](decisions/2026-09-ycza-user-facing-copy-lives-in.md) | user-facing copy lives in one catalog in KnitAppCore | copy, app |
| [2026-09.3ch7](decisions/2026-09-3ch7-a-link-holds-at-most.md) | a link holds at most one digest waiting, in an outbox both radios share | mesh, transport, interop |
| [2026-09.de8f](decisions/2026-09-de8f-xcodegen-generates-the-app-project.md) | XcodeGen generates the app project, and the Mac builds the iOS app | toolchain, build, ci |
| [2026-09.khjj](decisions/2026-09-khjj-a-peer-wakes-a-suspended.md) | a peer wakes a suspended iPhone by writing its GATT doorbell | ble, interop, transport |
| [2026-09.ahrr](decisions/2026-09-ahrr-locks-are-pthread-mutexes.md) | Locks are pthread mutexes, so TSan can see them | concurrency, testing, tooling |
| [2026-09.fkqb](decisions/2026-09-fkqb-the-mac-builds-every-iphone.md) | the Mac builds every iPhone app, and xtool is retired | toolchain, build, ci |
| [2026-09.jcdx](decisions/2026-09-jcdx-the-accessibility-audit-blocks.md) | The accessibility audit blocks, with named exemptions and a largest-size walk | accessibility, testing, ui, ci |
| [2026-09.vcdk](decisions/2026-09-vcdk-the-mac-peer-is-knit.md) | The Mac peer is knit-peer on CoreBluetooth, run in the desktop session | interop, testing, toolchain, ble |
| [2026-09.xgtz](decisions/2026-09-xgtz-periphery-blocks-on-the-mac.md) | Periphery blocks on the Mac and on Linux | tooling, ci, testing |
| [2026-09.zawh](decisions/2026-09-zawh-the-mac-signs-in-its.md) | The Mac signs in its desktop session, reached through a launchd job | toolchain, build, ci, signing |
| [2026-09.63em](decisions/2026-09-63em-device-ui-tests-run-by.md) | device UI tests run by hand from the Mac | testing, app |
| [2026-09.n393](decisions/2026-09-n393-groups-seal-with-v1-per.md) | Groups seal with v1 per-member wraps until the ratchet lands | crypto, groups, interop |
| [2026-10.dz8d](decisions/2026-10-dz8d-a-debug-build-s-bridge.md) | a debug build's bridge also listens on Wi-Fi, on a router pinned over USB | interop, testing, app |
| [2026-10.65xx](decisions/2026-10-65xx-a-peer-s-profile-verifies.md) | a peer's profile verifies them by scanning their knit-id code, and never pins from it | app, crypto, security |
| [2026-10.mueg](decisions/2026-10-mueg-a-lonely-iphone-in-the.md) | a lonely iPhone in the background seeks peers within a wake budget | ble, transport, interop |
| [2026-10.5wgg](decisions/2026-10-5wgg-a-block-hides-a-person.md) | A block hides a person and changes nothing the mesh sees | moderation, privacy, custody, ui |
| [2026-10.6cas](decisions/2026-10-6cas-a-photo-in-a-chat.md) | A photo in a chat is sealed in DMs and groups and public in Nearby | blobs, crypto, app |
| [2026-10.8cy5](decisions/2026-10-8cy5-a-store-build-is-a.md) | A store build is a Release archive that the Mac checks, signs and uploads | build, signing, ci, store |
| [2026-10.h6zz](decisions/2026-10-h6zz-file-records-cross-a-link.md) | FILE records cross a link one chunk at a time, each behind the radio's report of the last | ble, transport, interop |
| [2026-10.kedu](decisions/2026-10-kedu-knit-ships-for-iphone-only.md) | Knit ships for iPhone only | platform, store |
| [2026-10.nh55](decisions/2026-10-nh55-profile-photos-and-photos-in.md) | Profile photos and photos in chats come to the iPhone, carried as Android carries them | scope, blobs, interop |
| [2026-10.sepc](decisions/2026-10-sepc-a-face-is-a-person.md) | A face is a person's photo or their node id's tint, and a profile photo is cropped and saved on the phone | app, blobs, ui |
| [2026-10.ym9y](decisions/2026-10-ym9y-the-iphone-asks-for.md) | The iPhone asks for, serves and carries blobs as Android's BlobExchange does | mesh, blobs, interop |
| [2026-10.5waw](decisions/2026-10-5waw-knit-s-ios-look.md) | Knit's iOS look: the HIG and Liquid Glass, Signal's layout, Android's coral and stitch | ui, accessibility, brand |
| [2026-10.e4kz](decisions/2026-10-e4kz-messages-from-others-are-screened.md) | Messages from others are screened as they arrive, by Android's Detoxify model in Core ML | moderation, store, app, build |
| [2026-10.ehe6](decisions/2026-10-ehe6-reactions.md) | Reactions: six to pick, any one emoji shown, sent in the clear | messages, wire, interop, ui |
| [2026-10.rpmq](decisions/2026-10-rpmq-photos-from-others-are-screened.md) | Photos from others are screened on the iPhone when first shown, by Android's NSFW model in Core ML | moderation, blobs, app, build |
| [2026-10.u7cq](decisions/2026-10-u7cq-a-delete-removes-messages-from.md) | A delete removes messages from this iPhone and keeps them gone | messages, custody, store, ui |
| [2026-10.m9uq](decisions/2026-10-m9uq-the-iphone-answers-and-asks.md) | The iPhone answers and asks blob holder queries | mesh, blobs, interop, wire |
| [2026-10.pkbu](decisions/2026-10-pkbu-a-thread-is-a-uikit.md) | A thread is a UIKit collection view | ui, accessibility |
| [2026-10.5u39](decisions/2026-10-5u39-store-screenshots-come-from-a.md) | Store screenshots come from a UI-test walk in the Simulator | testing, store, ui |
| [2026-10.8e2u](decisions/2026-10-8e2u-every-conversation-runs-android-s.md) | Every conversation runs Android's slur list before the model | moderation, privacy |
| [2026-10.cgm3](decisions/2026-10-cgm3-everyone-agrees-to-terms-with.md) | Everyone agrees to terms with zero tolerance before using Knit | moderation, onboarding, ui |
| [2026-10.ds45](decisions/2026-10-ds45-the-iphone-reports-a-file.md) | The iPhone reports a file's progress to its sender, and holds on a SENDING answer's eta | mesh, blobs, interop, wire |
| [2026-10.f6kf](decisions/2026-10-f6kf-a-report-blocks-the-person.md) | A report blocks the person and deletes the message here, and can email Knit | moderation, privacy, ui |
| [2026-10.spcy](decisions/2026-10-spcy-the-iphone-screens-on-sending.md) | The iPhone screens on sending only in Nearby, and screens its profile photo | moderation, privacy |
| [2026-10.f3mv](decisions/2026-10-f3mv-a-picture-keeps-the-identity.md) | A picture keeps the identity it arrived under | blobs, crypto, privacy |
| [2026-10.g3k9](decisions/2026-10-g3k9-the-store-s-video-is.md) | The store's video is a scripted demo scene filmed in the Simulator | testing, store, ui |
| [2026-10.m4ah](decisions/2026-10-m4ah-a-picked-picture-is-shrunk.md) | A picked picture is shrunk as Android shrinks it | blobs, app |
| [2026-10.ytvx](decisions/2026-10-ytvx-a-moving-photo-plays-in.md) | A moving photo plays in a chat | blobs, app, ui |
| [2026-10.2acj](decisions/2026-10-2acj-the-demo-wears-real-faces.md) | The demo wears real faces and photos that only a debug build bundles | app, store, ui, testing |
| [2026-10.x2cq](decisions/2026-10-x2cq-a-debug-build-s-bridge.md) | a debug build's bridge records the screen with ReplayKit | interop, testing, app |
| [2026-10.xwjc](decisions/2026-10-xwjc-the-iphone-s-file-feed.md) | The iPhone's file feed is clocked by its receiver's reports | ble, mesh, blobs, interop |
| [2026-10.zv5c](decisions/2026-10-zv5c-tip-links-show-on-the.md) | Tip links show on the US storefront only | app, store, copy |
| [2026-10.6eyf](decisions/2026-10-6eyf-a-smaller-id-iphone-dials.md) | a smaller-id iPhone dials a flagged peer after a head start | ble, transport, interop |
| [2026-10.7uyt](decisions/2026-10-7uyt-whitespace-is-what-art-says.md) | Whitespace is what ART says it is | interop, wire, text |
| [2026-10.yddp](decisions/2026-10-yddp-app-review-s-clips-are.md) | App Review's clips are scripted scenes filmed like the store's video | testing, store, moderation |
| [2026-10.ab6k](decisions/2026-10-ab6k-the-lab-s-hardware-addresses.md) | The lab's hardware addresses and hosts live in a private env file, not the repository | peer, devices, build |
| [2026-10.nwt2](decisions/2026-10-nwt2-knit-takes-the-exempt-export.md) | Knit takes the exempt export answer because its encryption is CryptoKit | store, crypto, build |
| [2026-10.29z9](decisions/2026-10-29z9-typing-cues-go-one-hop.md) | Typing cues go one hop, unencrypted, and show at a thread's foot | messages, wire, interop, ui |
| [2026-10.2c6c](decisions/2026-10-2c6c-wi-fi-aware-on-the.md) | Wi-Fi Aware on the iPhone can only be a paired file lane, and waits on a spike | scope, transport, wifi-aware |
| [2026-10.mn29](decisions/2026-10-mn29-replies-quote-in-every-thread.md) | Replies quote in every thread, screened with the reply | messages, wire, interop, ui, moderation |
| [2026-10.zjmx](decisions/2026-10-zjmx-an-owner-writes-a-plane.md) | an owner writes a plane's change and a separate reviewer judges it | tooling, testing, interop |
| [2026-10.frmj](decisions/2026-10-frmj-unread-is-a-flag-the.md) | Unread is a flag the store sets as a message arrives | messages, store, ui, notifications |
| [2026-10.jwst](decisions/2026-10-jwst-everyone-is-one-mention-per.md) | @everyone is one mention per member | mentions, groups |
| [2026-10.nbhj](decisions/2026-10-nbhj-mentions-highlight-the-sender-s.md) | Mentions highlight the sender's words and alert apart | messages, wire, interop, ui, notifications |
| [2026-10.5sk9](decisions/2026-10-5sk9-forward-secrecy-ports-knit-next.md) | Forward secrecy ports knit-next's ratchet whole, dark behind one switch | crypto, dm, groups, interop |
| [2026-10.wcex](decisions/2026-10-wcex-a-reinstalled-iphone-recognises-the.md) | A reinstalled iPhone recognises the inits it answered and resets at once | crypto, custody |
| [2026-10.b4yk](decisions/2026-10-b4yk-dms-and-groups-seal-with.md) | DMs and groups seal with the ratchet, and the iPhone advertises 0x15F | crypto, dm, groups, interop |
| [2026-10.tpr5](decisions/2026-10-tpr5-add-contact-pins-a-key.md) | Add contact pins a key from a scanned code or a signed contact link | app, crypto, security |
| [2026-10.tydq](decisions/2026-10-tydq-knit-is-for-adults.md) | Knit is for adults, and the Knit team reads emailed reports within 24 hours | moderation, store, ui |
| [2026-10.z7a8](decisions/2026-10-z7a8-a-share-extension-hands-what.md) | A share extension hands what it takes to the app through an App Group | share, ui, signing |
| [2026-10.h7xw](decisions/2026-10-h7xw-an-inbound-frame-s-id.md) | an inbound frame's id has the shape its type is minted with | wire, mesh, custody, interop, security |
| [2026-10.qhsv](decisions/2026-10-qhsv-crashes-and-hangs-are-kept.md) | Crashes and hangs are kept on the iPhone and filed by the user | privacy, crash-reports, support |
| [2026-10.8hek](decisions/2026-10-8hek-the-iphone-s-pull-through.md) | The iPhone's pull-through carries a hop budget and a deadline | mesh, blobs, interop, wire |
| [2026-10.eyad](decisions/2026-10-eyad-an-incoming-photo-shows-how.md) | An incoming photo shows how far it has got | blobs, app |
| [2026-10.w6rn](decisions/2026-10-w6rn-a-cut-photo-resumes-from.md) | A cut photo resumes from the bytes the iPhone kept | blobs, transport, interop |
| [2026-10.f5zs](decisions/2026-10-f5zs-a-neighbour-s-digests-and.md) | a neighbour's digests and asks are metered and its link queues bounded | mesh, transport, custody, security |
| [2026-10.ue3y](decisions/2026-10-ue3y-voice-notes-record.md) | Voice notes record, play and travel as Android's do, in debug builds until approved | voice, blobs, app |
| [2026-10.7kxj](decisions/2026-10-7kxj-an-asker-s-echoes-are.md) | an asker's echoes are budgeted and unnamed blobs swept on the tick | mesh, blobs, security |
| [2026-10.9e7g](decisions/2026-10-9e7g-custody-s-cap-evicts-from.md) | custody's cap evicts from the largest sender, and a group frame is carried only under its own roster | custody, convergence, security, groups |
| [2026-10.s64c](decisions/2026-10-s64c-requests-and-the-room-are.md) | requests and the room are trimmed as Android trims them, and a trim never comes back | mesh, storage, security |
| [2026-10.vzem](decisions/2026-10-vzem-a-request-s-photos-wait.md) | a request's photos wait for accept, and strangers' room photos are bounded | mesh, blobs, security |
| [2026-10.6n48](decisions/2026-10-6n48-custody-refuses-a-frame-whose.md) | custody refuses a frame whose signed bytes exceed 60 KiB | custody, convergence, security |
| [2026-10.2ehy](decisions/2026-10-2ehy-a-sealed-dm-receipt-is.md) | a sealed DM receipt is re-sealed only for a new era, a lost receipt, or past its re-arm floor | receipts, ratchet, custody |
| [2026-10.k99b](decisions/2026-10-k99b-a-lookalike-or-invisible-name.md) | A lookalike or invisible name gets a discriminator, and received names are cleaned | interop, text |
| [2026-10.metv](decisions/2026-10-metv-custody-serves-a-group-s.md) | custody serves a group's frames to any peer | custody, convergence, groups |
| [2026-10.r88m](decisions/2026-10-r88m-custody-refuses-a-profile-whose.md) | custody refuses a profile whose signed bytes exceed 8 KiB | custody, convergence, security, keys, blobs |
| [2026-10.x246](decisions/2026-10-x246-a-received-quote-is-checked.md) | A received quote is checked against the original it names | messages, moderation, interop, ui |
| [2026-11.hpmt](decisions/2026-11-hpmt-a-link-proves-the-node.md) | A link proves the node id its HELLO claims | ble, crypto, security, interop |
| [2026-11.y793](decisions/2026-11-y793-a-block-also-holds-a.md) | A block also holds a person's profile and photo | moderation, privacy, ui |
| [2026-11.pydf](decisions/2026-11-pydf-a-store-build-opens-sample.md) | A store build opens sample chats anyone can try | store, app, ui, moderation |
| [2026-11.sv5t](decisions/2026-11-sv5t-the-iphone-reads-blinded-adverts.md) | The iPhone reads blinded adverts | ble, mesh, privacy, wire, crypto |
| [2026-11.6zhj](decisions/2026-11-6zhj-a-link-seals-everything-after.md) | A link seals everything after an ephemeral key exchange | ble, crypto, security, interop |
| [2026-11.aykf](decisions/2026-11-aykf-the-ui-walks-and-their.md) | The UI walks and their audit advise, not block | accessibility, testing, ci |
| [2026-11.w5ew](decisions/2026-11-w5ew-a-web-address-in-a.md) | A web address in a message opens on a tap | messages, ui, interop |
| [2026-11.hcvg](decisions/2026-11-hcvg-a-link-s-card-is.md) | A link's card is fetched by its sender, in debug builds until approved | messages, ui, network, interop, blobs |
| [2026-11.prsp](decisions/2026-11-prsp-the-iphone-airs-a-rotating.md) | The iPhone airs a rotating tag and sends its own presence keys | ble, mesh, privacy, wire, crypto |
| [2026-11.gjtd](decisions/2026-11-gjtd-a-name-is-screened-by.md) | A name is screened by the word lists when it is set and when it is drawn | moderation, interop, text |
| [2026-11.adrq](decisions/2026-11-adrq-text-dms-ride-spool-relays.md) | Text DMs ride spool relays, in debug builds until approved | scope, transport, spool, interop |
| [2026-11.xfcq](decisions/2026-11-xfcq-our-own-profile-frame-is.md) | Our own profile frame is kept, so an evicted stamp goes back as its bytes | crypto, custody, profiles |
| [2026-11.3jry](decisions/2026-11-3jry-custody-serves-a-peer-s.md) | custody serves a peer's mail first, in rounds as the link drains, and evicts the most widely carried at the cap | custody, convergence, mesh, security |
| [2026-11.58yk](decisions/2026-11-58yk-a-name-clash-fades-a.md) | A name clash fades a week after the look-alike was last heard | interop, text |
| [2026-11.kkd4](decisions/2026-11-kkd4-a-received-mention-lights-only.md) | A received mention lights only under the reader's label | mentions, names |
| [2026-11.ra3t](decisions/2026-11-ra3t-the-iphone-shows-and-sets.md) | The iPhone shows and sets a group's photo as Android does | groups, blobs, app |
| [2026-11.9847](decisions/2026-11-9847-voice-notes-ship-in-the.md) | Voice notes ship in the store build, and the sample chats carry two | voice, store, app, moderation |
| [2026-11.pxma](decisions/2026-11-pxma-a-member-who-left-changes.md) | A member who left changes neither a group's name nor its photo | groups |
| [2026-11.73y4](decisions/2026-11-73y4-group-scopes-derive-from-a.md) | Group scopes derive from a per-group root, ordered as Android orders it | scope, spool, groups, crypto, interop |
| [2026-11.em74](decisions/2026-11-em74-a-reopened-id-stays-unmarked.md) | A reopened id stays unmarked until a copy opens | ratchet, router, spool, interop |
| [2026-11.6rgb](decisions/2026-11-6rgb-a-shared-location-is-a.md) | A shared location is a geo: token in the words, as on Android | messages, ui, privacy, interop |
| [2026-11.a25p](decisions/2026-11-a25p-adding-someone-sends-them-a.md) | Adding someone sends them a request to add you back | contacts, crypto |
| [2026-11.j45a](decisions/2026-11-j45a-link-previews-and-sending-a.md) | Link previews and sending a location ship in the store build | store, privacy, network, ui |
| [2026-12.a4f2](decisions/2026-12-a4f2-a-tick-to-someone-who.md) | No tick, seed ack or key request answers someone we haven't accepted | contacts, crypto |
| [2026-12.w2fp](decisions/2026-12-w2fp-post-quantum-key-agreement-ships.md) | post-quantum key agreement ships on iPhones running iOS 26 or later, through CryptoKit alone | crypto, security, identity, interop, wire, platform |
| [2026-12.48ge](decisions/2026-12-48ge-translations-flow-from-the-copy.md) | Translations flow from the copy catalog through generated Apple string files to Weblate | copy, app, i18n |
