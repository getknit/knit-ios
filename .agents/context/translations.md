# Translations

How Knit for iOS's words reach other languages (ADR 2026-12.48ge). English is the source, and no language has landed
yet: the machinery is in place, and Weblate's components wait for it to reach GitHub's `main`. Knit for Android
translates through the same Weblate project, and its `.agents/context/translations.md` in knit-next is the longer
guide this one follows.

## Where the words live

- **`Copy` is the source** (`Sources/KnitAppCore/Copy/`, ADR 2026-09.ycza). Each string is one literal
  `NSLocalizedString(key, bundle: .main, value: English, comment: note)` call.
- **`scripts/strings.py` writes the tables** from those calls. Xcode can't extract them: they compile in the package,
  not the app target. The script writes:
  - `App/Localizations/en.lproj/Localizable.strings`, every string with its comment above it.
  - `Localizable.stringsdict`, every count under the stem `Copy.count(_:key:one:other:)` names.
  - `InfoPlist.strings`, the permission prompts under their Info.plist keys.
  - `App/Pseudo/en-XA.lproj` and `ar-XB.lproj`, the pseudolocales, which only a debug build bundles.
- **A translation is `App/Localizations/<lang>.lproj/`,** with the same three files, in Apple's folder names (`pt-BR`,
  `zh-Hans`, `id`). Weblate writes it. A key a translation lacks reads in English.
- **iOS shows a table's English over the code's.** After editing `Copy`, run `python3 -I scripts/strings.py` and commit
  what it writes. `scripts/check.sh strings`, part of `fast`, fails while a table is stale, and so do GitLab's
  `lint:strings` and GitHub's `strings` job.
- **The language picker** is iOS's own, Settings › Knit › Language. It appears once the app ships a second language.
  There is no picker in the app.

## Writing a string

- **Placeholders are positional wherever there are several** (`%1$@ … %2$@`), so a language can reorder them. The
  script fails a string that mixes them.
- **A count goes through `Copy.count`,** with English's `one` and `other` keyed `<stem>.one` and `<stem>.other`. The
  stem must not be another string's key. In a stringsdict, a translation adds its language's forms: `few` and `many`
  for Ukrainian, all six for Arabic. Weblate shows a stringsdict entry with no comment, so the stem and the forms must
  read clearly on their own.
- **A count a screen can show at 0** will need a `zero` form for languages that file 0 under `one` (Portuguese and
  French do). Android's rule is a `<name>_zero` string. Add the form when the first such language lands, and check on
  the Mac that the stringsdict honours it.
- **The comment says what each placeholder holds** and where the string shows. It's all a translator has.
- **Never build a sentence from pieces in code, and never change a string's case.** Either one breaks a language that
  orders words or capitalizes them differently.
- **Never rename a key once Weblate has it.** The rename orphans every translation. Change the value and keep the key.

## Weblate

