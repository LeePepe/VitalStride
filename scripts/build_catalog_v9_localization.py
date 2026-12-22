#!/usr/bin/env python3
"""Migrate VitalStride exercise catalog v8 to v9 with Apple String Catalog.

Responsibilities:
  1. Read `VitalStride/Resources/exercises-catalog.json` (v8, or idempotently v9
     paired with `VitalStride/Resources/Exercises.xcstrings`).
  2. Derive deterministic, immutable ASCII `nameKey` slugs (`exercise.<snake_case>`)
     for all 340 exercises and verify global uniqueness with zero collisions.
  3. Generate `VitalStride/Resources/Exercises.xcstrings` (Apple String Catalog v1.0,
     `sourceLanguage: "en"`, `extractionState: "manual"`, complete `en` and `zh-Hans`
     translated `stringUnit` entries for all 340 exercises).
  4. Write minified v9 `VitalStride/Resources/exercises-catalog.json`:
     - Remove `nameEn`, `nameZh`, and inline `searchKeywords` (after verifying
       100% parity with `exercises-search-aliases.json`).
     - Add `nameKey` on every exercise.
     - Preserve all other fields (`id`, `muscleGroup`, `equipment`, `primaryMuscles`,
       `secondaryMuscles`, `defaultWeight*`, `mediaKey`, `legacyNames`, `source`).
  5. Upgrade `VitalStride/Resources/exercises-search-aliases.json` version to `"9"`
     while preserving all `equipmentKeywords`, `searchSynonymGroups`, and
     `keywordsByPresetID`.

Usage:
    python3 scripts/build_catalog_v9_localization.py
    python3 scripts/build_catalog_v9_localization.py --check
"""
from __future__ import annotations

import argparse
import json
import re
import sys
from pathlib import Path
from typing import Any


REPO_ROOT = Path(__file__).resolve().parents[1]
CATALOG_PATH = REPO_ROOT / "VitalStride" / "Resources" / "exercises-catalog.json"
ALIASES_PATH = REPO_ROOT / "VitalStride" / "Resources" / "exercises-search-aliases.json"
XCSTRINGS_PATH = REPO_ROOT / "VitalStride" / "Resources" / "Exercises.xcstrings"

TARGET_VERSION = "9"
EXPECTED_EXERCISE_COUNT = 340
REQUIRED_LANGUAGES = ("en", "zh-Hans")
NAME_KEY_PATTERN = re.compile(r"^exercise\.[a-z0-9]+(?:_[a-z0-9]+)*$")


def load_json(path: Path) -> Any:
    return json.loads(path.read_text(encoding="utf-8"))


def make_name_key(name_en: str) -> str:
    cleaned = name_en.replace("°", " deg ").replace("'", "").replace("\u2019", "")
    slug = re.sub(r"[^A-Za-z0-9]+", "_", cleaned.lower()).strip("_")
    key = f"exercise.{slug}"
    if not NAME_KEY_PATTERN.match(key):
        raise ValueError(f"Generated invalid nameKey {key!r} from {name_en!r}")
    return key


def extract_xcstrings_names(xcstrings: dict[str, Any]) -> dict[str, dict[str, str]]:
    """Return {nameKey: {'en': ..., 'zh-Hans': ...}} from an Exercises.xcstrings dict."""
    if xcstrings.get("sourceLanguage") != "en":
        raise ValueError(
            f"Exercises.xcstrings must have sourceLanguage='en', got {xcstrings.get('sourceLanguage')!r}"
        )
    if xcstrings.get("version") != "1.0":
        raise ValueError(
            f"Exercises.xcstrings must have version='1.0', got {xcstrings.get('version')!r}"
        )
    strings = xcstrings.get("strings")
    if not isinstance(strings, dict):
        raise ValueError("Exercises.xcstrings missing 'strings' object")

    resolved: dict[str, dict[str, str]] = {}
    for key, entry in strings.items():
        if not isinstance(entry, dict):
            raise ValueError(f"Malformed xcstrings entry for key {key!r}")
        localizations = entry.get("localizations")
        if not isinstance(localizations, dict):
            raise ValueError(f"Missing localizations for key {key!r}")
        lang_values: dict[str, str] = {}
        for lang in REQUIRED_LANGUAGES:
            loc = localizations.get(lang)
            unit = loc.get("stringUnit") if isinstance(loc, dict) else None
            value = unit.get("value") if isinstance(unit, dict) else None
            state = unit.get("state") if isinstance(unit, dict) else None
            if not isinstance(value, str) or not value.strip():
                raise ValueError(f"Missing or empty {lang!r} stringUnit.value for key {key!r}")
            if state != "translated":
                raise ValueError(f"Expected state='translated' for {key!r}[{lang!r}], got {state!r}")
            lang_values[lang] = value
        resolved[key] = lang_values
    return resolved


