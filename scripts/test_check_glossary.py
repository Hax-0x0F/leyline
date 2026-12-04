# /// script
# requires-python = ">=3.12"
# dependencies = ["pyyaml==6.0.3", "defusedxml==0.7.1"]
# ///
"""Test check_glossary.py with the real docs/glossary.yml and synthetic string files."""

import json
import sys
import unittest

sys.dont_write_bytecode = True
from check_glossary import GLOSSARY_MD, GLOSSARY_YML, check, load_glossary  # noqa: E402 - bytecode must be off first

YML = GLOSSARY_YML.read_text(encoding="utf-8")
MD = GLOSSARY_MD.read_text(encoding="utf-8")


def catalogue(strings: dict[str, tuple[str | None, str | None]]) -> str:
    """An xcstrings catalogue: key -> (EN value, PL value)."""
    body = {}
    for key, (en, pl) in strings.items():
        locs = {}
        for lang, value in (("en", en), ("pl", pl)):
            if value is not None:
                locs[lang] = {"stringUnit": {"state": "translated", "value": value}}
        body[key] = {"localizations": locs}
    return json.dumps({"sourceLanguage": "en", "strings": body, "version": "1.0"})


def problems(files: dict[str, str], yml: str = YML, md: str = MD) -> list[str]:
    return check(files, yml, md)[0]


class GlossaryFileTest(unittest.TestCase):
    def test_the_glossary_is_valid_and_matches_the_markdown(self):
        rules, _, found = load_glossary(YML, MD)
        self.assertEqual(found, [])
        self.assertTrue(
            {"task-en", "task-pl", "ticket-en", "ticket-pl", "job-en", "work-en", "work-pl"} <= {r.id for r in rules}
        )

    def test_a_term_missing_from_the_markdown_is_found(self):
        md = MD.replace("\n### Thread\n", "\n### Conversation\n")
        found = load_glossary(YML, md)[2]
        self.assertIn("glossary.md: no heading for 'Thread' from glossary.yml", found)
        self.assertIn("glossary.md: 'Conversation' has no term in glossary.yml", found)

    def test_a_different_status_is_found(self):
        md = MD.replace("**PL:** Wątek (decided)", "**PL:** Wątek (in use)")
        self.assertIn("glossary.md: the PL line of 'Thread' does not match glossary.yml", load_glossary(YML, md)[2])

    def test_main_has_no_string_files(self):
        self.assertEqual(check({}, YML, MD), ([], [], 0))


class ForbiddenWordsTest(unittest.TestCase):
    def assert_found(self, en: str | None, pl: str | None, count: int = 1):
        found = problems({"a/Localizable.xcstrings": catalogue({"key": (en, pl)})})
        self.assertEqual(len(found), count, found)
        for line in found:
            self.assertIn('a/Localizable.xcstrings: key "key"', line)
            self.assertRegex(line, r'use "(thread|wątek)" instead')

    def test_task_ticket_and_job(self):
        for en in ("New task", "3 tasks", "Open ticket", "Ticket: %@", "Job finished", "%d jobs"):
            with self.subTest(en):
                self.assert_found(en, None)

    def test_polish_forms(self):
        for pl in (
            "Twoje zadanie",
            "Brak zadań",
            "W tym zadaniu",
            # "zgłoszenie" and "zlecenie" are Avoid (pl) lines in the glossary,
            # checked by .baseline/check_repo.py, not by this script.
            "Nowy ticket",
            "Praca",
            "Praca: %@",
            "Nowa praca…",
            "Zatrzymaj tę pracę.",
            "Dodaj do pracy",
            "2 prace z Claude'em",
            "5 prac",
        ):
            with self.subTest(pl):
                self.assert_found(None, pl)

    def test_work_as_the_name_of_a_thread(self):
        for en in (
            "Work",
            "Work…",
            "Work: %@",
            "New Work…",
            "Add to Work",
            "Stop this work.",
            "%d pieces of work",
            "1 work item",
            "2 works with Claude",
        ):
            with self.subTest(en):
                self.assert_found(en, None)

    def test_plural_variations_are_read(self):
        text = json.dumps(
            {
                "sourceLanguage": "en",
                "strings": {
                    "%d threads": {
                        "localizations": {
                            "pl": {
                                "variations": {
                                    "plural": {
                                        "one": {"stringUnit": {"value": "%d wątek"}},
                                        "many": {"stringUnit": {"value": "%d prac"}},
                                    }
                                }
                            }
                        }
                    }
                },
            }
        )
        found = problems({"Localizable.xcstrings": text})
        self.assertEqual(len(found), 1, found)
        self.assertIn('key "%d threads plural=many" (pl)', found[0])

    def test_the_key_is_checked_when_there_is_no_source_localization(self):
        found = problems({"Localizable.xcstrings": catalogue({"New task": (None, "Nowy wątek")})})
        self.assertEqual(len(found), 1, found)
        self.assertIn('key "New task" (en)', found[0])


