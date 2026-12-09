---
id: "2026-12.48ge"
slug: translations-flow-from-the-copy
title: "Translations flow from the copy catalog through generated Apple string files to Weblate"
date: 2026-12-09
topics: [copy, app, i18n]
---

# ADR 2026-12.48ge — Translations flow from the copy catalog through generated Apple string files to Weblate

Status: Accepted (2026-12-09). The Weblate components wait for the machinery to reach GitHub's `main`.

**Context:** Knit for Android translates through Hosted Weblate (project `knit`, component `app`, template
`values/strings.xml`), and its debug build ships the en-XA and ar-XB pseudolocales that every screenshot subject also
renders in (knit-next's `.agents/context/translations.md`). On iOS every string already lives in `Copy` as one literal
`NSLocalizedString(key, bundle: .main, value:, comment:)` call (ADR 2026-09.ycza), but no table shipped. ADR ycza
expected Xcode to fill a String Catalog from those calls. It can't: they compile in the package's `KnitAppCore`, not
the app target, and nothing on Linux reads `.xcstrings`. Weblate's format list doesn't name `.xcstrings` either.
Counts were two keys picked in code, which no language with a `few` or a `many` can translate, and changing a key's
shape once translations exist orphans them.

**Decision:** `Copy` stays the one source. `scripts/strings.py` reads its calls and writes Apple's plain formats,
which Weblate reads as monolingual files:

- `App/Localizations/en.lproj/Localizable.strings`, every string with its comment above it, is the template of
  Weblate's `ios` component. Translations land beside it as `<lang>.lproj`, through Weblate's pull requests.
- `Localizable.stringsdict` holds each count under the stem `Copy.count(_:key:one:other:)` names, with English's
  `one` and `other`. A translation adds its language's forms there (component `ios-plurals`). `Copy.count` reads the
  table's rule and falls back to English's pair where no table ships one, as on Linux.
- `InfoPlist.strings` holds the permission prompts under their Info.plist keys (component `ios-system`). They're left
  out of Localizable.strings, since only the system shows them.
- `App/Pseudo/en-XA.lproj` and `ar-XB.lproj` are Android's pseudolocales, built the way aapt2 builds them. en-XA
  accents each letter and pads to about 40 % longer, in brackets. ar-XB wraps each word in a right-to-left override,
  and its stringsdict carries all six of Arabic's plural forms. They ship in Debug builds only, outside Weblate's mask.

The script refuses a call it cannot read and lints what a translation needs: one key per string, a count stem no
string uses, positional placeholders wherever there are several, the count alone in a plural form, and an Info.plist
key for each `system.` string.

The obvious alternative is Xcode's extraction into an app String Catalog. It needs the strings in the app target,
Xcode to edit them and a Mac to check them, and Weblate couldn't read the result.

**Consequences / limits:**

- **A stale table shows old words.** iOS reads a shipped table's English before the code's `value:`.
  `scripts/check.sh strings` (in `fast`, GitLab's `lint:strings` and GitHub's `strings` job) fails when a table
  differs from the catalog. `check.sh xcode` and `release` run it again and check the tables land.
- **Weblate settings mirror Android's:** VCS `github` with pull requests from Weblate's fork against `main`,
  `chore(i18n): …` commits carrying `Signed-off-by: {{ author }}`, `new_lang: contact`, `edit_template: false`, and
  the placeholder check enforced. The project's glossary and translation memory are shared, so Android's translations
  appear as suggestions wherever the English matches.
- **A translation is a format string from outside.** `strings.py` checks every `<lang>.lproj` in both modes, so a
  Weblate pull request meets it in CI: each key is the English's, each value reads the English's arguments the same
  way (index and conversion), there is no `%n`, and each plural rule is a known stem with CLDR's categories alone,
  reading only its count. A mismatch would crash every phone in that language or show stray memory. The check's
  parser takes only the escapes Weblate writes, since CoreFoundation reads more (`\045` is an octal `%`, which hid a
  `%@` from the first parser), and on the Mac `--phone` reads every table with CoreFoundation too and fails on any
  difference.
  `TranslationTests` in `scripts/test_strings.py` feeds it each misreading. No check can read what a translation
  claims, so a trusted speaker reviews the security-bearing keys before a merge (`translations.md`).
- **Stringsdict entries carry no comment** in Weblate, so a count's stem and forms must read clearly on their own.
- **A key is never renamed** once Weblate has it: the rename orphans every translation. Two count stems
  (`chat-list.request-count`, `notifications.request-body`) were renamed while no translation existed, because each
  stem was also a string's key.
- **Deliberately English:** the sample chats (`DemoScene`, `DemoCast`) and their voice notes, `CrashIssueURL`'s
  template, the content filter's lists and models, and `Copy.productName`.
- **The pseudolocales are folders** (`Pseudo/en-XA.lproj`), copied whole, so Release's `EXCLUDED_SOURCE_FILE_NAMES`
  names them. As a localized group their files share en.lproj's names, and the first pattern tried (`*/Pseudo/*`)
  shipped them; `check.sh release` caught it.
- **Guards:** `scripts/test_strings.py`, and `CopyTests.aCountWithNoTableReadsEnglishsPair` and
  `aCountReadsTheTablesRuleWhereOneShips`.
