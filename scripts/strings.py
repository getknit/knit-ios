#!/usr/bin/env python3
"""Generate the app's string tables from the copy catalog, and check they are current.

    python3 -I scripts/strings.py            # write App/Localizations/en.lproj and App/Pseudo/*.lproj
    python3 -I scripts/strings.py --check    # fail if any written file would change, or a translation misreads (CI)

`Copy` (Sources/KnitAppCore/Copy/) is the only source of the app's words (ADR 2026-09.ycza): each string is one
literal `NSLocalizedString(key, bundle: .main, value: English, comment: note)` call. Xcode cannot extract those
into the app's tables, since they compile in a package rather than the app target, and nothing on Linux reads a
String Catalog, so this script reads the calls and writes Apple's plain formats, which Weblate reads too:

`App/Localizations/en.lproj/Localizable.strings` holds every string, its comment above it, in the catalog's
order. It is the template of Weblate's `ios` component, and translations land beside it as `<lang>.lproj`.

`App/Localizations/en.lproj/Localizable.stringsdict` holds every count, under the stem `Copy.count` names
(`status.linked`), with English's `one` and `other`. A language adds the plural forms it needs.

`App/Localizations/en.lproj/InfoPlist.strings` holds the permission prompts (`Copy.System`) under their
Info.plist keys. They live there alone, not in Localizable.strings, since only the system shows them.

`App/Pseudo/en-XA.lproj` and `App/Pseudo/ar-XB.lproj` are Android's two pseudolocales, for Debug builds only.
en-XA accents every letter and pads each string about 40 % longer, inside brackets; ar-XB wraps every word in a
right-to-left override, so English reads mirrored and the layout runs right to left. Placeholders and line
breaks pass through untouched. They sit outside App/Localizations so Weblate's file mask never sees them.

Every other `<lang>.lproj` is checked against the English, in both modes: each value becomes a format string on the
phone, so a key the English lacks, a conversion that reads an argument differently, `%n`, or a plural rule outside
CLDR's categories fails. Weblate's own placeholder check is a convenience; this is the gate a pull request meets.

Once a table ships, iOS shows the table's English rather than the `value:` in the code, so a stale table shows
old words: `--check` is a gate. A call this script cannot read (a key, value or comment that is not one literal)
is an error, never skipped.
"""

from __future__ import annotations

import argparse
import json
import os
import plistlib
import re
import subprocess
import sys
from collections.abc import Callable
from dataclasses import dataclass, field

ROOT = os.path.dirname(os.path.dirname(os.path.abspath(__file__)))
CATALOG = "Sources/KnitAppCore/Copy"
ENGLISH = "App/Localizations/en.lproj"
PSEUDO = "App/Pseudo"

# The Info.plist key each permission prompt in `Copy.System` fills. A new `system.` key needs a row.
INFO_PLIST = {
    "system.bluetooth-usage": "NSBluetoothAlwaysUsageDescription",
    "system.camera-usage": "NSCameraUsageDescription",
    "system.location-usage": "NSLocationWhenInUseUsageDescription",
    "system.microphone-usage": "NSMicrophoneUsageDescription",
    "system.photo-library-add-usage": "NSPhotoLibraryAddUsageDescription",
}

# CLDR's plural categories for each pseudolocale's language: English's two, and every one Arabic has, so a
# right-to-left walk also shows a count in each form a translation may add.
PSEUDO_PLURALS = {
    "en-XA": ("one", "other"),
    "ar-XB": ("zero", "one", "two", "few", "many", "other"),
}

# A printf conversion as Foundation reads it, positional or not. `%%` is a literal percent sign.
PLACEHOLDER = re.compile(r"%(?:\d+\$)?[-+ #0']*\d*(?:\.\d+)?(?:hh|h|ll|l|q|z|t|j|L)?[@dDiuUxXoOfFeEgGcCsSpaA%]")


class CatalogError(Exception):
    """A catalog file this script cannot read as ADR 2026-09.ycza says it is written."""


@dataclass
class Entry:
    """One `NSLocalizedString` call."""

    key: str
    value: str
    comment: str
    path: str
    line: int


@dataclass
class Plural:
    """One `Copy.count(_:key:one:other:)` call: its stem and the two English forms."""

    key: str
    one: Entry
    other: Entry


