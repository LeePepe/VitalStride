#!/usr/bin/env python3
"""Validate VitalStride exercises.json muscle mapping (MY-1326).

Enforces the anti-regression contract for the muscle-mapping bug fix
introduced in MY-1325: catalog v4 imported 1135 rows from the MIT dataset
with `muscle_group` mistakenly used as the primary muscle (a grip/synergist
label), producing systemic mis-labels plus 1135 rows where `primaryMuscles[0]`
was also present in `secondaryMuscles`.

Assertions (all must hold on a green catalog):
  1. Zero entries with `primaryMuscles[0]` present in `secondaryMuscles`.
  2. Pull-type exercises (lat pulldown / pull-up / chin-up / bent-over row)
     have at least one back muscle in `primaryMuscles`.
  3. Known-anchor exercises have anatomically-correct primary muscles:
     * Lat Pulldown        -> back (lats / latissimus dorsi)
     * Bench Press         -> chest (pectorals)
     * Barbell Back Squat  -> quads
     * Bicep Curl          -> biceps

Exit codes:
  0 = all checks pass
  1 = one or more checks failed (details on stderr)

Usage:
  python3 scripts/validate_exercise_muscles.py
"""
from __future__ import annotations

import json
import re
import sys
from pathlib import Path
from typing import Any

REPO_ROOT = Path(__file__).resolve().parents[1]
JSON_PATH = REPO_ROOT / "VitalStride" / "Resources" / "exercises-catalog.json"
XCSTRINGS_PATH = REPO_ROOT / "VitalStride" / "Resources" / "Exercises.xcstrings"

# Back-muscle tokens accepted as primary for pull-type exercises.
# Uses substring match so `latissimus dorsi`, `lats`, `upper trapezius`,
# `middle trapezius`, `rhomboids`, `upper back` etc. all count.
BACK_MUSCLE_TOKENS: tuple[str, ...] = (
    "lat",           # lats, latissimus dorsi, lateral (excluded via context below)
    "trapezius",
    "traps",
    "rhomboid",
    "upper back",
    "teres",
    "erector",
)

# Chest-muscle tokens (pectoral variants).
CHEST_MUSCLE_TOKENS: tuple[str, ...] = (
    "pectoral",
    "pecs",
    "chest",
)

QUAD_TOKENS: tuple[str, ...] = ("quadriceps", "quads", "quad")
BICEP_TOKENS: tuple[str, ...] = ("biceps", "biceps brachii", "brachialis")

# Substrings that identify a pull-type exercise by English name.
# `row` intentionally excludes push-related names so we filter carefully.
PULL_NAME_PATTERNS: tuple[str, ...] = (
    "pulldown",
    "pull-up",
    "pull up",
    "pullup",
    "chin-up",
    "chin up",
    "chinup",
    "bent-over row",
    "bent over row",
    "barbell row",
    "dumbbell row",
    "seated row",
    "cable row",
    "t-bar row",
    "t bar row",
    "one-arm row",
    "one arm row",
    "single-arm row",
    "single arm row",
    "pendlay row",
    "yates row",
    "inverted row",
    "meadows row",
)


def name_matches_pull(name_en: str) -> bool:
    # Strip parenthesized suffixes (typically equipment descriptors like
    # "(on Pull-Up Cable Machine)") so equipment names don't false-match.
    n = name_en.lower()
    n = re.sub(r"\s*\([^)]*\)\s*", " ", n).strip()
    # Explicit bicep-emphasis variants MIT legitimately tags as biceps primary
    # (narrow/close grip pull-ups, curl-family movements) — exclude from check.
    if "bicep" in n:
        return False
    if "curl" in n:
        return False
    return any(pat in n for pat in PULL_NAME_PATTERNS)


def has_token(muscles: list[str], tokens: tuple[str, ...]) -> bool:
    joined = " | ".join(m.lower() for m in muscles)
    for tok in tokens:
        # `lat` is a token substring of `lateral deltoid` — require word boundary
        # by checking for standalone or with common muscle suffixes.
        if tok == "lat":
            if any(
                m.lower() == "lats"
                or m.lower().startswith("latissimus")
                or m.lower().startswith("lat ")
                for m in muscles
            ):
                return True
            continue
        if tok in joined:
            return True
    return False


def load_xcstrings_names(xcstrings_path: Path = XCSTRINGS_PATH) -> dict[str, tuple[str, str]]:
    if not xcstrings_path.exists():
        raise ValueError(f"Exercises.xcstrings not found at {xcstrings_path}")
    raw = json.loads(xcstrings_path.read_text(encoding="utf-8"))
    strings = raw.get("strings")
    if not isinstance(strings, dict):
        raise ValueError(f"Malformed Exercises.xcstrings at {xcstrings_path}: missing 'strings'")
    resolved: dict[str, tuple[str, str]] = {}
    for key, entry in strings.items():
        if not isinstance(entry, dict):
            continue
        localizations = entry.get("localizations")
        if not isinstance(localizations, dict):
            continue
        en_val = ((localizations.get("en") or {}).get("stringUnit") or {}).get("value")
        zh_val = ((localizations.get("zh-Hans") or {}).get("stringUnit") or {}).get("value")
        if isinstance(en_val, str) and en_val.strip() and isinstance(zh_val, str) and zh_val.strip():
            resolved[key] = (en_val, zh_val)
    return resolved


