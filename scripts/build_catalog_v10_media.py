#!/usr/bin/env python3
"""Build & verify VitalStride exercise catalog v10 with zero-mismatch HEIC + animated WebP.

Responsibilities:
  1. Read localized catalog (`exercises-catalog.json` v9/v10), `Exercises.xcstrings`,
     `exercises-search-aliases.json`, `docs/data/exercises-source-data.json`, and
     pinned upstream dataset (`scripts/exercises_dataset_provenance.json`).
  2. Preserve all 340 preset UUIDs, `nameKey`s, muscles, default weights, legacyNames,
     and `source` without touching `Packages/VitalModels`.
  3. Apply the 45-item media audit cleanup (17 exact upstream replacements + 28 nulled
     `mediaKey` fallbacks) and 4 P2 `equipment` enum corrections from
     `scripts/build_catalog_v8_media.py`.
  4. Sync `VitalStride/Resources/ExerciseMedia/<mediaKey>.heic` (180x180 static first
     frames, zero orphans) and `VitalStride/Resources/ExerciseMediaAnimated/<mediaKey>.webp`
     (180x180 lightweight looping WebP animations transcoded from pinned upstream GIFs,
     coalescing consecutive identical frames, zero orphans, total <= 12 MB).
  5. Write minified v10 `exercises-catalog.json`, `exercises-search-aliases.json`, and
     `docs/data/exercise-media-mapping.json`, or run `--check` offline verification.

Usage:
    python3 scripts/build_catalog_v10_media.py --source /tmp/exercise-image-audit/upstream_exercises.json
    python3 scripts/build_catalog_v10_media.py --check
"""
from __future__ import annotations

import argparse
import concurrent.futures
import hashlib
import importlib.util
import io
import json
import re
import struct
import sys
import urllib.request
from pathlib import Path
from typing import Any


REPO_ROOT = Path(__file__).resolve().parents[1]
CATALOG_PATH = REPO_ROOT / "VitalStride" / "Resources" / "exercises-catalog.json"
ALIASES_PATH = REPO_ROOT / "VitalStride" / "Resources" / "exercises-search-aliases.json"
XCSTRINGS_PATH = REPO_ROOT / "VitalStride" / "Resources" / "Exercises.xcstrings"
MEDIA_DIR = REPO_ROOT / "VitalStride" / "Resources" / "ExerciseMedia"
ANIMATED_MEDIA_DIR = REPO_ROOT / "VitalStride" / "Resources" / "ExerciseMediaAnimated"
SOURCE_DATA_PATH = REPO_ROOT / "docs" / "data" / "exercises-source-data.json"
RECONCILIATION_PATH = REPO_ROOT / "docs" / "data" / "exercise-catalog-reconciliation.json"
PROVENANCE_PATH = REPO_ROOT / "scripts" / "exercises_dataset_provenance.json"
MAPPING_AUDIT_PATH = REPO_ROOT / "docs" / "data" / "exercise-media-mapping.json"

TARGET_VERSION = "10"
EXPECTED_EXERCISE_COUNT = 340
THUMBNAIL_DIMENSIONS = (180, 180)
DEFAULT_WEBP_QUALITY = 75
MAX_ANIMATED_TOTAL_BYTES = 12 * 1024 * 1024
MIN_FRAME_DURATION_MS = 80
EXPECTED_UPSTREAM_DATASET_COMMIT = "7455efae41b330c265e7cd4b78dfa848e7ce5ebd"
EXPECTED_UPSTREAM_DATASET_SHA256 = "656634224b8977b99a6d765470ee123260d4979715eaa4e7c0b7c8bb0d79f93d"
EXPECTED_UPSTREAM_NAMES_SHA256 = "8193ed6cfaa0d21194ccde9a70fd6dcf6e7814cdf449ccf9e4f98b231a666048"


def _load_script_module(name: str, filename: str) -> Any:
    path = REPO_ROOT / "scripts" / filename
    spec = importlib.util.spec_from_file_location(name, path)
    if spec is None or spec.loader is None:
        raise RuntimeError(f"Cannot load script module {path}")
    mod = importlib.util.module_from_spec(spec)
    spec.loader.exec_module(mod)
    return mod


_v8 = _load_script_module("build_catalog_v8_media", "build_catalog_v8_media.py")
_v9 = _load_script_module("build_catalog_v9_localization", "build_catalog_v9_localization.py")

UPSTREAM_SOURCE: str = _v8.UPSTREAM_SOURCE
VITALSTRIDE_SOURCE: str = _v8.VITALSTRIDE_SOURCE
VITALSTRIDE_CURATED_MAP: dict[str, tuple[str, str, str]] = _v8.VITALSTRIDE_CURATED_MAP
UPSTREAM_NULL_MEDIA_IDS: set[str] = _v8.UPSTREAM_NULL_MEDIA_IDS
VITALSTRIDE_EQUIPMENT_OVERRIDES: dict[str, str] = _v8.VITALSTRIDE_EQUIPMENT_OVERRIDES
OPTIONAL_NULL_OMIT_KEYS: tuple[str, ...] = ("mediaKey", "legacyNames", "searchKeywords")


def load_json(path: Path) -> Any:
    return json.loads(path.read_text(encoding="utf-8"))