@dataclass
class Catalog:
    """Every string and count the catalog holds, in file order."""

    entries: list[Entry] = field(default_factory=list)
    plurals: list[Plural] = field(default_factory=list)


# --- Reading Swift ------------------------------------------------------------------------------------------------


@dataclass
class Token:
    kind: str  # "ident", "string", "punct"
    text: str
    line: int


ESCAPES = {"n": "\n", "t": "\t", "r": "\r", "0": "\0", '"': '"', "'": "'", "\\": "\\"}


def _unescape(raw: str, path: str, line: int) -> str:
    """The value of a Swift literal's body: escapes resolved, `\\(` refused."""
    out: list[str] = []
    i = 0
    while i < len(raw):
        char = raw[i]
        if char != "\\":
            out.append(char)
            i += 1
            continue
        nxt = raw[i + 1] if i + 1 < len(raw) else ""
        if nxt in ESCAPES:
            out.append(ESCAPES[nxt])
            i += 2
        elif nxt == "u" and raw[i + 2 : i + 3] == "{":
            end = raw.index("}", i)
            out.append(chr(int(raw[i + 3 : end], 16)))
            i = end + 1
        elif nxt == "(":
            raise CatalogError(f"{path}:{line}: an interpolated string is not one literal")
        else:
            raise CatalogError(f"{path}:{line}: unknown escape \\{nxt}")
    return "".join(out)


def _multiline(body: str, path: str, line: int) -> str:
    """The value of a `\"\"\"` literal whose text, between the delimiters' lines, is `body`."""
    lines = body.split("\n")
    # The first line is what follows the opening delimiter (nothing), the last the closing one's indentation.
    if lines[0].strip():
        raise CatalogError(f"{path}:{line}: text on a multi-line literal's opening line")
    indent = lines[-1]
    if indent.strip():
        raise CatalogError(f"{path}:{line}: text before a multi-line literal's closing delimiter")
    content = lines[1:-1]
    pieces: list[str] = []
    for index, text in enumerate(content):
        if text.strip() and not text.startswith(indent):
            raise CatalogError(f"{path}:{line + index + 1}: a line indented less than its closing delimiter")
        text = text[len(indent) :]
        trailing = len(text) - len(text.rstrip("\\"))
        last = index == len(content) - 1
        if trailing % 2 == 1:
            pieces.append(_unescape(text[:-1], path, line + index + 1))
        else:
            pieces.append(_unescape(text, path, line + index + 1) + ("" if last else "\n"))
    return "".join(pieces)


def tokenize(source: str, path: str) -> list[Token]:
    """Swift's identifiers, string literals and punctuation, with comments dropped. Only as much Swift as the
    catalog uses: a raw string, the one shape it does not, is refused."""
    tokens: list[Token] = []
    i, line = 0, 1
    length = len(source)
    while i < length:
        char = source[i]
        if char == "\n":
            line += 1
            i += 1
        elif char.isspace():
            i += 1
        elif source.startswith("//", i):
            end = source.find("\n", i)
            i = length if end < 0 else end
        elif source.startswith("/*", i):
            end = source.find("*/", i)
            if end < 0:
                raise CatalogError(f"{path}:{line}: an unclosed comment")
            line += source.count("\n", i, end)
            i = end + 2
        elif source.startswith('"""', i):
            end = i + 3
            while True:
                end = source.find('"""', end)
                if end < 0:
                    raise CatalogError(f"{path}:{line}: an unclosed multi-line literal")
                backslashes = len(source[:end]) - len(source[:end].rstrip("\\"))
                if backslashes % 2 == 0:
                    break
                end += 3
            tokens.append(Token("string", _multiline(source[i + 3 : end], path, line), line))
            line += source.count("\n", i, end)
            i = end + 3
        elif char == '"':
            end = i + 1
            while end < length and source[end] != '"':
                if source[end] == "\n":
                    raise CatalogError(f"{path}:{line}: an unclosed string literal")
                end += 2 if source[end] == "\\" else 1
            tokens.append(Token("string", _unescape(source[i + 1 : end], path, line), line))
            i = end + 1
        elif char == "#" and source.startswith('#"', i):
            raise CatalogError(f"{path}:{line}: a raw string literal")
        elif char.isalnum() or char == "_":
            end = i
            while end < length and (source[end].isalnum() or source[end] == "_"):
                end += 1
            tokens.append(Token("ident", source[i:end], line))
            i = end
        else:
            tokens.append(Token("punct", char, line))
            i += 1
    return tokens


