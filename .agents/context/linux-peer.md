# The Linux peer (`knit-peer` and `KnitBlueZ`)

A headless Knit node on this machine's second Bluetooth adapter, for interop runs against Android phones
before there is an iPhone (P4). `.agents/specs/mvp.md` has what it must prove; `.agents/rules/devices.md` has
the rules for the radios and phones it touches.

## The adapter

- **Dongles A and B are the peer's adapters since 2026-10-03:** two Nordic nRF52840 Dongles (PCA10059) running
  `firmware/knit-hci`, Zephyr's `hci_usb` sample with Knit's controller settings ("The nRF52840 dongles"). They show
  up as USB `2fe3:000b`, "Knit nRF52840 HCI".
  - **Dongle A** has a public address, `$KNIT_ADAPTER_A`. It is knit-peer's default adapter, and
    `interop.py`'s `hci1`.
  - **Dongle B** is at `$KNIT_ADAPTER_B`. It is the second peer's adapter, `interop.py`'s `hci0`, so no run
    needs the maintainer's adapter.
  - **The addresses are the lab's own,** kept out of the repository in a gitignored `.private/lab.env`
    (`KNIT_ADAPTER_A`, `KNIT_ADAPTER_B`, `KNIT_ADAPTER_ATS2851`, `KNIT_ADAPTER_RESERVED`). `interop.py` and
    the scripts read that file, knit-peer reads the variables from its environment, and the root-run
    `knit-hci` reads `/etc/knit-hci.conf`. A contributor with other adapters sets their own.
  - **What both have:** 251-byte LE buffers × 8, data length extension, an MPS of 247, 8 connections, 4
    advertising sets, the 2M and Coded PHYs, and +8 dBm. They take incoming LE connections and advertise while
    linked in either role ("What the nRF52840 dongles showed").
- **The ATS2851 was `hci1` from 2026-09-29 to 2026-10-03** (Actions, USB `10d7:b012`), at
  `$KNIT_ADAPTER_ATS2851`. It has 251-byte LE buffers and the 2M and Coded PHYs, but legacy advertising only.
  It takes no incoming LE connection, so a peer on it only ever dials ("What the ATS2851 showed"). It is
  unplugged; `--adapter-address "$KNIT_ADAPTER_ATS2851"` still runs the peer there.
- **The Edimax BT-8500 was `hci1` until 2026-09-29** (USB `7392:c611`, Realtek RTL8761BU). Its controller has
  27-byte LE buffers, so the kernel offered an MPS of 23, the least the spec allows. Android copes with that;
  an iPhone does not ("What the iPhone showed"). It takes incoming connections, but cannot advertise while it
  holds one. Every section below dated before 2026-09-29 evening was measured on it. When it is plugged in,
  `--adapter-address` with its address runs the peer there.
- **`hci0` was the maintainer's** in these notes before 2026-10-03: an Intel controller (Bluetooth 5.4) at
  `$KNIT_ADAPTER_RESERVED` that holds the maintainer's own devices. The peer checks that its adapter has the
  expected address before it does anything, and binds every socket to that address, so nothing it does lands
  on another adapter. It runs on the Intel only as a shared adapter, with a go-ahead.
- **knit-next's emulator script passes the Edimax through** to an Android emulator, picking it by USB id, so the
  emulator and a peer on a dongle can run at once.
- **Adapters go by address.** The kernel numbers adapters in the order `btusb` binds them, which follows USB ports and
  replugs: on 2026-10-03 dongle A was `hci0`, the Intel `hci1` and dongle B `hci2`. Sections dated before 2026-10-01
  call the ATS2851 or the Edimax `hci1` and the maintainer's adapter `hci0`, the indices they had then. knit-peer,
  `interop.py`, `hci1-supervision.sh` and `scripts/knit-hci.sh` find adapters by address (ADR 2026-09.5ftc, amended
  2026-10-01 and 2026-10-03).
- **bluetoothd makes the newest adapter its default.** With a dongle plugged in after boot, `bluetoothctl` with no
  `select`, and the desktop's Bluetooth menu, point at the dongle. The maintainer's paired devices stay on the Intel.

## The nRF52840 dongles

The firmware lives in `firmware/knit-hci`, and `scripts/dongle-firmware.sh` builds and flashes it. Its header has the
one-off setup: a Zephyr workspace in `~/zephyrproject` trimmed to the Nordic modules, the Zephyr SDK's ARM toolchain
in `~/zephyr-sdk-1.0.1`, and Nordic's `nrfutil` with its `nrf5sdk-tools` command (`.agents/context/toolchain.md`,
"Dongle firmware").

- **Flashing needs someone at the dongle.** Press its sideways reset button: the red LED fades in and out, and Nordic's
  Open DFU Bootloader shows up as `1915:521f` with a `ttyACM` port. `scripts/dongle-firmware.sh flash /dev/ttyACMn`
  then writes the image over USB, with no probe. Its USB serial number is the chip's device address.
- **The stock sample is too small.** v4.4.2's `hci_usb` builds with 27-byte ACL buffers, one connection and no data
  length extension, the Edimax's limits. `prj.conf` sets each one.
- **The address is public.** Zephyr's controller reports `00:00:00:00:00:00` as its public address and runs on a
  static random one. knit-peer binds every socket as `BDADDR_LE_PUBLIC`, and the kernel routes a socket only to an
  adapter whose identity address has that type, so `main.c` gives the controller the chip's 48-bit FICR device
  address as public (`bt_ctlr_set_public_addr`). An HCI Reset clears only the random address.
- **The board's console is off.** The PCA10059's board files bring USB up at boot for a CDC ACM console, which
  would clash with the app's own USB device. `CONFIG_BOARD_SERIAL_BACKEND_CDC_ACM=n` turns it off; setting
  `CDC_ACM_SERIAL_INITIALIZE_AT_BOOT=n` alone does not, since that symbol's prompt is hidden.

## What spike (e) showed

Run on 2026-09-25 as the maintainer's own user, without root; D-Bus policy lets a user register
advertisements.

- **The advert:** BlueZ takes Android's layout through `LEAdvertisingManager1` on `hci1`: `Type` peripheral,
  `Discoverable`, and `ServiceData` for `FE30` holding the 24-byte payload, with no name and no includes.
  `RegisterAdvertisement` succeeds and `ActiveInstances` goes to 1.
- **The LE CoC listener:** a `SOCK_SEQPACKET` L2CAP socket bound to `hci1`'s address as `BDADDR_LE_PUBLIC`
  with PSM 0 gets a dynamic PSM (`0x0080` on the first try) at `BT_SECURITY_LOW`, and `BT_MODE` reads back
  LE flow control. `CBluetoothShim`'s `sockaddr_l2` is 14 bytes, the same as the kernel's.
- **`btmgmt --index 1 advinfo` hangs for a normal user.** Read state from the D-Bus properties instead.

## What the Pixel 3 showed

Three runs on 2026-09-25 against the Pixel 3 (Knit 2.7.0-alpha.0, a debug build), with the peer advertising a
node id just below the Pixel's so that the Pixel dials. The two other Knit phones in range sort lower and
never dialed.

- **Android finds the advert and dials the PSM:** RSSI −54 to −56 dBm, PSM parsed as 128, promotion after
  the 12 s dwell, and an L2CAP connect in 0.2 to 3.6 s.
- **The two-way HELLO works.** Android sends `nodeId|1|fff`, accepts our `nodeId|1|9`, and logs `bt link up`.
  It dials from a resolvable private address (LE random), which stayed the same across four links in five
  minutes.
- **After every link-up** Android sends its profile (one 548-byte `FRAME`), then a `DIGEST`, and another
  `DIGEST` about every 60 s while it is awake. No `KEEPALIVE`, and nothing else while we send nothing.
- **A link we close** reads `eof` on Android, which retries after about 10 s.
- **The advert comes back when an inbound link ends:** the Pixel saw the peer again and re-dialed four times
  in a row, 24 to 34 s after each close, the first after a link held for 100 s.
- **It is off while the link is up.** After each close the Pixel's dwell started again from zero. P4 confirmed
  why: see "What P4 found" below.
- **The advert interval is the kernel's default,** probably 1.28 s, close to Android's presence advert
  (`INTERVAL_HIGH`, about 1 s). BlueZ's `MinInterval` and `MaxInterval` are experimental, and `Experimental`
  is off in `/etc/bluetooth/main.conf`, so changing it would need root.

## Reading a GATT payload

In the `ios` profile the peer finds a node that advertises only the `0xFE30` UUID, as an iPhone does, by reading
the payload from its GATT characteristic (ADR 2026-09.xzpt), and its advert sets `FLAG_DIALS_GATT_PEERS`. The
`android` profile reads none and leaves the flag clear by default, as Android 2.7, A1 and 2.8.0 do, so an iPhone
dials it in either order. `--gatt-reads` makes it read and set the flag, as every Android build since knit-next
`713b29d6` does, still with service data and no doorbell (interop-audit finding IOS-9). An iPhone below it then
waits out its head start (ADR 2026-10.6eyf), and with `--never-sight` it is a gapped Android that never dials the
iPhone: `interop.py iphone-peer --release-android`.

- **A read** is `Device1.Connect`, then a wait for `ServicesResolved`, then `GetManagedObjects` to find the Knit
  characteristic in the device's `0xFE30` service, then `ReadValue`. The radio then drops the link, unless a
  channel uses it, for the reason bluetoothd's links are dropped below.
- **What BlueZ does with it** (BlueZ 5.72's `src/device.c`): `Connect` answers once the link is up, and
  `ServicesResolved` follows. A `Disconnect` while it is still connecting cancels it, which is how a read that
  runs out of time ends. `Connect` also makes a device permanent, and BlueZ stores it under
  `/var/lib/bluetooth/`, unless its address is private. Phones' addresses are, so reading an iPhone leaves
  nothing behind; reading another Linux peer, on a public address, leaves its entry under hci1.
- **The pacing** is `GattPayloads`' in `KnitMesh`: one device at a time, 20 s for each read (the shared default is
  12 s; `BlueZLoop.Configuration.readPacing`, ADR 2026-09.xzpt, amended 2026-11-11). A failed read waits 30 s, and a
  device that serves no payload waits ten minutes. A payload lasts until a dial to the device fails, a
  HELLO there names another node, or the device goes unheard for a minute of scanning while nothing links it (ADR
  2026-09.xzpt, amended 2026-09-29), and BlueZ forgetting the device drops it too. The log says `bluez read <node id>
  on PSM <psm> from dev_… over GATT`, or why a read failed, and `bluez forgetting the GATT payload of dev_…` with why.
- **Not yet seen on the air.** The fake BlueZ's GATT servers are the only ones this reader has met. Nothing in
  range serves the payload until the Mac (P7) or the iPhone (P8). A read makes hci1 a central for a second or
  two, and whether this controller keeps advertising meanwhile is unmeasured.

## Android's scan cadence decides how long a test waits

A settled Pixel 3 on battery with its screen off ran Knit's scan only every 17 minutes or so (`dumpsys
bluetooth_manager`), so it can take that long to notice a new peer. Awake, it found the peer within 15 s. With
the session's go-ahead for the phone, wake it (`input keyevent KEYCODE_WAKEUP`) and send the bridge's
`…debug.HEAL` to start a scan.

## Running it

`knit-peer` is the `Mesh` this port's app will run, on the BlueZ radio (ADR 2026-09.5ftc). Build it with
`swift build --product knit-peer`; the binary is `.build/out/Products/Debug-linux-x86_64/knit-peer`.

| Command | Does |
| --- | --- |
| `knit-peer run [--radio-profile android\|ios] [--instance NAME] [--name NAME] [--log debug\|info\|warning\|off]` | runs the node; JSON lines in on stdin, out on stdout, logs on stderr |
| `knit-peer run … --rssi-floor -100 --receive-mtu 247 --send-mtu 8192` | development knobs: a promotion floor below Android's −90 dBm, the L2CAP receive MTU (65535 by default), and the largest SDU written (247 by default, never above what the peer offers or 8192) |
| `knit-peer run … --feed window\|pace` | the file feed's A/B switch (ADR 2026-10.xwjc): `window`, the default, clocks a file to a peer that reports by its reports and reports a file coming in at the window's cadence; `pace` feeds at the 4 KiB/s budget and reports every 2 s, as Android's `…debug.LINKTUNE --es feed pace` does |
| `knit-peer run … --ratchet\|--no-ratchet` | the forward-secrecy ratchet's switch (ADR 2026-10.5sk9, ADR 2026-10.b4yk), on by default since the flip: the peer keeps its prekeys beside its identity, publishes the newest with the ratchet's bits (`0x1C015F`, `CAP_LINK_PROOF`, `CAP_BLIND_ADVERT` and `CAP_LINK_SEAL` included) in its profile, and seals and opens DMs and the group form with the ratchet. `--no-ratchet` makes it a v1 peer: its profile is `0x1C000F` with no prekey, though its HELLO still carries `1c215f` (`1c315f` in the `ios` profile) and its advert the low byte, `0x5F`. `--ratchet` names the default; the two together are refused. `interop.py`'s `Peer(ratchet=False)` passes `--no-ratchet` |
| `knit-peer run … --pq\|--no-pq` | post-quantum's switch (the `pqxdh` contract, §2; ADR 2026-12.w2fp), on by default beside the ratchet since the paired change's interop run passed (revision 35), and still on since revision 43 narrowed the app's default to Debug builds (a Release build defaults off; knit-peer is a lab tool), and `--pq`, the default, is still taken. On, the peer mints the KEM prekey in the peer's identity file, publishes `pqkeys` and signs `CAP_PQ` with `pqv` (`0x11C015F`); it needs the ratchet, so `--no-ratchet` alone turns it off and `--pq --no-ratchet` is refused. `--no-pq` stands in for an iPhone on iOS 18 to 25 (trial T5): v3 both ways, no bit, and it relays `pqkeys`. Once the identity has published, or pinned a peer's ML-DSA key, post-quantum stays on whatever the flag says, and `--no-ratchet` is refused. T5's `--no-pq` therefore needs an identity that never ran with it on, as `interop.py pq`'s fresh `keygen` gives. `interop.py`'s `Peer(pq=True)` passes `--pq`, `Peer(pq=False)` `--no-pq`, and the default neither, so every other run's peer now has post-quantum on |
| `knit-peer run … --blind` | starts airing a rotating tag in place of the node id, as a debug iPhone with its switch on does (ADR 2026-11.prsp): the `ios` profile in its GATT payload under `FLAG_BLINDED`, the `android` profile as service data. The gate is always open, so `advert` turns the switch while the peer runs, `--blind` or not |
| `knit-peer run … --lying` | the trials' lying switches, off unless given: five control commands that lie about a profile photo and our profile, `impostor`, which claims another node's id on the links, and the `pqxdh` trial T6's three forges ("Lying on purpose") |
| `knit-peer run … --seal on\|off\|downgrade\|plain-reply [--flip-sealed-bit] [--psm PSM]` | the `link-seal` trial's switches (ADR 2026-11.6zhj, the contract's T5 and T6), `on` unless given; none is in an app build. `off` seals nothing and airs no flag, as Android v2.11.0, and closes on a `KEY_SHARE`. `downgrade` strips the advert's `FLAG_LINK_SEAL` but keeps `CAP_LINK_SEAL` in the HELLO, dials plain, answers a plain dial claiming the bit, and skips its own responder-side refusal, so the target's dialer-side refusal is what runs. `plain-reply` answers a sealed dial with a plain HELLO claiming the bit. `--flip-sealed-bit` (BlueZ only) flips one bit at offset 5 or later in each link's first sealed frame after link-up, so the far end's reader still parses it and counts a frame that fails to open. `--psm` (BlueZ only, 128 to 255) listens on that LE PSM instead of the kernel's. Give a fresh one at every `--seal` change, never 128 (the kernel's own, the PSM a run without `--psm` gets) and never the last one used: a target holding the old GATT payload then fails at connect and reads it again, where a no-reply sealed dial never forgets a flagged payload (the contract's revision 2) |
| `knit-peer run … --never-sight NODE_ID[,NODE_ID…] --no-gatt-payload` | test switches, BlueZ only: never report those nodes as sighted, so the peer never dials them and admits their dials unsighted; and, in the `ios` profile, serve the doorbell without the payload characteristic, so a phone that reads payloads (A3) files the peer as a stranger and never sights it |
| `knit-peer run … --only-link NODE_ID[,NODE_ID…]` | a test switch on both hosts, in the link manager (knit-ios #58). The peer links with the named nodes and no others, both ways. Every other node's HELLO is closed unanswered and never registered, logged as `link refused <id>: not on the allow list`, so a `--flood` or a lie reaches no phone nobody named. `deny-link` and `allow-link` still work inside the list, and `allow-link` on an unnamed node lets nothing in. Unnamed phones still dial the peer, and each refused dial costs the dongle an ACL connection, during which the RTL8761BU advertises nothing. An id from `keygen --above` keeps clear phones from dialing, but a blinding phone dials every clear advert. In the `ios` profile the peer still reads the GATT payload of each unnamed UUID-only iPhone, which costs that phone a connection. The peer dials a blinded advert only once a presence key, a claim or a hint resolves it to a named node, and the proof still decides: a tag dial that proves an unnamed id closes before our PROOF. Most pairs link as before, because a blinding phone dials a clear peer. Two wait. With `--blind`, a named phone whose tag sorts below the peer's leaves the dial to the peer until a rotation on either side flips the order. In the `ios` profile, a named blinding phone without `FLAG_DIALS_GATT_PEERS` never finds the peer, and the peer won't dial it until a key or a claim names it. In the first case run the peer clear or wait for a rotation; in the second, use the `android` profile. A link made earlier in the run helps only briefly: its hint lasts while the link is held, and its `TAG_NEXT` claim about one rotation past its end. Only presence keys the phone has sent the peer last longer. `status` reports the list as `onlyLink`, sorted, or `null` without it |
| `knit-peer scan [--seconds 20] [--advertise android\|ios]` | lists the Knit nodes in range, never dialing, and links a node that advertises only the UUID just long enough to read its payload; `--advertise` also shows the advert |
| `knit-peer stranger [--payload none\|forged] [--rotate 20] [--seconds 1800]` | a test stimulus for knit-next #154, BlueZ only (knit-ios #3): advertises the `0xFE30` UUID as a device that is not Knit's, and registers the advert afresh every `--rotate` seconds. With LE privacy on its adapter it advertises from a resolvable private address, which changes on the controller's RPA timeout; a registration alone does not change it on the dongles ("What the stranger trial showed"). `none` serves the doorbell alone, so a reader files a stranger. `forged` serves a valid payload naming `zzzzzzzzzzzzzzzzzzzzzzzzzy`, the highest node id, which no phone dials. It hangs up on any dialer before a HELLO, so it never links |
| `knit-peer keygen [--above NODE_ID] [--below NODE_ID] [--instance NAME]` | keeps a new identity whose node id sorts inside the window, with the old name and photo |

- **Every command checks the adapter first.** `--adapter` defaults to `hci1` and `--adapter-address` to
  `$KNIT_ADAPTER_A`; with neither, the peer stops and asks for one. An adapter with another address stops the
  peer before anything opens.
- **`hci0` is refused by name** unless `--shared-adapter` is given, with its address (`--adapter hci0
  --adapter-address "$KNIT_ADAPTER_RESERVED" --shared-adapter`). A shared adapter keeps the links other
  devices hold: at start the peer drops only links on an adapter of its own, and it only ever drops links it
  made. `.agents/rules/devices.md` says when it may be used.
- **State** lives in `~/.local/state/knit-peer/<instance>/`: `identity` (0600) and `profile.json`, which keeps the
  profile version and publish stamp across restarts, `profile-frame` (0600), the profile frame last published, which
  every restart serves again since custody starts empty (ADR 2026-11.xfcq), and `avatar.jpg`, the peer's own photo,
  which `profile.json` names. Custody, peers, messages and every other blob live in memory.
- **Control lines** are JSON objects with a `cmd`, and an optional `tag` that the reply echoes. `KnitControl`
  holds the protocol, and a debug build of the app speaks it too, over USB or Wi-Fi (ADR 2026-09.kwa8,
  ADR 2026-10.dz8d): `status` (with `avatarHash`, our photo; `files`, the FILE records received, refused and sent;
  `blobs`, the blob holder query's counts under Android's bridge names less their `blob` prefix, from `queriesSent`
  to `pullThroughs` (ADR 2026-10.6e5t in knit-next); `footprint`, the size of each table the mesh keeps in memory, blobs wanted and files queued among them; and
  `router`, what the router has admitted, relayed and refused; `linksProven`, `linkProofFailed` and `linkClaimRefused`,
  the link proof's counts under Android's names (knit-ios #25); and `typing`, who the mesh holds typing where, as
  `{conv: [node id, …]}`, the shape of Android's `STATE.typing`), `peers` (names, aliases, safety numbers, each
  peer's `avatarHash` shown and `advertisedAvatarHash`, `blocked`, and the `prekeyId` of the ratchet prekey pinned for
  it, or `null`), `links` (links and sightings), `room` (`text`), `dm` (`to`,
  `text`); `room`, `dm` and `group-send` also take a `photo` as base64 and its `mime`, `image/jpeg` when absent, and
  then need no `text`, and their replies name the `attachmentHash` the photo is kept under (ADR 2026-10.6cas); a
  `replyTo`, the id of a message held here, makes any of them a reply quoting it, as Android's composer would under
  knit-peer and as the app's does under its bridge, and one not held is refused (ADR 2026-10.mn29); `mentions`, a
  list of node ids, mentions those people, each under the app's label under its bridge and the stored name or alias
  under knit-peer, and one whose "@" and name the `text` doesn't carry is dropped, as the composer drops it (ADR
  2026-10.nbhj),
  `accept` (`conv`), `name` (`name`, `status`, `openToChat`), `avatar` (`jpeg` as base64, a `path` knit-peer
  reads, or `clear`; ADR 2026-10.nh55), `deny-link` and `allow-link` (`peer`; a denied
  phone's unresolved tag costs one dial per rotation, address and start (and one more after 90 s unheard), which
  proves the id and closes before our PROOF, ADR 2026-11.sv5t), `block` and `unblock` (`peer`; a blocked peer's frames are still carried, relayed and ticked, and `status`'s `dropped` counts
  what stopped at delivery under `blocked`, ADR 2026-10.5wgg),
  `digest` (live custody ids and their fingerprint), `custody` (every live frame, and for a sealed chat who it is
  wrapped to, its seal's `v` and whether it is the ratchet's `groupForm`), `messages` (`conv`, `limit`; each message carries its `kind`, 0 for a message and Android's
  notice codes for a status line, a photo's `attachmentHash`, `attachmentMime` and `attachmentHeld`, whether its
  bytes are here, `moderation`, `flagged` or `waiting`, when the content filter flagged it or has yet to screen
  it, ADR 2026-10.e4kz, `reactions`, `{reactor: emoji}` as Android's bridge reports them, and a reply's `replyTo`,
  `{id, authorId, author, snippet, hasAttachment}`, where Android's bridge reports `replyToId`, `replyToAuthor` and
  `replyToSnippet`, and its `mentions`, `[{nodeId, name}]`, left out for none, as Android's bridge reports them since A8),
  `delete-message`
  (`id`) and `delete-chat` (`conv`; its reply's `deleted` says whether there was anything to delete), which delete
  here and send nothing, a group keeping us as a member (ADR 2026-10.u7cq), `react` (`id`, `emoji`; the same emoji
  again takes it back, and the reply's `emoji` is what we hold now, `null` once taken back; it goes out in the clear,
  ADR 2026-10.ehe6), `typing` (`conv`, or `to` for a DM's peer as Android's bridge takes it, the room when both are
  left out; one cue, one hop and in the clear, at most once every 8 s a thread, and the reply's `sent` says whether
  this one went, ADR 2026-10.29z9), `ratchet` (every pinned peer's DM ratchet state under the keys of Android's
  `RATCHET` dump, `peers`, and `prekeyId`, the prekey our profile names; with `reset`, a peer's node id, it first seals
  a reset toward that peer past the heuristic and says `forcedReset`, `declined` with Android's reason or `null`, and
  `reRooted`. Since P5a the reset goes out signed and flooded, as Android's bridge sends one, and with the ratchet's
  switch off it is declined. `seals` counts how our DMs were sealed, under Android's metric names: `dmSealedV2` for
  every ratchet seal, `dmSealedV3` for the compact ones, and `dmSealedV1Fallback`. `receipts` counts our receipts and
  ticks, under `MeshMetrics.Receipts`' names, since P5d: `receiptsSealed`, `receiptsSealedFallback`,
  `receiptsCustodied` for escalated batches, and `receiptsRidden` for the room ticks that rode. `answers` counts the
  inits our sealed profile answered (`introsAnswered`, since P5e), and `groups` the group form's seven counts under
  `MeshMetrics.Groups`' names, since P7d: `groupSealedRatchet`, `groupSealedV1Fallback`, `groupSeedsSent`,
  `groupSeedsAdopted`, `groupSeedsHeld`, `groupSeedsReplayed` and `groupKeyRequestsSent`, without the two root counts,
  which belong to `gr`; ADR 2026-10.5sk9),
  `contact-link` (our contact link, signed now, as `url`, `scheme` and `compact`, what Android's bridge prints for
  `INTRO --ez card true`) and `add-contact` (`text`, a contact link or a scanned code: their key pins, their conversation
  is accepted and their key asked for, as Add contact's preview does; `scan`, true, takes the scanner's path, which
  verifies them and asks for their key instead; either way they get a request to add us back once their profile pins,
  ADR 2026-11.a25p; `unblock`, true, unblocks them first; the reply names the `peer`, and refuses our own
  card, another key pinned for the id, and text that is no card, with Kotlin's reason; ADR 2026-10.tpr5),
  `advert` (the blinded advert, ADR 2026-11.prsp: the gate and the switch, `form` `clear` or `tag` and never its bytes,
  `epoch`, the last install's cause and tag facts, the turn, `restartsLeft`, `peers[]` by id or handle with `iDial` and
  `linkedAs`, `links[]` with `dialedByMe`, `tagAware` and `blinded`, the writer's `counters`, and on the iPhone `gatt`, its
  GATT server's layout and serials; `blind`, `on`, `off` or `clear`, stores the switch first and answers `applied` or a
  `why` once the air follows, within about 6 s) and `advert-rotate` (one forced rotation, or its `why`: `radio down`,
  `clear`, `announced`, `grace` or `throttled`; each spends one of the slot's four restarts),
  `stop` and `start` (the mesh, as Settings' Stop and Start do), and
  `quit` (the peer exits; the app's bridge only closes the connection).
- **Group commands** (ADR 2026-09.n393):
  - `group-create` (`members`, the others' node ids) makes a group, or opens the one they already share. Nothing
    is sent until its first message.
  - `group-send` (`conv`, `text`), `group-rename` (`conv`, `name`) and `group-leave` (`conv`) act on a group.
  - `group-photo` (`conv`, and `jpeg` as base64 or, on knit-peer alone, a `path`) sets an accepted group's photo and
    floods a `groupupdate` (ADR 2026-11.ra3t). There is no `clear`: a group's photo is replaced, never removed. The
    app's bridge reads no file a client names, for `avatar` too, so send the photo as base64 there. knit-peer keeps a
    group's photo in memory alone, unlike its own `avatar.jpg`, so a restart loses the bytes of one it set while its
    members still decide on it; set it again after a restart.
  - `groups` lists every group held, left ones included, each with its decided `photoHash` (printed only when it is a
    blob hash) and the `photoShownHash` it draws, `null` until the bytes are here and the group is accepted. `status`
    counts them.
- **Events** are `ready` (with `radioProfile`, and `host` and `version` from the app), `link` (`up` true or false), `profile`, `message` (with `request` for a stranger's
  first DM or group, a photo's `attachmentHash` and `attachmentMime`, a reply's `replyTo`, and its `mentions`), `sent`, `delivered`, `reaction` (`id`,
  `from` and `emoji`, `null` for one taken back, whenever someone's reaction to a message held here changes), `typing`
  (`typing`, the whole picture as `status` gives it, whenever someone starts, stops or lapses), `radio` (`state`:
  `on`, `off`, `unauthorized` or `unsupported`), `group` (`id`, `name`, `members`, `departed`, `left`, `photoHash` and
  `photoShownHash`, whenever a group changes), `attachment` (`hash`, once a message's photo has arrived) and
  `contactRequest` (`from`, once someone who added us raises a request where none stood; ADR 2026-11.a25p).
- **Log lines** carry `ms`, the wall-clock time, so they line up with a phone's logcat.

`scripts/interop.py` runs checklist L against one phone through knit-next's debug bridge: `check` in either
dial order (`--blank-name` for alias parity, `--expect-avatar` and `--peer-avatar` for photos both ways,
`--radio-profile ios` for the A1 group), `refusal` for the `ios` profile against Android 2.7 only (every A1 build
admits the dialer it expects refused), `replace` for A1's stale-link rule, `soak`, `relay` (the same two photo
flags pull photos through the middle peer), `android-rings` for companion change A4,
`android-reads`, companion change A3's device gate, `android-strangers`, knit-next #154's, and `contact-request`,
ADR 2026-11.a25p's one-sided add each way against an Android emulator on knit-next's `emulator-hci-bridge.sh`. It needs the
session's go-ahead for the phone (`.agents/rules/devices.md`). It keeps the run on that phone:

- **Before the peer starts**, it scans and picks a node id that no other phone in range dials.
- **Once the peer is up**, it refuses every other phone with `deny-link`, and then any node it sights later
  (`soak`, `relay`).

`soak` is MVP item 11's hour against that phone: room posts both ways, 20 a minute in all. With `--extras`, the
phone also reacts, types, sends DMs and posts photos, and the peer DMs back. It checks why each link ended, every
post's arrival and tick, the footprint against the caps, memory through the second half, and custody at the end,
and writes `.build/interop-soak/<start>/`.

`iphone-photos` sends photos both ways between the iPhone and the phone in Nearby, a DM and a group (ADR
2026-10.6cas): a fresh picture each way, so no node already holds it. The iPhone sends through its bridge and the
phone through its debug bridge's `SENDIMG`. The phone's log shows the iPhone's photo come in whole, and the
iPhone's `messages` shows the phone's photo held. The app's bridge then answers `photos` (`conv`): whether each
photo in the thread decodes as the thread draws it, a sealed one opened with its key. Android's bridge says nothing
of the kind, so the run keeps a screenshot of the phone's thread for a person to look at.

`relay` rehearses MVP item 7's line with a second peer on `hci0`, which needs its own go-ahead; `iphone-relay` runs
the line itself, with the iPhone in the middle ("What the iPhone showed"). The line is the
phone, then peer A on `hci1` in the `ios` profile standing in for the iPhone, then peer B on `hci0`, which refuses
the phone. Both peers sort above every phone, and A above B, so A dials the phone and B and nobody dials either.
Posts and DMs go both ways across A, and the three custody sets must converge.

`android-rings` is `iphone-rings` the other way round: Android rings the doorbell of a peer whose HELLO asks for it,
which is companion change A4 (knit-next `c3191717`, its ADR 2026-09.dqvb). The phone must run a debug build that
has it, and the first step checks that before the peer starts. A debug build logs a `bt state`
line every minute, and only an A4 build's counts `doorbells=` and `rings=`, so a line without them ends the run.
The peer then runs on `hci1` in the `ios` profile. Its GATT application serves a doorbell that counts rings
(`status.rung`), and its HELLO carries `CAP_DOORBELL`. `--link` picks whose link it is:

- **`dialed`**, the default, needs A3 too, and a `bt state` line with `gattPayloads=` shows it. The peer's id sorts
  below the phone's, so the phone reads its payload and dials it, and the ring tests a link Android dialed, whose
  capabilities came from the peer's HELLO reply. A phone with the flag set is waited for; one with it clear would be
  dialed by the peer as well, so then the peer runs with `--never-sight` for the phone.
- **`accepted`** is the link A4 rang before A3. The peer serves its doorbell without the payload
  (`--no-gatt-payload`), so an A3 phone takes it for a stranger and never sights it, and its id sorts above the
  phone's, so it dials the phone whatever the phone's flag.

The run checks five things in turn:

1. The phone logs `bt doorbell found <peer>` and rings the peer for its link-up frames.
2. The back-fill drains, and custody converges within `--converge-timeout` (600 s). A phone with knit-next's ADR
   2026-09.g64k sends each sender's key ahead of their backlog, so the fresh peer keeps all of it. It kept no key
   proofs before database v16, so frames from senders it pinned before its upgrade may stay behind until they
   expire. Those are allowed, and counted, as long as the peer holds nothing the phone lacks and dropped them
   for want of a key. The step also reports how many keys the phone served meanwhile, to anyone.
3. A room post from the phone, sent through its debug bridge, rings the peer again, and so does a DM. Android rings
   as it queues a frame, not as it writes it, so the run waits for 6 s with no ring, sends, and wants a ring
   within 8 s. That ring is the post's, even while the post itself waits in the link's queue.
4. The phone logs `bt ring <peer>`.
5. Neither side drops the link.

Last, the post and the DM must each reach the peer within `--arrival-timeout` (600 s) of being sent, and the step
reports how long each took. On `hci1` that can be minutes, behind the digests the phone queued during the back-fill
("Why the frames were late").

`android-reads` is companion change A3's device gate (knit-next ADR 2026-09.kwq2, merged in `f3f9cb9d`). The phone
runs an A3 debug build, whose `bt state` line counts `gattPayloads=` and `gattReads=`; the first step checks it. The
peer runs on `hci1` in the `ios` profile, serving its payload and its doorbell, and `--order` puts its id on one side
of the phone's:

- **`peer-below`:** the phone logs `bt gatt read <address> → <peer>`, dials the peer (`bt connect ok`), finds its
  doorbell on that link and rings it for the link-up frames. The peer must never dial the phone. A phone with
  `FLAG_DIALS_GATT_PEERS` set is waited for of the peer's own accord, and the run checks that it was. With the flag
  clear the peer would sight the phone, dial it, and refuse the phone's dial as one it makes itself, so the peer then
  runs with `--never-sight` for the phone: it holds its dials and admits the phone's unsighted.
- **`peer-above`:** the phone reads the payload and never logs `bt initiating to <peer>`; the peer dials, and the
  phone logs `bt accepted client <peer> (Admit, sighted=true)`, a sighting only the read can have given it. The peer
  refuses the phone until the phone has logged the read, or its dial could land first and be admitted unsighted.

In both orders every `bt gatt read` names a node without service data, never an Android phone the scan heard, and the
link must hold. The run reports the first link's time from the peer's start, MVP item 2's measure.

`android-forgets` shows each of the payload lifetime's forget rules firing once on the phone, through its `bt gatt
forget <address> (dial|hello <node>|quiet)` lines (ADR 2026-09.xzpt, amended 2026-09-29). Every peer on `hci1` has the
adapter's address, so each new identity is a node taking a reused address. In order: a peer below the phone is read,
linked and stopped, and the phone's redial fails (`dial`); the run then waits 30 s for the stack's own connect to
lapse. A peer above the phone is read and stopped, and nothing advertises for a minute of the phone's scanning
(`quiet`, which on a floored scan can take minutes). A peer above is read and stopped, and a new identity above it
dials in at once (`hello`, on a link the phone accepted). A peer below is read, linked and stopped, and a new identity
below it answers the phone's redial on the same PSM (`hello`, in the reply to the phone's dial).

`android-strangers` is knit-next #154's device trial (knit-ios #3). The phone runs a debug build with #154
(`8246d2ec`), whose `bt state` line carries `gattBudget=`, and the first step checks for it. `knit-peer stranger` runs
on dongle B with LE privacy on, set through `knit-hci b btmgmt` before the run and cleared after it however it ends,
and an RPA timeout of `--rotate` seconds (20), sent as HCI LE Set Resolvable Private Address Timeout through `knit-hci b
hcitool`, so B's address changes that often. `--quiet` pauses the other Android phones' meshes for the run, since
their links hold the phone at its floor scan.
A knit-peer in the `android` profile on dongle A sorts below the phone, so the phone dials it. Every `--cycle`
seconds (180) that peer refuses the phone and then allows it again, for a fresh promotion and dial. Thirty minutes
outgrow logcat's buffer, so the phone's transport log streams to `.build/interop-strangers-logcat.txt` for the whole
run, and the run grades it at the end:

- `reads-within-budget`: of every `bt gatt read` that ended, less those `bt gatt confirmed` refunded, at most 12 in
  any 10 minutes.
- `budget-spent-logged`: at least one `bt gatt budget spent`.
- `dials-not-starved`: no `bt initiating to <peer>` more than 12 s after the first `promote=` naming the peer.
- `stranger-rotated`: the phone read more than 12 addresses. Fewer means privacy did not rotate dongle B's address.

The summary also gives the reads begun per minute, the count of `scan paused: connect in flight`, and the
`gattBudget=` values seen. btmgmt quits at the end of its input before
its replies arrive, so `_privacy` feeds `knit-hci b btmgmt` one command every 2 s and closes the input after the last.

Every run that drives the iPhone and judges advertised ids holds the iPhone's own `advert` switch off, as each Pixel's
`ADVERT` is (`IPhoneAdvert`, ADR 2026-11.prsp), unless `--keep-blind`: a switch already off is left alone; one on is noted in
`~/.local/state/knit/interop-iphone-advert.json`, turned off for the run, and put back after with Knit brought to the front
by the Mac's devicectl first. A run that died before it could is put right by the next run's first step, and a restore that
cannot reach the bridge prints the `bridge` line to run by hand. With `--keep-blind` and the iPhone's switch on, `iphone`
judges a blinding iPhone toward a clear phone: the iPhone dials it, neither side refuses the other as legacy, and with
`--edge-wait N` it waits for the next slot edge (when it is within N seconds) and checks that the iPhone announced its tag in
`TAG_NEXT` and rotated, and that the phone knows the iPhone by a tag from then on.

`iphone-rotate` is the scriptable part of ADR 2026-11.prsp's Phase 3 probe. It turns the iPhone's switch on for the run,
links the phone and knit-peer's `ios` profile on dongle B (with `--gatt-reads`, a GATT client of the iPhone), and forces
`--rotations` rotations (10) through `advert-rotate`, waiting out `grace`, `throttled` (two minutes after each, since the
rotation sends its form to both links) and `announced`. After each, both the phone and the peer post, which rings the
iPhone. From the iPhone's log over USB it checks each rotation's `ble serving the payload's service <serial>` and a `ble
removed the payload's service <serial>`, that the doorbell's service kept its serial, that no `ble matched an added service
by order, not identity` appeared (counting `ble looks again at the services of`), that the iPhone logged as many `ble rung by`
lines as the phone's `bt ring` lines and the peer's doorbell writes together with no `bt doorbell absent`, and that both
links held. The peer runs at debug for its writes (`bluez ringing`, less any `bluez could not ring`): rings that wait on
one doorbell lookup go as one write, so its status `rings` can count more. The run stops when either link never comes up, since
every check after it would pass with nothing to judge.
The summary lists each rotation's serials, source and whether it aired a random tag. `--btmon PATH` captures dongle B's HCI
traffic through `knit-hci b btmon` for the handles and any Service Changed indication, which the script does not read.