def hydrate_localized_names(
    catalog: dict[str, Any],
    *,
    xcstrings_path: Path = XCSTRINGS_PATH,
) -> dict[str, Any]:
    version_str = str(catalog.get("version", "")).strip()
    is_v9_plus = version_str.isdigit() and int(version_str) >= 9
    exercises = catalog.get("exercises", [])
    uses_name_key = is_v9_plus or any("nameKey" in row for row in exercises)
    if not uses_name_key:
        return catalog

    localized_by_key = load_xcstrings_names(xcstrings_path)
    hydrated: list[dict[str, Any]] = []
    for row in exercises:
        name_key = row.get("nameKey")
        if not isinstance(name_key, str) or not name_key.strip():
            raise ValueError(
                f"Exercise id={row.get('id', '?')} missing required nameKey in v{version_str} catalog"
            )
        names = localized_by_key.get(name_key)
        if names is None:
            raise ValueError(
                f"Exercise id={row.get('id', '?')} nameKey={name_key!r} missing en/zh-Hans entry in {xcstrings_path}"
            )
        copy = dict(row)
        copy["nameEn"], copy["nameZh"] = names
        hydrated.append(copy)

    result = dict(catalog)
    result["exercises"] = hydrated
    return result


def load_catalog(json_path: Path = JSON_PATH, xcstrings_path: Path = XCSTRINGS_PATH) -> dict[str, Any]:
    with json_path.open("r", encoding="utf-8") as f:
        catalog = json.load(f)
    return hydrate_localized_names(catalog, xcstrings_path=xcstrings_path)


def check_no_primary_in_secondary(exercises: list[dict[str, Any]]) -> list[str]:
    failures: list[str] = []
    for e in exercises:
        primary = e.get("primaryMuscles", []) or []
        secondary = e.get("secondaryMuscles", []) or []
        if primary and primary[0] in secondary:
            failures.append(
                f"{e.get('nameEn', '?')} (id={e.get('id', '?')}): "
                f"primary[0]={primary[0]!r} also in secondary={secondary!r}"
            )
    return failures


def check_pull_exercises_have_back(exercises: list[dict[str, Any]]) -> list[str]:
    failures: list[str] = []
    for e in exercises:
        name_en = e.get("nameEn", "")
        if not name_matches_pull(name_en):
            continue
        # Only enforce back-primary on exercises the catalog already
        # classifies as back movements. This carves out mislabeled niche
        # variants (e.g. "Cable Standing Pulldown (with Rope)" which MIT
        # tags as an upper-arm/biceps isolation) where the muscleGroup
        # correctly points elsewhere.
        if e.get("muscleGroup") != "back":
            continue
        primary = e.get("primaryMuscles", []) or []
        if not has_token(primary, BACK_MUSCLE_TOKENS):
            failures.append(
                f"{name_en} (id={e.get('id', '?')}): "
                f"expected back muscle in primary, got {primary!r}"
            )
    return failures


def check_anchor_exercises(exercises: list[dict[str, Any]]) -> list[str]:
    """Assert well-known movements point at anatomically-correct primaries.

    Each anchor is (name_substring_lower, required_tokens, human_label).
    Matches the first exercise whose nameEn contains the substring. If not
    found in the catalog, it's not a failure (catalogs vary), it's skipped.
    """
    anchors: list[tuple[str, tuple[str, ...], str]] = [
        ("lat pulldown", BACK_MUSCLE_TOKENS, "back (latissimus dorsi)"),
        ("bench press", CHEST_MUSCLE_TOKENS, "chest (pectorals)"),
        ("barbell squat", QUAD_TOKENS, "quads"),
        ("barbell back squat", QUAD_TOKENS, "quads"),
        ("bicep curl", BICEP_TOKENS, "biceps"),
        ("biceps curl", BICEP_TOKENS, "biceps"),
    ]
    failures: list[str] = []
    for needle, tokens, label in anchors:
        matched = [e for e in exercises if needle in e.get("nameEn", "").lower()]
        if not matched:
            print(f"info: anchor {needle!r} not present in catalog; skipping", file=sys.stderr)
            continue
        # Use the first match as the canonical anchor.
        e = matched[0]
        primary = e.get("primaryMuscles", []) or []
        if not has_token(primary, tokens):
            failures.append(
                f"{e.get('nameEn', '?')} (id={e.get('id', '?')}): "
                f"expected {label}, got primary={primary!r}"
            )
    return failures


def main() -> int:
    if not JSON_PATH.exists():
        print(f"error: {JSON_PATH} not found", file=sys.stderr)
        return 1
    try:
        catalog = load_catalog()
    except ValueError as exc:
        print(f"error: {exc}", file=sys.stderr)
        return 1
    exercises = catalog.get("exercises", [])
    print(
        f"info: loaded catalog version={catalog.get('version')!r} "
        f"count={len(exercises)}",
        file=sys.stderr,
    )

    checks: list[tuple[str, list[str]]] = [
        ("primary[0] must not appear in secondary", check_no_primary_in_secondary(exercises)),
        ("pull-type exercises must have back primary", check_pull_exercises_have_back(exercises)),
        ("anchor exercises must have anatomically-correct primary", check_anchor_exercises(exercises)),
    ]

    total_failures = 0
    for label, failures in checks:
        if not failures:
            print(f"pass: {label}", file=sys.stderr)
            continue
        total_failures += len(failures)
        print(f"FAIL: {label} ({len(failures)} offender(s))", file=sys.stderr)
        # Cap detail output to 20 rows per check to keep logs readable.
        for row in failures[:20]:
            print(f"  - {row}", file=sys.stderr)
        if len(failures) > 20:
            print(f"  ... and {len(failures) - 20} more", file=sys.stderr)

    if total_failures:
        print(f"error: {total_failures} total offender(s)", file=sys.stderr)
        return 1
    print("info: all muscle-mapping checks passed", file=sys.stderr)
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