def _string_at(tokens: list[Token], index: int, path: str, what: str) -> str:
    token = tokens[index] if index < len(tokens) else None
    if token is None or token.kind != "string":
        line = token.line if token else tokens[-1].line
        raise CatalogError(f"{path}:{line}: {what} is not one string literal")
    return token.text


def _expect(tokens: list[Token], index: int, texts: list[str], path: str) -> int:
    """`index` past `texts`, which must come next, or an error naming what came instead."""
    for text in texts:
        token = tokens[index] if index < len(tokens) else None
        if token is None or token.text != text or token.kind == "string":
            line = token.line if token else tokens[-1].line
            found = token.text if token else "the end of the file"
            raise CatalogError(f"{path}:{line}: expected `{text}`, found `{found}` in an NSLocalizedString call")
        index += 1
    return index


def _call(tokens: list[Token], index: int, path: str) -> tuple[Entry, int]:
    """The `NSLocalizedString` call whose name is at `index`, and the index past its closing parenthesis."""
    line = tokens[index].line
    index = _expect(tokens, index + 1, ["("], path)
    key = _string_at(tokens, index, path, "the key")
    index = _expect(tokens, index + 1, [",", "bundle", ":", ".", "main", ",", "value", ":"], path)
    value = _string_at(tokens, index, path, "the value")
    index = _expect(tokens, index + 1, [",", "comment", ":"], path)
    comment = _string_at(tokens, index, path, "the comment")
    index = index + 1
    if index < len(tokens) and tokens[index].text == ",":
        index += 1
    index = _expect(tokens, index, [")"], path)
    return Entry(key, value, comment, path, line), index


def read_file(source: str, path: str, catalog: Catalog) -> None:
    """Adds `source`'s strings and counts to `catalog`."""
    tokens = tokenize(source, path)
    # Each open `Copy.count(`: the parenthesis depth it opened at, its stem, and its forms so far.
    counts: list[dict] = []
    depth = 0
    index = 0
    while index < len(tokens):
        token = tokens[index]
        if token.kind == "ident" and token.text == "NSLocalizedString":
            label = tokens[index - 2].text if index >= 2 and tokens[index - 1].text == ":" else None
            entry, index = _call(tokens, index, path)
            if counts and counts[-1]["depth"] == depth and label in ("one", "other"):
                counts[-1][label] = entry
            else:
                catalog.entries.append(entry)
            continue
        if (
            token.kind == "ident"
            and token.text == "count"
            and index >= 2
            and tokens[index - 1].text == "."
            and tokens[index - 2].text == "Copy"
            and index + 1 < len(tokens)
            and tokens[index + 1].text == "("
        ):
            depth += 1
            counts.append({"depth": depth, "line": token.line, "key": None, "one": None, "other": None})
            index += 2
            continue
        if token.kind == "punct" and token.text == "(":
            depth += 1
        elif token.kind == "punct" and token.text == ")":
            if counts and counts[-1]["depth"] == depth:
                catalog.plurals.append(_plural(counts.pop(), path))
            depth -= 1
        elif (
            counts
            and counts[-1]["depth"] == depth
            and token.kind == "ident"
            and token.text == "key"
            and index + 2 < len(tokens)
            and tokens[index + 1].text == ":"
        ):
            counts[-1]["key"] = _string_at(tokens, index + 2, path, "Copy.count's key")
            index += 3
            continue
        index += 1
    if counts:
        raise CatalogError(f"{path}:{counts[-1]['line']}: an unclosed Copy.count call")


def _plural(count: dict, path: str) -> Plural:
    line = count["line"]
    stem = count["key"]
    if stem is None:
        raise CatalogError(f"{path}:{line}: Copy.count without its `key:`, the stem its plural rule is filed under")
    one, other = count["one"], count["other"]
    if one is None or other is None:
        raise CatalogError(f"{path}:{line}: Copy.count needs `one:` and `other:` NSLocalizedString calls")
    for form, entry in (("one", one), ("other", other)):
        if entry.key != f"{stem}.{form}":
            raise CatalogError(f"{path}:{entry.line}: Copy.count `{stem}`'s {form} form is keyed `{entry.key}`")
    return Plural(stem, one, other)


