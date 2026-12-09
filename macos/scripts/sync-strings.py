#!/usr/bin/env python3
"""Regenerate Localizable.strings from Resources/Localization/strings.json.

The JSON file is the single source of truth for UI translations. Add an entry
with en/ja/ko strings, then run this script (or let the app build do it).
"""
import json
import os
import sys

ROOT = os.path.dirname(os.path.dirname(os.path.abspath(__file__)))
BASE = os.path.join(ROOT, "Resources", "Localization")
LANGS = ("en", "ja", "ko")


def escape(value: str) -> str:
    return value.replace("\\", "\\\\").replace('"', '\\"').replace("\n", "\\n")


def write_table(path: str, mapping: dict[str, str]) -> None:
    os.makedirs(os.path.dirname(path), exist_ok=True)
    with open(path, "w", encoding="utf-8") as handle:
        handle.write("/* PromptShelf — generated from strings.json. Do not edit by hand. */\n\n")
        for key in sorted(mapping):
            handle.write('"%s" = "%s";\n' % (escape(key), escape(mapping[key])))


def main() -> int:
    source = os.path.join(BASE, "strings.json")
    with open(source, encoding="utf-8") as handle:
        entries = json.load(handle)

    for language in LANGS:
        table = {}
        for key, translations in entries.items():
            if set(translations) != set(LANGS):
                print(f"invalid translation for {key!r}", file=sys.stderr)
                return 1
            table[key] = translations[language]
        write_table(os.path.join(BASE, f"{language}.lproj", "Localizable.strings"), table)

    write_table(os.path.join(BASE, "zh-Hans.lproj", "Localizable.strings"),
                {key: key for key in entries})
    print(f"wrote {len(entries)} strings for {', '.join(LANGS)} and zh-Hans")
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
