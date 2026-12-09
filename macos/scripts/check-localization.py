#!/usr/bin/env python3
"""Validate Resources/Localization/strings.json and generated tables.

- every key has exactly en / ja / ko translations
- format specifiers match the key
- generated .strings files contain the same keys for all four languages
"""
import json
import os
import re
import sys

ROOT = os.path.dirname(os.path.dirname(os.path.abspath(__file__)))
BASE = os.path.join(ROOT, "Resources", "Localization")
LANGS = ("en", "ja", "ko")
SPECIFIER = re.compile(r"%(?:\d+\$)?(?:lld|ld|d|@|%)")
LINE = re.compile(r'^"((?:[^"\\]|\\.)*)"\s*=\s*"((?:[^"\\]|\\.)*)";$')

errors: list[str] = []


def unescape(value: str) -> str:
    return value.replace('\\"', '"').replace("\\\\", "\\")


with open(os.path.join(BASE, "strings.json"), encoding="utf-8") as handle:
    entries = json.load(handle)

for key, translations in entries.items():
    if not isinstance(translations, dict) or set(translations) != set(LANGS):
        errors.append(f"{key!r}: expected en / ja / ko translations")
        continue
    expected = SPECIFIER.findall(key)
    for language in LANGS:
        value = translations[language]
        if not value.strip():
            errors.append(f"{key!r}: empty {language} translation")
        found = SPECIFIER.findall(value)
        if found != expected:
            errors.append(f"{key!r}: {language} format {found!r} != {expected!r}")

for language in ("zh-Hans",) + LANGS:
    path = os.path.join(BASE, f"{language}.lproj", "Localizable.strings")
    if not os.path.exists(path):
        errors.append(f"missing {path}")
        continue
    keys = set()
    with open(path, encoding="utf-8") as handle:
        for line in handle:
            match = LINE.match(line.strip())
            if not match:
                continue
            keys.add(unescape(match.group(1)))
    missing = set(entries) - keys
    extra = keys - set(entries)
    if missing:
        errors.append(f"{language}: {len(missing)} missing keys (e.g. {sorted(missing)[:3]})")
    if extra:
        errors.append(f"{language}: {len(extra)} extra keys (e.g. {sorted(extra)[:3]})")

if errors:
    for error in errors:
        print(error, file=sys.stderr)
    raise SystemExit(1)

print(f"localization ok: {len(entries)} keys x {len(LANGS) + 1} languages")