def read_catalog(root: str = ROOT) -> Catalog:
    """Every string and count in `root`'s catalog, file by file in name order."""
    catalog = Catalog()
    folder = os.path.join(root, CATALOG)
    for name in sorted(os.listdir(folder)):
        if name.endswith(".swift"):
            path = os.path.join(CATALOG, name)
            with open(os.path.join(folder, name), encoding="utf-8") as handle:
                read_file(handle.read(), path, catalog)
    lint(catalog)
    return catalog


# --- Rules --------------------------------------------------------------------------------------------------------


def placeholders(text: str) -> list[str]:
    """The conversions in `text`, without the literal `%%`."""
    return [match.group(0) for match in PLACEHOLDER.finditer(text) if match.group(0) != "%%"]


def lint(catalog: Catalog) -> None:
    """What a translation needs of the English: one key per string, positional placeholders wherever there are
    several (a translation may reorder them), one count per plural form, and a row for each permission prompt."""
    seen: dict[str, Entry] = {}
    every = catalog.entries + [entry for plural in catalog.plurals for entry in (plural.one, plural.other)]
    stems = {plural.key for plural in catalog.plurals}
    for entry in every:
        where = f"{entry.path}:{entry.line}"
        if entry.key in seen:
            first = seen[entry.key]
            raise CatalogError(f"{where}: key `{entry.key}` is already used at {first.path}:{first.line}")
        if entry.key in stems:
            raise CatalogError(f"{where}: key `{entry.key}` is a Copy.count stem too")
        seen[entry.key] = entry
        found = placeholders(entry.value)
        if len(found) > 1 and any("$" not in item for item in found):
            raise CatalogError(f"{where}: `{entry.key}` has several placeholders, so each must be positional (%1$@)")
        if "*/" in entry.comment:
            raise CatalogError(f"{where}: `{entry.key}`'s comment closes a .strings comment")
        if entry.key.startswith("system.") and entry.key not in INFO_PLIST:
            raise CatalogError(f"{where}: `{entry.key}` has no Info.plist key in strings.py's INFO_PLIST")
    for plural in catalog.plurals:
        for entry in (plural.one, plural.other):
            if len(placeholders(entry.value)) != 1:
                raise CatalogError(f"{entry.path}:{entry.line}: `{entry.key}` must hold the count alone")
    missing = set(INFO_PLIST) - seen.keys()
    if missing:
        raise CatalogError(f"INFO_PLIST names keys the catalog lacks: {', '.join(sorted(missing))}")


# --- Writing Apple's formats ---------------------------------------------------------------------------------------


def _quote(text: str) -> str:
    escaped = text.replace("\\", "\\\\").replace('"', '\\"').replace("\n", "\\n").replace("\t", "\\t")
    return f'"{escaped}"'


def strings_file(rows: list[tuple[str, str, str]]) -> str:
    """A `.strings` file of `(key, value, comment)` rows, each comment above its key, as Weblate reads them."""
    blocks = [f"/* {comment} */\n{_quote(key)} = {_quote(value)};\n" for key, value, comment in rows]
    return "\n".join(blocks)


def _format_type(conversion: str) -> str:
    """A stringsdict's `NSStringFormatValueTypeKey` for `conversion` (`%lld` → `lld`)."""
    return re.sub(r"^%(?:\d+\$)?", "", conversion)


def stringsdict_file(plurals: list[tuple[str, dict[str, str]]]) -> str:
    """A `.stringsdict` of `(stem, {category: format})` pairs, the count its one argument."""
    root: dict[str, dict] = {}
    for stem, forms in plurals:
        sample = next(iter(forms.values()))
        rule: dict[str, str] = {
            "NSStringFormatSpecTypeKey": "NSStringPluralRuleType",
            "NSStringFormatValueTypeKey": _format_type(placeholders(sample)[0]),
        }
        rule.update(forms)
        root[stem] = {"NSStringLocalizedFormatKey": "%#@count@", "count": rule}
    return plistlib.dumps(root, sort_keys=False).decode("utf-8")


