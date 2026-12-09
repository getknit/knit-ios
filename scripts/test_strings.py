"""Tests for strings.py: run anywhere with `python3 -m unittest discover -s scripts -p 'test_*.py'`, as CI's
`lint:scripts` does."""

from __future__ import annotations

import os
import contextlib
import io
import plistlib
import shutil
import sys
import tempfile
import unittest

sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))

import strings  # noqa: E402

BLOCK = '"""'


def call(key: str, value: str, comment: str = "A note", label: str = "") -> str:
    """One catalog call, as the Swift is written."""
    prefix = f"{label}: " if label else ""
    return f'{prefix}NSLocalizedString("{key}", bundle: .main, value: "{value}", comment: "{comment}")'


def catalog_of(source: str) -> strings.Catalog:
    catalog = strings.Catalog()
    strings.read_file(source, "Copy+Test.swift", catalog)
    return catalog


def system_calls() -> str:
    """The permission prompts every catalog must hold."""
    return "\n".join(call(key, f"Knit asks for {key}") for key in strings.INFO_PLIST)


class ReadingTests(unittest.TestCase):
    def test_a_one_line_call_reads_its_key_value_and_comment(self) -> None:
        catalog = catalog_of(call("common.cancel", "Cancel", "Button: close"))
        entry = catalog.entries[0]
        self.assertEqual((entry.key, entry.value, entry.comment, entry.line), ("common.cancel", "Cancel", "Button: close", 1))

    def test_a_multi_line_literal_joins_its_escaped_line_breaks(self) -> None:
        source = (
            'NSLocalizedString(\n    "about.body",\n    bundle: .main,\n    value: """\n'
            "        Knit finds people \\\n"
            '        nearby, "offline".\n'
            '        """,\n    comment: "About"\n)\n'
        )
        entry = catalog_of(source).entries[0]
        self.assertEqual(entry.value, 'Knit finds people nearby, "offline".')
        self.assertEqual(entry.line, 1)

    def test_a_multi_line_literal_keeps_an_unescaped_line_break(self) -> None:
        source = f'NSLocalizedString("k", bundle: .main, value: {BLOCK}\n    One\n    Two\n    {BLOCK}, comment: "c")'
        self.assertEqual(catalog_of(source).entries[0].value, "One\nTwo")

    def test_escapes_resolve(self) -> None:
        entry = catalog_of(call("k", 'Say \\"hi\\"\\t\\u{1F44D}')).entries[0]
        self.assertEqual(entry.value, 'Say "hi"\t👍')

    def test_comments_hold_no_calls(self) -> None:
        source = "/// `NSLocalizedString(_:value:comment:)` is the shape.\n/* NSLocalizedString( */\n" + call("k", "v")
        catalog = catalog_of(source)
        self.assertEqual([entry.key for entry in catalog.entries], ["k"])
        self.assertEqual(catalog.entries[0].line, 3)

    def test_a_trailing_comma_is_read(self) -> None:
        source = 'NSLocalizedString("k", bundle: .main, value: "v", comment: "c",)'
        self.assertEqual(catalog_of(source).entries[0].key, "k")

    def test_a_call_that_is_not_one_literal_is_an_error(self) -> None:
        for source in (
            'NSLocalizedString(key, bundle: .main, value: "v", comment: "c")',
            'NSLocalizedString("k", bundle: .main, value: "v" + more, comment: "c")',
            'NSLocalizedString("k", bundle: .module, value: "v", comment: "c")',
            'NSLocalizedString("k", bundle: .main, value: "Hi \\(name)", comment: "c")',
            'NSLocalizedString("k", bundle: .main, value: #"raw"#, comment: "c")',
            'NSLocalizedString("k", bundle: .main, value: "v", comment: "c"',
            'NSLocalizedString("k", bundle: .main, value: "unclosed, comment: "c")\n',
        ):
            with self.subTest(source=source), self.assertRaises(strings.CatalogError):
                catalog_of(source)

    def test_a_count_files_its_forms_under_its_stem(self) -> None:
        source = (
            "Copy.count(\n    count - 1,\n    key: \"status.linked\",\n"
            + call("status.linked.one", "%lld device", label="one")
            + ",\n"
            + call("status.linked.other", "%lld devices", label="other")
            + "\n)\n"
            + call("status.idle", "Idle")
        )
        catalog = catalog_of(source)
        self.assertEqual([entry.key for entry in catalog.entries], ["status.idle"])
        plural = catalog.plurals[0]
        self.assertEqual((plural.key, plural.one.value, plural.other.value), ("status.linked", "%lld device", "%lld devices"))

    def test_a_count_needs_its_stem_and_both_forms_under_it(self) -> None:
        one = call("s.one", "%lld x", label="one")
        other = call("s.other", "%lld xs", label="other")
        for source in (
            f"Copy.count(n, {one}, {other})",
            f'Copy.count(n, key: "s", {one})',
            f'Copy.count(n, key: "t", {one}, {other})',
            f'Copy.count(n, key: "s", {one}, {other}',
        ):
            with self.subTest(source=source), self.assertRaises(strings.CatalogError):
                catalog_of(source)

    def test_the_repos_catalog_reads_whole(self) -> None:
        catalog = strings.read_catalog()
        self.assertGreater(len(catalog.entries), 500)
        self.assertGreaterEqual(len(catalog.plurals), 9)