`iphone-blind-reads` is companion change A11's trial (the `blind-gatt-reads` contract, step 5). It needs no dongle. The
iPhone's switch must already be on when the run starts, set over the bridge and then Knit relaunched, because the run
flips nothing on the iPhone (run 3a7576, below). Both phones' switches go on for the run: the contact phone (`--device`, the iPhone's contact
both ways) and the stranger phone (`--second-device`, which has the iPhone in its contacts but not the other way round).
It reads each phone's logcat through `LogcatCapture` and the iPhone's log over USB, so Knit has to stay in front and the
iPhone unlocked. First it stops the iPhone's mesh until both phones forget its payload, then starts it, so the first read
on each phone is of a tag no link has announced. A gate follows the first links. It fails the run before its loop if the
restart left an unpublish unanswered, if bluetoothd (read over USB) rejected a channel on the iPhone's PSM, or if no
Pixel's own dial linked, after cycling a Pixel whose order gives it the dial or rotating a Pixel's tag up to three times. After that it goes slot by slot. Both phones post every three minutes,
which rings the iPhone. At each edge it checks that the iPhone announced and turned its tag with both links up. Ninety
seconds past the edge it cycles each link (`deny-link`, then `allow-link` on the iPhone), so the pair relinks by the new
slot's tag order. Every second edge is early instead until `--edges` (2) late ones have passed, and after that the kind
still owed comes next (late for a missing dial order, early for a missing dial-back): both links are cycled 15 s past it, so a relink comes inside rule 4's window while each phone still holds the last slot's payload. That
is run 223e21's case below, and Android's stale-read rule (the contract's §5). It stops once `--edges` late edges have
passed, both dial orders have shown for both phones, and the iPhone has dialed each back within 65 s of an early edge, or
after `--max-edges` (6). Two steps report whether the no-redial check met its cases: the iPhone's early dial-back, and,
as the control, a phone dialing the iPhone again once a link ended. Each is inconclusive if the tag order never gave it. The captures decide the rest. Each read resolves by key on the contact, and under a handle on the
stranger until its first link. Each link's dialer must match the phone's order, links up 40 s before an edge must still be
up 70 s after it, and no phone may dial a linked iPhone. The `(tag)` refunds must square with `gattBudget`, rule 4's
forgets must land 35 to 65 s past each edge, and the seal counters, legacy refusals and rings are checked on all three. A
lookup before the doorbell's service is up only happens by chance, because a blinding iPhone publishes its listener only
once that service is served, so `doorbell-settles` stays inconclusive unless one happened. The tag order is random each
slot, so a run that never saw one side dial counts as inconclusive rather than failed. A link that ends in a phone's own Bluetooth adapter restart
(`bluetooth adapter off` to `on`, or torn down `(adapter off)`) leaves its edge unjudged, and each phone's
`adapter-restarts` step lists every restart and reads inconclusive when there was one, since a stack crash and a user's
toggle look alike. At each edge the run also records
whether each phone sent the iPhone a `TAG_NEXT` (`bt tag next → <iPhone>`). When one didn't, it records that phone's
`TAG_NEXT_*` refusal counts, its `ADVERT` view of the link and the iPhone's HELLO capabilities. That is a record, not a
judgment: it is there to catch the Pixel 3's missing announcements if they come back.

`scripts/soak.py` is the other way round: a night against every Knit phone in range, driving none of them, so it
needs no go-ahead for a phone. The peer takes a node id above every phone's and dials them all, since this adapter
cannot be a central and a peripheral at once. It then sends traffic by phase, the way knit-next's lab soak does:

- **shakeout:** MVP item 11's hour, at 6 posts a minute.
- **sparse:** a post every few minutes.
- **dark:** only a burst or a round of DMs every hour or two, so the phones can doze.
- **mixed:** a last hour of steady posts.

Its posts carry knit-next's audit keys (`soak …` and `burst …`), so that repo's `.private/scripts/soak/cleanup.sh`
can purge them from the fleet afterwards; running it drives every phone. `status` and `report` read a run's
directory while it runs, and `report` checks it against item 11: crashes, why each link ended, custody, the
footprint, memory, and tick and DM delivery by phase.

## Lying on purpose

`knit-peer run --lying` turns knit-peer into a neighbour that lies about a profile photo and about its own profile, so
the photo ceiling and the profile door of ADR 2026-10.r88m can be tried on air (the `door-cap-lying-peers` order).
Without the flag nothing is wrapped and the peer is the honest one. With it, nine control commands set the lies, each
undone the same way, and nothing lies until one is set. The sixth, `impostor`, is the `link-hello-proof` trial's (its T4
and T5, knit-ios #25). The last three are the `pqxdh` trial T6's, which test the downgrade lock against a phone that has
already pinned this peer's post-quantum key.

**None of it is in a Knit app build.** The lies live in the `KnitPeer` module, which only `knit-peer` and
`KnitPeerTests` depend on, and the app's debug bridge speaks `KnitControl`, which names none of the commands.
`KnitPeerIsolationTests` checks both, and that the `Knit` product's target closure never reaches `KnitPeer`.

| Command | Set | Clear | What goes out |
| --- | --- | --- | --- |
| `lie-blobhas` | `{"hash":H,"size":N}` | `{"hash":H,"clear":true}` | each `blobhas` answer naming H claims `have` at N bytes, held or not (a `sending` answer keeps its state and ETA); hashes nobody asked about are never added |
| `junk` | `{"hash":H,"bytes":N,"declare":D}` | `{"hash":H,"clear":true}` | H reads as held, N bytes of junk fixed by the hash and offset, so the engine's own feed streams them; H's ATTACHMENT header declares D bytes, or no size when `declare` is left out |
| `advertise-photo` | `{"hash":H}` | `{"clear":true}` | an ordinary profile edit naming H as our photo, cleartext and sealed; H is withheld from our own reads, so a copy we hold is never pushed or served |
| `pad-profile` | `{"signedBytes":N}` | `{"clear":true}` | our profile signed once with its status padded to exactly N bytes of `signed`, a fresh stamp and version, written on every link once our HELLO and theirs have crossed, and on each new link while set |
| `ask-blob` | `{"hash":H,"peer":P}` | (once) | one plain unsigned `blobreq` for H on P's link, shaped as the engine's own, which our engine never learns of |
| `classical-init` | `{"peer":P,"text":T,"form":"v1","reset":true}`, `text`, `form` and `reset` optional | `pad-profile`'s `{"clear":true}` | a DM to P under a fresh classical X3DH init, v2 and signed, flagged `FLAG_RESET` (a classical reset) with `reset: true`, or a v1 DM with `form: "v1"`, written on every link as `pad-profile`'s forge is. P must be pinned with a prekey. It is built from the stores apart from the engine (`PqForge`), so our session with P stays as it is. Under the `pqxdh` contract's revision 41, a P that locked us reads the unflagged init read-only, uncounted, and shows its DM, then re-roots with its owed v4 reset; it refuses the flagged one, counts `pqDowngradeRefused`, hides its DM and sends a v4 reset unless its 6 h undecryptable floor is shut |
| `drop-pq-bit` | `{}` | `pad-profile`'s `{"clear":true}` | our profile at a higher version without `CAP_PQ` or `pqv`, signed once and written as `pad-profile`'s is, with its marker. A P that pinned the bit keeps it, sticky |
| `forge-pqkeys` | `{}` | `pad-profile`'s `{"clear":true}` | our `pqkeys` at the next version under a fresh ML-DSA key, the KEM prekey's real signature kept, written on every link. A P that pinned our key refuses it and counts `pqPinRefused` |
| `impostor` | `{"legacy":B,"claim":X,"dial":T}`, each optional | `{"clear":true}` | on each link that opens from then on: with `legacy`, a HELLO as Android v2.10.1 writes it, with no `CAP_LINK_PROOF`, no nonce and no PROOF, and nothing refused or closed on our side for a claim; with `claim`, a HELLO naming X instead of us, unsigned under `legacy`, and otherwise proved with our own key, so a target that checks finds the keys name another node; with `dial`, T dialed whatever the order, once promotion would. It is done in the link manager (`LinkManager.Impostor`), never by rewriting bytes. `legacy` also skips the seal: no `CAP_LINK_SEAL`, no `FLAG_LINK_SEAL` in the advert or GATT value, and a `KEY_SHARE` closes the link, as v2.10.1 does. Use `legacy` with `claim`: alone, our own signed profile carries `CAP_LINK_PROOF`, so a target closes the link once it lands (R4) and refuses every re-dial (R1); T3's legacy peer is a real v2.10.1 Pixel |

- **One forge at a time.** `pad-profile` and the three T6 forges share the radio's one injected frame, so setting one
  replaces whichever was set, and `{"cmd":"pad-profile","clear":true}` stops it.
- **The seal.** `--flood` and `--lying` wrap the radio above its `LinkOutbox`, which seals each entry as it leaves the
  queue, so between two sealing builds the junk, the rewrites and the injections go out sealed, in order with the honest
  records, and both modes keep meaning something (ADR 2026-11.6zhj). The wrappers forward `writeKeyShare`, `seal` and
  `dialGotNoReply` under their write lock. Only BlueZ, below them, sees ciphertext, which is why `--flip-sealed-bit`
  lives there.
- **The legacy pose** (the `link-seal` contract's revision 3, T6): `impostor` with `legacy` and `claim` drops the flag
  at once, but a target that already read our flagged GATT payload keeps dialing sealed and gets no reply, so it never
  takes the plain path the pose tests. Run the pose with knit-peer dialing (`dial` set too), or restart it with a fresh
  `--psm` before the target reads its payload. Toward a target holding the claimed phone's profile, R1 refuses it
  (`linkClaimRefused`); toward one that holds none, it links plain and unproven and no seal counter moves, which is the
  first-meeting residual the guarantee leaves.
- **Replies** carry `ok` and the whole `lying` state; `pad-profile` adds the forged `id` and how many links it was
  `written` on, and `ask-blob` says whether the ask was `sent` (queued for P's link). Without `--lying` each answers
  `{"ok":false,"error":"lying switches need knit-peer run --lying"}`.
- **`status.lying`** is `null` without the flag, and otherwise the switches and their counts:
  `{advertisedPhoto, impostor:{legacy,claim,dial}, blobhas:{H:N}, junk:{H:{bytes,declare}}, paddedProfile:{id,signedBytes}, counts:{blobhasRewritten,
  junkHeadersRewritten, junkBytesServed, advertisedPhotoPushed, forgedProfilesWritten:{node:n}, blobAsksSent:{node:n}}}`.
  `blobAsksSent` is the oracle for an ask that went out; `advertisedPhotoPushed` should stay 0.
- **Every lie logs** at `.info` with `lying:` in front, when set, cleared and each time it fires.
- **A profile lie ends at the next start at the latest.** While `advertise-photo`, `pad-profile` or `drop-pq-bit` is
  set, a `lying-profile` marker sits in the state directory. A start that finds it, with `--lying` or without, publishes
  an honest edit at a version and stamp above the lie before `ready`, then removes the marker. A forge is refused unless
  our version is behind the clock, and clearing one always edits, so no receiver is left on a forged profile.
- **What the liar does to itself:** with `junk` set, its own sweep reads the junk size, clears that photo from the
  owner's row on the liar and lets the real copy go for the session. A forge that comes back by relay lands in the
  liar's custody, and an echoed 8,193-byte forge moves the liar's own `profileOversizeRefused`. Read counters on the
  receiver only.

`scripts/door_cap.py` runs the order's five cases against one receiver: `--device iphone --other <adb serial>`, or the
other way round. Peer A on dongle A lies, peer B on dongle B is the photo's honest owner, and the iPhone's `deny-link`
keeps the other phone off the receiver. Each case starts B on a fresh photo, so no earlier mark applies, and they run
in the order 1, 5, 3, 4, 2: case 5 needs A passed over, case 3 restarts A so it never held the photo, and case 2's junk
leaves A declining that photo. Each prints `PASS` or `FAIL` with its evidence, and the run keeps its logs and
`results.json` under `.build/door-cap/<start>/`. It needs the go-ahead for both phones and both dongles, and every
other Knit phone out of range.

What the first trial (2026-10-31) taught the staging, each now in `door_cap.py`:

- **The liar holds junk, never the real photo.** A receiver whose first frames to a new neighbour wait behind its
  link-up backlog asks that neighbour blind once its query wait runs out (Android logs `blob ask … first (neighbour)`
  5 s after `blob query`), and the ask can cross the lie on air. A liar holding the real bytes then serves them, and
  the case shows nothing. Junk at the lied size gets a header the receiver cuts instead.
- **Both phones are refused from the peers' `ready` line.** A fence that swept three seconds in let a peer push a
  1.4 MB photo left in its state from an earlier trial, which the iPhone counted. Clear a liar's own photo too.
- **Against an Android receiver, the peers are keyed above it.** The phone dials peers whose ids sort below its own,
  and backs off every dial a pass refuses: its streak reached 30 and its retry 3.5 minutes. A peer above dials it
  itself as soon as it is allowed. The phone is kept awake (`Phone.wake`), since a dozing Pixel 3 sighted nobody.
- **Wi-Fi Aware carries the trial too.** A Pixel 8 with its Bluetooth off relayed the peers' profiles to the receiver
  over Aware. The receiver's own Aware is switched off for the pass with the debug bridge's `NANOFF --ez off true`, and
  back on after.
- **A phone can hold a dongle.** The Pixel 3 kept a GATT connection to dongle A as central after a pass, and the next
  pass's dials to A timed out. `hcitool -i hci0 con` shows it, and `bluetoothctl` (`select` the dongle, `disconnect`
  the address) frees it without root.
- **Junk to an Android phone is slow.** Its window stays silent, so the liar's feed runs at the paced budget it shares
  with its own pulls, about 750 bytes a second. Case 2 waits up to 30 minutes there.

## What P4 found

Measured on 2026-09-25 against the Pixel 3, less than a metre from the dongle, with three other Knit phones
in range.

- **bluetoothd keeps a link after the channel closes.** On every LE connection bluetoothd attaches its own
  GATT client and reads the peer's services, and that holds the ACL up after every L2CAP channel on it has
  closed. A link from spike (e) was still up hours later. While one is held, the adapter stays a peripheral,
  and this controller cannot advertise connectable while it is one. `Roles` lacks `central-peripheral`, and
  `RegisterAdvertisement` fails with `org.bluez.Error.Failed`. The Pixel's dials then end in the controller
  with HCI status 0x02, cancelled before our advert was ever heard (its `dumpsys bluetooth_manager` snoop
  summary). So the radio asks BlueZ to disconnect a device once its last channel closes, when the plane goes
  down, and at start for any link left from before. With that, the phone-dials order passed 12 of 12 twice.
- **The Pixel advertises quietly.** Knit asks for `TX_POWER_MEDIUM`, and the Pixel's controller picks −11 dBm, so
  the dongle hears it at −84 to −88 dBm while the Pixel hears the dongle at −55. A scan hears it only 3 to 10
  times in 30 s. Other BLE devices nearby come through 20 to 44 times in 20 s, and restarting discovery
  changed nothing. When the peer must dial the Pixel, promotion (12 s of dwell at −90 dBm or better) took up
  to nine minutes.
- **A link the peer dials times out in 420 ms.** The Pixel's HCI log shows every link at a 45 ms interval, the
  2M PHY and 251-byte packets. The supervision timeout differs: 5 s when the Pixel dials, 420 ms when hci1
  does. 420 ms is the kernel's default for connections it makes (`le_supv_timeout`, 0x2a). A Pixel busy
  with three other links misses that much, and the link ends in `ETIMEDOUT`, often within a minute. Only root
  can change it, per adapter and until the dongle is replugged: `sudo scripts/hci1-supervision.sh` writes 500
  (units of 10 ms) to `/sys/kernel/debug/bluetooth/hci1/supervision_timeout` once it has checked the adapter's
  address, and `scripts/hci1-supervision.sh --udev-rule` prints a rule that does it on every plug-in. No normal
  user can read the value back (`btmgmt` hangs, debugfs is root's). With it at 5 s,
  the peer-dials order passed 12 of 12, and the Pixel's log showed the link at 5000 ms. Without it, the
  phone-dials order is the reliable one. `interop.py` loosens the peer's promotion floor to −100 dBm, a
  development aid that nothing may depend on, so that the peer dials a quiet phone at all.
- **Back-fill is slow.** The Pixel sends its custody, 45 to 90 frames, at 0.5 to 0.8 KB/s, one record per write,
  in either dial order and at a 247 or a 65535 receive MTU alike: about two writes a second whatever their
  size. knit-next does not pace it, and the link parameters above are sound, so the Pixel's own stack is the
  limit. A post made meanwhile queues behind it and arrives about 10 s late. Posts made once custody has
  converged arrived in 1.3 to 2.9 s, within the MVP's 5 s.
- **The kernel binds to any address.** An LE socket binds and even listens on `00:00:00:00:00:01`, an address no
  adapter has. The BlueZ address check is therefore the only thing that keeps the peer on its own adapter,
  and no test opens a Bluetooth socket.
- **adb over the network goes stale** while the phone sleeps: `adb shell` hangs or returns nothing although
  `adb devices` lists it. `interop.py` reconnects that one serial and retries once.
- **A corrupted stream,** twice, both with the peer dialing: once a record with tag 0 after an `ETIMEDOUT`
  redial, and once a single 65,535-byte read, the whole receive MTU, starting `00 00 00 58`, after 79 s of
  quiet. Android never writes more than 8 KiB, so the kernel handed up a bogus SDU, apparently from a lost SDU
  boundary. The link manager drops the link on it, as Android does, and custody re-syncs after the redial.
  The short supervision timeout above is the likely trigger; the radio logs every read at debug level
  (`bluez chN read …`) to confirm it.
- **The `ios` profile re-registered its advert on every custody change.** The digest cue moves with each frame
  back-fill brings in, and the radio re-registered the advert each time, although neither the UUID-only advert
  nor the GATT value (cue zeroed) changes with it. The kernel logged `Unexpected advertising set terminated
  event` on `hci1` every second or two. The radio now re-registers only for bytes that reach the air.
- **bluetoothd on this machine is degraded.** Since 02:17 on 2026-09-25 it has logged `Unable to register device
  interface` for most newly found devices, about 14,000 times by evening; the log does not say which adapter
  found them. The peer still works, since the phones' device objects already exist. A restart of bluetoothd
  probably clears it, but it would also drop `hci0`'s live connections, so that is the maintainer's call.

## What A1 showed

Run on 2026-09-25 against the Pixel 3, first on the reviewed branch of companion change A1 and then on knit-next
`main` once it merged as `05dc2be1` (knit-next ADR 2026-09.shzv), the peer in the `ios` profile, so the Pixel never
sights it.

- **Android 2.7 refuses, as expected.** In 5 minutes the peer dialed the Pixel 5 times from below its id; 2 dials
  connected, and the Pixel closed each right after the HELLO. 3 never connected, the usual cost of the peer
  dialing.
- **A1 admits in both orders.** The Pixel logs `bt accepted client <id> (Admit, sighted=false)`. From below its
  id the checklist passed 14 of 14 and 13 of 13, and from above it 13 of 13, on the branch. On `main` it passed
  13 of 13 in each order.
- **A1 replaces a stale link.** `interop.py replace` links one peer, freezes it (the kernel keeps its channel
  open, so the Pixel's link goes quiet), then dials from a second process with the same identity. The Pixel
  logs `Replace, sighted=false` and no link-down for the replaced link, and the new link carries posts both
  ways in 1.5 to 4.9 s.
- **`main` holds a link 30 s before it replaces it.** A second dial 11.8 s and 22.4 s into the hold was refused
  (`bt refused client <id> (sighted=false heldAgeMs=…)`), and one 31 to 34 s in replaced the link. `interop.py
  replace` shows the two in turn: the refused process does what the radio always does when its last channel on a
  device closes and disconnects the phone, which ends the shared ACL and the first link with it, so the trial
  links again before the replacement.
- **The rig's weak spot is the shared ACL.** Two peer processes share one ACL to the phone, and in two of the runs
  on `main` the new link ended from this host 40 s after the replacement, with nothing in bluetoothd's log. In
  another, both processes crashed at once, when a write to their log file failed and `FileHandle.write(_: Data)`
  trapped (a CI container had just exited on this 98 % full disk); knit-peer now drops a line it cannot write.
  None of this is A1's: the replaced link's end never took the new link down.
- **The Moto G admits in both orders too.** It runs a TrebleDroid GSI (Android 14, LineageOS's stack) and logs
  `Admit, sighted=false` from below and above its id, and the two A1 phones still link to each other as before.
- **The Moto G loses what the peer sends it.** In 3 of 3 full checks with the default SDUs (up to 8192 bytes) the
  profile arrived and nothing after it did: no room post, no DM, no tick, and `unknown record type 0` when the
  link ended, so its reader had lost its place in the stream early on. With `--send-mtu 247` the same check
  delivered everything. Short probes at 512 to 8192 bytes, without the check's long back-fill, delivered their
  post every time, one of them with a bad record at close. The suspect is its stack reassembling a many-packet
  SDU while it is itself sending hard; not proven. The Pixel 3 takes 8192-byte SDUs throughout. Android reads
  the channel as a stream, so the radio now writes SDUs of 247 bytes by default.
- **A third phone's frames wait out the SeenSet.** The Moto G's back-fill carries the Pixel's frames ahead of the
  Pixel's profile, so a fresh peer drops them for want of the key (57 in one run), parks 16, and marks all seen;
  41 stayed unconverged through each check. Android's router marks a frame seen before it verifies it too
  (`MeshRouter.handleInbound`), so both platforms converged only after the 10 minutes. knit-next's fix (its ADR
  2026-09.9xuu, branch `fix/custody-converge`) serves profiles first and parks a whole custody quota per
  sender, and this port mirrors both (`CustodySync.missing`, `PendingInbound`).
- **A replaced link is not a new neighbour to Android,** so the Pixel does not push its profile again. The
  second process, holding no keys, gets the Pixel's frames by back-fill before the Pixel's profile, drops them
  (77 in one run, 16 parked), and marks them seen, so custody converges only after the SeenSet's 10 minutes.
  An iPhone that keeps its peers' keys will not see this.
- **Two traps in the rig.** A frozen process still holds its advert and GATT application in bluetoothd, and
  bluetoothd ended the whole ACL about a minute later, so the trial kills the frozen process once the phone
  has replaced its link. Two processes with one identity must publish the same profile frame, or the phone
  holds a copy the second never carries, so the second copies the first's state after the first is up.


## What the soak found

The first run of `scripts/soak.py`, 05:24 to 13:32 on 2026-09-26, against the Pixel 7, the Pixel 9, the Moto G
and the Pixel 3, with the peer dialing all four. It ran the shakeout, sparse and dark phases and was stopped before
the mixed hour. The run's directory is `.build/soak/20260926-0523/`.

- **Against MVP item 11:**
  - **Crashes:** none. The peer ran 8.1 hours without a restart.
  - **Growth:** none. Memory rose from 33.5 to 40.9 MB in the first hour, then held at 41.0 to 41.9 MB for seven.
    Open files stayed at 14 to 18. Custody peaked at 583 and fell to 441 as the room posts reached their 6 h
    TTL. The SeenSet held 2,603 ids, under its 4,096 cap. The other tables stayed flat, and no frame was
    parked.
  - **Delivery:** all 422 room posts were ticked, and all 36 DMs were delivered, 9 to each phone.
  - **Frames Android sends:** the peer discarded 14 FILE records without dropping a link.
  - **Link drops:** our side ended 1 of 213 links, on the bad read below.
  - **Not covered:** the phones posted nothing, since the run drives none of them. The room traffic went one way
    (the 145 posts received were back-fill), and `interop.py soak` is still the test for both ways.
- **bluetoothd cut 127 links: phones rotate their address.** BlueZ removes a device it has not heard for
  `TemporaryTimeout` (30 s by default), and removing a connected device disconnects it. Every advert restarts the
  timer, connected or not (5.72's `device_update_last_seen`). So when a phone moves to a new private address, the
  link on the old one is cut 30 s after its last advert. The socket reads `ECONNABORTED` (HCI reason 0x16,
  terminated by the local host), a whole-second GLib tick after the silence. Each of the 127 came 29.5 to 32 s
  after its address went quiet. No D-Bus call prevents it: `btd_device_set_temporary` ignores private addresses,
  so `Connect` and `Pair` cannot keep the device. `TemporaryTimeout = 0` in `/etc/bluetooth/main.conf` does. The
  maintainer set it the same day; below is what it took. The iPhone does not have this problem; it is this rig's
  BlueZ.
- **`TemporaryTimeout = 0` has to sit under `[General]`.** Appended at the end of `main.conf`, it lands in
  `[AdvMon]`, and bluetoothd logs `Unknown key TemporaryTimeout for group AdvMon` at start and keeps 30 s. That
  cost the first relay trial its link to the Pixel, cut 30.16 s after the Pixel's old address went quiet.
- **With it, nothing forgets a device, and the desktop's applet power-cycled both adapters.** bluetoothd kept every
  address every phone and every passing device rotated through: 124 objects on `hci0` and 114 on `hci1` within
  25 minutes. `blueman-applet` adds a D-Bus match rule per device. At 14:37:29 it hit the system bus's 2,048 match
  rules and then its 1,024 pending replies. A second later `blueman-mechanism` started and both adapters powered
  off for 25 s, which dropped every link on both, the maintainer's own included. So the radio now forgets quiet
  devices itself (`BlueZDevice.isStale`):
  - it forgets a device 60 s after it was last heard;
  - never one with a link, a channel or a GATT read in progress;
  - never one that is paired, bonded or trusted;
  - on a shared adapter, only a device that appeared after the peer started.
- **The rest of the drops were the radio's.**
  - **77 supervision timeouts,** most of them on the Pixel 7 once its signal fell to −93 dBm and below.
  - **4 unexplained `ECONNABORTED`s,** also on the Pixel 7 near the edge of range, with no silence and no
    disconnect from us or bluetoothd before them. Probably the dongle's controller ending a weak link and
    reporting it as a local disconnect; only btmon, which needs root, would show it.
  - **1 close from the phone.**
  - **Share of the run each link was up:** the Pixel 3 96 %, the Moto G 94 %, the Pixel 7 85 %, and the Pixel 9
    13 %. The Pixel 9 is a daily driver: it reset most dials with `ECONNRESET`, and was often out of range.
- **The 65,535-byte read came back at a 5 s supervision timeout.** Once in 213 links, after two minutes of quiet, a
  Pixel 3 channel read the whole receive MTU starting `00 00 00 d0`, and the link manager dropped the link on its
  tag-0 record. P4 blamed the 420 ms timeout; that no longer explains it.
- **The Pixel 3's own drops are a controller matter.** Its HCI log shows hci1's links at a 5 s supervision
  timeout, and it ends them with 0x28, "Instant Passed": holding six links, it misses the dongle's link-layer
  update instant.
- **Ticks wait for back-fill, and churn.** The phones carried about 300 custody frames, so a post's tick took four
  minutes at the start. After that the median was 6 to 8 s, and 90 % came within about 20 s. The dark phase's
  bursts, landing on dozing phones, had a median of 10 s and a 95th percentile of 52 s. All of it is above the
  MVP's 5 s. Each link lasted a few minutes before bluetoothd cut it, and every new link starts with a digest
  exchange, so the churn is the likely cause; a run with `TemporaryTimeout = 0` and the radio forgetting quiet
  devices would tell.
- **Two traps in the rig.** The lab phones' custody holds the profiles of about 33 old knit-peer identities, so the
  peer pins them all. The first trial DMed every pinned peer, which put 66 DMs into the lab's custody for a day;
  the driver now DMs only the phones in range. And while the peer is linked, its `android` advert is re-registered
  with every custody change. The dongle then answers each change with an advertising-set-terminated event, and
  the kernel logs `Unexpected advertising set terminated event`, about every 1.5 s in the shakeout. It did no
  visible harm.

## What the relay line showed

Three runs of `interop.py relay` on 2026-09-26, against the Pixel 3 on a debug build of knit-next `aeba5382`. Peer
A was on `hci1` in the `ios` profile, and peer B on `hci0`, shared, in the `android` profile.

- **Run 3 passed all 16 steps.**
  - **Links:** A linked B in 19.7 s and the Pixel in 6.7 s. B never linked the Pixel, and no link dropped.
  - **Custody:** A matched the Pixel's 451 frames in 195 s, and B matched A at once. At the end, B matched the
    Pixel at 455 frames. A relayed 455 frames and refused none.
  - **Group frames are left out.** Android serves a group frame only to the group's members
    (`ForwardSync.onDigest`), as `CustodySync.missing` does, so the check leaves out the Pixel's one group frame.
  - **Room:** B's post was on the Pixel in 2.4 s. The Pixel's took 22.6 s to reach B (below).
  - **DMs:** the Pixel's first DM reached B as a message request in 2.4 s, and B's reply was delivered in 1.7 s.
    The Pixel's DM was ticked.
- **Runs 1 and 2 failed on the rig, not the line.** Run 1 lost its link to the ignored `TemporaryTimeout`, and run
  2 lost both links to blueman's power cycle ("What the soak found"). Run 2 also held one frame, `fOqw…`, on A and
  B for seven minutes that the Pixel did not hold. It never came back, and the check now names the frames that
  differ (the peer's `custody` command and the phone's `STORE` rows).
- **A post right after a back-fill waits behind stale digests.** Android re-offers its whole custody id list, 13.6 KB
  at 451 ids, to every neighbour every 60 s (`reofferToNeighborsPeriodically`), on the link's single write queue.
  Behind the three-minute back-fill, three of them queued. Once the back-fill drained, they went out back to back
  at the Pixel's 1.6 KB/s, and the Pixel's post, written at 15:00:51, came after them. For knit-next: a queued
  DIGEST could give way to the newest one rather than wait beside it.
- **Back-fill ran at 2.3 frames a second in run 3,** and under one a second in runs 1 and 2. Android sends every
  missing frame in one loop, so the rate is its link's.

## What the both-ways soak showed

`interop.py soak --extras` against the Pixel 3, 15:07 to 16:12 on 2026-09-26. It ran MVP item 11's hour at 20
room posts a minute, both sides together, and 1,123 posts in all. Every 15 posts the phone also reacted, sent a
typing cue, posted a photo, or traded a DM with the peer, 74 extras in all. The run's directory is
`.build/interop-soak/20260926-1507/`. It passed 11 of 12 checks.

- **Against item 11:**
  - **Crashes:** none.
  - **Links:** the peer ended none. One link lasted 57 minutes, and then two ended a minute apart. On each, the
    Pixel logged reason 0x28, "Instant Passed", and the peer read `ETIMEDOUT` 5 s later. Both times the link had
    carried almost nothing for about 70 s before it ended. The Pixel was holding three links, as in the night
    soak.
  - **Growth:** custody peaked at 669 frames and the SeenSet at 2,250. Memory held at 38 MB and peaked at 40.6.
  - **What Android sends:** every photo's caption and every DM arrived. The three FILE records the photos carried
    were discarded without dropping the link. The peer refused no frame.
- **Delivery:** all 561 of the phone's posts arrived, with a median of 1.5 s and a 90th percentile of 14 s. 426 of
  them arrived within 5 s. The peer ticked every one, the ones the Pixel served again after a drop included.
  Custody matched at the end, at 668 frames.
- **21 of the peer's 562 posts were never ticked.** They are the ones sent in the stall before the first drop and
  across both drops. All 21 reached the Pixel, which shows them. The ticks were lost with the links: Android sends
  a room tick once, straight onto the author's link, and does not send it again once that link dies. For
  knit-next: a post can stay at ✓ though it was delivered.
- **Late phones are refused in time.** Two phones came into range during the hour, and the peer refused each
  before either could dial.

## What the iPhone showed

An iPhone 12 on iOS 27.0, from 2026-09-26, installed from this machine with `xtool dev run --usb` and read with
`idevicesyslog -p Knit` (`.agents/context/toolchain.md`). It links the Linux peer and the lab's Android phones
within seconds of opening. Two app bugs and two rig limits stood in the way first.

- **The app stopped at the Bluetooth grant.** xtool links every target as a static archive, and the linker left
  out `BLECore+Delegates.o`, which only the Objective-C runtime calls into. iOS then refuses a central manager
  with a restore identifier and no `willRestoreState`. The `Knit` target links with `-ObjC`, and
  `scripts/check.sh xcode` checks the app for the delegate methods.
- **A relaunch to restore Bluetooth found nobody.** iOS relaunches Knit in the background after an install, and
  the restored central already reports a scan, so the radio never asked for one. A scan for every advert finds
  nothing in the background, and still nothing once Knit comes to the front. `BLERadio.foregrounded()` starts
  the scan again whenever the scene becomes active.
- **bluetoothd asks the iPhone to pair.** Once a link is up, bluetoothd's battery plugin reads the iPhone's
  Battery Service, which iOS guards with encryption, so bluetoothd raises the link's security. The prompt comes
  back on every link, and left unanswered, the kernel's SMP timeout drops the link 30 s later.
  `sudo scripts/bluetoothd-no-battery.sh` runs bluetoothd without the plugin, for the whole machine, and
  `--undo` puts it back. Android phones serve no such service, so only the rig hits this.
- **The iPhone's writes to `hci1` stop after the HELLO.** `btmon` shows the kernel offering MTU 65535, MPS 23
  and 2,850 credits. The iPhone sends 16 or 17 fragments of 19 bytes in all, then nothing, with thousands of
  credits left. Its second message never completes, so the peer never reads it, though the link stays up and
  the peer's own traffic reaches the iPhone. A 247-byte receive MTU let one more message through and then
  stalled the same way. On `hci0` the iPhone's writes arrive at once, in 2,570-byte SDUs, so iPhone runs put
  the peer there with `--shared-adapter`. The iPhone's writes to the Android phones flow either way.

On `hci0`, with the peer refusing the Android phones so that it can advertise:

- **The room works both ways.** A post from the peer reached the iPhone, and the iPhone's tick marked it
  delivered: the peer reports a tick as a `delivered` event. The iPhone's posts reached the peer.
- **Profiles cross.** The peer pinned the iPhone's profile, which has no name, under its alias, and the
  iPhone's profile screen showed the peer's safety number.
- **DMs work both ways.** The iPhone's first DM reached the peer as a message request 84 ms after it was
  sent. Once the peer accepted it, the peer's sealed reply was opened on the iPhone and receipted as delivered,
  and the iPhone showed its own DM as delivered too. With the room, that passes MVP items 3 to 5 against the
  peer.
- **Back-fill is heavy.** Each side served the other hundreds of frames from the lab phones' old runs, and the
  iPhone's digest, about 20 KB, goes out again every minute.

On `hci1` again, for MVP item 8, with the peer in `--radio-profile ios`, so both sides find each other only
through the GATT payload:

- **Both orders link.** With the peer's id below the iPhone's, the iPhone read the peer's payload in 3 s and
  dialed it. With a `keygen --above` identity, the peer read the iPhone's payload, the first a real device has
  served it, waited out the 12 s dwell and dialed. `hci1`'s 23-byte fragments still stall the iPhone's writes
  after the HELLO, so item 8 checks the link here and `hci0` checks the traffic.
- **A backgrounded iPhone takes a dial.** iOS relaunched Knit in the background after an install, and the peer,
  which already knew the iPhone's address and PSM, dialed it; the link held when Knit came to the front. That
  is not background discovery, since the peer never had to find it.
- **The iPhone read its peer's payload again every 5 to 30 s.** After each read it drops the connection it made,
  CoreBluetooth reports a disconnect, and the handler forgot the payload as if a dial had failed. It forgets now
  only when a dial did.
- **A new identity at an old address draws a stale dial.** Swapping the peer's identity on `hci1` left the old
  node's sighting at the same address, so the iPhone dialed the old id once more, and the new peer refused it,
  until the sighting's 90 s linger ran out.

Against the Pixel 3 (Knit 2.7.0, a debug build with A1), with the iPhone dialing it, the peer refusing it, and
the other lab phones linked to both. The iPhone side was read from its database through a read-only container
mount (`.agents/context/commands.md`):

- **Profiles and safety numbers match.** The Pixel 3 renders the nameless iPhone as RegallyCosmicDune, the alias
  the iPhone shows for itself, and the iPhone shows Pixel3 by name. Both profile screens show the same safety
  number.
- **The room works both ways.** A post from the Pixel 3 reached the iPhone 1.4 s after it was sent. A post from
  the iPhone reached the Pixel 3 in under 3.1 s, a bound set by polling once a second, and the iPhone marked it
  delivered. Both posts showed ✓✓. The Pixel 3's tick can't be pinned on the iPhone, since the other phones tick
  too.
- **DMs work both ways, with the Android phone asking first.** The Pixel 3's first DM reached the iPhone in
  1.5 s and waited there as a request. The iPhone receipted it at once, and the Pixel 3 showed it delivered.
  After Accept, the iPhone's reply and the Pixel 3's answer each crossed in under 1.7 s, and each showed
  delivered on its sender. Only the recipient can sign a DM receipt, so Android takes the iPhone's receipts. An
  iPhone's first DM arriving as a request on Android is left untested, because this pair's conversation now
  exists; the peer covers the iPhone's side of that.

Through the debug bridge (ADR 2026-09.kwa8), `interop.py iphone` ran against the Pixel 3 at 23:02 with nobody at
either phone, and 13 of its 15 steps passed:

- **Items 3 to 6 hold unattended.** The iPhone pinned Pixel3 with the safety number the Pixel 3 shows. Posts and
  DMs crossed both ways in about 1.5 s, and each was ticked; the iPhone's DM carried the Pixel 3's own receipt.
  With the iPhone's mesh stopped, the Pixel 3 wrote a room post and a DM. The iPhone linked again 13.8 s after
  `start`, and both arrived 1.1 s after the link. Custody converged at 505 ids.
- **The direct link failed until the radio restarted.** Every dial to the Pixel 3 hung at connect for the 12 s
  watchdog, four times in two minutes, while three other phones linked in seconds, and the messages above went
  through them. After `stop` and `start` the Pixel 3 linked on the first dial. The cause was state restoration:
  when iOS relaunched Knit after the install, `willRestoreState` cancelled the connections the old process held
  before the central was powered on, and CoreBluetooth refused all 16 (`API MISUSE: can only accept this
  command while in the powered on state`), so they stayed up.
- **Fixed, and all 15 steps pass.** The radio now keeps restored connections aside and cancels them once the
  central reports `poweredOn` (`BLECore.dropRestored()`). After the next install iOS handed back 6, the radio
  dropped all 6 with no refusal, and at 23:12 the iPhone linked the Pixel 3 directly in 16 s. Posts and DMs
  crossed both ways in 1.0 to 1.5 s, the offline pair arrived 0.6 s after the link, and custody converged at
  519 ids.

`interop.py iphone-relay` ran MVP item 7's line twice from 23:28 with nobody at either phone, and both runs
passed all 17 steps. The line ran from the Pixel 3 through the iPhone to the peer, which ran on a shared `hci0`
in the `android` profile. The peer refused every node but the iPhone. The iPhone refused every node but the Pixel 3
and the peer, then let the rest link again at the end.

- **Links:** the iPhone dialed the peer about 23 s after it started. The peer linked nothing else, and neither
  side dropped a link.
- **Custody:** the iPhone already matched the Pixel 3, at 523 and 530 frames. It back-filled each new peer in
  40 s, and at the end all three sets matched, at 528 and 533.
- **The room:** the Pixel 3's post reached the peer in about 1.5 s, and the peer's reached the Pixel 3 in 1.4 and
  2.1 s.
- **DMs:** the Pixel 3's first DM reached the peer as a message request in 1.8 and 2.6 s. After Accept, the peer's
  reply was delivered in about 1.5 s, and the Pixel 3's DM showed delivered.
- **The iPhone's router relayed 8 and 9 frames** and refused none. These counts cover only frames the router
  passed on. The back-fill goes by digest, so it isn't counted.

`interop.py iphone-wake` ran MVP item 9's wake test from 23:46, with the maintainer locking the iPhone and later
unlocking it. Knit was open and linked to the Pixel 3 and three other lab phones. Every link was one the iPhone had
dialed, so a link to the iPhone's own channel is still untested. That run predates A4, so the Pixel 3 rang nothing.
Against a build with A4, `--expect-wakes` asks for what `--sender peer` does: every DM delivered within its minute,
and `bt ring` lines for the iPhone in the phone's log. Without it the run checks only the fallback.

- **L2CAP data does not wake a suspended Knit.** The iPhone locked at 23:47:14. bluetoothd released its last
  assertion on Knit at 23:47:23, and runningboardd suspended Knit that second. The Pixel 3 then sent a DM every
  minute for ten minutes. None was delivered in that window. runningboardd never resumed Knit, and bluetoothd took
  no new assertion on it, though four phones' traffic kept arriving on its links.
- **The link held.** The Pixel 3 listed the iPhone as linked at every look, 3 s apart, and logged no link down
  for it. The iPhone stayed locked for 14 minutes in all.
- **Everything waited on the link.** The maintainer opened Knit at 00:01:08, and all ten DMs arrived within the
  same second. They came from the link's buffer, not from custody. The Pixel 3 then showed all ten delivered.
  Knit posted a notification for each DM with Knit in front, each replacing the last, and none while the iPhone
  was locked.
- **The bridge did not come back.** iOS shuts an app's sockets when it suspends it (runningboardd logs
  `Shutdown sockets (SVC)`) and tells the listener nothing. The listener still looked ready, so the foreground
  left it alone. The arrival times above come from Knit's database, through the read-only mount, which also
  had to be mounted again. The bridge now makes a new listener at every foreground.

A doorbell then woke it (ADR 2026-09.khjj). Knit gained a writable characteristic beside its GATT payload, and a
peer on a shared `hci0` linked the locked iPhone, with the doorbell rung by hand through BlueZ's `WriteValue`:

- **A ring wakes Knit, and a DM with no ring still waits.** In each round the peer sent a DM and waited 40 s, and
  none was delivered. After a write without response the DM was delivered 4.8 s later, and after a write with a
  response 7.7 s later. At each ring runningboardd showed bluetoothd resuming Knit, which then ran for 9 s. In the
  third round a lab phone's link to the iPhone dropped first, and that disconnect woke Knit just the same.
- **BlueZ had not read the iPhone's services 13 s after the iPhone dialed the peer,** so its doorbell had no D-Bus
  object yet. BlueZ does read them on its own, and the devices left over from earlier runs held them, so the
  radio waits for the read. `Device1.Connect` is no way to hurry it: for the iPhone it took BlueZ's BR/EDR path,
  hung until the D-Bus timeout, and the link dropped and came back meanwhile.
- **bluetoothd refuses new devices.** Its journal shows `Unable to register device interface` for devices passing
  by, 709 times since midnight. The iPhone's own device registered, but a new phone might not. Restarting
  bluetoothd clears it, and would drop `hci0`'s live connections, so that is the maintainer's call.

With the ringing built into `LinkManager` and the Linux peer, `interop.py iphone-wake --sender peer` passed all 9
steps from 00:55, which is MVP item 9 against a sender that rings:

- **Every DM woke Knit.** For ten minutes locked, the peer sent a DM a minute and rang after each. By Knit's own clock
  each DM arrived 0.1 to 0.5 s after it was sent, and the peer saw each delivered at its next look, 3 s later (6 s
  once). The system log shows the same cycle ten times: Knit suspended, resumed by a ring, a notification posted,
  and suspended again. The peer rang 16 times in all.
- **The first ring waited 42 s for BlueZ.** The link came up at 00:55:16, BlueZ read the iPhone's services at
  00:55:58, and the ring the peer had been holding went out the same second.
- **The link held,** and the bridge answered as soon as Knit was opened, after 17 minutes suspended.

Then the iPhone rang. `interop.py iphone-rings` passed all 6 steps at 01:49, with the peer on `hci1` in the `ios`
profile, whose GATT application serves a doorbell that counts rings. The peer's id sorted below the iPhone's, so the
iPhone read its payload and dialed it:

- **The iPhone rings the peers it dialed.** It dialed the peer in 22 s. It found the peer's doorbell and rang it at
  once for the frames it sent at link-up, and rang again after a room post. Its frames on that link stalled on
  `hci1`'s fragments as before, but a ring is a GATT write, not a frame on the link, so it arrived.
- **Android links cost one look each.** The iPhone looked for a doorbell once on each of its three Android links,
  found none, and did not look again. None of those links dropped.
- **The peer rang back** in the same second. BlueZ read the iPhone's services far sooner than on `hci0`.

`interop.py iphone-scan` is P8's scan-filter check. A debug build's scan probe (`scan-filter` over the bridge) makes
Knit scan for the `0xFE30` UUID alone, as a scan in the background must, and records each advert it matches. Two
peers advertised, each on its own adapter: the `android` profile on a shared `hci0`, whose advert carries `0xFE30`
only as service data, and the `ios` profile on `hci1`, which lists it as a UUID. The iPhone refused both, so it only
watched them. The check ran three times from 02:25. The second run was stopped early (below), and the first and
third passed 7 of 7:

- **A filtered scan matches Android's advert.** With Knit open, the filter matched the `android` peer about once a
  second and all five lab phones by their service data, and the `ios` peer by its UUID list. iOS matches a UUID in
  service data as it does a listed one, so Android needs no UUID list for an iPhone to find it.
- **A locked iPhone matches both, slowly.** With the iPhone locked and Knit suspended, each peer started
  advertising on its own. The `android` peer first matched 30 s after its radio came on in the first run and 120 s
  in the third, and the `ios` peer 41 s in the third. In the first run the `ios` peer went unmatched for all of its
  60 s, and matched only as the screen woke, which starts the scan again, so the third run gave each peer 150 s.
  The lab phones matched too, each time one took a new address.
- **Each match wakes Knit.** bluetoothd took an assertion on Knit to deliver a match, as it does for a ring, and
  Knit ran for about 10 s each time. With five Android phones in range, the third run matched 71 adverts in five
  minutes locked, and runningboardd resumed Knit 16 times: it ran for 74 % of the window, and 77 % in the first
  run. In item 9's wake test, with the unfiltered scan, Knit slept for 14 minutes.
- **So Knit keeps its scan unfiltered.** An unfiltered scan goes quiet in the background, which is what lets a
  locked iPhone sleep between rings. Background discovery works with a filter, but needs a design that bounds its
  wakes, such as filtering only while Knit has too few links, since a link's disconnect wakes Knit anyway.
- **The iPhone keeps a GATT payload for as long as Knit runs,** unless a dial to that peer fails. The second run
  gave the `ios` peer a new identity, and the iPhone went on naming `hci1` by the old one. It never dialed the peer
  to find out, since the peer's id is the larger and the peer dials. The check now keeps the `ios` peer's identity
  from run to run. Only a test gives an address a new identity. A peer whose PSM changed fails the dial, and its
  payload is read again.
- **The `ios` peer hides while it reads.** With Knit open, the `ios` peer kept trying to read the iPhone's own
  payload, and a read can take over 12 s. `hci1` does not advertise while it holds a connection, so the filter
  matched the peer 5 times in 30 s, against 30 in the first run. While the iPhone was locked its advert listed no
  UUID, and the peer read nothing.

Also found on the way:

- **200 notifications for one back-fill.** The first build posted one per message. Each conversation now keeps
  one notification that shows its newest message, as Android's does, and a newer one replaces it quietly while
  it still shows.
- **Launching needs a hand.** `xtool launch` fails on iOS 27 (`DebugserverClient.Error.unknown`), so someone
  opens Knit on the phone.

## What A4 showed

The Pixel 3 ran a debug build of knit-next `c3191717`, built from a clean worktree and installed on 2026-09-27.
`interop.py android-rings` ran three times against it from 03:57, with the peer on `hci1` in the `ios` profile. The
third run passed 9 of 9, after the first two had shown what the run should measure:

- **Android rings the peer that asks.** In every run the Pixel looked up the peer's doorbell over the link's own
  connection and found it 4 s after the link came up, with no failed lookups. It rang once for its link-up frames,
  and once more 5 s later as that burst ended.
- **A ring comes as a frame is queued.** In the third run the post rang the peer 1.4 s after the bridge was told to
  send it, and the DM 1.5 s after, each after at least 6 s with no ring. Neither frame had reached the peer when
  the run ended.
- **The back-fill never drained.** The link carried about 0.5 KB/s for eight minutes, `hci1`'s rate, as in P4. The
  Pixel's custody is larger now, and 81 of its frames are relayed chats and receipts from senders whose keys a fresh
  peer lacks. The peer cannot verify them, so it keeps none, and the Pixel pushes them again while the link lasts,
  about every 10 minutes, since `LinkCrossings` holds back a frame that crossed the link inside that window. The
  first run timed the post's arrival and the second waited seven minutes for custody to converge; both failed on
  that queue. So the run checks rings, which do not wait for it, and only reports arrivals. knit-next found why
  (its ADR 2026-09.g64k). The Pixel held no signed copy of those senders' profiles: custody had lost them to the
  quota and the TTL, and its reinstall had emptied the only other copy, in memory. So neither it nor anyone else
  could send the key, and the peer's `keyreq` went unanswered. Android now keeps the frame each pin came from and
  sends that key ahead of a backlog, and this port mirrors it (`custody.md`, "Key recovery"). Senders the Pixel
  pinned before its upgrade stay stranded until their frames expire.
- **The link held** in all three runs, on both sides.

Then the iPhone, with a build whose HELLO carries `CAP_DOORBELL`. `interop.py iphone-wake --sender phone
--expect-wakes` passed 10 of 10 from 04:24, with the maintainer locking the iPhone and later opening Knit. It is MVP
item 9 against Android:

- **Every DM woke Knit.** The Pixel rang the iPhone within a second of each DM of the ten locked minutes. By Knit's
  database each DM arrived 0.1 to 0.3 s after it was sent, and the Pixel showed each delivered 3.2 s after it sent
  it. Knit posted a notification for each, without an error.
- **The iPhone heard 12 rings from the Pixel,** one for each DM and two for other frames. The Pixel's log held only
  the last 7 by the end, since its buffer turns over in about ten minutes, so `phone-rang` counts what is left.
  Another lab phone rang the iPhone too, so it runs an A4 build.
- **The first link attempt failed first.** Knit was opened at 04:20 and dialed the Pixel only at 04:21:53. That
  link, and the next at 04:22:05, each dropped within 2 s: the iPhone read a record whose tag was 87 (`W`), then one
  whose tag was 54 (`6`). Both bytes are printable, so the iPhone had lost its place in the stream, and it dropped
  the link, as it must. Each time the Pixel was still discovering the iPhone's GATT services for the doorbell,
  1 to 2 s into the link. The third link found the doorbell 4.5 s in and held for the whole run. The run's link
  check gave up at 120 s, before that third link, and the second run found it up at once.
- **The cause is not known yet.** It is new with A4 on both sides, and in every iPhone log kept this session these
  are the only two bad records. The iPhone's own streams are ruled out for the first drop, when no other channel
  was open, but not for the second, when one opened at the same moment.

A Bluetooth snoop log on the Pixel came next, from 04:45, turned on in Developer options and off again afterwards.
It did not catch a drop:

- **The drops did not come back.** The iPhone relinked 19 times, once after the Pixel's Bluetooth restarted and 18
  times through the bridge's `stop` and `start`, and no link dropped. What those links lacked was the first ones'
  load: the Pixel's avatar and a large back-fill, sent while its lookup ran.
- **The Pixel keeps each L2CAP frame whole.** The snoop kept only the last 11 of those link-ups, since Android
  keeps two files and the older one began at 11:24. On each, the Pixel discovered the iPhone's GATT services while
  L2CAP traffic ran, and no L2CAP frame on any connection, sent or received, was cut into by another. So the Pixel
  interleaving GATT packets into a frame is unlikely, though not ruled out under the first links' load.
- **Stop and Start left the iPhone without its GATT service.** In the first 8 relinks the Pixel found no doorbell.
  `stop()` removed the service, and the next start served it only if its value had changed, which it does only
  with the PSM, and iOS handed back PSM 192 every time. So after Settings' Stop and Start an iPhone served neither
  its payload nor its doorbell: no peer that reads GATT payloads could find it, and Android could not wake it.
  `stop()` now forgets the served value. With that build the Pixel found the doorbell on all 10 relinks.
- **The next drop explains itself.** A bad record's warning now says where in the stream it came, shows its first
  32 bytes as hex and as text, names the last four records' tags and sizes with the end of the last payload, and
  lists the last six reads (`LinkTrace`). A record that overran its length, a read that went missing and bytes
  that were never a record each look different there, on the iPhone and the peer alike.

## What the carrier's kept keys showed

knit-next's ADR 2026-09.g64k keeps the signed profile each pin came from and sends a sender's key ahead of their
backlog. The Pixel 3 ran it from 13:22 on 2026-09-27, as a debug build of that uncommitted work on
`fix/carrier-keeps-profile`, with A4 and database v16. Its custody still held about 200 room posts from knit-next's
own test sender, whose profile its quota had evicted. `interop.py android-rings` passed 10 of 10 from 14:46, with the
new custody step:

- **Custody converged.** The peer linked at 14:47:10, and 501 s later it held every one of the Pixel's 796 live ids,
  with nothing left behind. The Pixel served 2 keys during that time, to this peer or another neighbour. The
  morning's runs never converged, since 81 frames stayed unreadable.
- **The rings came on a quiet link.** The post rang the peer 3.5 s after it was sent, and the DM 1.6 s after, each
  after 6 s with no ring. Both phones held the link.
- **Neither frame had arrived when the run ended,** 12 s after the post and 3 s after the DM. `arrivals` looked
  once and did not wait. Both were late, not lost ("Why the frames were late").

## Why the frames were late

Six more runs against the Pixel 3 that afternoon found the frames late, not lost. One was a probe of five posts,
and five were `android-rings` runs as its `arrivals` step learned to wait. Every frame given long enough arrived: all
five posts, and the post and DM of the one run that waited 900 s. Three runs waited only 60 s and saw nothing, and
one failed on a helper bug before it looked. A frame the phone sends waits in its link's queue, and on `hci1` the
queue can hold minutes:

- **Android's link writer is first in, first out.** Frames and digests share one queue (`FramedLink.outbound`);
  only a file's chunks let frames in between them. The port's writer is the same (`Radio.write` writes "after
  everything written before").
- **A back-fill goes into it all at once.** A newcomer's digest reply queues every frame it lacks, about 780 and
  500 KB here, which `hci1` carries in about 9 minutes at 0.5 to 2.5 KB/s.
- **Digests pile up behind it.** Every 60 s the phone queues another digest of its whole custody, about 20 KB for 780
  ids, however much is already queued, and nothing merges or drops a stale one. After a 9-minute back-fill, about
  ten of them stand in line.
- **So a frame sent as custody matches waits behind them all.** In the run with a 900 s wait, the post and the DM
  took 393 s and 383 s. In the 6.5 minutes the post waited, ten digests landed where the phone makes one a minute,
  about 204 KB of the 211 KB the link carried. The link then dropped (`errno 110`) as that queue emptied, and the
  phone served both frames again from custody within 30 s of the next link.
- **Once the queue has emptied, frames are quick.** The probe sent its posts after custody had taken 10 minutes to
  match, and they took 1.0 to 6.3 s. The slowest landed 0.1 s after a digest it had queued behind.

Two runs had their first link drop with `errno 110`, 3 and 16 minutes in, and the peer dialed again within 20 s. In
three runs custody never matched within 600 s: once after such a drop, and twice because the other lab phones were
sending DMs, which queued behind the same digests. The custody step allows only frames the peer dropped for want of a
key, so live traffic like that fails it.

On a link between two phones, which carries tens of KB/s, the same queue drains in seconds, which is why only
`hci1` shows it. Both platforms now keep at most one digest waiting per link, and a newer one takes its place
(knit-next's ADR 2026-09.tjfb, this port's ADR 2026-09.3ch7). With that build on the Pixel 3, `android-rings`
passed all ten steps with a 900 s wait, and the post and DM took 133 s and 124 s. What was left was the
Android socket's own buffer, at least 120 KB: six digests already written there went out 33 to 37 s apart, and
the post landed right behind the sixth. The slot cannot reach bytes the socket holds.


## What the one-digest slot showed

This port's slot (ADR 2026-09.3ch7, at `fa87bac`) ran on both radios on 2026-09-27, with the Pixel 3 on
knit-next `11b91371`, which has knit-next's own slot.

- **The Linux peer on `hci1`:** `interop.py android-rings --peer-log debug --arrival-timeout 900` passed 10 of
  10 from 19:26 to 19:40. Custody converged at 742 ids in 522 s, and the post and DM arrived in 142 s and 133
  s. The peer never replaced a digest: the Pixel was back-filling it, so its own queue never backed up.
- **The iPhone 12, from `xtool dev run --usb`:** `interop.py iphone` passed 14 of 15 at 20:46 against the
  Pixel 3. Posts and DMs crossed both ways in about 1.6 s, and the offline pair arrived 3.4 to 3.6 s after the
  link. Its links waited for socket space 44 times in 373 writes, once with 6,641 bytes waiting, about one
  digest, and each wait drained. It never replaced a digest either, since links between phones drain too fast.
  The replacement itself is checked by `LinkOutboxTests` and `BlueZOutboxTests`.
- **`custody-converges` can fail at a sender's quota for up to 10 minutes.** It failed at 180 s on two frames
  the Pixel 3 wrote itself. The iPhone held a receipt of the Pixel's, from 13:37, that the Pixel had lost. The
  Pixel held its own profile, which it signs again and stores at every link-up, and the iPhone lacked it. The
  Pixel held 195 of its own frames against the per-sender quota of 200, so, as knit-next reads it, each of
  those arrivals was the oldest row and was evicted as it came in. The id stays in the 10-minute seen set, and
  `LinkCrossings` holds a frame off a link for 10 minutes after it crosses, so neither copy came back until
  both windows passed. At 21:46 both phones held the same 570 ids: the returned receipt had evicted the
  Pixel's older profile. knit-next found no rule on either side that drops such a frame for good. Wait out 11
  minutes, or flap the link, before reading this step as a failure.

## What the Mac showed (checklist M)

`knit-peer` runs on the Mac Mini on KnitBLE's CoreBluetooth radio, the iPhone's own, in the `ios` profile
(ADR 2026-09.vcdk). `scripts/mac-peer.sh` builds and signs it and runs it in the desktop session; macOS asked for
Bluetooth once, at the Mac, on 2026-09-28.

- **First light:** left alone for a minute with nobody refused, it linked three lab phones, learned 20 peers,
  converged custody on 366 frames, discarded 9 FILE records, and heard 12 doorbell rings from the A4 phones.
- **`interop.py check --mac` against the Pixel 3** (A1 and A4), 2026-09-28:
  - with the Mac's id below the phone's, 13 of 13: the link in 31 s, names both ways, custody converged on 369 ids
    in 21 s, the room both ways (1.7 s to the Mac), a DM from the phone arriving as a request, a DM from the Mac
    delivered and ticked, and the back-fill in 37 s;
  - with its id above, blank-named, 14 of 14: the same, plus alias parity (each side's alias the other shows) and
    the phone's three avatar FILE records discarded with the link kept.
- **The Mac always dialed.** Android before A3 cannot find an `ios`-profile peer, so in both id orders the Mac's
  central dialed the phone, and A1 admitted it unsighted. That was the same shape as the iPhone's links. An A3 phone
  with the flag set reads the Mac's payload, dials it when the Mac sorts below it, and the Mac waits.
- **`interop.py soak --mac --extras`, one hour against the Pixel 3** (12:19 to 13:24), passed 11 of 12. The link
  held all hour with no ending on either side, and the Mac's memory stayed at 12.5 MB. All 505 of the phone's
  posts arrived, 504 within 5 s (median 1.6 s), and all 506 of the Mac's were ticked (median 1.1 s). The extras
  crossed too: reactions, typing cues, 13 DMs each way, and 13 photos, whose FILE records were discarded. The
  footprint stayed bounded, and custody peaked at 501. The miss was `custody-converges-at-end`, at 303 s, on
  two of the Pixel's own frames at its sender quota, the case the one-digest slot's run describes: allow 11
  minutes.
- **The soak's guard had been dead since `c7ca742`,** which gave `_keep_to` two more parameters and left `soak`
  calling it with the old three. The thread died at start, so a node the first scan missed could join a soak.
  It is fixed, and this soak refused the iPhone as it appeared.

## What the iPhone's soak showed

`interop.py iphone-soak --peer --extras` ran MVP item 11 on the iPhone 12 on 2026-09-28, 14:45 to 15:46, on a
build with the memory headroom in `status`. It used `iphone-relay`'s line: the Pixel 3, then the iPhone, then a peer
on a shared `hci0` that refused the Pixel. So every post crossed both of the iPhone's links, at 20 a minute each,
relays included. The three authors took turns, 976 posts in all. Every 15 posts came an extra: 10 reactions,
10 typing cues and 9 photos from the phone, and 9 DMs each way between the iPhone and each of the other two. The run's
directory is `.build/interop-iphone-soak/20260928-1422/`. It passed 21 of 27 checks, and none of the 6 misses was
the iPhone's.

- **Against item 11:**
  - **Crashes:** none. The bridge stayed open all hour, and the phone held no crash or jetsam report from Knit.
  - **Links:** neither the iPhone nor the peer ended one. The one ending came before the hour: at 14:23:14 the Pixel
    read EOF on all three of its links within 10 ms, the iPhone's among them. The iPhone dialed it again, and it was
    back 24 s later. Both links then held for the whole hour.
  - **Growth:** the iPhone's SeenSet peaked at 1,772 and its custody at 500. Its memory headroom fell 1.5 MB through
    the second half, to 2,129,278 kB. `LinkCrossings` filled at 1,024 entries per link after 35 minutes, and relays
    went on at the same pace.
  - **What Android sends:** the iPhone took reactions, typing cues and photo captions without dropping a link. No
    FILE record reached it this time, though the Mac's hour that morning discarded some from the same photo; why
    is not known. The peer started empty, so it took its keys from the iPhone's back-fill.
- **Delivery:** every post reached the other two nodes, 325 of the phone's at the peer through the iPhone. The
  phone's posts reached the iPhone in a median of 1.6 s, 323 of 327 within 5 s, and the peer through it in 1.8 s.
  Every post of the iPhone's and of the peer's was ticked, in a median of 0.1 s. Every DM was delivered, both ways,
  with each partner.
- **The misses:**
  - **Custody never matched** (four checks). The iPhone carried a DM the Pixel had sent two hours earlier, which the
    Pixel and the peer had both purged. The recipient's receipt reached the iPhone before the DM did, and a receipt
    that arrives first purges nothing, on either platform (`.agents/context/custody.md`). By the end the Pixel held
    one such DM too, a DM from the peer to the iPhone. The iPhone receipted it at once and relayed it after the
    jitter, so the Pixel had the receipt first. Every other id matched.
  - **The phone showed only the peer's last few minutes** (`peer-posts-on-phone`). The Pixel took and screened every
    post, but its room was over Android's 2,000-row cap from the day's runs, and its sweep trims the room every
    10 minutes, oldest first, starting with strangers. The peer was a stranger to it and the iPhone was not, so every
    post of the peer's from before the last sweep, at 15:41, was gone. The run now has the phone DM the peer before the
    hour, which makes the peer someone the phone talks to.
  - **`extras` asked for FILE records,** which the phone decides whether to send. The run now reports them instead.

## What the iPhone's reboot showed

`interop.py iphone-reboot --restart` ran MVP item 1's second half on the iPhone 12 on 2026-09-28. It reads the
debug bridge's `storage` reply, which says where the launch found the identity and the database, and how the
launch went.

- **Storage:** the Keychain item is `cku` (`…AfterFirstUnlockThisDeviceOnly`). The database's directory,
  `knit.sqlite`, `-wal` and `-shm` are all `NSFileProtectionCompleteUntilFirstUserAuthentication`, and the directory
  is out of backups. That settles the protection class P5 left for the iPhone.
- **Relaunch:** passes. Swiping Knit away in the app switcher did not close it, twice: the same process answered
  afterwards. Why is not known. `devicectl device process launch --terminate-existing` did close it, and the new process
  had the same node id, read its keys and skipped onboarding. The script's relaunch step asks for the swipe and
  waits up to `--unlock-wait` for a new process; a devicectl relaunch satisfies it too.
- **Reboot:** passes. `idevicediagnostics restart` took the phone off USB 10 s later, and it was back 36 s after
  that. Unlocked and opened, Knit had the same node id, remembered onboarding, read its keys, kept the protection
  class, and ran the mesh.
- **iOS relaunched Knit on its own** 20.5 s after the boot, before the phone was back on USB, and before anyone
  touched it. Bluetooth state restoration is the likely cause, though the run cannot tell it from app prewarming.
- **The phone had no passcode then,** so it counted as unlocked from boot, and the early launch read the Keychain at
  once. `ideviceinfo -k PasswordProtected` cannot show whether a passcode is set: it reads `true` while the phone is
  locked and `false` once it is unlocked.

`iphone-reboot --restart --skip-relaunch` ran again at 22:24 that evening, with a passcode set, and passed 12 of 12
(`.build/interop-iphone-reboot/20260928-2224.jsonl`).

- **The USB pairing did not survive the passcode.** lockdownd answered `Invalid HostID` until `idevicepair pair` ran
  again and someone accepted the Trust prompt on the phone.
- **The phone stays off USB until the first unlock.** It left usbmuxd's list 9 s after the restart and stayed off
  for the 4.5 minutes it sat locked, which fits USB Restricted Mode. It came back when it was unlocked. The script
  used to wait for USB before it started the locked window. It now counts `--locked` from when the phone leaves
  USB, asks for the unlock, and keeps Knit closed for `--closed` seconds before asking for it.
- **iOS did not launch Knit before the first unlock.** Without a passcode it relaunched Knit 20.5 s after the boot.
  With one, Knit stayed closed for the 4.5 locked minutes, and iOS launched it in the background 8.4 s after the
  unlock. That launch read the Keychain at once (`readyBy` is `launch`, `waited` is null), and Knit was running
  65 s before anyone opened it. It had the same node id, remembered onboarding, read its keys, kept the protection
  class, and ran the mesh.
- **The waiting launch has still not run on a phone.** Its guard is tested: `IdentityKeys.load(from:)` throws rather
  than making new keys when the store is locked (`IdentityTests`). The `Launch` stages after it are not: waiting,
  then starting from protected data, the foreground or Retry. If iOS ever launches Knit before the first unlock,
  the `storage` reply's `launch` records which one started it.

## What the iPhone's status line showed

MVP item 10 ran by hand on the iPhone 12 on 2026-09-28, 22:36 to 22:49, with three lab phones in range. Someone read
each line off the screen. The debug bridge's `status`, polled about every 5 s, gave the mesh's running state and its
links, and `idevicesyslog` gave each state the radio reported (`ble on`, `off` or `unauthorized`). Every check passed.

- **The count:** the line read "Connected to 3 nearby devices" while the bridge reported 3 links.
- **Stop and Start in Settings:** Stop mesh took the links to 0, and the chat list showed the stopped line with its
  Start button. After Start mesh the first link was back in 12 s and all three in 16 s.
- **Bluetooth off,** switched in the Settings app: the radio reported `off`, the line said Bluetooth is off, and the
  mesh stayed marked running with no links. Switched back on, two links were back in 25 s and the third in 46 s,
  in the same process.
- **Bluetooth not allowed,** switched off for Knit in Privacy & Security: iOS ended Knit's process. Opened again, the
  radio reported `unauthorized`, and the line asked for Bluetooth with a Settings button that opened Knit's page
  there. Allowing it on that page ended the process too. The next launch reported `on` and had all three links back
  in 21 s.
- **The unsupported device** is not on hand, so `test:ios:simulator` checks its line through `-seedDemo
  -demoRadio unsupported`, with the other two refusals, and asserts that all three lines differ.
- **The bridge seems to answer one client at a time.** The watcher's poll got no answer while a `status` sent by hand
  was open.

## What both id orders showed

`interop.py iphone` and the new `interop.py iphone-peer` ran MVP items 2 to 6 on the iPhone 12 on 2026-09-29 from
01:21, with nobody at either phone. Every earlier iPhone run used the Pixel 3, whose id sorts above the iPhone's, so
only one order had been checked. The Pixel 7's sorts below it. The iPhone heard the Pixel 7 at −96 dBm, under the
−90 dBm floor, and never dialed it until the phone was moved closer. The runs are in `.build/interop-iphone/` and
`.build/interop-iphone-peer/`, and the link timings in `.build/interop-link-probe/`.

- **The Pixel 7, iPhone above: 20 of 20.** The pair had never talked. knit-next's bridge reports no request state,
  so the run reads the Requests screen through uiautomator: the iPhone's first DM was there, and the run tapped
  Accept. Replies then went both ways and were delivered. After a stop and a start, the link was back in 13.8 s.
  While the iPhone was stopped, each side wrote the other a post and a DM, and all four arrived 1.6 to 3.0 s after
  the link.
- **The Pixel 3, iPhone below: 17 of 17,** the same without the request, which this pair used up on 2026-09-26. The
  link was back in 16.7 s. The Pixel's offline pair reached the iPhone 0.7 s before that link, through a lab phone
  that linked first, and the iPhone's reached the Pixel 2.5 s after it.
- **The peer on a shared `hci0`, in both orders: 18 of 20 each.** Each run minted a fresh peer that refused every
  node but the iPhone. Names, aliases and safety numbers matched, posts and DMs crossed in under 0.1 s, and the
  iPhone's first DM arrived as a request. The offline four arrived 0.9 to 2.7 s after the link, which only their
  own link could carry. Both misses in each run were the stale DM below.
- **One stale DM kept custody apart.** The iPhone carries a DM the Pixel 3 sent `ux62sq…`, the Mac's peer, at 12:17
  on 2026-09-28, and the recipient's receipt for it, sent 1.5 s later. The iPhone took the receipt first, before
  the early-receipt fix, and holds both: it is the DM `iphone-soak` found. A fresh peer back-filled newest first
  also takes the receipt first, and with the fix it refuses the DM. The fix refuses such a DM on arrival and
  purges no copy already held, so the iPhone carries this one until it expires, at 12:17 on 2026-09-29. Until
  then, any custody check against the iPhone misses it.

Item 2's 30 s held for relinks to the phones, and not always for a first link:

- **Relinks after a start took 13.8 and 16.7 s to the phones, and 16.6, 20.7 and 38.7 s to the peer.** The last was
  a third `iphone-peer` run, after the fixes below, which passed 19 of 21 with the same two misses; its first link
  took 29.9 s.
- **A first link to a fresh peer took 14.7 to 54.7 s.** Of ten, three went past 30 s, in both orders. Every first
  dial succeeded within 0.7 to 1.6 s, so the time went before the dial.
- **The iPhone heard the peer's advert late and seldom.** Traced once a second, the iPhone first heard a new peer 3
  to 22 s after it started, at −48 to −58 dBm. Then it heard it every 3 to 5 s, once not for 10 s.
- **The advert's interval sets both delays.** With `hci0`'s interval set to 100 ms through debugfs, by hand and as
  root, the iPhone heard each of six fresh peers within 2 s and never went more than 1.7 s without one, and every
  first link came in 13.1 to 16.1 s, three in each order. Before, the peer advertised at the kernel's default, which
  could not be read without root. Android advertises about once a second (`INTERVAL_HIGH`, `BleAdvertiser.kt`), so a
  phone's first link should fall between the two.
- **Against the Pixel 7, two of five first links came within 30 s.** Its mesh was paused through the bridge until
  the iPhone forgot it, then resumed, five times, at −77 to −87 dBm: the links took 102.4, 28.2, 23.2, 37.2 and 73.3
  s. The iPhone first heard it 2 to 10 s after each resume, then with gaps of up to 15 s, which restarted the dwell
  in three of the five (`.build/interop-link-probe/*-phone`).
- **The iPhone dials a phone that has left.** The dwell counts from the first sighting until a later one shows a
  gap, so a departed phone stays promotable for the 90 s its sighting lingers. After each pause the iPhone dialed
  the silent Pixel two or three times, each dial timing out after 12 s, and its backoff reached 80 s. That held one
  dial until 72 s, 19 s after the dwell was met, and another until 98 s, after the first dial to the resumed phone
  also timed out, for a reason the log does not show. knit-next's `BlePresenceTracker` and `PromotionPolicy` have
  the same rule.
- **The dial waits for the next sighting.** `LinkManager` promotes on a sighting, a link event or a deadline, and no
  deadline marks a dwell running out, so a peer past its 12 s waits for the next advert heard from anyone. A gap
  over 8 s between sightings started the dwell again. Android's connect loop has the same rule.
- **Peers on `hci0` share one address.** The iPhone keeps a sighting for 90 s and redials it with backoff, so a peer
  started sooner is reached by a dial meant for the last identity, and its link time says nothing about item 2. The
  second `iphone-peer` run started 79 s after the first, so its 36.6 s is left out above. The scenario now waits for
  the iPhone to forget old peers (`iphone-forgot-old-peers`), and picks the peer's id so that as few phones as its
  order allows dial it and are refused.

`LinkManager` has since taken fixes for two of these (ADR 2026-09.6es2, amended 2026-09-29): it never dials a peer
quiet for more than 8 s, and it wakes when a candidate's dwell ends. Both held on the iPhone on 2026-10-01 ("What the
dwell fixes showed"). Neither helps a late first sighting, or a gap over 8 s that restarts the dwell. The 8 s limit
became 12 s on 2026-10-02 (amended that day), so a dwell that ends in a gap of 8 to 12 s still wakes and dials.

## What A3's gate showed

`interop.py android-reads` ran on 2026-09-29 from 14:01 against flag-clear debug builds of knit-next `feat/gatt-peers`
(`7c16aae5`) on the Pixel 7 and the Pixel 3, with the peer on `hci1`. The runs are in `.build/interop-android-reads/`.

- **The reader and the dial work, on the Pixel 7.** Below the phone, the peer was read 7.1 s after it started, and the
  phone dialed it at 22.2 s, found its doorbell on that link and rang it, so the dialed link took `CAP_DOORBELL` from
  the HELLO reply. The peer never dialed, and the link held 60 s: 11 of 11. Above the phone, the read came at 10.1 s,
  the peer dialed, and the phone logged `bt accepted client … (Admit, sighted=true)`, having never dialed. The first
  link came at 18.9 s.
- **A failed first read costs 30 s.** One read failed at `connect`, waited out its retry, and that run's first link
  took 71 s. The dwell counts from the read's sighting, not the first UUID advert, so a first link takes at least the
  read, 12 s and the connect.
- **A phone keeps a payload for good at an address it never dials.** A payload goes only when a dial to its address
  fails, and a phone never dials a node above it. Every peer here has `hci1`'s public address, so after a run with a
  peer above a phone, that phone sighted each later peer as the old one, listed it in reach, and never read again.
  The Pixel 7 and the Pixel 3, which had read the Pixel 7's peers from across the room, both did, until Knit
  restarts. KnitBlueZ forgets a payload once BlueZ forgets a device unheard for 60 s, and so never meets this; KnitBLE
  and Android did. In the field it strands a public-address peer that comes back with a new identity. The maintainer
  made three forget rules shared law for both sides (ADR 2026-09.xzpt, amended 2026-09-29): a failed dial, a HELLO
  naming another node, and a minute of scanning without a sighting.
- **A dial outlived its watchdog.** The Pixel 7 redialed the departed peer, and its 12 s watchdog gave up, but the
  stack's connect lived on, brought up a link when the next peer advertised, and held it with no channel for eight
  minutes. This dongle cannot advertise while connected, so the phone never heard the next peer. The run now waits for
  the phone to forget the last peer before it starts (`phone-forgot-old-peers`).
- **A Linux central drops the link at 420 ms.** With the peer as central, after the doorbell lookup the Pixel's stack
  put back the link's first values, the kernel's 420 ms supervision timeout, and the link dropped 4 s later. The relink
  kept knit-next #102's 5 s. It is the walk test's 720 ms on a BlueZ central.

The gate ran again from 15:05 on knit-next `b7480e85`, still flag clear, with the payload lifetime's three forget rules,
freshly installed on both phones, and the peer built from this repo's `683c387`:

| Phone | Order | Steps | Read at | First link at |
| --- | --- | --- | --- | --- |
| Pixel 7 (API 37) | peer below | 10 of 11 | 57.7 s | 73.2 s |
| Pixel 7 | peer above | 10 of 10 | 37.1 s | 43.1 s |
| Pixel 3 (API 31, the pre-33 read callback) | peer below | 11 of 11 | 13.2 s | 40.5 s |
| Pixel 3 | peer above | 10 of 10 | 98.8 s | 104.8 s |

- **Both phones read, dial and are dialed as A3 says.** Below the phone, it dialed, found the doorbell and rang it,
  and the peer never dialed. Above, the phone admitted the peer as a dialer it had sighted and never dialed. Every
  read named the peer, never an Android phone.
- **First reads fail often, and each costs 30 s.** Three of the four runs began with a failed read (`timeout@discover`
  twice, `connect` once), and the Pixel 3's second read failed too. That, not the dial, is where the long first links
  went.
- **The Pixel 7's one miss was the peer's own.** 58.8 s into the hold, the peer's channel read failed with errno 38,
  and the phone saw the link end at its 5 s supervision timeout. The same hold passed in every other run.
- **The Pixel 3 showed the 420 ms put-back again,** for half a second before knit-next #102's 5 s came back, and the
  link held.
- **Each forget rule fired, on the Pixel 7** (`android-forgets`): `quiet` at 15:22:20, once the address of a payload
  above the phone went unheard; `hello` on a link the phone accepted at 15:28:44, the dialer then admitted unsighted;
  `hello` in the reply to the phone's own dial at 15:29:58, the dial failing as HANDSHAKE; and `dial` at 15:40:12, a
  redial to the stopped peer that timed out.
- **The open case happened on the rig.** The first `android-forgets` began with a payload above the phone at `hci1`'s
  address, and its peer below the phone kept the address busy, so nothing forgot the payload and the phone never read
  the peer. The scenario now orders its stages so that a peer above the phone goes quiet before one below it starts.
- **The stray connection came back once,** after the phone redialed a stopped peer, and was dropped from `hci1`'s
  side. It predates A3 and has an order of its own.

## What A3's flag showed

knit-next `8a6d1a58` sets `FLAG_DIALS_GATT_PEERS` whenever the reader runs. From 16:04 on 2026-09-29 the lab's Pixel 7
and Pixel 3 ran debug builds of it, and the peer ran this repo's `00fe701`. Its scan read each phone's flags byte as
`0x03`, the side channel and the new bit.

| Run | Steps | First link at |
| --- | --- | --- |
| `android-reads`, Pixel 7, peer below | 10 of 11, then 11 of 11 on the rerun | 87.7 s, then 54.4 s |
| `android-reads`, Pixel 7, peer above | 11 of 11 | 207.9 s |
| `android-reads`, Pixel 3, peer below | 12 of 12 | 51.2 s |
| `android-reads`, Pixel 3, peer above | 8 of 11, then 11 of 11 on the rerun | 194.9 s, then 19.5 s |
| `iphone`, Pixel 3, iPhone below | 19 of 19 | 15.9 s, and 3.3 s after a restart |
| `iphone`, Pixel 7, iPhone above, moved within a metre | 19 of 19 | 10.5 s, and 13.8 s after a restart |
| `iphone-wake --sender phone --expect-wakes`, Pixel 3 | 10 of 10 | |

- **The flag works.** Below a flagged phone, the peer waited of its own accord and the phone dialed it, in both runs
  on each phone. The Pixel 3, above the iPhone, dialed the iPhone at link-up and again after a restart, and the
  iPhone, above the Pixel 7, dialed it both times.
- **A link Android dialed wakes the iPhone.** Locked for ten minutes, the iPhone took all ten of the Pixel 3's DMs
  3.2 to 3.8 s after each was sent, and the Pixel 3 logged ten rings. By Knit's database each DM arrived 0.1 to 0.3 s
  after it was sent. It is MVP item 9 on a link Android dialed, which only A3 can make.
- **Two misses were the rig's, and each passed on its rerun.** The Pixel 7's first link to a peer below it dropped
  three times, each a supervision timeout on the phone and errno 38 on the peer, which is `hci1`'s controller ending
  the link with a reason the kernel does not map. Each drop followed the phone moving the link to 50 ms with a
  peripheral latency of 5, and the rerun held through the same move, so the dongle as peripheral copes only sometimes.
  The Pixel 3 once never read the peer at all while its reader stood idle, then held a connection to `hci1` with no
  channel; dropped from `hci1`'s side, the rerun read it in 10.2 s. Its scanner history settled why: every 12 s
  window from 16:22 to 16:24 returned the three Android phones and never `hci1`, because `hci1` was not advertising.
  From 16:21:24, a second before the peer started, `hci1` held a central's connection to the Pixel 3's GATT server,
  and this dongle stops advertising while it holds any. The only thing on `hci1` then was `interop.py`'s pre-run
  `knit-peer scan`, which links any device BlueZ lists with the `0xFE30` UUID and no service data to read its
  payload, and BlueZ folds a phone's service-data UUID into that list. Its log was not kept, so the read is likely,
  not shown. `interop.py` now keeps the scan's log (`.build/interop-scan.log`), and `android-reads` checks that
  `hci1` holds no connection before its peer starts (`hci1-idle`).
- **The Pixel 7 needs to be near the iPhone.** At its usual place the iPhone heard it at −97 dBm, under the −90 dBm
  floor, and never dialed; within a metre it linked in 10.5 s.
- **The peer can be slow to dial a phone it may dial.** Above the Pixel 7, the peer's first dial came three minutes
  after the phone's read let it, while it waited to hear the phone's advert long enough; the peer's log does not name
  the device behind each advert, so the wait cannot be read closer.

## What the iPhone's forget rules showed

On 2026-09-29 from 16:50 the iPhone 12 ran a debug build of this repo's `268d044`, whose KnitBLE carries the payload
lifetime's forget rules (ADR 2026-09.xzpt, amended 2026-09-29), installed from the Mac with `devicectl`.
`interop.py iphone-forgets` staged each rule with knit-peer in the `ios` profile, restarted under new identities at
one public address. Its runs and the iPhone's logs are in `.build/interop-iphone-forgets/`.

- **Every rule fired on the iPhone, on `hci0`:** `its HELLO named …` in the reply to the iPhone's own dial (17:16:09),
  `quiet for a minute of scanning` (17:30:47, and again at 17:32 on the corrected stage), and `its HELLO named …` from a
  new identity that dialed in (17:31:08).
- **The iPhone keys a link it accepted as it keys the device it read.** That last forget named the identifier its read
  had used, `E40C48A0-…`, so CoreBluetooth gives a peer the same identifier as a central and as a peripheral, which
  `heardHello` assumes for an accepted link. It had not been checked on hardware before.
- **KnitBLE's quiet forget comes at the next advert.** KnitBLE checks for quiet at each UUID-only advert, before that
  advert can be sighted with the payload, so the forget is logged when the address next advertises, not when the
  minute ends. The payload is never used stale. Android and KnitBlueZ sweep on a timer as well.
- **`hci1` could not be read at all.** Each of the iPhone's reads of it gave up after 12 s, as the iPhone's writes to
  it stall, so the rules run on `hci0`.
- **A read that meets the peer's own read can cost ten minutes.** Twice, the iPhone began reading a new peer while that
  peer was connected to read the iPhone. The read ended with no line in Knit's log, since KnitBLE logs neither a
  failed nor a stranger outcome, and the iPhone read nothing for the next ten minutes, a stranger's wait. Where the
  peer's read had just ended, the iPhone's read succeeded. knit-peer's `--no-gatt-reads` keeps a peer from reading, so
  the stages the iPhone only has to read run clear of it. Both are follow-ups: a log line for each outcome of a read,
  as Android's `bt gatt read … failed|stranger (<phase>)` gives, and why an overlapping read is filed as a stranger.
- **The Moto G linked the last peer once,** since this scenario refuses only the nodes its first scan heard.

## What the walk test showed

On 2026-09-29 from 03:48, the maintainer walked the Pixel 7 away from the iPhone 12 until it had no links left.
The iPhone stayed on this machine's USB, and the Pixel 7 had its Bluetooth snoop log on. The snoop, both Pixels'
logcats, the iPhone's log and a once-a-second record are in `.build/interop-walk/20260929-0348/`, and `btmon -r`
decodes the snoop.

- **The iPhone's link timed out.** It dropped at 03:53:28 with HCI reason 0x08, Connection Timeout, 0.73 s after
  the Pixel last heard the iPhone. The iPhone logged its channel ending, and the Pixel an EOF, within a second.
  Before the drop the iPhone heard the Pixel's advert at −81 to −92 dBm, and not at all in its last 34 s.
- **iOS sets a 720 ms supervision timeout.** The iPhone dialed, so it was the central. It opened the link at a
  30 ms interval, no latency and a 720 ms timeout, then moved it to LE 2M. Every link an Android phone dialed ran at
  a 5 s timeout, and the Pixel 3's moved to LE 2M too, so the radio mode is not the difference.
- **iOS took 5 s when the Pixel asked, and the Pixel's stack put 720 ms back.** When A4's GATT client began its
  discovery, Android's stack asked for a 10 to 20 ms interval and a 5 s timeout, and iOS granted 15 ms and 5 s.
  When discovery found the doorbell 2 s later, the stack asked for the link's first values, 30 ms and 720 ms, and
  got them. The next link-up went the same way (knit-next #102).
- **There was no Bluetooth link between the Pixels to compare.** Turning the snoop on restarted the Pixel 7's
  Bluetooth, and the Pixel 9 and Pixel 3 did not link to it again until after the walk. The Pixel 7 and Pixel 9
  stayed in touch through Wi-Fi Aware discovery, which the Diagnostics screen shows as a link. knit-next's bridge
  lists peers in reach as `reachable`, not links, so the Pixels' `bt state` lines in logcat are the record of their
  links.

## What the ATS2851 showed

On 2026-09-29 from 20:40, with the Actions ATS2851 as `hci1`, knit-peer ran in both profiles against the lab
phones, the iPhone 12 and the Mac's peer. Nobody drove a phone. `btmon -i hci1` ran from 21:17. The captures and
logs are in `.build/interop-ats2851/`.

- **The controller's answers can be read without root.** Setting `Adapter1.Powered` off and on reruns the kernel's
  init, and an unprivileged raw HCI socket on the adapter sees each Command Complete, though not the commands or
  the LE Meta events. The controller has LE buffers of 251 bytes × 6, a maximum and default data length of 251
  bytes (2,120 µs) both ways, and every LE state. Its features include LL privacy and the 2M and Coded PHYs, but
  not extended advertising.
- **The iPhone's writes flow.** In the `ios` profile, with an id above the iPhone's, the peer read the iPhone's
  payload in 6.4 s, dialed it, and was linked 18.9 s after it started, writing SDUs of up to 247 bytes. The iPhone
  then sent 232 KB in 94 SDUs, 89 of them 2,570 bytes, 206 KB of it in the first 8.3 s. The peer's custody went
  from 0 to 395 within 10 s, and the link held for the run's 3 minutes. On the Edimax those writes stalled after
  the HELLO.
- **The peer dials Android and advertises while linked.** It dialed hzwy, whose custody converged in about 70 s,
  and re-registered its advert 19 times during the back-fill as the digest cue moved, each time without error.
  Its dials to a phone at −87 dBm timed out twice.
- **It takes no incoming LE connection.** No Android phone dialed the peer's `android` advert in five runs. The
  Mac's peer heard it at −39 to −50 dBm and dialed it about a dozen times, and every dial ran out its 12 s
  watchdog. btmon showed no LE Connection Complete, though the kernel unmasks that event. The advert is ADV_IND from the public
  address every 1.28 s, and takes connect requests from anyone.
- **Scanning is not the cause.** The dials failed the same with the discovery scan at 100% duty (the kernel's
  11.25 ms window every 11.25 ms), at 50% (30 ms every 60 ms) and at 0.4% (11.25 ms every 2.56 s). They failed
  with no scan at all, too, from an advert registered alone with nothing else running on the adapter.
- **It answers no scan request either.** nRF Connect on the Pixel 9 listed the address without the name that
  advert's scan response carries, and its Connect did nothing, with nothing in btmon. The controller sends its
  adverts but ignores every reply to them.
- **Classic works both ways.** The Pixel 9 paired with it over BR/EDR: a Connect Request, Secure Simple Pairing
  and a stored link key. Only the peripheral side of LE fails.
- **`btmgmt --index N <command>` acts on `hci0`.** In BlueZ 5.72 a one-shot command runs inside
  `bt_shell_attach()`, before `main()` applies `--index`, and commands such as `set-sysconfig` and
  `read-sysconfig` then fall back to index 0. One such `set-sysconfig` meant for `hci1` changed `hci0`'s discovery
  scan. Interactively the index applies first: `sudo btmgmt --index 1 --timeout 10` with `select hci1` fed before
  anything else, and the prompt shows `[hci1]`.
- **Read that way, `hci1` keeps the kernel's defaults:** the discovery scan at `0x0012` over `0x0012` (types
  `0x0011` and `0x0012`) and a supervision timeout of `0x002a`, 420 ms (type `0x001a`). That timeout is what
  `hci1-supervision.sh` raises through debugfs, and `set-sysconfig -v 001a:2:f401` in the same session sets it
  to 5 s without debugfs.

## What the put-back race showed

On 2026-09-30 from 00:05 the Pixel 7 and the Pixel 3 ran debug builds of knit-next `ed9446bf`, merged as
`3e566b1f`, which asks for BALANCED again when the stack puts a central's first timeout back
after the doorbell lookup (knit-next #102, ADR 2026-09.dqvb amended). `interop.py` read each link's
`bt conn params` lines from the phone's log and judged the last one after `bt doorbell found`, which must say
`timeout=5000ms`. `--links 10` brought each link down and up again until ten had found the doorbell. Each link
held 60 s before it was judged. The runs and a raw logcat stream of each are in `.build/interop-balanced/`.

| Central | Phone | Steps | Links at 5 s | Put-backs re-asked |
| --- | --- | --- | --- | --- |
| The iPhone 12 | Pixel 7 | 51 of 51 | 10 of 10 | 720 ms on all 10 |
| knit-peer on `hci0`, shared | Pixel 7 | 48 of 48 | 10 of 10 | 420 ms on 2 |
| knit-peer on `hci0`, shared | Pixel 3 | 36 of 39 | 10 of 10 | 420 ms on 5, one of them twice |

- **Every link ended at 5 s.** No link logged a timeout under 5 s after its last re-ask, and the settle timer never
  fired: each put-back came within half a second of the ask, and the callback answered it.
- **An iPhone puts 720 ms back every time; BlueZ only sometimes.** On each of the iPhone's links, 720 ms landed
  about 0.2 s after the phone asked for BALANCED. BlueZ's 420 ms landed on 2 of the Pixel 7's links and 5 of the
  Pixel 3's.
- **A failed update can use up a re-ask.** The Pixel 3 logged status 42 (`0x2A`, a transaction collision) on 5 of
  its 10 links: a report of an update that failed, carrying the parameters the link kept. On four it came just after
  a 5 s report, a second request colliding with the first, and changed nothing. On the fifth link the first
  re-ask was answered by 420 ms with status 42: the update had failed and the link had kept its timeout. The fix
  counted that as another put-back and spent its second and last re-ask on it. BALANCED then came through, but a
  put-back after it would have found nothing left to answer it. knit-next `fe2eeed6` (built as `24bac000`) spends
  no re-ask on a report whose status is not 0, and no longer reads its timeout. The phones here ran `ed9446bf`,
  before that change.
- **Three lookups found no doorbell.** Three of the Pixel 7's link-ups against the peer logged
  `bt doorbell lookup failed … (discover)`, a 10 s discovery timeout, so the phone never asked for BALANCED. They
  were not counted, and each held its 60 s.
- **The Pixel 7 settles at a peripheral latency of 5, the Pixel 3 at none.** The last line was 45 ms either way,
  with either central, so the latency is the Pixel 7's own request.
- **The peer ran on `hci0`.** `hci1` is now the ATS2851, which takes no incoming connection, so a phone cannot read
  a peer there. `android-reads --hci0` runs the peer and its scan on the maintainer's adapter, shared, with the
  go-ahead. The scan's reads of the iPhone dropped twice there, so `--known` names an iPhone to take as heard.
- **The Pixel 3 read nothing while it dozed.** Behind the keyguard it never read the peer in 180 s, and admitted its
  first dial unsighted under A1, which failed A3's three read checks. It read the peer before the later links.
- **The iPhone could not be the Pixel 3's central.** The Pixel 3's node id sorts above the iPhone's, so the Pixel 3
  dials it. The maintainer dropped that run rather than change an identity.

The maintainer then had the Pixel 3 run again on knit-next `24bac000`, merged as `fe2eeed6`, which spends no
re-ask on a failed update (from 02:00, the same scenario on `hci0`,
`.build/interop-balanced/20260930-0200-pixel3-peer-above-hci0-24bac000/`):

- **45 of 45 steps, 10 of 10 links at 5 s.** BlueZ's 420 ms came back on 3 of them, and one re-ask answered each.
  No report in the whole run carried a status other than 0, so the collisions of the first run did not recur.
- **The Pixel 3 was awake,** and read the peer 6.7 s after it started and linked at 17.5 s, where the first run's
  dozing phone never read it.
- **Two lookups found no doorbell.** One logged `bt doorbell absent`: discovery finished without the doorbell, on a
  peer that serves it. The other's discovery timed out, and that link stayed at 420 ms, though it held its 60 s.
  Neither was counted.

## What the group runs showed

Six runs on 2026-09-30, from 20:55 to 22:20, against the Pixel 3 (Knit 2.7.0, a debug build installed at 15:17
that day), with the iPhone 12 and knit-peer both built from this port's groups branch (ADR 2026-09.n393). The
Pixel 7 was not on adb, so a peer was each run's third member. The logs are in
`.build/interop-group/20260930/`.

- **`iphone-group` passed all 36 steps** on its second run. The first stopped before any step, because
  `keygen` wants a bound. The line was `iphone-relay`'s: the Pixel, then the iPhone, then the peer on `hci0`,
  shared.
  - **Arrival:** the Pixel's group reached the iPhone in 2.1 s and the peer, through the iPhone, in 2.3 s. The
    Pixel was a stranger to the peer, which held the group as a message request. The iPhone had written to the
    Pixel before, so it held the group as a chat.
  - **Sealing:** the iPhone's reply was wrapped to the Pixel and the peer, and both showed it. The reply and
    the Pixel's first message were both ticked.
  - **Rename:** the Pixel wrote its rename line, with the new name, 0.7 s after the iPhone renamed the group,
    and the peer took the name.
  - **A member nobody holds a key for is skipped.** The iPhone's group of itself, the Pixel and an identity
    nothing runs was wrapped to the Pixel alone, and the Pixel showed it. Once the Pixel had left, the
    iPhone's next message there waited for a key, sealed to nobody.
  - **Leave:** the peer's leave reached the iPhone and the Pixel within a second. The iPhone's roster then had
    the peer departed, and its next message was wrapped to the Pixel alone and never reached the peer.
  - **Rejoin:** the iPhone left the group and made it again under the same id. The Pixel showed its leave, its
    rejoin and its message, each within a second.
  - **Custody:** the iPhone and the Pixel matched at 164 frames, the run's group included, and the peer and
    the iPhone at 159, group frames left out.
- **`group`, two peers and the Pixel with no iPhone, never linked its second peer.** A run in which Android
  carries a group between two peers is still owed.
  - On `relay`'s line, A on `hci1` linked B on `hci0` in 15.4 s, but all eight of A's dials to the Pixel ran
    out the 12 s watchdog.
  - With A on `hci0`, A linked the Pixel at once and passed every step between the two of them: the request on
    A, the reply and its ticks, the rename line, the keyless member skipped, the Pixel's leave, and A's leave
    and rejoin. B's ten dials to A from `hci1` timed out, so each step that needed B failed.
  - In a star around the Pixel, every one of B's dials from `hci1` timed out: thirteen while the Pixel held
    five links, and five more once the iPhone had let go of it. The Pixel's cap is the shipped six, and its
    log shows no connection from `hci1`, though it shows A's from `hci0`. On this rig the ATS2851 does not
    link the Pixel 3.
- **What the runs read.** `interop.py` takes who a sealed chat is wrapped to from the `custody` reply's
  `wrappedTo`. It leaves group frames out of the custody comparison on both sides, bar the group the run made,
  which the hub and the Pixel both carry: a group frame is served only to the members it lists
  (`ForwardSync.onDigest`), and a node may carry one it was never served.

## What the dwell fixes showed

On 2026-10-01 from 21:02 the Pixel 7 probe of 2026-09-29 ran again, on an iPhone build with both of `LinkManager`'s
fixes (ADR 2026-09.6es2, amended 2026-09-29). The iPhone 12 ran a debug build from that day, and the Pixel 7 a
knit-next debug build installed that afternoon. The method was unchanged: the Pixel's mesh was paused through its
bridge until the iPhone forgot it, then resumed, and the iPhone's sighting was read once a second. It ran eight
times, at −68 to −84 dBm. The samples, the iPhone's log and the probe are in
`.build/interop-link-probe/20261001-2102-phone/`.

- **Four of eight first links came within 30 s:** 14.2, 15.2, 16.2 and 23.2 s, then 46.3, 48.3, 50.3 and 79.3 s.
  On 2026-09-29 two of five had.
- **Both fixes held.** The iPhone never dialed the paused Pixel. Before, it dialed it two or three times a pause,
  and its backoff reached 80 s. Each link came from a single dial, 1.4 to 4.3 s before the link was up, and none
  timed out. When the dwell ran unbroken, the dial went out within 0.5 s of its end.
- **The slow links came from gaps in hearing the phone.** The iPhone heard the Pixel every 2 to 7 s, though Android
  advertises about once a second. In the four slow samples it went 9 to 36 s without hearing it, up to three times
  in a row, and each gap over 8 s restarted the dwell. Two first sightings came late, 10.1 and 16.2 s after the
  resume.
- **One dial probably went to a late wake.** In the 79.3 s sample the dwell ended 7.86 s after the last sighting,
  inside the 8 s limit, and no dial went out. The next sighting came 9.3 s after the last and restarted the dwell.
  `Mesh` sleeps until a dwell's end through `Task.sleep` with no tolerance, which Darwin may run late, and a wake
  140 ms late finds the peer quiet too long. The log does not record wake times, so the cause is inferred.
- **A 12 s limit would have linked all eight.** Replayed on the recorded sightings with the gap reset and the
  silence limit both at 12 s, every sample links in 13.8 to 29.3 s, assuming wakes on time. The 8 s gap reset is
  Android's too (`BlePresenceTracker`).
- **A scan through bluetoothd cannot say whose gaps they are.** With `DuplicateData`, the ATS2851 reported the
  Pixel 7 once in 20 s at −63 dBm, since the kernel's scan filters duplicate adverts. Telling the Pixel's
  advertising from the iPhone's hearing takes a raw scan with that filter off (`hcitool lescan --duplicates`)
  under `btmon`, both as root on the ATS2851.
- **The kernel had swapped the adapters' numbers.** That evening the ATS2851 was `hci0`, and the maintainer's Intel
  adapter was `hci1`, with their speaker and keyboard on it. knit-peer picks its adapter by address and was
  unaffected. The sudoers lines for `btmon`, `btmgmt` and `hcitool` name `hci1`, though, so they reached the
  maintainer's adapter. A 15 s trial scan ran there before the swap was found, and the speaker and keyboard stayed
  connected. Since then, knit-peer, the scripts and the root tools find each adapter by its address (ADR 2026-09.5ftc,
  amended 2026-10-01).

## What the raw scan showed

The Pixel 7 probe ran twice more on 2026-10-01, with the ATS2851 as a second receiver beside the iPhone. Through
`scripts/knit-hci.sh`, `hcitool lescan --passive --duplicates` kept its controller scanning with the duplicate filter
off, and `btmon -w` wrote every report to a btsnoop file. The ATS2851 and the iPhone both hear only legacy adverts on
the 1M PHY, which from the Pixel means Knit's presence set (`presenceParams`: legacy, connectable, about once a
second). The probe now also prints each pause's and resume's wall time, so the capture lines up with the iPhone's
sightings, and the Pixel's logcat was saved after each run. The Pixel 7 ran the same knit-next debug build as at
21:02. The data is in `.build/interop-link-probe/20261001-2248-phone/` and `20261001-2314-phone/`, and knit-next #112
has the Android write-up.

- **At 22:48, 2 of 8 first links came within 30 s:** 14.2 and 28.2 s, then 40.2, 59.3, 69.3, 78.4, 81.4 and 109.5 s.
  From resume to dial the ATS2851 heard the Pixel 0.07 to 0.39 times a second, against about once a second when
  idle, and its silences matched the iPhone's, 33, 60 and 45 s in three samples, so the Pixel was not advertising.
- **The Pixel's log shows why.** At every resume, within about 2 s, a bonded device at `…12:31` connected at a 15 ms
  interval (`conn_interval=12`). Knit logs it as `KnitWear: bonded central connected`, and the Pixel's Fitbit log
  names it `Meshtastic_1230`. In the same instant the stack refused an advertising enable with
  `CONNECTION_REJECTED_LIMITED_RESOURCES(0x0d)`, after Knit had already logged `advertising`. Knit's `BleAdvertiser`
  does not override `onAdvertisingEnabled`, so nothing brought the presence set back, and it returned on its own 10
  to 60 s later.
- **With `Meshtastic_1230` disabled, at 23:14, 5 of 8 came within 30 s:** 14.2, 16.2, 19.2, 20.2 and 22.1 s, then
  30.2, 48.3 and 74.4 s. In the samples without a refusal the ATS2851 heard the Pixel 0.36 to 0.58 times a second.
- **One miss was the Pixel's again.** 0.1 s after its adverts came up, the Pixel opened its A3 read of the iPhone's
  GATT payload, a link at `conn_interval=12`, and 0.2 s later the stack refused an enable as before. Neither receiver
  heard the presence set until 43.5 s after the resume, and the iPhone linked at 74.4 s.
- **The other two misses were the iPhone's.** The ATS2851 had no gap over 8 s there, and heard 6, then 2 and 9 adverts
  inside the iPhone's gaps of 11.3, 9.0 and 22.7 s. Replayed with a 12 s gap reset and silence limit, those two link
  at 18.8 and 16.6 s. The replay cannot rescue the Pixel's miss, since with its presence advert down a dial has
  nothing to connect to.
- **Item 2 against this Pixel waits on both phones.** knit-next #112 asks Android to notice a refused enable and bring
  the presence set back. On this side the iPhone misses adverts the ATS2851 hears, and the 12 s limit, an amendment
  to ADR 2026-09.6es2, is the candidate, still undecided.
- **The capture's tools.** `btmon`'s text output aborted with `buffer overflow detected` under both `-t` and `-T`
  (BlueZ 5.72), so the capture went to a btsnoop file with `-w` and was decoded in Python. `lescan` ran on the
  ATS2851, where no other scan was running.

## What the 12 s limit showed

The Pixel 7 probe ran twice on 2026-10-02, with the Pixel on knit-next's fix for #112 (`c6218c68` on
`fix/presence-advert-reassert`, knit-next's ADR 2026-10.9utz) and `Meshtastic_1230` still disabled, and the same raw
scan beside it. The bridge went over Wi-Fi (`KNIT_IPHONE_HOST`). The probe keeps the iPhone's log only when the phone
is on USB too; it was, so the dials are timed. The Pixel's logcat was recorded through each run instead of dumped
after it. The data is in `.build/interop-link-probe/20261002-0035-phone/` and `20261002-0116-phone/`.

- **With the #112 fix and the 8 s limit, at 00:35, 4 of 8 first links came within 30 s:** 17.9, 18.0, 26.1 and 26.7
  s, then 31.3, 34.9, 41.6 and 118.2 s, a median of 29.0 s.
- **The Pixel's advert stayed up.** The longest silence the ATS2851 heard while the Pixel's mesh ran was 19.6 s,
  against 43.5 s the night before, and only one sample had a silence over 8 s. The stack refused four enables, all on
  the path that never reaches the app, so the fix's `bt advert refused` and `bt advert enabled again` lines never
  appeared, and only a scanner shows the recovery. One refusal, after the A3 read 48 s into sample 3, still left 19.6 s
  with nothing heard, through re-enables at 51.3 and 52.8 s that reported no error.
- **The misses were the iPhone's.** In three of the four the ATS2851 never went more than 7.3 s without hearing the
  Pixel, while the iPhone went 8.3 to 14.8 s between sightings, through 1 to 6 adverts the ATS2851 heard. A dwell that
  ended in such a gap got no wake, and the next advert restarted it. The iPhone caught 46 % of what the ATS2851 heard,
  against 48 % over USB the night before, so the Wi-Fi bridge did not cost it adverts.
- **With the 12 s limit, at 01:16, 7 of 8 came within 30 s:** 15.5, 16.5, 17.6, 22.7, 24.3, 26.8 and 29.8 s, then
  41.8 s, a median of 23.5 s. The longest silence the ATS2851 heard was 11.1 s.
- **The one miss was a 26.8 s gap in what the iPhone heard,** from 0.3 to 27.1 s after the resume, while the ATS2851
  heard the Pixel 10 times. The dwell restarted at 27.1 s, and the timer dialed when it ended at 39.1 s, 6.7 s after
  the last sighting. No gap reset under 27 s would have kept that dwell running.
- **One dial went to the paused Pixel,** 9.7 s after the pause in sample 2, when the backoff from the dropped link
  ended within 12 s of its last advert (ADR 2026-09.6es2, amended 2026-10-02). It timed out at 22.3 s, and no other
  dial followed. Dial to link took 1.4 to 5.5 s in both runs.
- **knit-next's bar for #112 holds with the Meshtastic radio off:** 7 of 8 within 30 s, and no silence near 30 s. The
  runs with `Meshtastic_1230` on follow ("What the Meshtastic radio showed").

## What the Meshtastic radio showed

The same probe ran three more times on 2026-10-02 with `Meshtastic_1230` enabled on the Pixel 7, the iPhone on the 12 s
limit, and the raw scan beside it. The data is in `.build/interop-link-probe/20261002-0138-phone/`, `-0221-phone/`
and `-0238-phone/`.

| Run | Pixel build | Within 30 s | Median | Longest silence | Refusals |
| --- | --- | --- | --- | --- | --- |
| 01:38 | #112's fix (`c6218c68`) | 3 of 8 | 35.1 s | 22.1 s | 16 |
| 02:21 | the receiver fix (`288fc0ea`) | 6 of 8 | 21.2 s | 14.5 s | 21 |
| 02:38 | `288fc0ea`, Coded mode off | 6 of 8 | 22.2 s | 7.2 s | 0 |

The silence is the longest the ATS2851 heard nothing from the Pixel while its mesh ran. The refusals are the
`CONNECTION_REJECTED_LIMITED_RESOURCES` lines in the Pixel's log. Before #112's fix, on 2026-10-01 at 22:48, the same
case linked 2 of 8 within 30 s, with a median of 64.3 s.

- **At 01:38 the fix never re-enabled the advert after the radio connected.** At every resume the radio connected at a
  15 ms interval 1.7 to 2.1 s in, and the stack refused the presence enable within 0.02 s. The fix's first enable came
  at 11.6 to 11.7 s, its 10 s retry, so for about 10 s the ATS2851 heard nothing. Android Auto logged each
  `ACL_CONNECTED` within 0.08 s, but Knit's receiver never fired: it was registered `RECEIVER_NOT_EXPORTED`, and on
  Android 17 the Bluetooth app sends `ACL_*` from its own uid, not from `system_server`. knit-next exported it in
  `288fc0ea`, with a `bt acl edge` log line.
- **At 02:21 the receiver fired,** about 0.5 s after each connection, and the presence set was enabled again 2.5 s
  later, at 4.8 to 5.2 s. Each resume still began with a refusal as the radio connected, 8 in all, which took the
  presence set down with the experimental Coded one. Seven more followed the transport's enables of the Coded set
  (`coded advertising enable=true status=4`), and the presence set's own enables were never refused. In samples 2
  and 8 the presence enable reported success and the ATS2851 still heard nothing until the 10 s retry, about 15 s in. knit-next counts that a cost of the Coded experiment (its ADR 2026-10.yvn6), which a
  shipped build did not have then. Since knit-next `713b29d6` (2026-10-09), release runs the Coded set too, in AUTO
  mode on any controller with Coded and extended advertising. The other misses were the iPhone's.
- **At 02:38, with the Coded mode off,** the Pixel's stack refused nothing and the ATS2851 never went more than 7.2 s
  without hearing it. Both misses were the iPhone's 8 s gap reset. In sample 2 its gaps of 12.0, 9.9 and 8.9 s each
  restarted the dwell, and it linked at 48.4 s. In sample 6 one gap of 11.1 s made 31.0 s. The ATS2851 heard the Pixel
  2 to 8 times inside each of those gaps.
- **A 12 s gap reset is the next lever.** Replayed through the iPhone's sightings, it links 7 of 8 at 02:21 and 8 of 8
  at 02:38, but one sample in each sits on a sighting exactly 12.0 s after the last, so the replay flatters it by about
  one.
- **The dial to a paused phone came in 6 of the day's 32 pauses on the 12 s limit,** 8.3 to 10.6 s after the pause,
  once each, and every one timed out with no dial after it (ADR 2026-09.6es2, amended 2026-10-02).
- **Android's side is done.** knit-next recorded these runs in its ADR 2026-10.9utz, and both fixes are on its `main`.
  The Pixel's Coded mode is back on `auto`.

## What the photo runs showed

`interop.py iphone-photos` ran on 2026-10-03 between the iPhone 12 and the Pixel 3 on Android 2.8.0, with the lab's
other phones in range. Its first run passed all 11 steps it had then. The second, with the iPhone's `photos` check
and the phone's screenshots added, passed all 17:

- **Every photo crossed whole, both ways, in all three threads.** The phone's log timed each of the iPhone's photos,
  about 40 KB, at 2.6 to 3.7 s on the link. The phone's photos were held on the iPhone 8.6 to 10.1 s after
  `SENDIMG` answered.
- **Both sides open what the other sealed.** The iPhone decodes the phone's DM and group photos with the key each
  message carried. The phone's screen shows the iPhone's, sealed in the DM and the group and in the clear in Nearby,
  and ticks its own ✓✓ once the iPhone has them.
- **A camera-sized photo takes as long as the link takes.** A 480,729-byte JPEG, sealed to 480,757 B, crossed the DM
  in 45.6 s, about 10.5 KB/s. That is the rate the iPhone's profile photo got on the same link in Phase 1 (13,109 B
  in 1.2 s), well under the 28 KiB/s pace a file is allowed.

## What the reaction runs showed

`interop.py iphone-react` ran on 2026-10-04 between the iPhone 12, built from `feat/reactions` at `90d8541`, and the
Pixel 3 on Android 2.8.0, with the Pixel 7, 8 and 9 in range (ADR 2026-10.ehe6). The third run passed 17 of its 18
steps:

- **Reactions crossed both ways in Nearby, a DM and a group,** each within 0.5 s of the bridge's answer. The Pixel 3's
  👍 showed on the iPhone, and the iPhone's ❤️ on the Pixel, whose screen drew it beside its own outlined 👍. The
  iPhone's 😂 replaced its ❤️ in Nearby and a second 😂 took it back, on the Pixel too. The Pixel's 🔥, outside the
  iPhone's six, reached the iPhone 2.0 s after it was sent.
- **A restart flipped nothing, and the block held.** For 90 s after the iPhone's mesh stopped and started, no
  reaction it held changed, and custody matched at 480 ids. The 😮 the Pixel sent while the iPhone blocked it never
  showed there. After the unblock the iPhone still shows the Pixel's earlier 👍 on that DM while the Pixel shows its
  😮, the way a DM sent during a block stays unseen.
- **The relink after that restart failed for 7 minutes.** The Pixel 3, 8 and 9, which dial the iPhone, read PSM 192
  from its GATT service, and every dial failed within a second (`bt connect … failed reason=OTHER`) or ran out the
  12 s watchdog. The iPhone kept the link it dials, to the Pixel 7. A second `stop` and `start` cleared it: the
  Pixel 8 linked on its next dial, 35 s after the start, and the Pixel 3 on its next, 3 min 44 s after, once its
  backoff ran out.
- **Nothing was listening on PSM 192.** The run's logs, read again on 2026-10-14, show why. The scenario sends
  `stop` and `start` back to back, one bridge round trip apart. `stop()` asked iOS to unpublish the channel but kept
  the PSM until iOS answered. The start came first, found the PSM still set and published nothing. The late answer
  then cleared it, and the GATT service went on serving 192 with no channel behind it. No iPhone log was kept from
  the first restart, but the syslog at the second stop fits: bluetoothd got `CBMsgIdStopAdvertising` and
  `CBMsgIdRemoveAllServices` from Knit but no `CBMsgIdUnpublishL2CAPChannel`, so the radio held no PSM by then. The
  second start published again and got 192 back. The only `ble listening on PSM 192` logged that night came after
  that second start. Earlier restart series paused about 4 s between the two commands, which gave iOS time to
  answer. The radio now forgets the PSM at the stop, waits for that answer before it publishes again, and serves a
  payload only while that payload's PSM is published ("What the restart trial showed").
- **The first two runs found harness bugs.** `iphone-react` lacked `--udid` and `--host`. Then the Pixel's group
  message never reached the iPhone: a group's id comes from its members alone, and the Pixel held the iPhone's
  `leave` from the pair's own group, sent on 2026-10-03, so `MKGROUP` reused a group the iPhone had left. The
  scenario now adds a fresh ghost member. `iphone-delete` makes the same pair's group, so it would fail the same way.
- **The iPhone's own screens were not looked at.** Its passcode is set, and XCUITest on the phone waits for someone
  to type it (ADR 2026-09.63em).

## What the restart trial showed

On 2026-10-14 from 00:57, the iPhone 12's mesh was stopped and started through the bridge, with `stop` and `start`
sent back to back as `iphone-react` sends them, one round trip apart over USB. The Pixel 8 and 9, which dial the
iPhone, and the Pixel 7, which it dials, were in range, and so was the Pixel 3, busy with another trial and left
alone. The iPhone's syslog (Knit's radio lines and bluetoothd's L2CAP lines) and the Pixels' logcat were captured
throughout.

- **The old build failed on every restart that unpublished.** Over five cycles on `1.0.0 (3)`, the stops in cycles 1,
  3 and 5 sent `CBMsgIdUnpublishL2CAPChannel`, and their starts sent no `CBMsgIdPublishL2CAPChannel` and logged no
  `ble listening on PSM`. The Pixel 8 failed on PSM 192 in all three, two or three dials each with `reason=OTHER`,
  and the Pixel 9 in the first. The Pixel 8 linked 66 and 73 s after the start in cycles 3 and 5, and not within
  150 s in cycle 1, each time once the iPhone's own head-start dial got through. The stops in cycles 2 and 4 found
  the PSM already gone and sent no unpublish, so their starts published 192, and the Pixel 8 linked on its first
  dial, 3.5 and 11 s after the start.
- **Publishing without waiting moved the PSM.** A build whose start published at once, counting the answer when it
  came, got 193 on its first restart: bluetoothd took the publish while 192 was still held, and the answer for 192
  came 0.2 s later. The PSM then flipped between 192 and 193 on every restart. The Pixels dialed the PSM they had
  read before, so over ten cycles the Pixel 8 failed 11 dials and the Pixel 9 failed 7, and the Pixel 8 linked 25 to
  68 s after each start. Nothing stayed down, but every restart cost each phone a failed dial.
- **Waiting for the answer kept 192.** With the start waiting for the unpublish's answer, up to 5 s, all ten cycles
  logged `ble stopped`, then `ble stopped listening on PSM 192` 127 to 459 ms later, then `ble listening on PSM
  192` at once. The Pixel 8 linked on its first dial every time, 12.6 to 16.9 s after the start, and the Pixel 9 in
  12.9 to 38.9 s. Two of the Pixel 9's 14 dials failed with `reason=OTHER` while the iPhone listened on 192 and had
  just accepted the Pixel 8 on it. bluetoothd logged no incoming channel for either, and its next dial linked each
  time. No wait ran out, and no answer came late.
- **Two restarts back to back held too.** In three cycles of `stop`, `start`, `stop`, `start`, the second stop came
  about 70 ms after the first, before the answer. The answer came 77 to 142 ms after that, and the start published
  192. No Pixel dial failed.
- **Not tried:** Bluetooth off and on in the iPhone's Settings, and Knit's own Stop and Start in Settings. The
  phone's passcode keeps XCUITest from driving its screen (ADR 2026-09.63em).

## What background seeking showed

`interop.py iphone-seek` ran four times on 2026-10-02 against the iPhone 12, locked each time, with the lab phones in
range refused (ADR 2026-10.mueg). Knit's log and runningboardd's came over USB (`.build/iphone-seek/`).

- **A link the far side dialed ended unheard.** On the first build, an `ios` peer on the ATS2851 dialed the iPhone,
  and knit-peer was killed once Knit was suspended. Knit logged nothing more until it was opened four minutes later,
  when `ble ch4 ended`, `link down`, `link seeking on` and `link seeking off (front)` all came within 70 ms. An L2CAP
  stream's end waits in a suspended process like its data, so Knit never knew to seek.
- **A watched connection wakes Knit for that end.** The next build connects the far side of every accepted link as a
  peripheral too (`attach`, in `BLECore+Links.swift`), which CoreBluetooth did 0.5 s after the channel opened, under
  the identifier the iPhone had read the peer's payload from. With hci1 powered off under a locked iPhone,
  bluetoothd took an assertion on Knit (`requestedReason:Bluetooth`) in the same second, and Knit logged `link down`
  and `link seeking on` 0.3 s after the power went. Knit was not run without the watch against a powered-off adapter,
  so whether the channel's end alone would have woken it there is not known.
- **The budget held.** Seeking with four refused phones in range, Knit spent its eight wakes in 2 minutes, one every
  10 to 28 s, and ran about 100 s of those 130, as P8's check found. Then it logged `link seeking off (budget spent
  after 8 wakes)`, went back to the unfiltered scan, and runningboardd did not resume it again in the 23 minutes
  before the iPhone was unlocked.
- **Reinstalling Knit on the Pixel 9 no longer strands the iPhone.** With the Pixel's link to the locked iPhone up,
  the run force-stopped Knit on the Pixel and opened it 5 s later. The iPhone heard the link end 4.8 s after the stop,
  sought, and on its third wake dialed the Pixel itself, though the Pixel's id sorts above it, 28 s after the drop.
  The Pixel admitted it unsighted (`bt accepted client … sighted=false`), the link came up 36 s after the drop, and a
  DM from the Pixel rang the iPhone and was delivered 2.5 s after it was sent, all before anyone touched the iPhone.
- **A link the iPhone dialed ends audibly when Android's app dies.** On that relinked link, a second force-stop
  reached Knit 4.5 s later. Android drops the connection once its app holds none of it, and the iPhone's own
  connection ends in `didDisconnectPeripheral`. A far side whose stack keeps the connection after its app has gone,
  such as BlueZ with a GATT client of its own, was not tried; the iPhone holds no hci0 link here.
- **The tooling had two traps.** `knit-hci` finds the ATS2851 in `hcitool dev`, which lists only adapters that are up,
  so it cannot power it back on; `iphone-seek` powers it through BlueZ's D-Bus by address instead. And `btmgmt`
  quits when its input ends, before it sends the command, so a command piped to it needs the input held open.

## What the nRF52840 dongles showed

On 2026-10-03 from 13:45, with dongles A and B on Zephyr's `v4.4-branch` at `f8523a9c66`. Nobody drove a phone, and
the maintainer's adapter was not used. The ATS2851 was unplugged.

- **Zephyr v4.4.2 wedges them.** Its USB HCI class copies every packet to the host into a 64-byte buffer, so the
  251-byte ACL packets and 255-byte events `prj.conf` asks for overflow it. On the first build, scans worked for a
  few minutes. Then every LE Set Extended Scan Enable (`0x2042`) and Advertising Enable (`0x2039`) timed out
  (`-110`), and no event reached the host until a replug. Zephyr fixed it on `v4.4-branch` in `ea86c1235c`
  (2026-09-04), after v4.4.2. On the branch's head, ten 8 s scans over both dongles, each with GATT payload reads,
  logged no timeout, and each heard 2 to 4 nodes.
- **Linux takes them as they are.** BlueZ gives each the public address from the firmware, central and peripheral
  roles, 4 advertising instances, and 1M, 2M and Coded secondary channels. `hciconfig` shows an ACL MTU of 251:8.
  knit-peer selected each by address, with no code change.
- **A peer on one accepts a dial from a peer on the other.** In two runs, a peer on A sorted above a peer on B and
  dialed it, and B accepted: the incoming LE connection the ATS2851 never took. Each wrote SDUs of up to 247 bytes.
  DMs crossed in 0.3 to 0.9 s and were ticked, and the link held its 60 s with no drop.
- **Both advertise while linked.** Sampled every 10 s over the link's minute, each peer kept hearing the other's
  advert, last heard 0.6 to 7.6 s before.
- **Android phones dial them.** Lab phones dialed both peers, which refused them as the run asked. The ATS2851
  never took such a dial.
- **Dials can be slow.** In the second run two of A's three dials ran out knit-peer's 12 s watchdog: B accepted
  the channel 11.9 s and 13.9 s after each dial began, while a refused phone was linking to both and B was
  re-registering its advert. The third connected in 5.1 s, and the first run's link came up 31 s after start. Not
  yet read in btmon.
- **The kernel logs some noise.** `ACL packet for unknown connection handle` came at the start or end of a phone's
  refused link, and one `Opcode 0x2041 failed: -16` (Extended Scan Parameters refused as busy) came when a dial
  timed out. Neither cost a link.
- **The iPhone dials them, and its writes flow.** From 14:15 `interop.py iphone-peer` ran the peer on dongle B
  against the iPhone 12, with the maintainer's go-ahead. The iPhone dialed the dongle each time, and wrote SDUs of
  2,570 bytes from the start: 297 KB on one link and 265 KB on another, 93 KB of each in the first 10 s. On the
  Edimax those writes stalled after the HELLO.
- **The second run passed 21 of 21.** The link came up 29.3 s after the peer started, and custody matched at 466
  frames in 30 s. Posts and DMs crossed in 0.05 to 2.5 s, and the iPhone's first DM was a request. After the
  iPhone's offline step the link was back in 21.5 s, and the four offline messages arrived 3.0 to 3.6 s after it.
  Custody matched again at 488 frames.
- **The first run missed both custody steps, for a reason unrelated to the dongle.** The iPhone carries 4 frames of
  one group from earlier group runs, and a group frame is served only to its members, so a fresh peer never gets
  them. `iphone-peer` now leaves group frames out, as `relay` and `group` do. `iphone-relay` and `iphone-soak` still
  compare them.
- **One link dropped.** In the first run, during the second custody wait, BlueZ reported the iPhone's link closed at
  −48 dBm, with nothing in the kernel log. It was back in 19 s. Who ended it needs btmon.
- **Still to run:** the relay line with B as its second peer, six links held at once, and btmon on a slow dial and
  on a drop.

## What the head start showed

On 2026-10-10 the iPhone 12 ran the head start (ADR 2026-10.6eyf), with the maintainer's go-ahead for the batch and
the device lease. Each count below is a link-up timed from the iPhone's mesh starting after 95 s stopped (`interop.py
iphone --links N`). That is long enough for the phone's 90 s sighting of the iPhone to linger out. Every phone sorts
above the iPhone (`dlrr…`) and sets `FLAG_DIALS_GATT_PEERS` (flags `3`, so knit-next `713b29d6` or later). The other
phones in range were kept out with the iPhone's `deny-link`, or a `PAUSE` through the Android bridge. "Last timeout" is
the phone's last `bt conn params` line for the link, after `bt doorbell found`.

**Build `364efec`, a 15 s head start (27 s of dwell):**

- **The Pixel 9, open with one other link, `--wake screen`:** 3 link-ups before the phone left the lab. It dialed at
  28.1 s and 16.5 s. In the third, the iPhone logged `link head start over for ijeeg… (dwell=27484ms rssi=-81dBm)`, and
  the phone refused that dial, `bt refused client dlrr… (sighted=true …)` at 14:08:54, having read the iPhone's GATT
  payload at 14:08:34. Its own dial landed at 14:08:58, 33.8 s after the start. That third link-up is the refusal case:
  over 30 s because of the refused dial and the phone's own failed first attempt. All three ended at 5000 ms. In an
  earlier link-up the moto-g, flagged and above too, took the one head-start slot, so it was paused.
- **The Pixel 3, open with one other link (the moto-g), `--wake screen`:** 10 link-ups. The phone dialed 9 of them at
  15.6 to 17.2 s. The iPhone dialed the seventh at 28.9 s, after its head start. That link opened at `timeout=720ms`.
  Then came `bt doorbell found`, a re-ask on the put-back, and `timeout=5000ms`. All 10 ended at 5000 ms.
- **The Pixel 3, screen off and settled, `--wake none`:** 3 head-start link-ups at 29.6, 31.5 and 32.0 s, each ending
  at 5000 ms, before the run stopped for the change below. The iPhone's dial to the dozing phone took 4.7 s from `link
  dialing` to `link up`. With the dwell counted from the first sighting, a 15 s head start put two of three links
  over MVP item 2's 30 s. The revised contract made it 12 s.

**Build `311c950`, a 12 s head start (24 s of dwell):**

- **The Pixel 3, open, `--wake screen`:** 10 link-ups. The phone dialed 9 at 16.2 to 17.6 s, and the iPhone dialed one
  after its head start (`dwell=24175ms`) at 25.6 s. All 10 came within 30 s and ended at 5000 ms. None was refused.
- **The Pixel 3, screen off, `--wake none`:** 10 link-ups, all 10 head-start dials. The phone stayed dozing
  throughout. First-link times: 26.8, 26.8, 27.0, 28.8, 26.7, 27.1, 27.1, 28.1, 26.0 and 26.0 s. Every link found the
  doorbell, and every last timeout was 5000 ms.

- **The Pixel 7, below the iPhone:** `interop.py iphone --links 3` passed 23 of 23 steps. The iPhone dialed each
  link, as before, and each ended at 5000 ms after a re-ask on the 720 ms put-back.
- **knit-peer on dongle A, `iphone-peer --release-android --adapter hci1`:** 23 of 23 steps. The iPhone sighted the
  peer with flags `2` and dialed it after its head start (`dwell=24303ms`). The link came 78.2 s after the peer process
  started, since the iPhone first heard the peer about 54 s in. After the offline step it relinked in 27.4 s, with
  another head-start line (`dwell=24119ms`).

An open phone reads the iPhone's payload within about 4 s of each start, so it usually dials before the head start
ends. The head start is what links a screen-off phone, which scans every 240 s or more.

## What AND-3's trial showed

On 2026-10-10 from 16:05, `interop.py android-keeps-iphone` ran against the Pixel 8 on a debug build of knit-next
`b7c13e57`, AND-3's fix, since merged as `a03fe167` on knit-next's local `main` (not yet pushed). The Pixel 3, Pixel
7, Pixel 9 and moto-g were paused through their bridges for each run and resumed after. Nobody touched the iPhone 12:
the Mac's `devicectl device process launch` opened the Settings app to send Knit to the background, and opened Knit
again to bring the same process back (pid unchanged). XCUITest could not do it unattended, since the phone's
passcode stops automation mode until someone types it (ADR 2026-09.63em). Each step's JSON and the iPhone's log are
in `.build/and3/`.

| Run | iPhone build | Stages | Steps | Failed |
| --- | --- | --- | --- | --- |
| 1 | `311c950` (head start) | held, redial | 26 | 2 |
| 2 | this branch at `07f24ca` (`4a4bb9b`'s product code) | held, redial | 25 | 2 |
| 3 | the same | redial | 18 | 2 |
| 4 | the same | redial | 18 | 1 |

- **A backgrounded iPhone's link now scores the floor, and holds at the cap.** In run 2 the Pixel 8 dialed the
  iPhone after sighting it, and `bt state`'s `linkScores` read −74 dBm with Knit in front. With the cap at the one
  link it held, Knit left the front, and once it had been away over 90 s the link scored −90, where `main` gives a
  link out of presence −127. It held ten minutes, a DM a minute, without a `link down`, scored −90 still, and was
  up on the iPhone when Knit came back.
- **A link the iPhone dialed scores −90 under either rule.** In run 1 the iPhone ran the head start (ADR
  2026-10.6eyf) and dialed the Pixel 8 first. Android reads no GATT payload from an address a link holds, so it
  never sighted the iPhone during that link, which scored −90 in front and behind alike. AND-3 concerns the links
  Android dials, and with the head start Android dials only when it wins the race.
- **Android dials a shed iPhone back from its presence.** In run 1 the Pixel 8 shed the backgrounded iPhone (`bt
  evicting … (score=-72 doorbell=true)`) and, its cap cleared, dialed it again 8.3 s later from the presence it still
  held, half a minute after it last heard it: `promote=[…]`, then `bt initiating to …`. The link was back before the
  iPhone's seek dialed. So the trial holds the cap at 0 until the iPhone's dial comes, which keeps Android from
  dialing, and reads Rule 2's verdict from the refusal at the cap.
- **The iPhone's background dial came too late for Rule 2's window.** Knit heard each shed at once (`Code=7`, then
  `link seeking on (background, no links)`). In run 3 its first dial to reach a HELLO was judged 45 s after the shed,
  in run 4 108 s after, after two dials that left no line on the phone. Both verdicts read `sighted=false … atCap=true
  doorbell=true heardAgoMs=null inPresence=false`: presence, which lasts 90 s from when Knit left the front, had
  already run out, so these dials were unsighted under either rule. A dial judged while the iPhone is unheard but
  still in presence, Rule 2's case, was not seen on hardware; its verdict rests on knit-next's JVM tests. Android's
  own re-dial from presence, as in run 1, normally fills that gap. The baseline on `main` was skipped, since it hangs
  on the same window; the held stage's −74 in front against −90 away is the evidence that tells the builds apart.
- **The re-dialed link ended at BALANCED.** In run 4, once the cap cleared, the iPhone's dial was admitted (`Admit,
  sighted=false … inPresence=false`), and its parameters went 5000, then the iPhone's 720 put back, re-asked (`again
  (put-back 720ms)`), then 5000 ms, where it stayed for the minute it was judged.
- **The ordering check was skipped.** It needs a knit-peer link that stops being heard while it stays up, and
  knit-peer cannot stop advertising under a held link.

## What build 6's lab run showed

On 2026-11-05, with the go-ahead, a Debug build of 1.0.0 (6) ran on the iPhone 12 against the Pixel 8, nobody at either
phone. It carries the sample chats (ADR 2026-11.pydf) and everything on `main` since build 5.

| Suite | Steps | Failed | Why |
| --- | --- | --- | --- |
| `iphone` | 21 | 0 | |
| `iphone-peer` | 21 | 0 | |
| `iphone-relay` | 17 | 0 | |
| `iphone-group` | 36 | 0 | |
| `iphone-photos` | 18 | 0 | |
| `iphone-react` | 18 | 0 | |
| `iphone-reply` | 16 | 0 | |
| `iphone-block` | 11 | 0 | |
| `iphone-contact` | 7 | 0 | |
| `iphone-delete` | 13 | 0 | |
| `iphone-soak`, 15 minutes with `--extras` | 14 | 0 | |
| `iphone-ratchet` | 38 | 1 | `group-form-both-sides`, on a pair that had run it before |
| `iphone-typing` | 12 | 1 | `group-iphone-cue-shows`, on a group the phone never accepted |
| `iphone-mention` | 10 | 7 | The phone's bridge has no A8, so nothing was tested |
| `iphone-resume` | 31, then 28 | 1, then 1 | Each direction resumed in one of the two runs |
| `android-keeps-iphone` | 23, then 15 twice | 2, 2, 1 | `held` passed; `redial` below |

Four of those failures read like bugs and are not. Each took a trial to tell apart:

- **A rerun can't adopt a seed twice.** A group's id comes from its members, so `iphone-ratchet` lands the same pair in
  the same group every run. `groupSeedsAdopted` moves only the first time. The group held an earlier run's messages.
- **Android drops a cue for a group it hasn't accepted.** `InboundPipeline.handleTyping` checks `isAccepted`, and
  `iphone-typing`'s group has a ghost and no history. One line sent through the bridge didn't accept it. In a group both
  phones had written in, the cue showed in 0.6 to 1.5 s, both ways. `MeshEngine.handleTyping` has no such check, so
  an iPhone shows a cue in a thread it hasn't accepted, which Android doesn't.
- **A carrier can serve the tail.** A fifth phone in range took the cut photo and served the rest, 591,317 bytes from
  97,305. `iphone-resume` reads the phone's serve line alone, so it reported a failure. Refuse the fifth phone with the
  bridge's `deny-link`, or `--quiet` it. `out-cut` also failed once when the phone's network adb log stopped.
- **`redial` needs the iPhone lonely, and it varies.** With the fifth phone linked, the iPhone never seeks. With it
  refused, one run got no dial in 150 s, and the next logged `link seeking on (background, no links)` and had its dial
  judged 17 s after the shed. That one failed the step the other way round: the dial came so soon the phone still counted
  the iPhone as sighted.

The sample chats held up on the same phones. Over a live link, a DM arrived and a post left while they were open, a
notification showed over them, they survived the background, a relaunch came up live, and 20 rounds of opening and
leaving left the memory Knit may use flat. No crash or hang was saved, and no phone's Knit restarted.

## What the stranger trial showed

On 2026-10-12, with the go-ahead, `android-strangers` ran on the Pixel 7 against a knit-next build with #154
(`8246d2ec`). The first two `none` runs did not test the budget: the stranger's address never rotated on the air,
and a settled phone seldom heard it. Once both were fixed, both variants passed every step in 30 minutes, with
Pixels 3, 8 and 9 paused (`--quiet`):

| Variant | Charged reads | Most in 10 min | Budget spent | Dials | Longest wait | Addresses read |
| --- | --- | --- | --- | --- | --- | --- |
| `none` | 36 | 12 | 10 times | 13 | 4.9 s | 35 |
| `forged` | 33 | 12 | 7 times | 13 | 4.2 s | 33 |

Reads stopped for three or four minutes each time the budget filled. The forger's 26 payload reads all named
`zzzzzzzzzzzzzzzzzzzzzzzzzy`, and no `bt gatt confirmed` refunded any of them.

- **A registration does not rotate the address.** btmon on dongle B showed the kernel give each new advertising set
  its own resolvable private address. Dongle A, listening, heard the stranger at one address for a minute of
  registrations every 10 s. In the 30-minute run the Pixel read `59:20:…` at 01:39 and 01:49 and `73:AC:…` at 01:54
  and 02:04: one address per 15 minutes, the kernel's default `rpa_timeout`, read again as each 10-minute stranger
  wait ran out. The controller advertises from the device's random address, not the set's.
- **The controller rotates it.** Under privacy the kernel advertises with own address type `0x03`, so the controller
  makes the address from the key in its resolving list and rotates it on the RPA timeout, 900 s by default. With the
  timeout set to 20 s (HCI `0x08|0x002E` through `knit-hci b hcitool`), dongle A heard the stranger at five addresses
  in 90 s, each for up to 20 s. The stranger's own advert is exactly `03 03 30 fe 02 01 06`, which picks it out of a
  capture. Power-cycling B every 15 s gave five addresses in 80 s too.
- **A power cycle used to pile up adverts.** BlueZ keeps an advert and a GATT application registered through a power
  cycle and puts them back when the power returns. KnitBlueZ forgot both instead, so each power-on registered more:
  the application answered AlreadyExists, and the fourth advert "Maximum advertisements reached". Going down now
  withdraws them (`aPowerCycleWithdrawsWhatWasRegisteredAndRegistersItOnceAgain`).
- **Dongle B dropped out in the first run.** From six minutes in, B was unregistered every 30 to 45 s and came back
  each time as a fresh controller, with privacy off and its public address on the air. btmon showed `Close Index` and
  `Delete Index` with no HCI error. The kernel logged no USB disconnect, and the USB device number stayed the same.
  Once the run stopped, btusb stayed unbound from B until the maintainer replugged it. The cause is not known; a
  process claiming the interface through usbfs would look like this. It did not happen again: not in 10 minutes of the
  stranger alone with privacy on, nor in the three 30-minute runs after the replug.
- **A settled phone scans little.** With links up and nothing to dial, the Pixel sits in its `floor` tier, whose scan
  windows are short and far apart. In the first full run it read 2 addresses in 30 minutes. With the other Pixels
  paused it kept two links, the iPhone's and the paused Pixel 9's, and read two or three addresses a minute.

## What the resume trial showed

`interop.py iphone-resume` on 2026-10-25 (ADR 2026-10.w6rn), with `2c28bf4` on the iPhone 12 (iOS 27.0.1) and the
Pixel 9 on knit-next 2.11.0-alpha.0. The Pixel 8, 7 and 3 were capped at no links for the run, so no carrier held a
copy to answer the re-ask. Each way, the photo was a fresh noise JPEG of about 690 KB in a DM: 692,310 B sealed to
692,338 B into the iPhone, and 692,906 B sealed to 692,934 B out of it. The link had been up for 30 s or more, and the
Pixel's `BLECAP 0` cut it five seconds into the stream. The run passed every step, with nothing inconclusive.

| | Into the iPhone | Out of the iPhone |
| --- | --- | --- |
| Link down after the cap | 0.5 s on the Pixel, 2.5 s on the iPhone | 0.3 s on the iPhone, 0.5 s on the Pixel |
| Kept by the receiver | 86,017 B (`mesh partial … kept`) | 68,623 B (`PartialBlobs` `kept`) |
| Redial | the iPhone, 13.2 s after the cap cleared | the Pixel, 9.1 s after |
| Tail | 606,321 B from 86,017, in 53.0 s at 14.7 KB/s, windowed | 624,311 B from 68,623, in 56.4 s at 13.4 KB/s, windowed |
| Counters | `resumedIn` 1, `splicesRefused` 0 | `resumedOut` 1 on the iPhone |

- **The tail began well after the relink.** Its END came 78 s after the relink into the iPhone and 141 s after the
  relink into the Pixel. Less the streams themselves, the tails began about 25 s and 85 s after the relinks. The run
  does not say what held them: the holder's 45 s serve memo and the asker's round are both candidates (ADR
  2026-10.m9uq).
- **Nothing crossed twice.** Neither holder logged a whole serve of the photo after the cut. The prefix and the tail
  added up to the sealed size each way, and the Pixel's copy passed its hash check.
- **Bluetooth off mid-photo kept the prefix (by hand, later that day).** The iPhone was fetching a 189,484 B DM photo
  from the Pixel 9 when Bluetooth was turned off on it, 10 s in, and back on 14 s later. Whether that was in Settings
  or Control Centre wasn't recorded. At `ble off` Knit dropped all four links and kept 59,358 B. 14 s after `ble on`
  it linked to the Pixel 7, a release build that held a copy by then, and took a 130,126 B tail from it in 8.6 s
  (`resumed at 59358`). The joined blob was stored and the prefix dropped. That is a resume from a second holder,
  which the scripted run never covers.
- **The toggle left Android's links up.** iOS kept the connections under the links Knit dropped: the Pixel 9 wrote
  the rest of the photo into its channel with no error. The three Pixels whose ids sort above the iPhone's refused
  its redials until each had gone 12 s without hearing it. That took the Pixel 3 56 s, the Pixel 8 87 s and the
  Pixel 9, the closest, 14 min (knit/knit-next#216).
- **Still owed by hand:** a Settings Stop mid-photo, which should keep nothing.

## What the blinded-advert reader showed

On 2026-11-07 the iPhone 12 (iOS 27.0.1) ran `feat/blind-reader` (ADR 2026-11.sv5t), at `1d6affd` and then with
`5951cbb`, beside two Pixels on knit-next debug builds (2.11.0-alpha.3, installed that morning) that air rotating tags
(knit-next ADR 2026-11.xp6d). The Pixel 9 counts the iPhone as a direct contact; the Pixel 3 does not. The Pixel 7, the
Pixel 8 and a moto aired their ids. The maintainer gave the session's go-ahead, and nothing wiped a phone's data. A run
that wanted one pair alone denied the other phones with the iPhone's `deny-link`, and Knit went to the background
through `devicectl`, never a lock.

| Trial | What it showed |
| --- | --- |
| knit-peer (`android`, dongle A, a fresh identity) beside both blinding Pixels | Both dialed it, and it dialed no tag. Across the 14:15 edge it took a `TAG_NEXT` from each, none refused, with no redial. Dongle B's scan report named the tags `~zzzz…0` and `~zzzz…1`, never a whole tag. Neither Pixel logged ` blind=legacy`. |
| The install | `v22` ran, with no `storeRefused`. Status `capabilities` read `c015f`, the HELLO `c315f`. |
| Key delivery | The Pixel 9 sent its keys over the first link that carried the iPhone's new bit, and the iPhone stored three (`presenceKeys.stored`). It listed them only once the run's DM made the Pixel its direct contact (`aliases.contacts` 0 to 1, 280 expected tags). |
| `--keep-blind iphone --links 3`, the Pixel's screen on | MVP items 2 to 6 passed, with no ` blind=legacy`. The open Pixel dialed every link-up first, each ending at 5 s, so none counted as a head start: an open phone's run wants `--count any`. |
| The same, screen off (`--wake none`) | 29 steps passed. Three of the four link-ups were the iPhone's head-start tag dials, each logging `link ~zzzz…N proved <id>` and ending at 5 s after one 720 ms put-back. |
| The Pixel 9 denied, so unlinked | Resolved by key alone through a Knit restart (its new advert at first sight), a Bluetooth toggle (6 s after it came back) and the 15:15 edge (1 s after). `resolvedByClaim` and `resolvedByHint` stayed put, and no sighting showed a tag. The Pixel 3, with no key, stayed an unresolved handle. |
| The Pixel 9 at `BLECAP` 0 | It refused each dial `atCap=true`. The iPhone's dials came 50, 98, 71 and 92 s apart, none inside its 10, 20, 40 and 80 s backoff. |
| `ADVERT_ROTATE`, linked | Each rotation was announced (`tagNextTaken` +1), with no redial, and the links held. A second rotation of the Pixel 3 inside two minutes was refused `throttled`, so this cannot make the unannounced rotation the design pass's trial (c) wants. |
| The 16:00 edge, both Pixels linked | No link line for two minutes around it, and `tagNextTaken` +2. |
| Knit in the background from 16:02 to 16:31 | The Pixel 3's link held through two edges and the iPhone took both announcements. Back at the front it dialed no Pixel 3 handle. The Pixel 9's link dropped at 16:07 (below), and the iPhone's own head-start tag dial relinked it 46 s after the front. |
| `--keep-blind iphone-seek --far phone --mode relink`, the Pixel 3 aired clear | 9 steps passed. In the background with no link, the iPhone tag-dialed the restarted Pixel 9 on its second wake of eight and linked 17.4 s after the drop, and the DM arrived. |

- **A refused tag was redialed at every advert (`1d6affd`).** With the Pixel 3 denied, each mesh start brought a
  head-start tag dial to its unresolved tag 24 s in, then another every 1 to 3 s until the mesh stopped: bursts of 11,
  20, 31 and 12 dials. Each proved the refused id and closed with no line and no backoff. `5951cbb` closes such a dial
  before our PROOF and marks its dial key. On that build three restarts and an edge cost one dial, logged `link ~zzzz…9
  proved refused <id>`, and the Pixel logged `bt refused client … (proof=eof)` and no link. After `allow-link` the
  Pixel linked 24 s later. Only the bridge's and knit-peer's `deny-link` reach this path.
- **The Pixel 9 dropped every link at once, twice.** At 15:51 and 16:07, screen off, it logged `bt link down … (eof)`
  for the iPhone and its other phones together, and the iPhone and the Pixel 3 saw a plain end. After the first, the
  Pixel redialed the iPhone itself 4 min 14 s later, its screen-off scan cadence, while the iPhone heard it at −84 dBm
  too seldom to build a head start's dwell.
- **#16's check, half done.** The Pixel 3 left knit-peer out of `awareNear=` and `awareHeard=`, but it was not dormant
  (`NANDORM` `stayReason` "cue targets", from the other phones' Wi-Fi Aware), so "no `aware awake: SIGHTING` for it" is
  still owed, with the other Aware phones away.
- **`interop.py`'s `--links` had crashed since `c332e65`.** A second `_counted` replaced the link counter; `5a414fe`
  renamed it.
- **Still owed:** trial (c), the stale-link replace after a rotation the Pixel does not announce, which needs a way to
  make one; and a 20-minute knit-peer run of `5951cbb` with a blinding Pixel denied.

## What the blinded-advert writer showed

On 2026-11-11 the iPhone 12 (iOS 27.0.1) ran `feat/blind-writer` at `6795964` (ADR 2026-11.prsp, Phases 1–4), installed
over `main`'s v23 database (v24 applied with no `storeRefused`). The Pixel 9 (a direct contact both ways) and the Pixel 3
(new id `b7ievz635gd64c2zywknwkndzm`, the iPhone's contact but not the other way round) ran knit-next debug builds that
air tags without A11, so they read a blinded GATT payload as a stranger. The Pixel 7 and 8 were in range but not on adb.
Neither nRF52840 dongle was plugged in, so `android-rings`, `iphone-forgets`, `iphone-rotate` and btmon could not run.
The maintainer gave the go-ahead; nothing wiped a phone's data, and both phones' switches were back at their defaults
after.

| Trial | What it showed |
| --- | --- |
| Clear mode (the switch off, what ships), `interop.py iphone --device <Pixel 9>` | 21 of 21 steps. `advert` read `form: clear`, `gatt.layout: combined`, `appliedClear`, PSM 192. The iPhone guard moved nothing. |
| Own presence keys | The Pixel 9 and the Pixel 3 each held the iPhone's current and next generation 6 to 22 s after the mint. The Pixel 9 listed them (`direct`), the Pixel 3 held them unlisted. |
| A block of the Pixel 3 | A fresh pair at once (`rotations` 2, `leavers` 2): the Pixel 9 got it, the Pixel 3 kept only the old pair. After the unblock the Pixel 3 took the new pair within 45 s (the audience grew back). |
| `advert blind on` with four links up | `applied` at once. Four `link chN closed: the advert flipped to a tag`, then `ble removed the combined service 2`, `ble serving the doorbell's service 3`, `ble serving the payload's service 4` 5 ms later: iOS takes a second `0xFE30` primary. Every link back within 19 s, each the iPhone's own dial. |
| The pinned Pixel 9 on the split layout | `bt doorbell found` 5 s after link-up (its `getService` takes the first `0xFE30` service, which is the doorbell's), then rings. |
| Rings to a backgrounded iPhone (`devicectl`) | Before any rotation, after three forced rotations (payload service 4→7, the doorbell's 3 throughout), and after the flip back: every DM from the Pixel 9 rang (`rung` 13→16, 17→22, 28→37) with no second `doorbell found` across the rotations and no `doorbell absent` anywhere. The doorbell handle the Pixel looked up once held. |
| The 13:00 slot edge | `link tag next to …` for all four links at 12:56:30 (edge − 210 s), the payload service 7→8 at 13:00:00.05, the doorbell's 3 kept, `restartsLeft` back to 3. The Pixel 9 announced its own tag in the same second. |
| `advert blind off` | Every link back within 41 s: the Pixel 7 at 9 s, the Pixel 3 at 25 s, the Pixel 8 and 9 at 41 s. The Pixel 9's first redial failed on the address's cached payload, forgot it (`bt gatt forget … (dial)`), re-read and linked. |
| The guard, SIGKILLed mid-run with the switch stored on | The note held `{"stored": true}`. The next run restored it first (`leftover … applied: true`), held the switch off for 21 of 21 steps, restored it on with Knit brought forward (`opened`, 1.3 s) and deleted the note. |

- **One link swap at an edge, the reader's.** At 13:00:28 the iPhone gave an unresolved `~zzzz…6` its head start and
  tag-dialed it. It was the Pixel 3's new tag, which no key resolves here (the Pixel 3 sends the iPhone no key), and
  `TAG_NEXT` from the Pixel 3 had not attributed it. The proof named the held id, so the safety net replaced the old
  link (`replaced its stale link ch13 with ch20`). ADR 2026-11.sv5t accepts that swap; why the Pixel 3's announcement did
  not attribute is not chased here.
- **Forced rotations 20 s apart went through** after the first refusals: `throttled` held from the flip's own send for
  about two minutes, then three rotations ran in a minute. The fourth would have aired a random tag (`restartsLeft` 0).
- **SIGKILL leaves a Pixel's `ADVERT` switch off.** `ClearAdverts` keeps no note, and the next run leaves a switch stored
  off alone by design, so the Pixel 9 needed `…debug.ADVERT --ez clear true` by hand.
- **Still owed:** the dongle runs (`android-rings`, `iphone-forgets`, `iphone-rotate` with btmon for D's ATT handle and
  Service Changed), which ran the same afternoon (next section), `iphone-wake` (someone has to lock the iPhone), a
  restoration relaunch and a cold launch with the switch on, and everything A11 owes.

## What the writer's dongle runs showed

From 13:40 on 2026-11-11 both nRF52840 dongles were back, dongle A on `hci2` and dongle B on `hci1`. The iPhone kept
`6795964`, and knit-peer was rebuilt from `bd739bd` (`6795964` plus docs). The maintainer gave the go-ahead, the Intel
was left alone, and the guard put both phones' switches back after each run.

| Run | Steps | What it showed |
| --- | --- | --- |
| `iphone-forgets`, the peer on dongle A in the `ios` profile | 10 of 10 | The iPhone, in clear mode, read the peer's payload at every stage and forgot it by each rule: the HELLO of the node it dialed, a minute of quiet, and the HELLO on a link it accepted. |
| `android-rings --link accepted`, the Pixel 9 | 10 of 10 | The Pixel found the doorbell in the peer's combined service 7 s after link-up with no failed lookup. It rang for the link-up, then 1.7 s after the post and 0.8 s after the DM. Custody converged at 538 ids in 436 s. |
| `android-rings` (`--link dialed`), the Pixel 9 twice and the Pixel 3 once | 2 of 3 each | The phone never dialed the peer (below). |
| `iphone-rotate --device <Pixel 9> --btmon`, the peer on dongle B | 28 of 29 | Ten forced rotations and the 14:15 edge. The payload service went from 21 to 32, 11 served and 11 removed, while the doorbell's stayed 20. Rotations 4 to 8 aired random tags (`restartsLeft` 0), and the edge brought the restarts back. No `ble matched an added service by order` and no `ble looks again`. Both links held throughout. |

- **The doorbell's ATT handle stays put.** btmon on dongle B shows every one of the peer's ten rings written to handle
  `0x0067`, from 14:08:12 to 14:17:13, across all ten rotations and the edge.
- **iOS indicates Service Changed at every rotation, twice.** The first indication covers the new payload service
  (`0x006f–0x0071` at the first), the second, 0.1 to 1.5 s later, the one removed (`0x006c–0x006e`). The edge's
  rotation did the same. Each new payload service took the three handles above the last, from `0x006c` up to
  `0x008a`, and none was reused. No indication covered the doorbell's service. BlueZ subscribed only when its discovery
  ended at 14:08:12, so the first rotation, 11 s earlier, sent that link none. Handles climb by three a rotation for the
  process's life. No Pixel HCI snoop was taken, so what the Pixel 9 was told is still open. Its rings all landed.
- **`rings-heard` failed on a count, not a lost ring.** The iPhone logged `ble rung by` for all 29 of the Pixel's `bt
  ring` lines and for each of the peer's ten writes. The peer's status counted eleven: `LinkManager.rings` counts each
  ring it decides on, while BlueZ keeps the rings that wait on a doorbell lookup in a set and writes them once. The
  link-up's ring and the first rotation's post waited out the 10 s settle together and went as one write. The check
  now counts the peer's writes (`bluez ringing`, less any `bluez could not ring`), with the peer at debug.
- **Forced rotations inside two minutes of an announcement tell nobody.** Rotations 2 to 8 ran 11 s apart with no
  `throttled`. The 14:15 slot's announcement was due at 14:11:30, and `TagNextSends` holds a `current` send that
  close to it (`beforeAnnounce`), so no link was sent a form and nothing throttled the next rotation. Rotation 9 waited
  out the standing announcement (210 s), told the Pixel, and rotation 10 waited out the throttle.
- **`--link dialed` lost to the head start.** Each phone's first GATT read of dongle A failed. The Pixel 9's stack
  logged `Disconnecting … due to out of resources` with five links up, and the Pixel 3's failed twice at connect, then
  `timeout@discover`. The peer's 24 s head start ran out before the phone read again, 38 to 44 s later, so the peer
  dialed. The branch leaves the head start alone, and first reads failed this way in A3's runs too ("What A3's gate
  showed").
- **The reruns with the new count (15:05 to 15:33).** `rings-heard` passed in both full runs: 26 phone rings and 13
  writes heard of 14 decided, then 27 and 15. Neither run passed whole, for reasons the count does not touch:
  - **The iPhone's link to the peer dropped once in each** (runs 2 and 5 of the day, on dongle B and then dongle A),
    11.6 s and 31 s after a rotation. On dongle B, btmon shows the rotation's indications confirmed and BlueZ's
    search ended by 14:34:19. The iPhone, the link's central, sent its last packet at 14:34:23.7. At 14:34:28.0 the
    peer opened a connection to the iPhone's new random address to read its payload, and the old link timed out
    half a second later (`Connection Timeout`, 5 s). On dongle A the peer failed a read of a new address 27 s before
    its channel aborted (`errno 103`). Both drops came as the iPhone changed its address. The first run, which held,
    may never have crossed one. A sixth run, on dongle B after its replug (15:42 to 16:06), passed `rings-heard`
    (33 and 13 of 14, 46 heard) and dropped once more, as the iPhone moved from `45:D0:…` to `4D:93:…`: the peer
    opened its read connection to the new address at 15:56:05.46, and the old link timed out 4.9 s later, so its last
    radio contact fell within 0.1 s of that connection. On dongle B the first time it fell 4.3 s before.
  - **A clear iPhone drops the same way, so blinding is not the cause.** A control from 16:29 to 17:10 held the
    iPhone's switch off and ran the same line for 40 minutes, with no rotations: the Pixel and knit-peer's `ios` profile
    on dongle B as a GATT reader, posts every 2 minutes. The iPhone changed its address three times, about every 14.5
    minutes (`72:5C:…` to `40:72:…` to `48:99:…` to `68:86:…`), and its link to the peer dropped at each one. Each
    time, the peer opened a connection to the new address to read its payload (16:38:26.9, 16:53:06.9, 17:07:07.7), and
    the old link timed out 4.92 s later at its 5 s supervision timeout, so it lost radio contact within about 80 ms of
    the new connection. The peer cannot tell the new address is the iPhone it holds, so it makes a second connection
    to the same device, which the iPhone's side evidently ends the first for. The Pixel's link held throughout, as it
    did in every run. The peer relinked within 20 to 90 s each time, and one post waited out the gap.
  - **After each relink the peer dialed the iPhone's tag again,** six times in 6 minutes the first time, every one
    refused (`we dial it`) or timed out. The tag the old link claimed by `TAG_NEXT` keeps its claim for the claim
    lifetime past the link's end. `AdvertAliases.standing` answers with a claim before a hint, and a claim holds a
    dial off only while its own link is held, so the hint the new link's HELLO gave never counts. The same reader
    rule redials a blinding Android that dials back in. Since 2026-11-11 a claim whose link has ended yields to the
    same id's hint on its live link (ADR 2026-11.sv5t, amended), and `iphone-rotate` fails `no-redial-while-linked`
    on any `link head start over for <the iPhone>` while the peer holds a link to it.
  - **The fix held on air (`2e82f18`, 17:45 to 18:55).** `iphone-rotate` alone did not reach the case. Its first
    relink followed a tag that was never announced to the peer, so no claim stood. At its second relink the peer's
    own dial won, and that dial records a fresh claim. After the slot's restarts its forced rotations air random
    tags, which are never announced. A 45-minute hold followed instead: the iPhone's switch on, no forced rotations,
    the same line, and posts every 2 minutes. It crossed four address changes. The iPhone dialed back in each time,
    once more after a link that lasted a second. Its links then held 625, 686 and 618 seconds, and its last held 12
    seconds until the run stopped. The peer made no dial to the iPhone while any of them held, and
    `no-redial-while-linked` passed. Just before the 625-second link, the peer's head start had resolved the
    iPhone by the dead claim three times while unlinked. Before the fix, that relink brought the first redial within
    8 ms to 7 s.
  - **The iPhone ends a link when the same device connects to it again (20:04, a second clear-mode control).** The
    iPhone's own `bluetoothd` log (`idevicesyslog -p bluetoothd` over USB) and dongle B's btmon covered one address
    change. At 20:04:15 iOS logged the rotation (`Advertising stopped due to address change`) and listed its links,
    the peer's among them as healthy. At 20:04:17 the peer's read connection to the new address came in from the
    dongle's Public address, under the same CoreBluetooth device UUID as the peer's link. In the same second iOS
    logged that link `disconnected … with reason 708` (700 plus HCI 0x08, a timeout), and the dongle timed out 5 s
    later. At 20:04:29 a Pixel's Knit link ended the same way, as a new connection came in under that Pixel's UUID. The
    Pixel 8's read at 20:04:15 came from a new random address, under a new UUID, and ended nothing. So a second
    connection from an address that already holds a link to the iPhone replaces that link. The dongle's address never
    changes, so its read always does that. An Android phone does it only while its private address is still the one
    its link was made from, which is why the Pixel 9's link, hours old, survived every change. Every reader that reads
    a new address with a second connection can meet this: Android's `BleGattPayloadReader`, KnitBlueZ and KnitBLE's
    reader. The maintainer chose a fast relink over preventing the second connection.
  - **The fast relink (`bf25916`; ADR 2026-09.6es2, amended 2026-11-11).** In the
    20:04 control the iPhone redialed 10 s after its link ended, over the read's own connection, and the peer refused
    it (`link refused …: we dial it`) because its order said it dials the iPhone. The peer's own dials then failed with
    `0x3e` until 20:06:41, 2 min 19 s after the drop. For 30 s after the radio closes a proven link, the link manager
    now admits a dialer proving that id out of order, unless its own dial or proof to that id is open, and logs `link
    <id> relinks out of order on chN`. KnitBlueZ keeps a read's connection 2 s after a read that found a payload, as
    KnitBLE does, since the peer's Disconnect at the read's end would have ended that redial. A relink over the read's
    connection runs on the dongle's own connection parameters: dongle B's creates set a 5 s supervision timeout, while a
    dongle on the kernel's 420 ms default would drop it under load ("A link the peer dials times out in 420 ms"). An
    Android above the iPhone still refuses the redial.
  - **Its trial did not reach the window (22:22 to 22:58).** A clear-mode hold with the Pixel 3 and the peer on dongle
    B crossed three address changes, at 22:26, 22:44 and 22:56 (iOS scheduled them 1113 and 669 s apart). The iPhone
    never dialed back, so the window admitted nothing, and no `we dial it` refusal came either. The peer relinked by its
    own dial each time, 57, 18 and 59 s after the drop. Two of the three first reads of the new address gave up at
    their 12 s timeout, and a failed read waits 30 s before the next. Each read that succeeded then waited out the 12 s
    dwell before the peer dialed, and each of those dials linked at once, at the dongle's 5 s supervision timeout. In the
    20:04 control the iPhone had redialed after 10 s. What decides whether it redials is not known yet.
  - **Round 2 (`57b05f0`, 2026-11-11 23:43 to 2026-11-12 00:19): no dwell, a 20 s read.** The same hold crossed three
    address changes:
    - **23:46:** the read landed 3 s after the drop, and the peer dialed at its backoff's end, 8.3 s after the drop,
      with no dwell. The read's 2 s grace had already let its connection go, and the dial's fresh connection failed
      with `0x3e`: the iPhone did not answer it, 2 s after the dongle's previous connection closed. A re-read and
      the doubled backoff brought the link back 35.3 s after the drop.
    - **00:04:** the first read's connection failed with `0x3e`, so iOS replaced nothing. bluetoothd removed the
      iPhone's old address 30 s after it went quiet (`bluez forgot the doorbell of …: BlueZ removed it`), and removing a
      connected device ends its link (HCI 0x16, below). The next read's dial went 1 ms after it, rode the read's
      connection, and linked 11.7 s after the drop.
    - **00:19:** a read that took 12.2 s, which the old 12 s limit would have failed. The dial went at the backoff's end,
      and the run ended before it linked.
    So the dwell skip and the 20 s read work, and a dial that rides the read's connection links at once. A dial that
    comes after the 2 s grace needs a fresh connection, which the iPhone left unanswered once, 2 s after the dongle's
    last one closed.
  - **`TemporaryTimeout` is back at 30 s.** `/etc/bluetooth/main.conf` reads `#TemporaryTimeout = 0` (changed
    2026-11-01), so bluetoothd cuts a link on an address that went quiet 30 s ago, as in the section on it below.
    KnitBlueZ forgets quiet devices itself, so setting it back to 0 under `[General]` needs only the maintainer and
    root.
  - **A Zephyr dial through the accept list goes blind while the same controller enables an advert set** (knit-next's
    finding, 2026-11-11). `ull_filter_adv_update()` (`ll_sw/ull_filter.c:690`, privacy build) clears the filter accept
    list and refills it only for an advert that filters by it, so an initiator using the list loses it. Every
    KnitBlueZ connect in these captures used `Accept list is not used`, which is clear of it. It is filed upstream
    as zephyrproject-rtos/zephyr#125576. Once a fix lands, knit-hci can take it and knit-next's bridge workaround
    (`82ac3ee`) can go.
  - **Dongle B hung at 14:44:07** (`command 0x2043 tx timeout`, opcodes failing `-110`) and left the bus at 15:11
    after failed resets, so the third run never linked the peer and a fourth could not start. It needs replugging.
    `iphone-rotate` now stops when either link never comes up, and records `advertising` with each rotation.
- **Still owed:** a rule for the readers' second connection at the iPhone's address change (above, not the
  writer's: it breaks the line `iphone-rotate`'s `links-held` judges once a run crosses an address change, and it
  drops Android links too), the plan's knit-peer trials (`RefuseLegacy` against a peer that
  withholds `CAP_BLIND_ADVERT`, and the iPhone beside a blinding knit-peer), which no run scripts yet, and everything
  A11 owes. `iphone-wake`, both relaunches and the Pixel's snoop for Service Changed came on 2026-11-12, in the next
  section.

## What the writer's relaunches and the locked wake showed

From 00:43 on 2026-11-12 the iPhone 12 kept `6795964`. The Pixel 3, 8 and 9 were on adb and the Pixel 7 was in range,
all on knit-next debug builds without A11. No dongle was used. The maintainer gave the go-ahead and locked and opened the
iPhone for `iphone-wake`. Nothing wiped a phone's data. The iPhone's Knit and `bluetoothd` logs (`idevicesyslog`) and the
Pixels' logcat ran throughout, and the iPhone's switch went back to the build's default after (`advert` with `blind:
clear`).

| Trial | What it showed |
| --- | --- |
| `devicectl … launch --terminate-existing … -- -blind on`, the switch off | The launch failed (`The process identifier of the launched application could not be determined`). iOS started Knit itself 5.5 s after the terminate, in the background and without the argument, so the switch stayed off. That was a clear restoration relaunch (`ble restored the central with 11 connections`, `ble restored the peripheral`, PSM 192). |
| The switch turned on over the bridge, then a cold launch with no argument | The new process read the stored switch. iOS still handed it the last process's state: 11 connections and `ble restored 2 0xFE30 services, to remove once powered on`. At the first power-on it removed them, served the doorbell's service 0.55 s after its first line, published, and served the payload's 27 ms later. The listener got PSM 193, and the Pixel 3 and 9 each failed one dial on 192 (`reason=OTHER`). The iPhone dialed all four phones and had them back 13.6 to 28.6 s after its start, with one bring-up rotation and `matchedByOrder` 0. |
| A restoration relaunch with the switch on: Knit sent to the background, then `devicectl … process terminate` | `bluetoothd` kept both of Knit's sessions ("will be persisted, as it was performing long-term action"). A Pixel's GATT link dropped, and it relaunched Knit ("Resurrecting zombie application") 1.8 s after the terminate. The same restored lines came, then the doorbell's service 0.25 s after the first line, PSM 192 again, and the payload's 6 ms later. The seek wake dialed all four 4 s in, and three linked 6.4 to 7.6 s after the relaunch. |
| `--keep-blind iphone-wake --device <Pixel 9> --expect-wakes` | 10 of 10. Every DM of ten locked minutes woke Knit. Each ticked 3.4 to 10.1 s after it was sent and arrived 0.1 to 8.6 s after. The Pixel rang ten times, and the link held. |

- **The last process's services stay up until the first power-on.** `bluetoothd` served them from the terminate until
  the relaunch removed them, 1.6 s later, so a read in that gap got the last process's tag. Both processes blinded, so
  nothing clear went out. A switch flipped between two processes, the case ADR 2026-11.prsp removes them for, was not
  tried.
- **A cold launch moved the PSM.** The new process published within about a second of the old one's death and got 193,
  as a publish did on 2026-10-14 while an unpublish was unanswered ("What the restart trial showed"). The relaunch,
  1.8 s after its terminate, got 192. The writer does not move the publish, so a clear cold launch probably meets the
  same. That was not tried. Each Pixel that held 192 failed one dial, and the iPhone dialed it within 11 s.
- **Bring-ups share the slot's restarts across processes.** `restartsLeft` read 1 after the cold launch and the
  relaunch, both in the 00:45 slot (an edge restores 3), while each process's `bringUpsInSlot` read 1. So the mark
  carries the count from one process to the next. A third relaunch in the slot would leave none, and a fourth would air
  a random tag. How often iOS relaunches Knit unprompted is still unmeasured: both of these were forced.
- **The locked iPhone turned its slot at its wakes.** The `TAG_NEXT` due at 00:56:30 went to all four links at 00:57:03,
  the first wake after it (a ring), and the 01:00 rotation came at 01:00:02, both while locked. The doorbell's service
  stayed 1 and the payload's went from 2 to 3. The Pixel 9 rang ten times with no second doorbell lookup. Its own
  `TAG_NEXT` at 00:56:30 waited for the iPhone's next wake.
- **A phone that airs its id never redials a suspended blinding iPhone.** After the relaunch the Pixel 7's dial timed
  out 17 s in, and nothing retried it while Knit was suspended (00:47:13 to 00:49:20). It linked 24 s after Knit came to
  the front. The Pixel 7 airs its id, so the order gives the dial to the iPhone, and without A11 Android reads a blinded
  payload as a stranger's. A11 does not change this: it keeps `AdvertOrder.iDial` on forms, and a clear phone never
  dials a blinded form. It is filed as knit/knit-next#317.
- **The Pixel 3 never announces its tag to the iPhone.** At 00:56:30 it sent `TAG_NEXT` to its three other links but
  not the iPhone's, while the Pixel 9 sent the iPhone one. Android sends one only to a peer that `hearsTagNext` passes
  (`PresenceKeyPolicy.kt:209-213` at the pin: neither blocked nor departed), so the Pixel 3 probably holds the iPhone in
  one of those sets. The Pixel's sets were not read. That fits the swaps at its edges. At 00:45:14 the iPhone tag-dialed
  the Pixel 3's new, unresolved tag while it held their link. The Pixel refused it (`heldProven=true`), and the held link
  ended 67 ms later. The 13:00:28 swap on 2026-11-11 fits too ("What the blinded-advert writer showed").
- **The Pixel 9 is never told of Service Changed.** Its HCI snoop, pulled with a bugreport, ran from 00:32 to 01:25. It
  held 23 connections to the iPhone's four addresses, across the 00:45 and 01:00 slot turns and both relaunches. A later
  run from 01:14 added the switch flipped on, the 01:15 edge, three forced rotations and the flip back. The Pixel wrote
  the iPhone no ATT Write Request at all, only the doorbell's Write Commands. So it never set the CCCD of the iPhone's
  Service Changed (value handle `0x0008`, CCCD `0x0009`), and no indication reached it. BlueZ subscribes and was told
  twice per rotation ("What the writer's dongle runs showed"), and the iPhone subscribes to the Pixel's. The Pixel
  instead discovers the whole database at each new connection and reads its Database Hash. Within a connection it keeps
  the handles it found. The doorbell's never moved, so on one connection, from 00:47:02 to 01:03:37, its rings landed at
  `0x0067` across the 01:00 turn. So `onServiceChanged` never fires toward an iPhone, and a payload read on a connection
  held across a rotation would go to a handle from before it. Why Android does not subscribe to a peer it has not bonded
  with was not checked in its source.
- **Still owed:** the knit-peer trials the dongle section lists, and everything A11 owes.

## What the link-seal trial showed

On 2026-11-09 the iPhone 12 ran `feat/link-seal` at `d2b55a1` (ADR 2026-11.6zhj), beside the Pixel 9 and a Pixel 3 with
a fresh identity, both on knit-next's `feat/link-seal` at `554458ef9` with blinded adverts, and knit-peer on dongle A.
The moto (v2.10.x) linked plain alongside. The maintainer gave the session's go-ahead, nothing wiped a phone's data, and
the test messages were purged afterwards on all three phones.

- **T4, phone to iPhone.** The Pixel 9 dialed the iPhone and the iPhone dialed the Pixel 3, and both links came up
  sealed and proven, with no failed seal on any side. Android's `bt connect ok … durMs` read 771 ms sealed against 491 ms
  plain before the upgrade for the Pixel 9, and 1,999 ms against 1,189 ms for the Pixel 3. The iPhone refused two plain
  dials first (`linkSealRefused` 2): the Pixels still held its pre-seal GATT payload. The Pixel 3 logged
  `bt gatt forget … (seal)`, the revision-1 rule, and its next dial sealed. `interop.py iphone-photos` crossed text and
  photos both ways in the room, a DM and a group with each Pixel. Its four failed steps were the harness's own reads (a
  network `adb logcat` timing out on the Pixel 9, and one window on the Pixel 3), and logcat shows every photo arrived.
- **A backgrounded, seeking iPhone seals.** With Knit sent to Settings by `devicectl` and every peer but the Pixel 3
  denied, the Pixel 3's Knit was force-stopped and restarted. The iPhone dialed it 15 s later from the background, the
  link sealed, and photos flowed at once.
- **T5, the capture.** A stream parser over `btmon -w` rebuilt each LE CoC channel per direction. With the seal on,
  every stream opened with one 37-byte tag-10 `KEY_SHARE` and carried only tag 11 after it. No node id showed as text
  anywhere, and none as raw bytes inside a channel: only in knit-peer's own clear advert and the iPhone's GATT payload,
  which ADR 2026-11.6zhj leaves readable. With `--seal off` on a fresh PSM, the streams opened with the HELLO and PROOF,
  the ids showed in clear, and the link came up plain and proven.
- **T6, downgrade and tamper**, each run with a fresh identity and PSM:
  - `--seal downgrade` above the iPhone: the iPhone refused its plain dials before replying (`linkSealRefused` +4 over
    the retries), the Pixel 9 refused the bit-claiming reply to its own plain dial (`bt dial refused … (seal=plain)`),
    and no link came up.
  - `--seal plain-reply`: the iPhone's sealed dials met a plain HELLO and counted failed seals (+3), and the Pixel 9
    logged `link seal failed: hello where a key share belongs`.
  - `--flip-sealed-bit`: sealed links to the iPhone and the Pixel 3 closed 0.3 to 0.5 s after link-up, each counting
    `linkSealFailed`.
  - The legacy pose with `--lying` and `dial`: claiming the Pixel 9's id, whose profile the iPhone holds, R1 refused it
    (`linkClaimRefused`). Claiming an id it held no profile for, the link came up plain and unproven (`215f`) with no
    seal counter moving: the first-meeting residual.
  - knit-peer averaged 0.2% CPU over a three-minute downgrade run.
- **Not run on air:** a wrong-length `KEY_SHARE` toward the iPhone's responder. No knit-peer switch sends one, and
  `LinkSealResponderTests` covers it.

## What the blinded GATT reads trial showed

On 2026-11-12 from 12:57 to 13:33, `interop.py iphone-blind-reads` (run `223e21`) ran companion change A11's trial
(the `blind-gatt-reads` contract, step 5). The iPhone 12 ran `main` at `4fc71c3`, which has the same `Sources/` as this
branch, at schema v24 with no `storeRefused`. The Pixel 9 (the contact, a contact both ways) and the Pixel 3 (the
stranger, `b7ievz63…`, in the iPhone's contacts but not the other way round) ran knit-next's local trial build
`12dee50e3`. All three were blinding. No dongle was used. The maintainer gave the go-ahead, nothing wiped a phone's
data, and afterwards the iPhone's switch went back to the build's default (`blind clear`), while the Pixels kept their
debug default.

The run had 36 steps: 33 passed, 1 failed and 2 were inconclusive. It crossed the 13:15 and 13:30 edges.

| What | What it showed |
| --- | --- |
| Resolution | The contact resolved all 4 of its blinded reads by key, to the iPhone. The stranger held its first read under a handle (`~zzzz…1`), then resolved 3 by claim and 1 by hint after its first link, and never by key. |
| Links | The six links the run judged (of seven link-ups on the iPhone) were each dialed as the phone's own order said: the iPhone dialed both phones at the start and at the 13:15 relinks, and both phones dialed at the 13:30 relinks. There was no head start and no legacy refusal on either side. Each link that was up before an edge was still up after it. |
| Refunds and budget | Each link that followed a blinded read in its slot brought `bt gatt confirmed <address> (tag) → <iPhone>`: 3 on the contact and 2 on the stranger (1 excused, read in the slot's first minute). `gattBudget` agreed with the logged reads and refunds at all 67 `bt state` lines, peaking at 10 of 12. |
| Rule 4 | The stranger forgot the iPhone's new address at edge + 37 s, unlinked there. Each linked address was forgotten seconds after the cycle took its link down (+94 s and +115 s past the edge, spared until then). No address was forgotten twice for one edge, and none was missed. |
| The seal | `linksSealed` rose by 7 on the iPhone (one per link-up to the phones), 6 on the contact and 4 on the stranger. `linkSealFailed` and `linkSealRefused` did not move. |
| The doorbell | 59 `bt ring` lines from the phones (35 and 24), 59 `ble rung by` on the iPhone, and no `bt doorbell absent`. No lookup came before the doorbell's service, so `doorbell-settles` was inconclusive on both, which the supervisor accepted. |
| `TAG_NEXT` (recorded) | Both phones announced their coming tag to the iPhone at both edges, at edge − 210 s, the Pixel 3 included. |

- **The failure: the stranger redialed the linked iPhone at the 13:30 edge.** At 13:30:00.6, 11.9 and 33.2, still linked to
  the iPhone, the Pixel 3 logged `bt initiating to <iPhone>` (the id it resolves the new tag to, by the claim the iPhone's
  `TAG_NEXT` gave it). Each was a tag dial that ended `HANDSHAKE` with `tag dial: no reply`, backing off 9, 21 and 38 s.
  The iPhone refused each with `RefuseHeld` ("it holds a link here, so it hears our tag there") and resent its tag over
  the held link once. Its `refusedHeld` reached 3. The contact, which resolves by key, made no such dial, and neither
  phone did at 13:15. So the cause is on Android's side, and it goes back to the Android worker, as the contract says.
- **The fresh-reads stop:** with the iPhone's mesh stopped for 181 s, the contact forgot its payload by rule 3. The
  stranger still held `7F:D9:…`, an old iPhone address from before the capture that it no longer heard. Rule 3 counts
  scan time only, which a screen-off Pixel accrues in 8 s windows every 2 to 4 minutes. Both phones' first reads after
  the start were fresh.
- **The iPhone's restarts were spent** when the run began (`restartsLeft` 0, after link-seal's forced rotations in the
  same slot). The bring-up's tag still resolved by key on the contact.
- **No read raced an iPhone dial.** The iPhone's one link timeout, at 13:32:21, had no Pixel read within 3 s of it. A
  `bt gatt read <address> failed (connect)` right after each edge forget, while the iPhone was about to dial that phone,
  is bounded: one unrefunded charge per address per slot (the Android worker's reading of `12dee50e3`).

## What the blinded GATT reads reruns showed

On 2026-11-12, after knit-next's fix for the stranger's redial in run `223e21`, both Pixels ran knit-next's local trial
build `a55ae9a96`. The iPhone ran `main` at `4fc71c3` (the same `Sources/` as this branch, schema v24). The maintainer
gave the go-ahead for each run, nothing wiped a phone's data, and every switch went back to its default after.

**Run `3a7576` (15:56 to 16:39, stopped by SIGINT): the iPhone's listener died, knit/knit-ios#53.** The run flipped the
iPhone's switch on at its start. About 25 s later its fresh-reads mesh stop logged `ble heard no answer to 1 unpublishes
in 5000 ms, so publishes`. At the start it logged `ble listening on PSM 193`, but bluetoothd had no endpoint for 193. Every
Pixel dial was answered `Rejecting connection for PSM:0x00c1 (Could not find a session, endpoint or pipe)`, at 16:36:22
and 16:36:52 and, after the switch was cleared, at 16:40:36, 16:40:41 and 16:40:47. No Pixel's dial linked in the whole
run, and once the order gave the Pixels the dial, neither pair could link. Earlier, from 16:16 to 16:22, the Pixel 9's
link went down at the cycle and the iPhone's three dials back to it timed out at connect, so nothing reached it at the
link layer. Its own HCI log showed its connectable set up throughout, while it carried seven ACLs (an Oura ring, a Jiobit
tracker and a watch beside its three Knit links). That one came back on its own. The step results before the stop were
10 passed and 2 failed (both relinks). The strict no-redial check held on both Pixels over a 16 to 19 s window, past the
16:30 edge, where the order had turned toward them while their links were still up. On the Pixel 3 that window had run
`223e21`'s shape exactly: a stale payload from the last slot, a dead claim and a live hint.

**The recovery.** `advert blind on` over the bridge, then `devicectl … launch --terminate-existing` from the Mac, which
answered "process identifier … could not be determined" while iOS relaunched Knit in the background. The new process
logged `ble listening on PSM 192`, with no unanswered unpublish. A plain `devicectl` launch brought it forward, and
bluetoothd accepted the Pixel 9's own dial on `0x00c0` at once.

**Run `70c5df` (17:06 to 18:02, lease G): 44 steps, 42 passed, 1 failed and 1 inconclusive.** The run found the iPhone
blinding and moved nothing. The listener gate passed on PSM 192 without rotating a Pixel, since the Pixel 9's own dial
linked first. Four edges went late, early, late, early, and the run then stopped on its own rule.

| What | What it showed |
| --- | --- |
| Resolution | The contact resolved all 7 reads by key. The stranger resolved 7 by claim and never by key. Its first blinded read came after its first link, which was the iPhone's dial, so this run held nothing under a handle first (runs `223e21` and `3a7576` did). |
| Links | Both Pixels linked in both dial orders by the order, with no head start and no legacy refusal. On the early edges the iPhone dialed each back within 65 s of the 18:00 edge, and each Pixel dialed again once a link ended. No Pixel dialed the iPhone while it held a link to it. That includes the late edge after an early one, where the Pixel 9's link held through rule 4's window. |
| Refunds and budget | 3 refunds on each Pixel, with 1 excused on each. `gattBudget` agreed at all 102 `bt state` lines. The Pixel 9's budget peaked at 12 of 12. |
| Rule 4 | On time or spared on both, none twice and none missed. |
| The seal | `linksSealed` rose by 12 on the iPhone, one per link-up, 6 on the Pixel 9 and 10 on the Pixel 3, with no failed seal or refused plain link. |
| The doorbell | 89 rings from the phones and 89 `ble rung by`, with no `absent`. The Pixel 9 logged `bt doorbell settling … (8680ms since link up)` at 17:30:36, then `bt doorbell found` at 17:30:40, the contract's settle path, which came up by chance on the early cycle. |
| The listener | bluetoothd took 8 channels on PSM 192 and rejected none. |
| `TAG_NEXT` (recorded) | Both Pixels announced to the iPhone at all four edges, at edge − 210 s. |

- **The failure: the stranger's link dropped across the 17:45 edge.** It went down at 17:46:09, edge + 69.6 s (`eof`).
  The Pixel 3's own Bluetooth stack restarted then: `scan failed: 3` and `scan failed: 2` at 17:46:09.600, `bluetooth
  adapter off` at 17:46:09.633 and .646, and `bluetooth adapter on` at 17:46:12.086. All four of its links ended in the
  same second. It came during the third of its tag dials to the Pixel 9, which sends it no `TAG_NEXT`, an
  Android-to-Android gap. The supervisor attributes the failure to the adapter. Re-judged offline as information only,
  with links that ended within 3 s of an adapter-off left out, the step would read inconclusive, with one edge held where
  two are wanted.
- **The inconclusive one:** the stranger's doorbell settle, since no lookup came before the doorbell's service.

## What the default-on check showed

On 2026-11-12, 23:08 to 23:22, after ADR 2026-11.prsp's Phase 7 (`3c112bb`) turned a debug build's blinded advert on by
default. bluetooth-reviewer owed it on that change. The iPhone ran `main` at `f240b5b` Debug, installed with no kept
switch (`debug.launch.blind` absent). The Pixel 9 and the Pixel 3 ran knit-next `main` at `f018bc8ce` Debug, checked by
their APKs' hash, blinding by default. bluetoothd and Knit were read over USB (`idevicesyslog`), with both Pixels'
logcat, throughout.

| Step | What it showed |
| --- | --- |
| A cold launch with no kept switch (`devicectl … launch --terminate-existing`) | `advert` read `default` and `value` true, `stored` null, `blinding` and `expectsBlinding` true, and the split layout. Knit logged `the blinded advert writer is on in this debug build, its switch on`, served the doorbell's service, then `ble listening on PSM 192`. bluetoothd took 5 incoming channels on `0x00c0` in the first minute and rejected none. |
| A restoration relaunch: Knit in the background, then `devicectl … process terminate` | bluetoothd resurrected Knit 1.4 s after the terminate. The new process started with the switch on, logged `ble restored the peripheral` and `ble restored 2 0xFE30 services, to remove once powered on`, and listened on PSM 192 again. It relinked every peer by its own dials first. Every incoming channel below reached this process. |
| `interop.py iphone-react --device <Pixel 9>` | 18 of 18. `IPhoneAdvert` flipped the iPhone to its id with the radio up at 23:17:00, and the run stopped the mesh 111 s later. The unpublish was answered in 0.27 s and PSM 192 came back. bluetoothd took 3 channels on it before the run ended, and 2 within 12 s of the exit's flip back to the default (`restored null, applied true`). |

- **No `Rejecting connection for PSM` and no `ble heard no answer`** in the whole session, so knit/knit-ios#53 did not
  show. The run's stop came 111 s after its flip, not within 30 s as in run `3a7576`, so this was not that run's timing.
- **A legacy run now flips a lab iPhone with no kept choice twice** (ADR 2026-11.prsp, Phase 7). A kept `-blind off`
  spares those flips.

## What the listener recycle probe showed

On 2026-11-12, 23:42 to 00:01, the probe owed by knit/knit-ios#53's safety net (`fix/53-listener-unpublish`). The
iPhone ran that branch's Debug build beside the Pixel 9 and the Pixel 3, both on knit-next `f018bc8ce` and blinding,
with bluetoothd and Knit read over USB. The DEBUG bridge command `skip-unpublish` leaves the next stop's unpublish
unsent with its deadline armed, so each mesh stop and start meets the 5 s wait with no answer, as run `3a7576` did.

| Step | What it showed |
| --- | --- |
| Recycles 1 to 3 | Each logged `ble heard no answer to 1 unpublishes in 5000 ms, so recycles the peripheral manager`, `ble recycled the peripheral manager (k of 3)` and `ble found the recycled peripheral manager powered on`, then `ble listening on PSM 192`. bluetoothd showed the old session checking out and erased, and a new one registering with `persistence: on (CBSR) restoreID: app.getknit.knit.peripheral`, the same restore identifier, each time within the same second. After the first, bluetoothd accepted 2 incoming channels on `0x00c0`, the Pixel 9's own dial among them. After the second and third the iPhone dialed every peer itself, so nothing came in, and those two listeners were not proven. |
| A fourth, with the 3 recycles spent | `so publishes` and `ble spent its 3 peripheral manager recycles, so publishes on the same one`, then `ble listening on PSM 193`. bluetoothd then logged `Rejecting connection for PSM:0x00c1 (Could not find a session, endpoint or pipe)`: run `3a7576`'s fault, reproduced on demand by a publish on the same manager after an unanswered unpublish. |
| A relaunch after the recycles (`devicectl … launch --terminate-existing`) | `ble restored the peripheral` and `ble restored 2 0xFE30 services`, then `ble listening on PSM 192`: the shared restore identifier survives a recycle. |
| One more recycle on the fresh process | Recycled and listened on 192, and bluetoothd accepted an incoming channel 34 s later, from an ambient Knit Android phone. |
| A background terminate | bluetoothd resurrected Knit, which restored the peripheral and listened on 192. |
| #53's own sequence: a flip with 5 links up, a stop 26 s later, a start 60 s after | The unpublish was answered at once, PSM 192 came back, and an incoming channel was accepted. Not reproduced, as in the earlier attempt. |

- **No API MISUSE, no `still not powered on`, no `ignored a recycled peripheral manager's restored state`** in the
  session. The one rejection is the fourth step's.
- **What it settles:** a fresh peripheral manager gets bluetoothd a fresh endpoint, even with the old PSM never
  unpublished, while a publish on the same manager does not. What triggers the unanswered unpublish in the wild is still
  unknown.
- **The cap went.** The probe ran with the then cap of 3 recycles a process, hence `(k of 3)` and the fourth step. The
  maintainer dropped it on 2026-11-13, keeping one recycle at a time and the 10 s `still not powered on` warning.