def english_files(catalog: Catalog) -> dict[str, str]:
    """`en.lproj`'s three files, by path."""
    return _tables(catalog, ENGLISH, lambda text: text, ("one", "other"))


def _tables(catalog: Catalog, folder: str, transform, categories: tuple[str, ...]) -> dict[str, str]:
    texts = [(e.key, transform(e.value), e.comment) for e in catalog.entries if e.key not in INFO_PLIST]
    system = [(INFO_PLIST[e.key], transform(e.value), e.comment) for e in catalog.entries if e.key in INFO_PLIST]
    plurals = []
    for plural in catalog.plurals:
        forms = {category: transform(plural.one.value if category == "one" else plural.other.value) for category in categories}
        plurals.append((plural.key, forms))
    return {
        f"{folder}/Localizable.strings": strings_file(texts),
        f"{folder}/Localizable.stringsdict": stringsdict_file(plurals),
        f"{folder}/InfoPlist.strings": strings_file(system),
    }


# --- Pseudolocales -------------------------------------------------------------------------------------------------

ACCENTS = dict(
    zip(
        "abcdefghijklmnopqrstuvwxyzABCDEFGHIJKLMNOPQRSTUVWXYZ",
        "åƀçðéƒĝĥîĵķļɱñöþǫŕšţûṽŵẋýžÅƁÇÐÉƑĜĤÎĴĶĻṀÑÖÞǪŔŠŢÛṼŴẊÝŽ",
    )
)
PADDING = "one two three four five six seven eight nine ten eleven twelve thirteen fourteen fifteen".split()
RLM, RLO, PDF = "\u200f", "\u202e", "\u202c"


def _segments(text: str) -> list[tuple[bool, str]]:
    """`text` cut into `(is_text, piece)`: placeholders and line breaks are pieces of their own, never text."""
    pieces: list[tuple[bool, str]] = []
    last = 0
    for match in re.finditer(PLACEHOLDER.pattern + r"|\n", text):
        if match.start() > last:
            pieces.append((True, text[last : match.start()]))
        pieces.append((False, match.group(0)))
        last = match.end()
    if last < len(text):
        pieces.append((True, text[last:]))
    return pieces


def long_text(text: str) -> str:
    """en-XA, as aapt2 writes it: every letter accented, then words padding it about 40 % longer, in brackets."""
    pieces = _segments(text)
    accented = "".join("".join(ACCENTS.get(c, c) for c in piece) if is_text else piece for is_text, piece in pieces)
    letters = sum(len(piece) for is_text, piece in pieces if is_text)
    target = max(1, round(letters * 0.4))
    padding: list[str] = []
    while sum(len(word) + 1 for word in padding) < target:
        padding.append(PADDING[len(padding) % len(PADDING)])
    return f"[{accented} {' '.join(padding)}]"


def right_to_left(text: str) -> str:
    """ar-XB, as aapt2 writes it: each word in a right-to-left override, so it reads mirrored."""
    out: list[str] = []
    for is_text, piece in _segments(text):
        if not is_text:
            out.append(piece)
            continue
        for word in re.split(r"(\s+)", piece):
            out.append(word if not word or word.isspace() else f"{RLM}{RLO}{word}{PDF}{RLM}")
    return "".join(out)


PSEUDO_TRANSFORMS = {"en-XA": long_text, "ar-XB": right_to_left}


def pseudo_files(catalog: Catalog) -> dict[str, str]:
    """Each pseudolocale's three files, by path."""
    files: dict[str, str] = {}
    for locale, transform in PSEUDO_TRANSFORMS.items():
        files.update(_tables(catalog, f"{PSEUDO}/{locale}.lproj", transform, PSEUDO_PLURALS[locale]))
    return files


def generate(root: str = ROOT) -> dict[str, str]:
    """Every file this script writes, by repo-relative path."""
    catalog = read_catalog(root)
    return {**english_files(catalog), **pseudo_files(catalog)}


# --- Checking translations -----------------------------------------------------------------------------------------