class LintTests(unittest.TestCase):
    def lint(self, source: str) -> None:
        strings.lint(catalog_of(source + "\n" + system_calls()))

    def test_a_clean_catalog_passes(self) -> None:
        self.lint(call("a", "%1$@ and %2$@") + "\n" + call("b", "100%% sure, %@"))

    def test_a_key_is_used_once(self) -> None:
        with self.assertRaises(strings.CatalogError):
            self.lint(call("a", "x") + "\n" + call("a", "y"))

    def test_several_placeholders_are_positional(self) -> None:
        with self.assertRaises(strings.CatalogError):
            self.lint(call("a", "%@ and %@"))

    def test_a_stem_is_no_strings_key(self) -> None:
        source = (
            call("s", "Requests")
            + f'\nCopy.count(n, key: "s", {call("s.one", "%lld x", label="one")}, {call("s.other", "%lld xs", label="other")})'
        )
        with self.assertRaises(strings.CatalogError):
            self.lint(source)

    def test_a_plural_form_holds_the_count_alone(self) -> None:
        source = f'Copy.count(n, key: "s", {call("s.one", "one x", label="one")}, {call("s.other", "%lld xs", label="other")})'
        with self.assertRaises(strings.CatalogError):
            self.lint(source)

    def test_a_comment_cannot_close_its_strings_comment(self) -> None:
        with self.assertRaises(strings.CatalogError):
            self.lint(call("a", "x", comment="ends */ early"))

    def test_every_permission_prompt_has_its_plist_key(self) -> None:
        with self.assertRaises(strings.CatalogError):
            self.lint(call("system.contacts-usage", "Knit reads contacts"))
        with self.assertRaises(strings.CatalogError):
            strings.lint(catalog_of(call("a", "x")))


class WritingTests(unittest.TestCase):
    def test_a_strings_file_escapes_and_comments_each_row(self) -> None:
        text = strings.strings_file([("k", 'a "b"\\\n\tc', "Note"), ("l", "x", "Other")])
        self.assertEqual(text, '/* Note */\n"k" = "a \\"b\\"\\\\\\n\\tc";\n\n/* Other */\n"l" = "x";\n')

    def test_a_stringsdict_files_each_form_under_its_stem(self) -> None:
        text = strings.stringsdict_file([("status.linked", {"one": "%lld device", "other": "%lld devices"})])
        rule = plistlib.loads(text.encode("utf-8"))["status.linked"]
        self.assertEqual(rule["NSStringLocalizedFormatKey"], "%#@count@")
        self.assertEqual(
            rule["count"],
            {
                "NSStringFormatSpecTypeKey": "NSStringPluralRuleType",
                "NSStringFormatValueTypeKey": "lld",
                "one": "%lld device",
                "other": "%lld devices",
            },
        )

    def test_english_keeps_the_prompts_out_of_localizable(self) -> None:
        catalog = catalog_of(call("common.cancel", "Cancel") + "\n" + system_calls())
        files = strings.english_files(catalog)
        self.assertNotIn("system.", files[f"{strings.ENGLISH}/Localizable.strings"])
        info = files[f"{strings.ENGLISH}/InfoPlist.strings"]
        self.assertIn('"NSBluetoothAlwaysUsageDescription" = "Knit asks for system.bluetooth-usage";', info)

    def test_each_pseudolocale_writes_its_plural_categories(self) -> None:
        source = f'Copy.count(n, key: "s", {call("s.one", "%lld x", label="one")}, {call("s.other", "%lld xs", label="other")})'
        files = strings.pseudo_files(catalog_of(source + "\n" + system_calls()))
        for locale, categories in strings.PSEUDO_PLURALS.items():
            rule = plistlib.loads(files[f"{strings.PSEUDO}/{locale}.lproj/Localizable.stringsdict"].encode("utf-8"))["s"]
            self.assertEqual([key for key in rule["count"] if not key.startswith("NS")], list(categories))