class AllowedTest(unittest.TestCase):
    def test_allowed_text(self):
        allowed = {
            "keep": ("Keep working without me", "Pracuj beze mnie"),
            "status": ("Working · SSH diagnosis", "Pracuje · diagnoza SSH"),
            "verb": ("This does not work offline.", "Pracujesz sam."),
            "thread": ("New thread", "Nowy wątek"),
            "count": ("1 thread with Claude", "1 wątek z Claude'em"),
            "tracker": ("Open a task from your tracker", "Otwórz zadanie z trackera"),
            "draft": ("A task draft for your tracker", "Szkic zadania dla trackera"),
            "kerberos": ("Kerberos ticket expired", "Bilet Kerberos wygasł"),
            "cache": ("Ticket cache", "Pamięć podręczna biletów"),
            "summary": ("Work summary", "Podsumowanie pracy"),
            "time": ("Time in sessions", "Czas pracy w sesjach"),
            "manual": ("Manual work comes first", "Praca ręczna jest pierwsza"),
            "percent": ("At least 90 % full", "Zajęty w co najmniej 90 %"),
        }
        self.assertEqual(problems({"Localizable.xcstrings": catalogue(allowed)}), [])

    def test_decided_terms_pass(self):
        decided = {
            "tracker": ("Task tracker", "Tracker zadań"),
            "task": ("Task (in a task tracker)", "Zadanie w trackerze"),
            "manual": ("Manual work", "Praca ręczna"),
            "summary": ("Work summary", "Podsumowanie pracy"),
            "keep": ("Keep working without me", "Pracuj beze mnie"),
            "delegation": ("Delegated work", "Delegowanie"),
            "draft": ("Task draft for your tracker", "Szkic dla trackera"),
        }
        self.assertEqual(problems({"Localizable.xcstrings": catalogue(decided)}), [])

    def test_an_exception_for_one_key(self):
        yml = YML.replace(
            "exceptions: []",
            "exceptions:\n  - {file: Localizable.xcstrings, key: legacy, forbidden: job-en, reason: test}",
        )
        files = {"Localizable.xcstrings": catalogue({"legacy": ("Job", None), "other": ("Job", None)})}
        found = problems(files, yml)
        self.assertEqual(len(found), 1, found)
        self.assertIn('key "other"', found[0])

    def test_an_exception_needs_a_known_rule(self):
        yml = YML.replace("exceptions: []", "exceptions:\n  - {file: a, key: b, forbidden: nothing, reason: c}")
        self.assertEqual(len(load_glossary(yml, MD)[2]), 1)


class OtherFormatsTest(unittest.TestCase):
    PO = """# Synthetic translation
msgid ""
msgstr ""
"Language: pl\\n"
"Plural-Forms: nplurals=3; plural=(n==1 ? 0 : 1);\\n"

#: window.ui:3
msgctxt "sidebar"
msgid "New thread"
msgstr "Nowa "
"praca"

msgid "%d thread"
msgid_plural "%d threads"
msgstr[0] "%d wątek"
msgstr[1] "%d zadania"

#~ msgid "Old task"
#~ msgstr "Stare zadanie"

msgid "Open job"
msgstr "Otwórz wątek"
"""

    def test_po(self):
        found = problems({"po/pl.po": self.PO})
        self.assertEqual(len(found), 3, found)
        self.assertIn('po/pl.po: key "sidebar | New thread msgstr" (pl): "praca"', found[0])
        self.assertIn('key "%d thread msgstr[1]" (pl): "zadania"', found[1])
        self.assertIn('key "Open job" (en): "job"', found[2])

    def test_po_language_from_the_folder(self):
        text = 'msgid "New thread"\nmsgstr "Nowa praca"\n'
        self.assertEqual(len(problems({"locale/pl/LC_MESSAGES/leyline.po": text})), 1)

    def test_po_without_a_language(self):
        text = 'msgid "New thread"\nmsgstr "Nowy wątek"\n'
        found = problems({"po/leyline.po": text})
        self.assertEqual(len(found), 1)
        self.assertIn("cannot tell the language", found[0])

    def test_pot_checks_only_the_source(self):
        text = 'msgid "New task"\nmsgstr ""\n'
        self.assertEqual(len(problems({"po/leyline.pot": text})), 1)

    def test_qt_ts(self):
        text = """<?xml version="1.0" encoding="utf-8"?>
<!DOCTYPE TS>
<TS version="2.1" language="pl_PL" sourcelanguage="en">
<context>
    <name>Sidebar</name>
    <message>
        <source>New thread</source>
        <translation>Jedno zadanie</translation>
    </message>
    <message numerus="yes">
        <source>%n thread(s)</source>
        <translation>
            <numerusform>%n wątek</numerusform>
            <numerusform>%n prace</numerusform>
        </translation>
    </message>
</context>
</TS>
"""
        found = problems({"kde/leyline_pl.ts": text})
        self.assertEqual(len(found), 2, found)
        self.assertIn('key "Sidebar | New thread [0]" (pl): "zadanie"', found[0])
        self.assertIn('key "Sidebar | %n thread(s) [1]" (pl): "prace"', found[1])

    def test_typescript_is_not_a_string_file(self):
        self.assertEqual(check({"web/task.ts": "export const task = 'job';\n"}, YML, MD), ([], [], 0))

    def test_unknown_formats_are_skipped_clearly(self):
        found, notes, read = check({"mac/Localizable.strings": '"a" = "task";\n'}, YML, MD)
        self.assertEqual((found, read), ([], 0))
        self.assertEqual(notes, ["SKIPPED: mac/Localizable.strings: this check cannot read .strings files yet"])

    def test_a_broken_file_is_a_problem(self):
        found = problems({"Localizable.xcstrings": "{"})
        self.assertEqual(len(found), 1)
        self.assertIn("cannot read", found[0])


if __name__ == "__main__":
    unittest.main()