LOCALIZATIONS = "App/Localizations"
TABLES = ("Localizable.strings", "Localizable.stringsdict", "InfoPlist.strings")
CLDR_CATEGORIES = ("zero", "one", "two", "few", "many", "other")
# The escapes this script and Weblate write, and the only ones a translation may use. CoreFoundation reads more
# (`\045` is an octal `%`, `\U` takes one to four hex digits), so an escape outside this list could hide a conversion
# from the check that the phone would read: each is refused, and the Mac reads every table with CoreFoundation too.
STRINGS_ESCAPES = {"n": "\n", "t": "\t", '"': '"', "\\": "\\"}


def parse_strings(text: str, path: str) -> dict[str, str]:
    """A `.strings` file's quoted `"key" = "value";` rows, its comments skipped. Anything CoreFoundation might read
    differently is an error rather than a guess: an escape Weblate never writes, whitespace other than a space, a tab
    or a line feed between tokens, a line comment that another line break ends. On the Mac, `--phone` also reads the
    file with CoreFoundation itself."""
    rows: dict[str, str] = {}
    i, length = 0, len(text)

    def fail(what: str) -> CatalogError:
        return CatalogError(f"{path}:{text.count(chr(10), 0, i) + 1}: {what}")

    def skip() -> int:
        j = i
        while j < length:
            if text[j] in " \t\n" or (j == 0 and text[j] == "\ufeff"):
                j += 1
            elif text.startswith("/*", j):
                end = text.find("*/", j + 2)
                if end < 0:
                    raise fail("an unclosed comment")
                j = end + 2
            elif text.startswith("//", j):
                end = text.find("\n", j)
                end = length if end < 0 else end
                # CoreFoundation also ends a line comment at these, so a row hidden here would be one the phone reads.
                if any(c in text[j:end] for c in "\r\u2028\u2029"):
                    raise fail("a line comment broken by a character other than a line feed")
                j = end
            elif text[j].isspace():
                raise fail(f"whitespace other than a space, a tab or a line feed (U+{ord(text[j]):04X})")
            else:
                break
        return j

    def quoted() -> tuple[str, int]:
        if i >= length or text[i] != '"':
            raise fail("expected a quoted string")
        out: list[str] = []
        j = i + 1
        while j < length and text[j] != '"':
            if text[j] == "\\":
                nxt = text[j + 1 : j + 2]
                if nxt in STRINGS_ESCAPES:
                    out.append(STRINGS_ESCAPES[nxt])
                    j += 2
                else:
                    raise fail(f"unknown escape \\{nxt}")
            else:
                out.append(text[j])
                j += 1
        if j >= length:
            raise fail("an unclosed string")
        return "".join(out), j + 1

    while True:
        i = skip()
        if i >= length:
            return rows
        key, i = quoted()
        i = skip()
        if text[i : i + 1] != "=":
            raise fail(f"expected = after {key!r}")
        i += 1
        i = skip()
        value, i = quoted()
        i = skip()
        if text[i : i + 1] != ";":
            raise fail(f"expected ; after {key!r}'s value")
        i += 1
        if key in rows:
            raise fail(f"key {key!r} appears twice")
        rows[key] = value


def conversions(text: str) -> dict[int, str]:
    """`text`'s arguments, each index (from 1) mapped to the conversion that reads it (`@`, `lld`, flags and width
    included), or an error naming what Foundation could misread: an unknown conversion such as `%n`, positional and
    plain conversions mixed, or two that read one argument differently."""
    found = [m for m in PLACEHOLDER.finditer(text) if m.group(0) != "%%"]
    rest = PLACEHOLDER.sub("", text)
    if "%" in rest:
        raise ValueError("a % that is no conversion Knit passes (such as %n)")
    positional = [m for m in found if re.match(r"%\d+\$", m.group(0))]
    if positional and len(positional) != len(found):
        raise ValueError("positional and plain conversions mixed")
    reads: dict[int, str] = {}
    for order, match in enumerate(found, start=1):
        spec = re.sub(r"^%(?:\d+\$)?", "", match.group(0))
        index = int(re.match(r"%(\d+)\$", match.group(0)).group(1)) if positional else order
        if reads.get(index, spec) != spec:
            raise ValueError(f"argument {index} read as both %{reads[index]} and %{spec}")
        reads[index] = spec
    return reads