def build_v9_artifacts(
    current_catalog: dict[str, Any],
    current_aliases: dict[str, Any],
    existing_xcstrings: dict[str, Any] | None = None,
) -> tuple[dict[str, Any], dict[str, Any], dict[str, Any]]:
    exercises = current_catalog.get("exercises")
    if not isinstance(exercises, list) or len(exercises) != EXPECTED_EXERCISE_COUNT:
        raise ValueError(
            f"Expected {EXPECTED_EXERCISE_COUNT} exercises, found "
            f"{len(exercises) if isinstance(exercises, list) else type(exercises).__name__}"
        )

    existing_names = extract_xcstrings_names(existing_xcstrings) if existing_xcstrings is not None else {}

    aliases_keywords = current_aliases.get("keywordsByPresetID")
    if not isinstance(aliases_keywords, dict):
        raise ValueError("exercises-search-aliases.json missing keywordsByPresetID object")

    inline_keywords = {
        row["id"]: row["searchKeywords"]
        for row in exercises
        if row.get("searchKeywords")
    }
    if inline_keywords and inline_keywords != aliases_keywords:
        raise ValueError(
            "Inline searchKeywords in exercises-catalog.json do not match "
            "keywordsByPresetID in exercises-search-aliases.json"
        )

    seen_ids: set[str] = set()
    seen_keys: set[str] = set()
    new_exercises: list[dict[str, Any]] = []
    strings_entries: dict[str, Any] = {}

    for row in exercises:
        row_id = row.get("id")
        if not isinstance(row_id, str) or not row_id:
            raise ValueError("Exercise row missing id")
        if row_id in seen_ids:
            raise ValueError(f"Duplicate exercise id: {row_id}")
        seen_ids.add(row_id)

        if "nameEn" in row and "nameZh" in row:
            name_en = row["nameEn"]
            name_zh = row["nameZh"]
            if not isinstance(name_en, str) or not name_en.strip():
                raise ValueError(f"Empty nameEn for exercise {row_id}")
            if not isinstance(name_zh, str) or not name_zh.strip():
                raise ValueError(f"Empty nameZh for exercise {row_id}")
            name_key = row.get("nameKey") or make_name_key(name_en)
        else:
            name_key = row.get("nameKey")
            if not isinstance(name_key, str) or not NAME_KEY_PATTERN.match(name_key):
                raise ValueError(f"Exercise {row_id} missing valid nameKey and inline names")
            localized = existing_names.get(name_key)
            if localized is None:
                raise ValueError(f"Exercise {row_id} nameKey {name_key!r} missing from Exercises.xcstrings")
            name_en = localized["en"]
            name_zh = localized["zh-Hans"]

        if not NAME_KEY_PATTERN.match(name_key):
            raise ValueError(f"Invalid nameKey {name_key!r} for exercise {row_id}")
        if name_key in seen_keys:
            raise ValueError(f"Duplicate nameKey collision: {name_key!r} (exercise {row_id})")
        seen_keys.add(name_key)

        out_row: dict[str, Any] = {"id": row_id, "nameKey": name_key}
        for key, value in row.items():
            if key in {"id", "nameKey", "nameEn", "nameZh", "searchKeywords"}:
                continue
            out_row[key] = value
        new_exercises.append(out_row)

        strings_entries[name_key] = {
            "extractionState": "manual",
            "localizations": {
                "en": {
                    "stringUnit": {
                        "state": "translated",
                        "value": name_en,
                    }
                },
                "zh-Hans": {
                    "stringUnit": {
                        "state": "translated",
                        "value": name_zh,
                    }
                },
            },
        }

    xcstrings = {
        "sourceLanguage": "en",
        "strings": {key: strings_entries[key] for key in sorted(strings_entries)},
        "version": "1.0",
    }

    existing_ver = str(current_catalog.get("version", "")).strip()
    effective_version = (
        str(max(int(TARGET_VERSION), int(existing_ver)))
        if existing_ver.isdigit()
        else TARGET_VERSION
    )

    v9_catalog = {
        "version": effective_version,
        "exercises": new_exercises,
    }

    v9_aliases = {
        "version": effective_version,
        "equipmentKeywords": current_aliases["equipmentKeywords"],
        "searchSynonymGroups": current_aliases["searchSynonymGroups"],
        "keywordsByPresetID": aliases_keywords,
    }

    return v9_catalog, v9_aliases, xcstrings