The project is `knit` on Hosted Weblate (<https://hosted.weblate.org/projects/knit/>), which Android's `app` component
already uses. iOS gets three components on one clone:

| Component | Format | File mask | Template |
| --- | --- | --- | --- |
| `ios` | iOS Strings (UTF-8), monolingual | `App/Localizations/*.lproj/Localizable.strings` | `App/Localizations/en.lproj/Localizable.strings` |
| `ios-plurals` | Stringsdict | `App/Localizations/*.lproj/Localizable.stringsdict` | its `en.lproj` file |
| `ios-system` | iOS Strings (UTF-8) | `App/Localizations/*.lproj/InfoPlist.strings` | its `en.lproj` file |

- **Set up like Android's.** Weblate never pushes: its bot commits in its fork of `getknit/knit-ios` and opens a pull
  request against `main`, so a translation goes through CI.
  - Commits read `chore(i18n): …` and carry `Signed-off-by: {{ author }}` for the DCO check.
  - New languages are requested, not created (`new_lang: contact`). Source strings are edited only in the repo
    (`edit_template: false`). The placeholder check is enforced.
  - A GitHub webhook to `https://hosted.weblate.org/hooks/github/` makes Weblate pull on every push.
- **Shared with Android:** the glossary and the translation memory. Much of `Copy` was adapted from Android's
  `strings.xml`, so Android's translations show as suggestions wherever the English matches.
- **CI checks the placeholders.** `scripts/strings.py --check` refuses a translated
  value that reads its arguments differently from the English: a `%@` where a count is passed would crash Knit for
  everyone in that language, and an extra conversion would show memory that was never text. It also refuses a key or
  a plural form the English lacks, and `%n`. Weblate has a placeholder check too, but a pull request opened outside
  Weblate never meets it.
- **The check reads a table as the phone does.** CoreFoundation reads escapes a looser parser would not: `\045` is an
  octal `%`, so `"\045@"` is a `%@` on the phone. A translation may use only `\"`, `\\`, `\n` and `\t`, the escapes
  Weblate writes, and every other escape is refused. On the Mac, `check.sh xcode` and `release` run
  `strings.py --check --phone`, which reads every table again with CoreFoundation (`plutil`) and fails if it reads
  differently.
- **A trusted speaker reviews the claims.** A translator could change what a safety number, a block or a permission
  prompt promises and leave every placeholder where it was, and CI would pass it. Before a translation
  merges, someone the maintainer trusts in that language reads at least the keys under `add-contact.`, `profile.`
  (verification and safety numbers), `chat.encrypt` (both `chat.encrypted` and `chat.encryption`),
  `groups.encryption.`, `location.consent.`, `block.`, `requests.`, `report.`, `relays.`, `crash.`, `delete.`,
  `moderation.`, `terms.` and the `InfoPlist.strings` prompts. A new string that claims something about secrecy or
  consent adds its prefix here. Turn on Weblate's review workflow (only approved strings reach a pull request) when the
  iOS components are created.
- **The pseudolocales stay out of it.** They live in `App/Pseudo/`, outside the file mask, and the same check reads
  them.
- Anything that changes Weblate's state (a component, a commit, a push, a lock) is confirmed with the maintainer first.

## A layout for every language

A translation often runs a third longer than the English, and two or three times longer in a one-word label. Arabic,
Persian and Hebrew lay the screen out right to left. Check a layout under the pseudolocales a debug build ships:

- **en-XA**, long text: each letter accented and each string about 40 % longer, in brackets.
- **ar-XB**, right to left: each word mirrored and the whole layout reversed. Its stringsdict has all six of Arabic's
  plural forms.

Three ways to see them:

- **By hand:** a debug build offers both under Settings › Knit › Language. In the Simulator, launch with
  `-AppleLanguages '(ar-XB)' -AppleLocale ar_XB`. The Knit scheme carries both as unticked arguments, and
  `commands.md` has the `simctl` line.
- **The walks:** `KNIT_UI_LANGUAGES="en-XA ar-XB" scripts/check.sh uitest` walks every screen in each one and keeps
  every screen's picture in the result bundle. CI's walk doesn't run them, since it's at its time limit (ADR
  2026-11.aykf).
- **The store's screens:** `KNIT_SHOT_LANGUAGES="en-XA ar-XB" scripts/check.sh shots` takes them as
  `<mode>_<language>_<shot>.png`.

Nothing checks clipping automatically. The audit's clipping check is off (`AuditPolicy`), so read the pictures:

- a label cut off or ellipsized on an action
- text wrapped under a fixed height
- a row whose trailing text pushes its title off
- an icon that should mirror and doesn't (a back chevron), or one that mirrors and shouldn't (a play button, the
  mark)
- text that must read left to right in every language (a safety number, a key, a log line) but doesn't

Fix the layout, not the string. Knit for Android's guide lists the patterns: stack what can't share a row, and let a
button take a second line rather than clip.

## Deliberately English

These stay English unless the plan changes:

- The sample chats (`DemoScene`, `DemoCast`) and their voice notes in `App/SampleMedia/`: App Review's sample, and
  every person in them speaks English.
- `CrashIssueURL`'s issue template, which the maintainers read.
- The content filter's word lists and models (`App/Models/`): a post in another language is screened far less.
- `Copy.productName`, "Knit".