def _same_arguments(english: str, translated: str) -> str | None:
    """Why `translated` cannot stand in for `english` as a format string, or None when it reads the same arguments
    the same way."""
    try:
        theirs = conversions(translated)
    except ValueError as error:
        return str(error)
    ours = conversions(english)
    if theirs != ours:
        want = " ".join(f"{i}:%{c}" for i, c in sorted(ours.items())) or "none"
        got = " ".join(f"{i}:%{c}" for i, c in sorted(theirs.items())) or "none"
        return f"reads arguments {got}, the English {want}"
    return None


def plutil_reading(path: str) -> object:
    """`path` as CoreFoundation reads it, the phone's own parser, through the Mac's `plutil`."""
    result = subprocess.run(["plutil", "-convert", "json", "-o", "-", path], capture_output=True, text=True)
    if result.returncode != 0:
        raise ValueError(result.stderr.strip() or result.stdout.strip() or "plutil could not read it")
    return json.loads(result.stdout)


def check_translations(
    root: str = ROOT, catalog: Catalog | None = None, phone: Callable[[str], object] | None = None
) -> list[str]:
    """What is wrong with each translation in App/Localizations, and the pseudolocales: every key one the English
    has, every value reading the English's arguments the same way, every plural rule a known stem's with CLDR's
    categories alone. Each value becomes a format string on the phone, so a stray `%@` where a count is passed
    would crash Knit for everyone in that language, and an extra conversion would show memory that was never text.

    `phone`, on the Mac, reads a table as CoreFoundation does (`plutil_reading`): every table must read the same there
    as here, so this check never judges a file the phone reads differently."""
    catalog = catalog or read_catalog(root)
    english = {e.key: e.value for e in catalog.entries if e.key not in INFO_PLIST}
    system = {INFO_PLIST[e.key]: e.value for e in catalog.entries if e.key in INFO_PLIST}
    plurals = {p.key: p for p in catalog.plurals}
    folders = []
    for base in (LOCALIZATIONS, PSEUDO):
        full = os.path.join(root, base)
        if os.path.isdir(full):
            folders += [f"{base}/{name}" for name in sorted(os.listdir(full)) if name.endswith(".lproj")]
    problems: list[str] = []
    for folder in folders:
        if folder == ENGLISH:
            continue
        names = sorted(os.listdir(os.path.join(root, folder)))
        for name in names:
            if name not in TABLES:
                problems.append(f"{folder}/{name}: not one of Knit's tables ({', '.join(TABLES)})")
        for name, known in (("Localizable.strings", english), ("InfoPlist.strings", system)):
            path = f"{folder}/{name}"
            if name not in names:
                continue
            try:
                with open(os.path.join(root, path), encoding="utf-8") as handle:
                    rows = parse_strings(handle.read(), path)
            except (CatalogError, UnicodeDecodeError) as error:
                problems.append(f"{path}: {error}")
                continue
            if phone is not None and not _reads_alike(phone, root, path, rows, problems):
                continue
            for key, value in rows.items():
                if key not in known:
                    problems.append(f"{path}: {key!r} is no key of the English table")
                    continue
                why = _same_arguments(known[key], value)
                if why:
                    problems.append(f"{path}: {key!r} {why}")
        path = f"{folder}/Localizable.stringsdict"
        if "Localizable.stringsdict" in names:
            problems += _check_stringsdict(root, path, plurals, phone)
    return problems


def _reads_alike(phone: Callable[[str], object], root: str, path: str, ours: object, problems: list[str]) -> bool:
    """Whether CoreFoundation reads `path` as this script did; if not, a problem says so."""
    try:
        theirs = phone(os.path.join(root, path))
    except ValueError as error:
        problems.append(f"{path}: CoreFoundation cannot read it: {error}")
        return False
    if theirs != ours:
        problems.append(f"{path}: CoreFoundation reads it differently from strings.py, so its check would mislead")
        return False
    return True


