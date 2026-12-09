# Copy

Rules for any text a person reads.

- **User-facing text goes through the `product-language-editor` skill, then the `humanizer` skill.** That
  covers UI strings, Info.plist usage descriptions, notifications, README, CONTRIBUTING, SECURITY, the
  CHANGELOG, store listings and help text.
- **Other prose goes through `humanizer`:** ADR bodies, `.agents/` files, docs, and merge request
  descriptions.
- **Legal text goes through neither:** `COPYING`, `DCO`, `APP-STORE-EXCEPTION.md`. It changes only on
  purpose, with a lawyer's read for the exception.
- **Scope every security claim to what it covers.** Direct and group messages are end-to-end encrypted. Between
  phones running the ratchet (this build, and Knit for Android 2.3 and later) they also have forward secrecy, and
  their reactions and delivery ticks are sealed, except a tick to someone whose phone reached the user's first (an
  add, a group they made) and whom the user hasn't accepted, which goes in the clear until they do (ADR
  2026-12.a4f2). Toward an older phone, and in a group that includes one, they take v1, which has none, and the
  reactions and ticks go in the clear. So does a DM sent to someone added by link or code before their profile
  arrives (ADR 2026-10.tpr5). A group's name, photo and member list are never encrypted, and neither are typing
  indicators. The Nearby room is open to everyone in range. Forward secrecy covers what was recorded off the air,
  not a phone in someone's hands (ADR 2026-10.5sk9).
- **Name the boundary once, and plainly.** The iPhone finds new people while Knit is open. In the background
  it looks for people only once it has lost its last link, and stops after a few tries that lead nowhere (ADR
  2026-10.mueg). Its links stay up there, but a suspended Knit reads them only when a phone wakes it (ADR
  2026-09.khjj), so say that some phones' messages wait until Knit is next open. Never say open links "keep
  working".
- **UI strings live in one catalog** (`Copy`, in `Sources/KnitAppCore/Copy/`), never inline in a view (ADR
  2026-09.ycza). Android's `strings.xml` is the starting point, adapted to what the iPhone does: Bluetooth
  only, no Wi-Fi Aware. `App/Info.plist`'s usage strings keep a copy that `CopyTests` holds equal.
- **Use `NSLocalizedString(_:bundle:value:comment:)`, not `String(localized:)`.** Linux Foundation has no
  `LocalizationValue` (checked against the Swift 6.4 toolchain), so `KnitAppCore` would stop building on
  Linux. Each call is one literal key, value and comment, which `scripts/strings.py` reads.
- **Write every string for a translator** (ADR 2026-12.48ge, `.agents/context/translations.md`):
  - Placeholders are positional wherever a string holds more than one (`%1$@ … %2$@`), so a language can reorder
    them.
  - A count goes through `Copy.count(_:key:one:other:)`, under a stem no other string uses.
  - The comment says what each placeholder holds.
  - Never build a sentence from pieces in code or change a string's case.
- **After editing `Copy`, run `python3 -I scripts/strings.py`** and commit the tables it writes. `check.sh strings`
  fails while they differ, because the phone reads the table's English, not the code's.
- **Never rename a key Weblate has.** The rename orphans every translation of it. Change the value and keep the key.