class PseudoTests(unittest.TestCase):
    def test_long_text_accents_pads_and_brackets(self) -> None:
        text = strings.long_text("Connected to %lld nearby devices")
        self.assertTrue(text.startswith("[Çöññéçţéð ţö %lld ñéåŕƀý ðéṽîçéš "))
        self.assertTrue(text.endswith("]"))
        self.assertGreaterEqual(len(text), len("Connected to %lld nearby devices") * 1.3)

    def test_long_text_pads_even_a_word(self) -> None:
        self.assertEqual(strings.long_text("OK"), "[ÖĶ one]")

    def test_right_to_left_overrides_each_word(self) -> None:
        rtl = f"{strings.RLM}{strings.RLO}"
        end = f"{strings.PDF}{strings.RLM}"
        self.assertEqual(strings.right_to_left("Add %@?"), f"{rtl}Add{end} %@{rtl}?{end}")

    def test_placeholders_and_line_breaks_pass_through(self) -> None:
        for source in ("%1$@ sent %2$lld photos\nat 100%%", "Add me: %@", "%lld%% done"):
            for transform in (strings.long_text, strings.right_to_left):
                with self.subTest(source=source, transform=transform.__name__):
                    result = transform(source)
                    self.assertEqual(strings.placeholders(result), strings.placeholders(source))
                    self.assertEqual(result.count("\n"), source.count("\n"))
                    self.assertEqual(result.count("%%"), source.count("%%"))