def _check_stringsdict(
    root: str, path: str, plurals: dict[str, Plural], phone: Callable[[str], object] | None = None
) -> list[str]:
    try:
        with open(os.path.join(root, path), "rb") as handle:
            rules = plistlib.load(handle)
    except (plistlib.InvalidFileException, ValueError, OSError) as error:
        return [f"{path}: unreadable: {error}"]
    if not isinstance(rules, dict):
        return [f"{path}: not a dictionary of plural rules"]
    problems: list[str] = []
    if phone is not None and not _reads_alike(phone, root, path, rules, problems):
        return problems
    for stem, rule in rules.items():
        where = f"{path}: {stem!r}"
        plural = plurals.get(stem)
        if plural is None:
            problems.append(f"{where} is no count the English has")
            continue
        if not isinstance(rule, dict) or set(rule) != {"NSStringLocalizedFormatKey", "count"}:
            problems.append(f"{where} holds more or less than its format and its count")
            continue
        if rule["NSStringLocalizedFormatKey"] != "%#@count@":
            problems.append(f"{where}'s format is {rule['NSStringLocalizedFormatKey']!r}, not %#@count@")
        count = rule["count"]
        if not isinstance(count, dict):
            problems.append(f"{where}'s count is not a dictionary")
            continue
        value_type = _format_type(placeholders(plural.other.value)[0])
        if count.get("NSStringFormatSpecTypeKey") != "NSStringPluralRuleType":
            problems.append(f"{where} is not a plural rule")
        if count.get("NSStringFormatValueTypeKey") != value_type:
            problems.append(f"{where} reads its count as %{count.get('NSStringFormatValueTypeKey')}, not %{value_type}")
        forms = {k: v for k, v in count.items() if not k.startswith("NSStringFormat")}
        unknown = set(forms) - set(CLDR_CATEGORIES)
        if unknown:
            problems.append(f"{where} has forms CLDR has not: {', '.join(sorted(unknown))}")
        if "other" not in forms:
            problems.append(f"{where} has no other form, which every language needs")
        for category, text in forms.items():
            if not isinstance(text, str):
                problems.append(f"{where}'s {category} form is not text")
                continue
            try:
                reads = conversions(text)
            except ValueError as error:
                problems.append(f"{where}'s {category} form: {error}")
                continue
            # A form may leave the number out ("a minute"), never read anything but the count.
            if reads and reads != {1: value_type}:
                problems.append(f"{where}'s {category} form reads more than its count as %{value_type}")
    return problems


# --- Command line --------------------------------------------------------------------------------------------------


def stale(files: dict[str, str], root: str = ROOT) -> list[str]:
    """The paths in `files` whose committed text differs."""
    changed = []
    for path, text in files.items():
        try:
            with open(os.path.join(root, path), encoding="utf-8") as handle:
                current = handle.read()
        except FileNotFoundError:
            current = None
        if current != text:
            changed.append(path)
    return changed


def main(argv: list[str]) -> int:
    parser = argparse.ArgumentParser(prog="strings.py", description=__doc__.split("\n")[0])
    parser.add_argument("--check", action="store_true", help="fail instead of writing (CI, check.sh strings)")
    parser.add_argument("--root", default=ROOT, help="repository root (default: this script's parent)")
    parser.add_argument(
        "--phone", action="store_true", help="also read every translation with CoreFoundation, through plutil (the Mac)"
    )
    args = parser.parse_args(argv)
    try:
        files = generate(args.root)
    except CatalogError as error:
        print(f"strings.py: {error}", file=sys.stderr)
        return 1
    problems = check_translations(args.root, phone=plutil_reading if args.phone else None)
    if problems:
        print("strings.py: a translation does not read as the English does:", file=sys.stderr)
        for problem in problems:
            print(f"  {problem}", file=sys.stderr)
        return 1
    changed = stale(files, args.root)
    if args.check:
        if changed:
            print("strings.py: out of date with the catalog; run python3 -I scripts/strings.py:", file=sys.stderr)
            for path in changed:
                print(f"  {path}", file=sys.stderr)
            return 1
        print(f"strings.py: {len(files)} tables match the catalog, and every translation reads as the English does")
        return 0
    for path in changed:
        full = os.path.join(args.root, path)
        os.makedirs(os.path.dirname(full), exist_ok=True)
        with open(full, "w", encoding="utf-8") as handle:
            handle.write(files[path])
        print(f"wrote {path}")
    return 0


if __name__ == "__main__":
    sys.exit(main(sys.argv[1:]))