def render_minified_json(data: Any) -> str:
    return json.dumps(data, ensure_ascii=False, separators=(",", ":"))


def clean_upstream_name(name: str) -> str:
    """Repair known 4-row upstream mojibake ('в°' -> '°') identically to exercises-source-data.json."""
    return name.replace("в°", "°")


def normalize_upstream_name_for_rationale(name: str) -> str:
    """Case- and outer-whitespace-only normalization; preserves exact punctuation and internal spacing."""
    return clean_upstream_name(name).strip().lower()


def compute_upstream_names_sha256(names_by_id: dict[str, str]) -> str:
    canonical = json.dumps(names_by_id, ensure_ascii=False, sort_keys=True, separators=(",", ":")).encode("utf-8")
    return hashlib.sha256(canonical).hexdigest()


def _normalize_alnum_tokens(name: str) -> str:
    return re.sub(r"\s+", " ", re.sub(r"[^a-z0-9]+", " ", clean_upstream_name(name).lower())).strip()


def load_authoritative_upstream_names(
    *,
    source_data_path: Path = SOURCE_DATA_PATH,
    provenance_path: Path = PROVENANCE_PATH,
    reconciliation_path: Path = RECONCILIATION_PATH,
) -> dict[str, str]:
    """Resolve authoritative upstream exerciseId -> name from checked-in locked repository sources.

    Cross-verifies:
      1. `docs/data/exercises-source-data.json` (82 upstream-backed catalog rows with exact `id` & `name`),
      2. `scripts/exercises_dataset_provenance.json` (`upstreamNamesById` across all 1,324 pinned rows), and
      3. `docs/data/exercise-catalog-reconciliation.json` (all 1,324 `sourceId -> normalizedName` entries).
    """
    source_data = load_json(source_data_path)
    provenance = load_json(provenance_path)
    reconciliation = load_json(reconciliation_path)

    if provenance.get("commit") != EXPECTED_UPSTREAM_DATASET_COMMIT:
        raise ValueError(
            f"Provenance commit mismatch: expected {EXPECTED_UPSTREAM_DATASET_COMMIT!r}, got {provenance.get('commit')!r}"
        )
    if provenance.get("sha256") != EXPECTED_UPSTREAM_DATASET_SHA256:
        raise ValueError(
            f"Provenance dataset sha256 mismatch: expected {EXPECTED_UPSTREAM_DATASET_SHA256!r}, got {provenance.get('sha256')!r}"
        )

    raw_names_by_id = provenance.get("upstreamNamesById")
    expected_count = provenance.get("upstreamRowCount")
    if not isinstance(raw_names_by_id, dict) or len(raw_names_by_id) != expected_count:
        raise ValueError(
            f"Provenance upstreamNamesById missing or count mismatch: expected {expected_count}"
        )

    authoritative: dict[str, str] = {}
    for ex_id, ex_name in raw_names_by_id.items():
        if not isinstance(ex_id, str) or not isinstance(ex_name, str) or not ex_name.strip():
            raise ValueError(f"Malformed provenance upstreamNamesById entry: {ex_id!r} -> {ex_name!r}")
        cleaned = clean_upstream_name(ex_name)
        if cleaned != ex_name:
            raise ValueError(f"Uncleaned mojibake in provenance upstreamNamesById for {ex_id!r}: {ex_name!r}")
        authoritative[ex_id] = cleaned

    manifest_names_sha = provenance.get("upstreamNamesSha256")
    computed_names_sha = compute_upstream_names_sha256(authoritative)
    if manifest_names_sha != EXPECTED_UPSTREAM_NAMES_SHA256 or computed_names_sha != EXPECTED_UPSTREAM_NAMES_SHA256:
        raise ValueError(
            "Provenance upstreamNamesById SHA-256 integrity check failed: "
            f"manifest={manifest_names_sha!r}, computed={computed_names_sha!r}, "
            f"expected={EXPECTED_UPSTREAM_NAMES_SHA256!r}"
        )

    rec_prov = reconciliation.get("provenance", {})
    if rec_prov.get("commit") != provenance.get("commit") or rec_prov.get("sha256") != provenance.get("sha256"):
        raise ValueError("Reconciliation provenance commit/sha256 out of sync with provenance manifest")

    rec_seen: dict[str, str] = {}
    for section in ("matchedByExistingUUID", "matchedByOriginalName", "newUpstream"):
        for row in reconciliation.get(section, []):
            src_id = row.get("sourceId")
            norm_name = row.get("normalizedName")
            if not isinstance(src_id, str) or not isinstance(norm_name, str):
                raise ValueError(f"Malformed reconciliation entry in {section}: {row!r}")
            rec_seen[src_id] = norm_name

    if set(rec_seen.keys()) != set(authoritative.keys()):
        raise ValueError("Mismatch between reconciliation sourceIds and provenance upstreamNamesById")
    for src_id, norm_name in rec_seen.items():
        if _normalize_alnum_tokens(authoritative[src_id]) != norm_name:
            raise ValueError(
                f"Authoritative name mismatch against reconciliation for {src_id}: "
                f"{authoritative[src_id]!r} vs {norm_name!r}"
            )

    if not isinstance(source_data, dict) or not source_data:
        raise ValueError("docs/data/exercises-source-data.json must be a non-empty JSON object")
    for catalog_id, row in source_data.items():
        if not isinstance(row, dict):
            raise ValueError(f"Malformed source-data entry for {catalog_id!r}")
        src_id = row.get("id")
        src_name = row.get("name")
        if not isinstance(src_id, str) or not isinstance(src_name, str) or not src_name.strip():
            raise ValueError(f"Missing id/name in exercises-source-data.json for {catalog_id!r}")
        cleaned_sd_name = clean_upstream_name(src_name)
        if authoritative.get(src_id) != cleaned_sd_name:
            raise ValueError(
                f"exercises-source-data.json name mismatch for {src_id}: "
                f"{cleaned_sd_name!r} vs {authoritative.get(src_id)!r}"
            )
        authoritative[src_id] = cleaned_sd_name

    return authoritative