class TranslationTests(unittest.TestCase):
    """A translated table becomes a format string on the phone: each misreading below is refused, by key."""

    COUNT = (
        'Copy.count(n, key: "chat-list.unread", '
        + call("chat-list.unread.one", "%lld unread", label="one")
        + ", "
        + call("chat-list.unread.other", "%lld unread", label="other")
        + ")"
    )

    def make_root(self) -> str:
        root = tempfile.mkdtemp()
        self.addCleanup(shutil.rmtree, root)
        os.makedirs(os.path.join(root, strings.CATALOG))
        source = "\n".join([call("added", "%1$@ added %2$@"), call("hello", "Hello %@"), call("plain", "Plain"), self.COUNT])
        with open(os.path.join(root, strings.CATALOG, "Copy.swift"), "w", encoding="utf-8") as handle:
            handle.write(source + "\n" + system_calls())
        os.makedirs(os.path.join(root, strings.LOCALIZATIONS, "de.lproj"))
        return root

    def write(self, root: str, name: str, text: str) -> None:
        with open(os.path.join(root, strings.LOCALIZATIONS, "de.lproj", name), "w", encoding="utf-8") as handle:
            handle.write(text)

    def stringsdict(self, forms: dict, value_type: str = "lld", stem: str = "chat-list.unread") -> str:
        count = {"NSStringFormatSpecTypeKey": "NSStringPluralRuleType", "NSStringFormatValueTypeKey": value_type, **forms}
        return plistlib.dumps({stem: {"NSStringLocalizedFormatKey": "%#@count@", "count": count}}).decode("utf-8")

    def problems(self, root: str) -> list[str]:
        return strings.check_translations(root)

    def test_a_faithful_translation_passes(self) -> None:
        root = self.make_root()
        self.write(root, "Localizable.strings", '/* c */\n"added" = "%2$@ wurde von %1$@ hinzugefügt";\n"hello" = "Hallo \\"%@\\"";\n')
        self.write(root, "Localizable.stringsdict", self.stringsdict({"one": "Eine ungelesen", "other": "%lld ungelesen"}))
        self.write(root, "InfoPlist.strings", '"NSCameraUsageDescription" = "Knit nutzt die Kamera";\n')
        self.assertEqual(self.problems(root), [])

    def test_each_misreading_is_refused_by_key(self) -> None:
        cases = {
            '"hello" = "Hallo %lld";': "'hello'",
            '"hello" = "Hallo %@ %2$@";': "'hello'",
            '"added" = "%1$@ fügte %3$@ hinzu";': "'added'",
            '"added" = "%1$@ fügte %1$@ hinzu";': "'added'",
            '"plain" = "100%n";': "'plain'",
            '"plain" = "Einfach %@";': "'plain'",
            '"stranger" = "Fremd";': "'stranger'",
            '"chat-list.unread" = "%@";': "'chat-list.unread'",
        }
        for row, key in cases.items():
            with self.subTest(row=row):
                root = self.make_root()
                self.write(root, "Localizable.strings", row + "\n")
                found = self.problems(root)
                self.assertEqual(len(found), 1, found)
                self.assertIn(key, found[0])

    def test_a_plural_rule_is_a_known_count_read_as_the_english_reads_it(self) -> None:
        cases = [
            self.stringsdict({"other": "%@ ungelesen"}),
            self.stringsdict({"other": "%lld ungelesen"}, value_type="@"),
            self.stringsdict({"other": "%lld von %2$lld"}),
            self.stringsdict({"one": "%lld"}),
            self.stringsdict({"other": "%lld", "several": "%lld"}),
            self.stringsdict({"other": "%lld"}, stem="unknown"),
            plistlib.dumps({"chat-list.unread": {"NSStringLocalizedFormatKey": "%@", "count": {}}}).decode("utf-8"),
            "not a plist",
        ]
        for text in cases:
            with self.subTest(text=text):
                root = self.make_root()
                self.write(root, "Localizable.stringsdict", text)
                self.assertTrue(self.problems(root))

    def test_an_unreadable_table_or_a_stray_file_is_refused(self) -> None:
        for name, text in (
            ("Localizable.strings", '"hello" = "Hallo";\n"hello" = "Hi";\n'),
            ("Localizable.strings", '"hello" = "Hallo"'),
            ("Localizable.strings", '"hello" = "Hallo \\q";'),
            ("Localizable.strings", "/* open"),
            ("Localizable.strings", "hello = Hallo;"),
            ("InfoPlist.strings", '"NSContactsUsageDescription" = "Kontakte";'),
            ("Main.storyboard", "<xml/>"),
        ):
            with self.subTest(name=name, text=text):
                root = self.make_root()
                self.write(root, name, text)
                self.assertTrue(self.problems(root))

    def test_check_fails_on_a_misreading_translation(self) -> None:
        root = self.make_root()
        with contextlib.redirect_stdout(io.StringIO()), contextlib.redirect_stderr(io.StringIO()) as errors:
            self.assertEqual(strings.main(["--root", root]), 0)
            self.write(root, "Localizable.strings", '"hello" = "Hallo %lld";\n')
            self.assertEqual(strings.main(["--root", root, "--check"]), 1)
        self.assertIn("'hello'", errors.getvalue())

    def test_the_parser_reads_what_foundation_reads(self) -> None:
        text = '\ufeff// note\n/* c */ "a" = "x\\n\\t\\"\\\\é";\n"b"="y" ;'
        self.assertEqual(strings.parse_strings(text, "t"), {"a": 'x\n\t"\\é', "b": "y"})

    def test_an_escape_foundation_reads_otherwise_is_refused(self) -> None:
        # CoreFoundation reads \045 as an octal %, so "\045@" is a %@ on the phone and no conversion to a looser parser.
        for escape in ("\\045@", "\\0", "\\101", "\\U0025@", "\\u0025", "\\r", "\\'", "\\a"):
            with self.subTest(escape=escape), self.assertRaises(strings.CatalogError):
                strings.parse_strings(f'"k" = "a {escape} b";', "t")

    def test_a_token_break_foundation_reads_otherwise_is_refused(self) -> None:
        # CoreFoundation ends a line comment at CR, U+2028 and U+2029 too, so the row after one would be read there.
        for text in (
            '"k" = "a";\n// x\r"j" = "%@";\n',
            '"k" = "a";\n// x\u2028"j" = "%@";\n',
            '"k" = "a";\n// x\u2029"j" = "%@";\n',
            '"k"\u00a0= "a";',
            '"k" =\r"a";',
            '"k" = "a";\ufeff',
        ):
            with self.subTest(text=text), self.assertRaises(strings.CatalogError):
                strings.parse_strings(text, "t")

    def test_an_octal_conversion_is_refused_in_a_translation(self) -> None:
        root = self.make_root()
        self.write(root, "Localizable.strings", '"plain" = "Einfach \\045@";\n')
        found = self.problems(root)
        self.assertEqual(len(found), 1, found)
        self.assertIn("unknown escape", found[0])

    def test_a_table_the_phone_reads_otherwise_is_refused(self) -> None:
        root = self.make_root()
        self.write(root, "Localizable.strings", '"hello" = "Hallo %@";\n')
        self.write(root, "Localizable.stringsdict", self.stringsdict({"other": "%lld ungelesen"}))
        self.assertEqual(strings.check_translations(root, phone=self.read_as_written), [])
        other = strings.check_translations(root, phone=lambda path: {"hello": "Hallo %lld"})
        self.assertEqual(len(other), 2, other)
        self.assertTrue(all("CoreFoundation reads it differently" in problem for problem in other))

        def unreadable(path: str) -> object:
            raise ValueError("bad plist")

        self.assertIn("CoreFoundation cannot read it", strings.check_translations(root, phone=unreadable)[0])

    @staticmethod
    def read_as_written(path: str) -> object:
        """What CoreFoundation would read from a table this test wrote, by the script's own readers."""
        if path.endswith(".stringsdict"):
            with open(path, "rb") as handle:
                return plistlib.load(handle)
        with open(path, encoding="utf-8") as handle:
            return strings.parse_strings(handle.read(), path)

    def test_the_pseudolocales_pass(self) -> None:
        self.assertEqual(strings.check_translations(), [])