def render_minified_json(data: Any) -> str:
    return json.dumps(data, ensure_ascii=False, separators=(",", ":"))


def render_xcstrings_json(data: Any) -> str:
    return json.dumps(data, ensure_ascii=False, indent=2) + "\n"


def main(argv: list[str] | None = None) -> int:
    parser = argparse.ArgumentParser(description="Build VitalStride catalog v9 + Exercises.xcstrings")
    parser.add_argument(
        "--check",
        action="store_true",
        help="Verify checked-in v9 artifacts match deterministic output without writing files",
    )
    args = parser.parse_args(argv)

    current_catalog = load_json(CATALOG_PATH)
    current_aliases = load_json(ALIASES_PATH)
    existing_xcstrings = load_json(XCSTRINGS_PATH) if XCSTRINGS_PATH.exists() else None

    v9_catalog, v9_aliases, xcstrings = build_v9_artifacts(
        current_catalog,
        current_aliases,
        existing_xcstrings=existing_xcstrings,
    )

    rendered_catalog = render_minified_json(v9_catalog)
    rendered_aliases = render_minified_json(v9_aliases)
    rendered_xcstrings = render_xcstrings_json(xcstrings)

    if args.check:
        mismatches: list[str] = []
        if not CATALOG_PATH.exists() or CATALOG_PATH.read_text(encoding="utf-8") != rendered_catalog:
            mismatches.append(str(CATALOG_PATH))
        if not ALIASES_PATH.exists() or ALIASES_PATH.read_text(encoding="utf-8") != rendered_aliases:
            mismatches.append(str(ALIASES_PATH))
        if not XCSTRINGS_PATH.exists() or XCSTRINGS_PATH.read_text(encoding="utf-8") != rendered_xcstrings:
            mismatches.append(str(XCSTRINGS_PATH))
        if mismatches:
            print(f"error: v9 artifacts out of sync: {', '.join(mismatches)}", file=sys.stderr)
            return 1
        print("Catalog v9 localization artifacts verified in sync.")
        return 0

    CATALOG_PATH.write_text(rendered_catalog, encoding="utf-8")
    ALIASES_PATH.write_text(rendered_aliases, encoding="utf-8")
    XCSTRINGS_PATH.write_text(rendered_xcstrings, encoding="utf-8")

    print(
        f"Catalog v{TARGET_VERSION} localization built successfully:\n"
        f"  Exercises: {len(v9_catalog['exercises'])} unique nameKeys\n"
        f"  exercises-catalog.json: {CATALOG_PATH.stat().st_size} bytes\n"
        f"  exercises-search-aliases.json: {ALIASES_PATH.stat().st_size} bytes\n"
        f"  Exercises.xcstrings: {XCSTRINGS_PATH.stat().st_size} bytes"
    )
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