def validate_rationale_matches_upstream(
    exercise_name: str,
    match_class: str,
    rationale: str,
    upstream_name: str,
) -> None:
    if match_class not in ("A", "B"):
        raise ValueError(f"Unexpected match_class {match_class!r} for {exercise_name!r}")
    expected_prefix = "Exact match: " if match_class == "A" else "Close variant: "
    if not rationale.startswith(expected_prefix):
        raise ValueError(
            f"Rationale for {exercise_name!r} (class {match_class}) must start with "
            f"{expected_prefix!r}, got {rationale!r}"
        )
    rationale_body = rationale[len(expected_prefix) :]
    normalized_up = normalize_upstream_name_for_rationale(upstream_name)
    normalized_rat = normalize_upstream_name_for_rationale(rationale_body)
    if not normalized_up or normalized_rat != normalized_up:
        raise ValueError(
            f"Rationale for {exercise_name!r} contradicts upstream name {upstream_name!r}: "
            f"expected '{expected_prefix}{upstream_name}', got {rationale!r}"
        )


def gif_rel_from_upstream(row: dict[str, Any], expected_media_key: str) -> str:
    gif_rel = row.get("gif_url", "")
    if not gif_rel.startswith("videos/") or not gif_rel.endswith(".gif"):
        raise ValueError(f"Unexpected upstream gif_url for {row.get('id')}: {gif_rel!r}")
    if Path(gif_rel).stem != expected_media_key:
        raise ValueError(
            f"Mismatched image/gif stem for {row.get('id')}: {expected_media_key!r} vs {gif_rel!r}"
        )
    return gif_rel