class CommandTests(unittest.TestCase):
    def setUp(self) -> None:
        quiet = contextlib.ExitStack()
        quiet.enter_context(contextlib.redirect_stdout(io.StringIO()))
        quiet.enter_context(contextlib.redirect_stderr(io.StringIO()))
        self.addCleanup(quiet.close)

    def make_root(self, source: str) -> str:
        root = tempfile.mkdtemp()
        self.addCleanup(shutil.rmtree, root)
        os.makedirs(os.path.join(root, strings.CATALOG))
        with open(os.path.join(root, strings.CATALOG, "Copy.swift"), "w", encoding="utf-8") as handle:
            handle.write(source + "\n" + system_calls())
        return root

    def test_check_fails_until_written_then_passes(self) -> None:
        root = self.make_root(call("common.cancel", "Cancel"))
        self.assertEqual(strings.main(["--root", root, "--check"]), 1)
        self.assertEqual(strings.main(["--root", root]), 0)
        self.assertEqual(strings.main(["--root", root, "--check"]), 0)

    def test_check_fails_when_the_catalog_moves(self) -> None:
        root = self.make_root(call("common.cancel", "Cancel"))
        strings.main(["--root", root])
        with open(os.path.join(root, strings.CATALOG, "Copy.swift"), "a", encoding="utf-8") as handle:
            handle.write("\n" + call("common.save", "Save"))
        self.assertEqual(strings.main(["--root", root, "--check"]), 1)

    def test_an_unreadable_catalog_fails(self) -> None:
        root = self.make_root('NSLocalizedString(key, bundle: .main, value: "v", comment: "c")')
        self.assertEqual(strings.main(["--root", root]), 1)


if __name__ == "__main__":
    unittest.main()