def build_v10_catalog(
    current_catalog: dict[str, Any],
    current_aliases: dict[str, Any],
    xcstrings: dict[str, Any],
    source_data_by_id: dict[str, Any],
    upstream_rows: list[dict[str, Any]],
    provenance: dict[str, Any],
) -> tuple[dict[str, Any], dict[str, Any], dict[str, Any], dict[str, tuple[str, str]]]:
    exercises = current_catalog.get("exercises")
    if not isinstance(exercises, list) or len(exercises) != EXPECTED_EXERCISE_COUNT:
        raise ValueError(f"Expected {EXPECTED_EXERCISE_COUNT} exercises, found {len(exercises)!r}")

    localized_names = _v9.extract_xcstrings_names(xcstrings)
    upstream_by_id = {row["id"]: row for row in upstream_rows}
    expected_prov_names = provenance.get("upstreamNamesById")
    if isinstance(expected_prov_names, dict):
        actual_clean_names = {row["id"]: clean_upstream_name(row["name"]) for row in upstream_rows}
        if (
            actual_clean_names != expected_prov_names
            or compute_upstream_names_sha256(actual_clean_names) != EXPECTED_UPSTREAM_NAMES_SHA256
        ):
            raise ValueError("Pinned upstream snapshot names out of sync with provenance upstreamNamesById")

    vital_names: set[str] = set()
    for row in exercises:
        if row.get("source") == VITALSTRIDE_SOURCE:
            loc = localized_names.get(row["nameKey"])
            if loc is None:
                raise ValueError(f"Missing Exercises.xcstrings entry for {row['nameKey']!r}")
            vital_names.add(loc["en"])

    unknown_curated = sorted(set(VITALSTRIDE_CURATED_MAP) - vital_names)
    if unknown_curated:
        raise ValueError(f"Curated mapping references unknown vitalstride exercises: {unknown_curated}")

    new_exercises: list[dict[str, Any]] = []
    media_sources: dict[str, tuple[str, str]] = {}
    audit_entries: list[dict[str, Any]] = []
    counts = {"upstreamCovered": 0, "upstreamNulled": 0, "classA": 0, "classB": 0, "classC": 0}

    for row in exercises:
        row_id = row["id"]
        name_key = row["nameKey"]
        loc = localized_names.get(name_key)
        if loc is None:
            raise ValueError(f"Missing localized strings for {name_key!r}")
        name_en = loc["en"]
        name_zh = loc["zh-Hans"]

        out_row: dict[str, Any] = {
            k: v
            for k, v in row.items()
            if k not in OPTIONAL_NULL_OMIT_KEYS or v is not None
        }
        out_row.pop("nameEn", None)
        out_row.pop("nameZh", None)
        out_row.pop("searchKeywords", None)

        if row_id in VITALSTRIDE_EQUIPMENT_OVERRIDES:
            out_row["equipment"] = VITALSTRIDE_EQUIPMENT_OVERRIDES[row_id]

        source = row.get("source")
        if source == UPSTREAM_SOURCE:
            sd = source_data_by_id.get(row_id)
            if sd is None:
                raise ValueError(f"Missing source_data for upstream exercise {row_id}")
            up_row = upstream_by_id.get(sd["id"])
            if up_row is None:
                raise ValueError(f"Upstream id {sd['id']} not found in pinned dataset")
            if row_id in UPSTREAM_NULL_MEDIA_IDS:
                out_row.pop("mediaKey", None)
                counts["upstreamNulled"] += 1
            else:
                media_key = _v8.media_key_from_upstream(up_row)
                gif_rel = gif_rel_from_upstream(up_row, media_key)
                out_row["mediaKey"] = media_key
                media_sources[media_key] = (up_row["image"], gif_rel)
                counts["upstreamCovered"] += 1
        elif source == VITALSTRIDE_SOURCE:
            hydration_probe = {**out_row, "nameEn": name_en, "nameZh": name_zh}
            match = VITALSTRIDE_CURATED_MAP.get(name_en)
            if match is not None:
                up_id, match_class, rationale = match
                up_row = upstream_by_id.get(up_id)
                if up_row is None:
                    raise ValueError(f"Unknown upstream id {up_id} for {name_en}")
                _v8.validate_anatomy_compatibility(hydration_probe, up_row)
                cleaned_up_name = clean_upstream_name(up_row["name"])
                validate_rationale_matches_upstream(name_en, match_class, rationale, cleaned_up_name)
                media_key = _v8.media_key_from_upstream(up_row)
                gif_rel = gif_rel_from_upstream(up_row, media_key)
                out_row["mediaKey"] = media_key
                media_sources[media_key] = (up_row["image"], gif_rel)
                counts[f"class{match_class}"] += 1
                audit_entries.append(
                    {
                        "id": row_id,
                        "nameEn": name_en,
                        "nameZh": name_zh,
                        "muscleGroup": out_row["muscleGroup"],
                        "equipment": out_row["equipment"],
                        "matchClass": match_class,
                        "upstreamId": up_id,
                        "upstreamName": cleaned_up_name,
                        "upstreamEquipment": up_row["equipment"],
                        "upstreamBodyPart": up_row["body_part"],
                        "upstreamTarget": up_row["target"],
                        "mediaKey": media_key,
                        "rationale": rationale,
                    }
                )
            else:
                out_row.pop("mediaKey", None)
                counts["classC"] += 1
                audit_entries.append(
                    {
                        "id": row_id,
                        "nameEn": name_en,
                        "nameZh": name_zh,
                        "muscleGroup": out_row["muscleGroup"],
                        "equipment": out_row["equipment"],
                        "matchClass": "C",
                        "upstreamId": None,
                        "mediaKey": None,
                        "rationale": "No reliable upstream equivalent",
                    }
                )
        else:
            raise ValueError(f"Unexpected source {source!r} for {row_id}")

        ordered_row: dict[str, Any] = {"id": row_id, "nameKey": name_key}
        for key in (
            "muscleGroup",
            "equipment",
            "primaryMuscles",
            "secondaryMuscles",
            "defaultWeightLow",
            "defaultWeightMid",
            "defaultWeightHigh",
            "mediaKey",
            "legacyNames",
            "source",
        ):
            if key in out_row:
                ordered_row[key] = out_row[key]
        for key, value in out_row.items():
            if key not in ordered_row:
                ordered_row[key] = value
        new_exercises.append(ordered_row)

    v10_catalog = {
        "version": TARGET_VERSION,
        "exercises": new_exercises,
    }
    v10_aliases = {
        "version": TARGET_VERSION,
        "equipmentKeywords": current_aliases["equipmentKeywords"],
        "searchSynonymGroups": current_aliases["searchSynonymGroups"],
        "keywordsByPresetID": current_aliases["keywordsByPresetID"],
    }

    covered = counts["upstreamCovered"] + counts["classA"] + counts["classB"]
    audit_report = {
        "catalogVersion": TARGET_VERSION,
        "upstreamCommit": provenance["commit"],
        "upstreamSha256": provenance["sha256"],
        "summary": {
            "totalExercises": len(new_exercises),
            "coveredExercises": covered,
            "fallbackExercises": len(new_exercises) - covered,
            "coverageRate": round(covered / len(new_exercises), 4),
            "upstreamCoveredCount": counts["upstreamCovered"],
            "upstreamNulledCount": counts["upstreamNulled"],
            "classACount": counts["classA"],
            "classBCount": counts["classB"],
            "classCCount": counts["classC"],
            "uniqueMediaKeys": len(media_sources),
        },
        "upstreamNulledIds": sorted(UPSTREAM_NULL_MEDIA_IDS),
        "equipmentOverrides": dict(sorted(VITALSTRIDE_EQUIPMENT_OVERRIDES.items())),
        "vitalstrideMappings": audit_entries,
    }
    return v10_catalog, v10_aliases, audit_report, media_sources


def transcode_gif_bytes_to_webp(gif_bytes: bytes, *, quality: int) -> bytes:
    try:
        from PIL import Image, ImageChops, ImageSequence
    except ImportError as exc:
        raise RuntimeError(
            "Pillow (PIL) is required only when transcoding GIFs to animated WebP; "
            "install Pillow or use --check / --skip-download."
        ) from exc

    with Image.open(io.BytesIO(gif_bytes)) as gif_img:
        frames: list[Image.Image] = []
        durations: list[int] = []

        for raw_frame in ImageSequence.Iterator(gif_img):
            rgb = raw_frame.convert("RGB")
            if rgb.size != THUMBNAIL_DIMENSIONS:
                rgb = rgb.resize(THUMBNAIL_DIMENSIONS, Image.Resampling.LANCZOS)
            raw_duration = int(raw_frame.info.get("duration") or gif_img.info.get("duration") or 120)
            duration_ms = max(MIN_FRAME_DURATION_MS, raw_duration)

            if frames and ImageChops.difference(frames[-1], rgb).getbbox() is None:
                durations[-1] += duration_ms
            else:
                frames.append(rgb)
                durations.append(duration_ms)

        if not frames:
            raise ValueError("Decoded 0 frames from upstream GIF")
        if len(frames) == 1:
            # Ensure looping multi-frame container semantics even for degenerate 2-identical-frame sources.
            half = max(MIN_FRAME_DURATION_MS, durations[0] // 2)
            frames = [frames[0], frames[0].copy()]
            durations = [half, half]

        out_buf = io.BytesIO()
        frames[0].save(
            out_buf,
            format="WEBP",
            save_all=True,
            append_images=frames[1:],
            duration=durations,
            loop=0,
            quality=quality,
            method=6,
        )
        return out_buf.getvalue()


def download_and_convert_webp_one(
    commit: str,
    media_key: str,
    gif_rel: str,
    animated_dir: Path,
    *,
    quality: int,
    force_rebuild: bool = False,
) -> tuple[str, int]:
    webp_path = animated_dir / f"{media_key}.webp"
    if not force_rebuild and webp_path.exists() and webp_path.stat().st_size > 0:
        return media_key, webp_path.stat().st_size

    url = f"https://raw.githubusercontent.com/hasaneyldrm/exercises-dataset/{commit}/{gif_rel}"
    req = urllib.request.Request(url, headers={"User-Agent": "VitalStride-media-v10/1.0"})
    with urllib.request.urlopen(req, timeout=60) as resp:
        gif_bytes = resp.read()
    if len(gif_bytes) < 500:
        raise ValueError(f"Downloaded GIF too small for {media_key}: {len(gif_bytes)} bytes")

    webp_bytes = transcode_gif_bytes_to_webp(gif_bytes, quality=quality)
    webp_path.write_bytes(webp_bytes)
    return media_key, len(webp_bytes)


def inspect_animated_webp(path: Path) -> tuple[tuple[int, int], int]:
    return inspect_animated_webp_bytes(path.read_bytes(), label=path.name)


def _validate_anmf_subchunks(payload: bytes, *, label: str) -> None:
    if len(payload) <= 16:
        raise ValueError(f"{label}: ANMF chunk missing image bitstream sub-chunk ({len(payload)} bytes)")

    sub_offset = 16
    image_bitstream_chunks = 0
    while sub_offset < len(payload):
        if sub_offset + 8 > len(payload):
            raise ValueError(f"{label}: truncated ANMF sub-chunk header at offset {sub_offset}")
        sub_fourcc = payload[sub_offset : sub_offset + 4]
        (sub_size,) = struct.unpack_from("<I", payload, sub_offset + 4)
        sub_payload_start = sub_offset + 8
        sub_payload_end = sub_payload_start + sub_size
        if sub_payload_end > len(payload):
            raise ValueError(
                f"{label}: truncated ANMF sub-chunk {sub_fourcc!r} ({sub_payload_end} > {len(payload)})"
            )
        sub_payload = payload[sub_payload_start:sub_payload_end]
        if sub_fourcc == b"VP8L":
            if len(sub_payload) < 5 or sub_payload[0] != 0x2F:
                raise ValueError(
                    f"{label}: invalid VP8L lossless bitstream header in ANMF (size={len(sub_payload)})"
                )
            image_bitstream_chunks += 1
        elif sub_fourcc == b"VP8 ":
            if (
                len(sub_payload) < 10
                or (sub_payload[0] & 0x01) != 0
                or sub_payload[3:6] != b"\x9d\x01\x2a"
            ):
                raise ValueError(
                    f"{label}: invalid VP8 keyframe bitstream header in ANMF (size={len(sub_payload)})"
                )
            image_bitstream_chunks += 1
        padded_end = sub_payload_end + (sub_size & 1)
        if padded_end > len(payload):
            raise ValueError(f"{label}: missing RIFF pad byte in ANMF sub-chunk {sub_fourcc!r}")
        sub_offset = padded_end

    if image_bitstream_chunks != 1:
        raise ValueError(
            f"{label}: expected 1 VP8/VP8L image sub-chunk in ANMF, found {image_bitstream_chunks}"
        )


def inspect_animated_webp_bytes(data: bytes, *, label: str = "<webp>") -> tuple[tuple[int, int], int]:
    """Pure-stdlib RIFF/WEBP container validator (zero Pillow dependency).

    Verifies exact RIFF/WEBP header & payload length, VP8X animation bit + canvas
    dimensions, ANIM infinite-loop header (loop_count == 0), and >=2 well-formed
    ANMF animation frames with positive geometry and duration.
    """
    if len(data) < 30:
        raise ValueError(f"{label}: WebP file too small ({len(data)} bytes)")
    if data[0:4] != b"RIFF" or data[8:12] != b"WEBP":
        raise ValueError(f"{label}: invalid RIFF/WEBP magic header")
    (riff_size,) = struct.unpack_from("<I", data, 4)
    if riff_size + 8 != len(data):
        raise ValueError(f"{label}: RIFF size mismatch ({riff_size + 8} vs {len(data)} bytes)")

    offset = 12
    canvas_size: tuple[int, int] | None = None
    has_animation_flag = False
    loop_count: int | None = None
    frame_count = 0

    while offset < len(data):
        if offset + 8 > len(data):
            raise ValueError(f"{label}: truncated RIFF chunk header at offset {offset}")
        fourcc = data[offset : offset + 4]
        (chunk_size,) = struct.unpack_from("<I", data, offset + 4)
        payload_start = offset + 8
        payload_end = payload_start + chunk_size
        if payload_end > len(data):
            raise ValueError(f"{label}: truncated chunk {fourcc!r} ({payload_end} > {len(data)})")
        payload = data[payload_start:payload_end]

        if fourcc == b"VP8X":
            if chunk_size != 10:
                raise ValueError(f"{label}: invalid VP8X chunk size {chunk_size}")
            flags = payload[0]
            has_animation_flag = bool(flags & 0x02)
            width = 1 + int.from_bytes(payload[4:7], "little")
            height = 1 + int.from_bytes(payload[7:10], "little")
            canvas_size = (width, height)
        elif fourcc == b"ANIM":
            if chunk_size != 6:
                raise ValueError(f"{label}: invalid ANIM chunk size {chunk_size}")
            (loop_count,) = struct.unpack_from("<H", payload, 4)
        elif fourcc == b"ANMF":
            if chunk_size <= 16:
                raise ValueError(f"{label}: invalid ANMF chunk size {chunk_size}")
            frame_x = 2 * int.from_bytes(payload[0:3], "little")
            frame_y = 2 * int.from_bytes(payload[3:6], "little")
            frame_w = 1 + int.from_bytes(payload[6:9], "little")
            frame_h = 1 + int.from_bytes(payload[9:12], "little")
            duration_ms = int.from_bytes(payload[12:15], "little")
            if frame_w <= 0 or frame_h <= 0 or duration_ms <= 0:
                raise ValueError(f"{label}: invalid ANMF geometry/duration")
            if canvas_size is not None and (
                frame_x + frame_w > canvas_size[0] or frame_y + frame_h > canvas_size[1]
            ):
                raise ValueError(f"{label}: ANMF frame exceeds canvas {canvas_size}")
            _validate_anmf_subchunks(payload, label=label)
            frame_count += 1

        offset = payload_end + (chunk_size & 1)

    if canvas_size is None or not has_animation_flag or loop_count is None:
        raise ValueError(f"{label}: missing animated WebP VP8X/ANIM chunks")
    if loop_count != 0:
        raise ValueError(f"{label}: expected infinite loop (0), got {loop_count}")
    return canvas_size, frame_count


def sync_animated_directory(
    commit: str,
    media_sources: dict[str, tuple[str, str]],
    *,
    skip_download: bool = False,
    quality: int = DEFAULT_WEBP_QUALITY,
    force_rebuild: bool = False,
) -> dict[str, Any]:
    ANIMATED_MEDIA_DIR.mkdir(parents=True, exist_ok=True)
    expected_files = {f"{key}.webp" for key in media_sources}

    for existing in list(ANIMATED_MEDIA_DIR.iterdir()):
        if existing.name not in expected_files:
            existing.unlink()

    if not skip_download:
        with concurrent.futures.ThreadPoolExecutor(max_workers=12) as pool:
            futures = [
                pool.submit(
                    download_and_convert_webp_one,
                    commit,
                    key,
                    gif_rel,
                    ANIMATED_MEDIA_DIR,
                    quality=quality,
                    force_rebuild=force_rebuild,
                )
                for key, (_img_rel, gif_rel) in sorted(media_sources.items())
            ]
            for fut in concurrent.futures.as_completed(futures):
                fut.result()

    return verify_animated_directory(set(media_sources.keys()))


def verify_static_directory(expected_keys: set[str]) -> dict[str, Any]:
    if not MEDIA_DIR.is_dir():
        raise RuntimeError(f"Missing static media directory: {MEDIA_DIR}")
    expected_files = {f"{k}.heic" for k in expected_keys}
    actual_entries = {p.name for p in MEDIA_DIR.iterdir()}
    non_files = sorted(p.name for p in MEDIA_DIR.iterdir() if not p.is_file())
    if non_files:
        raise RuntimeError(f"Unexpected non-file entries in ExerciseMedia: {non_files}")
    actual_files = actual_entries
    if actual_files != expected_files:
        raise RuntimeError(
            f"Static ExerciseMedia mismatch: extra={sorted(actual_files - expected_files)}, "
            f"missing={sorted(expected_files - actual_files)}"
        )
    total_bytes = 0
    bad_dims: list[str] = []
    for key in sorted(expected_keys):
        p = MEDIA_DIR / f"{key}.heic"
        size = p.stat().st_size
        if size <= 0:
            raise RuntimeError(f"Empty HEIC file: {p}")
        total_bytes += size
        dims = _v8.verify_heic_dimensions(p)
        if dims != THUMBNAIL_DIMENSIONS:
            bad_dims.append(f"{key}:{dims}")
    if bad_dims:
        raise RuntimeError(f"Unexpected HEIC dimensions: {bad_dims[:5]}")
    return {"fileCount": len(actual_files), "totalBytes": total_bytes}


def verify_animated_directory(expected_keys: set[str]) -> dict[str, Any]:
    if not ANIMATED_MEDIA_DIR.is_dir():
        raise RuntimeError(f"Missing animated media directory: {ANIMATED_MEDIA_DIR}")
    expected_files = {f"{k}.webp" for k in expected_keys}
    actual_entries = {p.name for p in ANIMATED_MEDIA_DIR.iterdir()}
    non_files = sorted(p.name for p in ANIMATED_MEDIA_DIR.iterdir() if not p.is_file())
    if non_files:
        raise RuntimeError(f"Unexpected non-file entries in ExerciseMediaAnimated: {non_files}")
    actual_files = actual_entries
    if actual_files != expected_files:
        raise RuntimeError(
            f"Animated ExerciseMediaAnimated mismatch: extra={sorted(actual_files - expected_files)}, "
            f"missing={sorted(expected_files - actual_files)}"
        )
    total_bytes = 0
    bad_dims: list[str] = []
    non_animated: list[str] = []
    for key in sorted(expected_keys):
        p = ANIMATED_MEDIA_DIR / f"{key}.webp"
        size = p.stat().st_size
        if size <= 0:
            raise RuntimeError(f"Empty WebP file: {p}")
        total_bytes += size
        dims, n_frames = inspect_animated_webp(p)
        if dims != THUMBNAIL_DIMENSIONS:
            bad_dims.append(f"{key}:{dims}")
        if n_frames < 2:
            non_animated.append(f"{key}:{n_frames}")
    if bad_dims:
        raise RuntimeError(f"Unexpected WebP dimensions: {bad_dims[:5]}")
    if non_animated:
        raise RuntimeError(f"Non-animated WebP files (<2 frames): {non_animated[:5]}")
    if total_bytes > MAX_ANIMATED_TOTAL_BYTES:
        raise RuntimeError(
            f"Animated WebP bundle size {total_bytes} bytes exceeds {MAX_ANIMATED_TOTAL_BYTES} byte cap"
        )
    return {"fileCount": len(actual_files), "totalBytes": total_bytes}


def check_offline() -> int:
    catalog = load_json(CATALOG_PATH)
    aliases = load_json(ALIASES_PATH)
    xcstrings = load_json(XCSTRINGS_PATH)
    source_data = load_json(SOURCE_DATA_PATH)
    mapping_audit = load_json(MAPPING_AUDIT_PATH)
    authoritative_upstream_names = load_authoritative_upstream_names()

    if catalog.get("version") != TARGET_VERSION:
        print(f"error: expected catalog version {TARGET_VERSION!r}, got {catalog.get('version')!r}", file=sys.stderr)
        return 1
    if aliases.get("version") != TARGET_VERSION:
        print(f"error: expected aliases version {TARGET_VERSION!r}, got {aliases.get('version')!r}", file=sys.stderr)
        return 1
    if mapping_audit.get("catalogVersion") != TARGET_VERSION:
        print(f"error: expected mapping catalogVersion {TARGET_VERSION!r}", file=sys.stderr)
        return 1

    exercises = catalog.get("exercises", [])
    if len(exercises) != EXPECTED_EXERCISE_COUNT:
        print(f"error: expected {EXPECTED_EXERCISE_COUNT} exercises, got {len(exercises)}", file=sys.stderr)
        return 1

    _v9.extract_xcstrings_names(xcstrings)
    expected_keys = {row["mediaKey"] for row in exercises if row.get("mediaKey")}
    if len(expected_keys) != mapping_audit["summary"]["uniqueMediaKeys"]:
        print("error: uniqueMediaKeys mismatch between catalog and mapping audit", file=sys.stderr)
        return 1

    for row in exercises:
        if row.get("source") == UPSTREAM_SOURCE:
            sd_row = source_data.get(row["id"])
            if not isinstance(sd_row, dict):
                print(f"error: missing exercises-source-data.json entry for {row['id']}", file=sys.stderr)
                return 1
            up_id = sd_row.get("id")
            if row["id"] in UPSTREAM_NULL_MEDIA_IDS:
                if row.get("mediaKey") is not None:
                    print(f"error: expected nulled mediaKey for upstream exercise {row['id']}", file=sys.stderr)
                    return 1
            else:
                mk = row.get("mediaKey")
                if not isinstance(mk, str) or not mk.startswith(f"{up_id}-"):
                    print(
                        f"error: upstream exercise {row['id']} mediaKey {mk!r} does not match source id {up_id!r}",
                        file=sys.stderr,
                    )
                    return 1

    for entry in mapping_audit.get("vitalstrideMappings", []):
        match_class = entry.get("matchClass")
        if match_class in ("A", "B"):
            curated = VITALSTRIDE_CURATED_MAP.get(entry["nameEn"])
            if curated is None:
                print(f"error: mapping entry {entry['nameEn']!r} missing from VITALSTRIDE_CURATED_MAP", file=sys.stderr)
                return 1
            up_id = entry.get("upstreamId")
            if not isinstance(up_id, str) or up_id not in authoritative_upstream_names:
                print(
                    f"error: mapping entry {entry['nameEn']!r} references unknown upstreamId {up_id!r}",
                    file=sys.stderr,
                )
                return 1
            authoritative_name = authoritative_upstream_names[up_id]
            if entry.get("upstreamName") != authoritative_name:
                print(
                    f"error: mapping entry {entry['nameEn']!r} upstreamName {entry.get('upstreamName')!r} "
                    f"does not match authoritative source name {authoritative_name!r} for {up_id}",
                    file=sys.stderr,
                )
                return 1
            if (curated[0], curated[1], curated[2]) != (up_id, match_class, entry["rationale"]):
                print(f"error: mapping audit out of sync with VITALSTRIDE_CURATED_MAP for {entry['nameEn']!r}", file=sys.stderr)
                return 1
            validate_rationale_matches_upstream(
                entry["nameEn"],
                match_class,
                entry["rationale"],
                authoritative_name,
            )
        elif match_class == "C":
            if entry.get("upstreamId") is not None or entry.get("upstreamName") is not None or entry.get("mediaKey") is not None:
                print(f"error: class C entry {entry.get('nameEn')!r} must have null upstream/media fields", file=sys.stderr)
                return 1
        else:
            print(f"error: unexpected matchClass {match_class!r} for {entry.get('nameEn')!r}", file=sys.stderr)
            return 1

    static_stats = verify_static_directory(expected_keys)
    animated_stats = verify_animated_directory(expected_keys)
    print(
        f"Catalog v{TARGET_VERSION} media verified in sync: "
        f"{static_stats['fileCount']} .heic ({static_stats['totalBytes']} B) + "
        f"{animated_stats['fileCount']} .webp ({animated_stats['totalBytes']} B)."
    )
    return 0


def main(argv: list[str] | None = None) -> int:
    parser = argparse.ArgumentParser(description="Build & verify VitalStride catalog v10 media")
    parser.add_argument("--source", default=None, help="Optional local path to pinned upstream exercises.json")
    parser.add_argument("--skip-download", action="store_true", help="Validate existing media files without downloading")
    parser.add_argument("--check", action="store_true", help="Offline parity check of checked-in v10 catalog & media")
    parser.add_argument("--webp-quality", type=int, default=DEFAULT_WEBP_QUALITY, help="WebP encoding quality (1-100)")
    parser.add_argument("--force-rebuild-webp", action="store_true", help="Re-encode all animated WebP files")
    args = parser.parse_args(argv)

    if args.check:
        try:
            return check_offline()
        except Exception as exc:  # noqa: BLE001
            print(f"error: {exc}", file=sys.stderr)
            return 1

    current_catalog = load_json(CATALOG_PATH)
    current_aliases = load_json(ALIASES_PATH)
    xcstrings = load_json(XCSTRINGS_PATH)
    source_data_by_id = load_json(SOURCE_DATA_PATH)
    upstream_rows, provenance = _v8.load_verified_upstream(args.source)

    v10_catalog, v10_aliases, audit_report, media_sources = build_v10_catalog(
        current_catalog,
        current_aliases,
        xcstrings,
        source_data_by_id,
        upstream_rows,
        provenance,
    )

    image_only_map = {k: img_rel for k, (img_rel, _gif_rel) in media_sources.items()}
    static_stats = _v8.sync_media_directory(
        provenance["commit"],
        image_only_map,
        skip_download=args.skip_download,
    )
    animated_stats = sync_animated_directory(
        provenance["commit"],
        media_sources,
        skip_download=args.skip_download,
        quality=args.webp_quality,
        force_rebuild=args.force_rebuild_webp,
    )

    CATALOG_PATH.write_text(render_minified_json(v10_catalog), encoding="utf-8")
    ALIASES_PATH.write_text(render_minified_json(v10_aliases), encoding="utf-8")
    MAPPING_AUDIT_PATH.write_text(
        json.dumps(audit_report, ensure_ascii=False, indent=2) + "\n",
        encoding="utf-8",
    )

    summary = audit_report["summary"]
    print(
        f"Catalog v{TARGET_VERSION} built successfully:\n"
        f"  Exercises: {summary['totalExercises']} total | "
        f"{summary['coveredExercises']} covered ({summary['coverageRate']*100:.2f}%), "
        f"{summary['fallbackExercises']} fallback\n"
        f"  Static HEIC: {static_stats['fileCount']} files, {static_stats['totalBytes']} bytes "
        f"({static_stats['totalBytes']/1024:.1f} KB / {static_stats['totalBytes']/(1024*1024):.2f} MB)\n"
        f"  Animated WebP: {animated_stats['fileCount']} files, {animated_stats['totalBytes']} bytes "
        f"({animated_stats['totalBytes']/1024:.1f} KB / {animated_stats['totalBytes']/(1024*1024):.2f} MB)\n"
        f"  exercises-catalog.json: {CATALOG_PATH.stat().st_size} bytes\n"
        f"  exercises-search-aliases.json: {ALIASES_PATH.stat().st_size} bytes"
    )
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
