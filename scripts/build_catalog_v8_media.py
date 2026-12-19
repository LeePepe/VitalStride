#!/usr/bin/env python3
"""Build VitalStride exercises catalog v8 with deduplicated 180x180 HEIC media.

Responsibilities:
  1. Load pinned upstream dataset (`scripts/exercises_dataset_provenance.json`)
     and verify its SHA-256 checksum.
  2. Preserve all 340 exercises (exact UUIDs, names, muscle mappings, weights,
     keywords, legacyNames, source) from `exercises-catalog.json` v7.
  3. Populate `mediaKey` for:
     - All 82 `hasaneyldrm/exercises-dataset` rows from their upstream `image` stem.
     - Curated Class A (exact/synonym match) and Class B (close anatomical variant)
       matches for `vitalstride` rows, with muscle-group cross-checks.
     - Leave Class C (no reliable upstream equivalent) without `mediaKey`.
  4. Download deduplicated 180x180 static JPG thumbnails from the pinned upstream
     commit (never GIF/videos) and transcode via macOS `sips` to HEIC (quality 75)
     under `VitalStride/Resources/ExerciseMedia/<mediaKey>.heic`.
  5. Split `equipmentKeywords` and `searchSynonymGroups` out of
     `VitalStride/Resources/exercises-catalog.json` into
     `VitalStride/Resources/exercises-search-aliases.json` (both minified, v8),
     and omit null optional fields from exercise rows.
  6. Export the A+B audit report to `docs/data/exercise-media-mapping.json`.

Usage:
    python3 scripts/build_catalog_v8_media.py
    python3 scripts/build_catalog_v8_media.py --source /tmp/hasaneyldrm_exercises_7455efae.json
    python3 scripts/build_catalog_v8_media.py --skip-download
"""
from __future__ import annotations

import argparse
import concurrent.futures
import hashlib
import json
import subprocess
import tempfile
import urllib.request
from pathlib import Path
from typing import Any


REPO_ROOT = Path(__file__).resolve().parents[1]
CATALOG_PATH = REPO_ROOT / "VitalStride" / "Resources" / "exercises-catalog.json"
ALIASES_PATH = REPO_ROOT / "VitalStride" / "Resources" / "exercises-search-aliases.json"
MEDIA_DIR = REPO_ROOT / "VitalStride" / "Resources" / "ExerciseMedia"
SOURCE_DATA_PATH = REPO_ROOT / "docs" / "data" / "exercises-source-data.json"
LEGACY_BUNDLE_SOURCE_DATA_PATH = REPO_ROOT / "VitalStride" / "Resources" / "exercises-source-data.json"
PROVENANCE_PATH = REPO_ROOT / "scripts" / "exercises_dataset_provenance.json"
MAPPING_AUDIT_PATH = REPO_ROOT / "docs" / "data" / "exercise-media-mapping.json"

TARGET_VERSION = "8"
UPSTREAM_SOURCE = "hasaneyldrm/exercises-dataset"
VITALSTRIDE_SOURCE = "vitalstride"
HEIC_QUALITY = "75"
THUMBNAIL_DIMENSIONS = (180, 180)
OPTIONAL_NULL_OMIT_KEYS = ("mediaKey", "legacyNames", "searchKeywords")

UPSTREAM_BODY_PART_TO_GROUP: dict[str, str] = {
    "back": "back",
    "cardio": "fullBody",
    "chest": "chest",
    "lower arms": "arms",
    "lower legs": "legs",
    "neck": "shoulders",
    "shoulders": "shoulders",
    "upper arms": "arms",
    "upper legs": "legs",
    "waist": "core",
}

# Curated, anatomically verified mapping for `vitalstride` exercises:
#   nameEn -> (upstream_id, match_class, rationale)
# Class A: Exact movement or direct naming synonym with matching equipment/anatomy.
# Class B: Close biomechanical variant using same/analogous equipment and primary muscles.
# Unlisted `vitalstride` exercises are Class C (no reliable upstream equivalent; mediaKey omitted).
VITALSTRIDE_CURATED_MAP: dict[str, tuple[str, str, str]] = {
    # --- Chest ---
    "Incline Barbell Bench Press": ("0047", "A", "Exact match: barbell incline bench press"),
    "Decline Barbell Bench Press": ("0033", "A", "Exact match: barbell decline bench press"),
    "Incline Dumbbell Bench Press": ("0314", "A", "Exact match: dumbbell incline bench press"),
    "Cable Crossover": ("0155", "A", "Exact match: cable cross-over variation"),
    "Machine Chest Press": ("0577", "A", "Exact match: lever chest press"),
    "Pec Deck Fly": ("0596", "A", "Exact match: lever seated fly"),
    "Incline Dumbbell Fly": ("0319", "A", "Exact match: dumbbell incline fly"),
    "Decline Dumbbell Bench Press": ("0301", "A", "Exact match: dumbbell decline bench press"),
    "Low Cable Fly": ("0179", "A", "Exact match: cable low fly"),
    "Wide Push-Up": ("1311", "A", "Exact match: wide hand push up"),
    "Pike Push-Up": ("0662", "B", "Bodyweight push-up family visual fallback"),
    "Spiderman Push-Up": ("0778", "B", "Close variant: spider crawl push up"),
    "Smith Machine Bench Press": ("0748", "A", "Exact match: smith bench press"),
    "Smith Machine Incline Press": ("0757", "A", "Exact match: smith incline bench press"),
    "Machine Incline Chest Press": ("1299", "A", "Exact match: lever incline chest press"),
    "Machine Pec Fly": ("0596", "A", "Exact match: lever seated fly"),
    "Barbell Floor Press": ("0025", "B", "Close variant: barbell bench press"),
    "Dumbbell Floor Press": ("0289", "B", "Close variant: dumbbell bench press"),
    "Dumbbell Squeeze Press": ("0340", "B", "Close variant: dumbbell lying hammer press"),
    "Close-Grip Dumbbell Press": ("1731", "A", "Exact match: dumbbell close grip press"),
    "High Cable Fly": ("0227", "B", "Close variant: cable standing fly"),
    "Incline Cable Fly": ("0171", "A", "Exact match: cable incline fly"),
    "Single-Arm Cable Fly": ("1262", "A", "Exact match: cable one arm decline chest fly"),
    "Svend Press": ("0856", "A", "Exact match: weighted svend press"),
    "Kettlebell Floor Press": ("1298", "A", "Exact match: kettlebell one arm floor press"),
    "Dumbbell Around the World": ("0288", "A", "Exact match: dumbbell around pullover"),
    "Barbell Guillotine Press": ("0045", "A", "Exact match: barbell guillotine bench press"),
    "Cable Crossover (Low to High)": ("0179", "A", "Exact match: cable low fly"),
    "Decline Machine Press": ("1300", "A", "Exact match: lever decline chest press"),
    "Isometric Push-Up Hold": ("0662", "B", "Close variant: bodyweight push-up"),
    "Incline Barbell Close-Grip Press": ("0047", "B", "Close variant: barbell incline bench press"),
    "Deficit Push-Up": ("1274", "B", "Close variant: deep push up"),
    "High-to-Low Cable Crossover": ("0155", "A", "Exact match: cable cross-over variation"),
    "Seated Cable Chest Fly": ("0188", "B", "Close variant: cable middle fly"),
    "Single-Arm Cable Chest Press": ("1265", "B", "Close variant: cable one arm incline press"),
    "Neutral-Grip Dumbbell Bench Press": ("0352", "A", "Exact match: dumbbell neutral grip bench press"),
    "Neutral-Grip Incline Dumbbell Press": ("0321", "A", "Exact match: dumbbell incline hammer press"),

    # --- Back ---
    "Dumbbell Single-Arm Row": ("0292", "A", "Exact match: dumbbell one arm bent-over row"),
    "Lat Pulldown": ("2330", "A", "Exact match: cable lat pulldown full range of motion"),
    "Seated Cable Row": ("0861", "A", "Exact match: cable seated row"),
    "T-Bar Row": ("0606", "A", "Exact match: lever t bar row"),
    "Machine Row": ("1350", "A", "Exact match: lever seated row"),
    "Straight-Arm Pulldown": ("0238", "A", "Exact match: cable straight arm pulldown"),
    "Pendlay Row": ("3017", "A", "Exact match: barbell pendlay row"),
    "Wide-Grip Lat Pulldown": ("0198", "B", "Close variant: cable pulldown"),
    "Barbell Deadlift Row": ("0027", "B", "Close variant: barbell bent over row"),
    "Close-Grip Lat Pulldown": ("0818", "B", "Close variant: twin handle parallel grip lat pulldown"),
    "Reverse-Grip Lat Pulldown": ("0673", "A", "Exact match: reverse grip machine lat pulldown"),
    "Single-Arm Lat Pulldown": ("3563", "A", "Exact match: cable one arm pulldown"),
    "Machine Lat Pulldown": ("0579", "A", "Exact match: lever front pulldown"),
    "Machine Rear Delt Row": ("1313", "B", "Close variant: lever unilateral row"),
    "Smith Machine Bent-Over Row": ("1359", "A", "Exact match: smith bent over row"),
    "Chest-Supported Dumbbell Row": ("0327", "A", "Exact match: dumbbell incline row"),
    "Seal Row": ("0248", "B", "Close variant: cambered bar lying row"),
    "Barbell Shrug (Back)": ("0095", "A", "Exact match: barbell shrug"),
    "Dumbbell Rear Delt Row": ("1328", "A", "Exact match: dumbbell lying rear delt row"),
    "Kettlebell Row": ("0541", "A", "Exact match: kettlebell one arm row"),
    "Kettlebell Renegade Row": ("0521", "A", "Exact match: kettlebell alternating renegade row"),
    "Dumbbell Prone Y Raise": ("3541", "A", "Exact match: dumbbell incline y-raise"),
    "Dumbbell Prone T Raise": ("3541", "B", "Close variant: dumbbell incline y-raise"),
    "Single-Arm Cable Row": ("0214", "A", "Exact match: cable seated one arm alternate row"),
    "Wide-Grip Seated Cable Row": ("0218", "A", "Exact match: cable seated wide-grip row"),
    "Machine High Row": ("0581", "A", "Exact match: lever high row"),
    "Bodyweight Back Extension": ("0489", "A", "Exact match: hyperextension"),
    "Dumbbell Gorilla Row": ("0293", "B", "Close variant: dumbbell bent over row"),
    "Barbell Yates Row": ("0027", "B", "Close variant: barbell bent over row"),
    "Neutral-Grip Pull-Up": ("0651", "A", "Exact match: pull up (neutral grip)"),
    "Barbell Landmine Row": ("0574", "B", "Close variant: lever bent over row (barbell)"),
    "Neutral-Grip Lat Pulldown": ("0818", "A", "Exact match: twin handle parallel grip lat pulldown"),
    "MAG Medium Neutral-Grip Lat Pulldown": ("0818", "B", "Close variant: twin handle parallel grip lat pulldown"),
    "Seated V-Bar Cable Row": ("0213", "B", "Close variant: cable seated high row (v-bar)"),
    "Single-Arm Seated Cable Row": ("0214", "A", "Exact match: cable seated one arm alternate row"),
    "Rope Straight-Arm Pulldown": ("0237", "A", "Exact match: cable straight arm pulldown (with rope)"),
    "Cable Neutral-Grip Chest-Supported Row": ("0861", "B", "Close variant: cable seated row"),

    # --- Shoulders ---
    "Barbell Overhead Press": ("1457", "A", "Exact match: barbell standing wide military press"),
    "Dumbbell Shoulder Press": ("0405", "A", "Exact match: dumbbell seated shoulder press"),
    "Machine Shoulder Press": ("0603", "A", "Exact match: lever shoulder press"),
    "Reverse Pec Deck Fly": ("0602", "A", "Exact match: lever seated reverse fly"),
    "Arnold Press": ("2137", "A", "Exact match: dumbbell arnold press"),
    "Cable Rear Delt Fly": ("0225", "A", "Exact match: cable standing cross-over high reverse fly"),
    "Lu Raise": ("0334", "B", "Close variant: dumbbell lateral raise"),
    "Dumbbell Rear Delt Fly": ("0378", "A", "Exact match: dumbbell rear fly"),
    "Barbell Behind-the-Neck Press": ("0788", "A", "Exact match: standing behind neck press"),
    "Smith Machine Overhead Press": ("0766", "A", "Exact match: smith shoulder press"),
    "Machine Lateral Raise": ("0584", "A", "Exact match: lever lateral raise"),
    "Barbell Z Press": ("0091", "B", "Close variant: barbell seated overhead press"),
    "Plate Front Raise": ("0041", "B", "Close variant: barbell front raise"),
    "Kettlebell Press": ("0546", "A", "Exact match: kettlebell seated press"),
    "Kettlebell Bottoms-Up Press": ("0546", "B", "Close variant: kettlebell seated press"),
    "Dumbbell Prone Reverse Fly": ("0383", "A", "Exact match: dumbbell reverse fly"),
    "Dumbbell Scaption": ("0376", "B", "Close variant: dumbbell raise"),
    "Single-Arm Dumbbell Press": ("0361", "A", "Exact match: dumbbell one arm shoulder press"),
    "Cable Y Raise": ("0162", "B", "Close variant: cable front raise"),
    "Machine Reverse Fly": ("0602", "A", "Exact match: lever seated reverse fly"),
    "Barbell Bradford Press": ("0105", "A", "Exact match: barbell standing bradford press"),
    "Behind-the-Back Cable Lateral Raise": ("0178", "B", "Close variant: cable lateral raise"),
    "Cable Rope Front Raise": ("0162", "A", "Exact match: cable front raise"),
    "Neutral-Grip Dumbbell Shoulder Press": ("0404", "A", "Exact match: dumbbell seated shoulder press (parallel grip)"),

    # --- Legs ---
    "Barbell Back Squat": ("0043", "A", "Exact match: barbell full squat"),
    "Leg Press": ("0739", "A", "Exact match: sled 45 leg press"),
    "Dumbbell Walking Lunge": ("0336", "A", "Exact match: dumbbell lunge"),
    "Leg Extension": ("0585", "A", "Exact match: lever leg extension"),
    "Lying Leg Curl": ("0586", "A", "Exact match: lever lying leg curl"),
    "Bulgarian Split Squat": ("0410", "A", "Exact match: dumbbell single leg split squat"),
    "Machine Calf Raise": ("0605", "A", "Exact match: lever standing calf raise"),
    "Goblet Squat": ("1760", "A", "Exact match: dumbbell goblet squat"),
    "Barbell Hip Thrust": ("3562", "A", "Exact match: barbell glute bridge two legs on bench"),
    "Cable Pull-Through": ("0196", "A", "Exact match: cable pull through (with rope)"),
    "Seated Leg Curl": ("0599", "A", "Exact match: lever seated leg curl"),
    "Hack Squat": ("0743", "A", "Exact match: sled hack squat"),
    "Sumo Deadlift": ("0117", "A", "Exact match: barbell sumo deadlift"),
    "Barbell Pause Squat": ("0043", "B", "Close variant: barbell full squat"),
    "Safety Bar Squat": ("1436", "B", "Close variant: barbell high bar squat"),
    "Barbell Split Squat": ("2810", "A", "Exact match: barbell split squat v. 2"),
    "Smith Machine Squat": ("0770", "A", "Exact match: smith squat"),
    "Smith Machine Split Squat": ("0768", "A", "Exact match: smith single leg split squat"),
    "Single-Leg Press": ("1425", "A", "Exact match: sled 45 degrees one leg press"),
    "Pendulum Squat": ("0743", "B", "Close variant: sled hack squat"),
    "Pistol Squat": ("1759", "A", "Exact match: single leg squat (pistol)"),
    "Bodyweight Squat": ("3543", "B", "Close variant: bodyweight drop jump squat"),
    "Bodyweight Lunge": ("1460", "A", "Exact match: walking lunge"),
    "Reverse Lunge": ("0381", "A", "Exact match: dumbbell rear lunge"),
    "Lateral Lunge": ("1410", "B", "Close variant: barbell lateral lunge"),
    "Cable Hip Abduction": ("0710", "B", "Close variant: side hip abduction"),
    "Nordic Hamstring Curl": ("3193", "B", "Close variant: glute-ham raise"),
    "Barbell Calf Raise": ("1372", "A", "Exact match: barbell standing calf raise"),
    "Seated Calf Raise": ("0594", "A", "Exact match: lever seated calf raise"),
    "Leg Press Calf Raise": ("1391", "A", "Exact match: sled calf press on leg press"),
    "Kettlebell Lunge": ("0536", "A", "Exact match: kettlebell lunge pass through"),
    "Kettlebell Single-Leg Deadlift": ("1757", "B", "Close variant: dumbbell single leg deadlift"),
    "Hip Adductor Machine": ("0598", "A", "Exact match: lever seated hip adduction"),
    "Hip Abductor Machine": ("0597", "A", "Exact match: lever seated hip abduction"),
    "Barbell Stiff-Leg Deadlift": ("0116", "A", "Exact match: barbell straight leg deadlift"),
    "Wall Sit": ("0624", "B", "Close variant: march sit (wall)"),
    "Cable Romanian Deadlift": ("0157", "A", "Exact match: cable deadlift"),
    "Cable Ankle-Cuff Glute Kickback": ("0228", "A", "Exact match: cable standing hip extension"),
    "Cable Ankle-Cuff Hip Abduction": ("0710", "B", "Close variant: side hip abduction"),

    # --- Arms ---
    "Dumbbell Curl": ("0294", "A", "Exact match: dumbbell biceps curl"),
    "Hammer Curl": ("0313", "A", "Exact match: dumbbell hammer curl"),
    "Close-Grip Bench Press": ("0030", "A", "Exact match: barbell close-grip bench press"),
    "Cable Tricep Pushdown": ("0201", "A", "Exact match: cable pushdown"),
    "Dumbbell Overhead Tricep Extension": ("0430", "A", "Exact match: dumbbell standing triceps extension"),
    "Dip": ("0814", "A", "Exact match: triceps dip"),
    "Preacher Curl": ("0070", "A", "Exact match: barbell preacher curl"),
    "Concentration Curl": ("0297", "A", "Exact match: dumbbell concentration curl"),
    "EZ-Bar Curl": ("0447", "A", "Exact match: ez barbell curl"),
    "Skull Crusher": ("0060", "A", "Exact match: barbell lying triceps extension skull crusher"),
    "Tricep Kickback": ("0333", "A", "Exact match: dumbbell kickback"),
    "Reverse Curl": ("0080", "A", "Exact match: barbell reverse curl"),
    "Cable Overhead Tricep Extension": ("0194", "A", "Exact match: cable overhead triceps extension (rope attachment)"),
    "Incline Dumbbell Curl": ("0318", "A", "Exact match: dumbbell incline curl"),
    "Spider Curl": ("1675", "B", "Close variant: dumbbell reverse spider curl"),
    "Cable Hammer Curl": ("0165", "A", "Exact match: cable hammer curl (with rope)"),
    "Bayesian Cable Curl": ("0190", "B", "Close variant: cable one arm curl"),
    "Zottman Curl": ("0439", "A", "Exact match: dumbbell zottman curl"),
    "Cross-Body Hammer Curl": ("0298", "A", "Exact match: dumbbell cross body hammer curl"),
    "EZ-Bar Preacher Curl": ("1627", "A", "Exact match: ez barbell close grip preacher curl"),
    "Machine Bicep Curl": ("0575", "A", "Exact match: lever bicep curl"),
    "21s Barbell Curl": ("0031", "B", "Close variant: barbell curl"),
    "Bench Dip": ("0129", "A", "Exact match: bench dip (knees bent)"),
    "Diamond Tricep Push-Up": ("0283", "A", "Exact match: diamond push-up"),
    "Cable Overhead Tricep Extension (Rope)": ("0194", "A", "Exact match: cable overhead triceps extension (rope attachment)"),
    "Single-Arm Cable Pushdown": ("1723", "A", "Exact match: cable one arm tricep pushdown"),
    "Cable Tricep Kickback": ("0860", "A", "Exact match: cable kickback"),
    "EZ-Bar Skull Crusher": ("2186", "A", "Exact match: ez barbell decline triceps extension"),
    "Dumbbell French Press": ("2188", "A", "Exact match: dumbbell seated triceps extension"),
    "JM Press": ("0052", "A", "Exact match: barbell jm bench press"),
    "Machine Tricep Extension": ("0607", "A", "Exact match: lever triceps extension"),
    "Dumbbell Wrist Curl": ("0369", "A", "Exact match: dumbbell over bench wrist curl"),
    "Machine Preacher Curl": ("0592", "A", "Exact match: lever preacher curl"),
    "Behind-Back Cable Curl": ("0190", "B", "Close variant: cable one arm curl"),
    "Rope Tricep Pushdown": ("0200", "A", "Exact match: cable pushdown (with rope attachment)"),
    "V-Bar Tricep Pushdown": ("0241", "A", "Exact match: cable triceps pushdown (v-bar)"),
    "Overhead Rope Tricep Extension": ("1724", "A", "Exact match: cable rope high pulley overhead tricep extension"),
    "Single-Arm Neutral-Grip Cable Pushdown": ("1723", "B", "Close variant: cable one arm tricep pushdown"),
    "Cable Rope Hammer Curl": ("0165", "A", "Exact match: cable hammer curl (with rope)"),
    "Single-Arm Cable Bicep Curl": ("0190", "A", "Exact match: cable one arm curl"),
    "High Cable Double Bicep Curl": ("1636", "A", "Exact match: cable overhead curl"),

    # --- Core ---
    "Plank": ("3665", "B", "Close variant: power point plank"),
    "Crunch": ("0267", "A", "Exact match: crunch (hands overhead)"),
    "Cable Crunch": ("0175", "A", "Exact match: cable kneeling crunch"),
    "Ab Wheel Rollout": ("0857", "A", "Exact match: wheel rollerout"),
    "Cable Woodchop": ("0862", "A", "Exact match: cable twist (up-down)"),
    "Pallof Press": ("0979", "B", "Close variant: band horizontal pallof press"),
    "Bicycle Crunch": ("0972", "B", "Close variant: band bicycle crunch"),
    "Side Plank": ("3544", "A", "Exact match: bodyweight incline side plank"),
    "Hanging Knee Raise": ("1761", "A", "Exact match: hanging oblique knee raise"),
    "Dragon Flag": ("3303", "B", "Close variant: flag"),
    "L-Sit Hold": ("3419", "A", "Exact match: l-sit on floor"),
    "V-Up": ("1014", "B", "Close variant: band v-up"),
    "Lying Leg Raise": ("0620", "A", "Exact match: lying leg raise flat bench"),
    "Flutter Kick": ("0459", "A", "Exact match: flutter kicks"),
    "Cable Pallof Press (Core)": ("0979", "B", "Close variant: band horizontal pallof press"),
    "Barbell Rollout": ("0084", "A", "Exact match: barbell rollerout"),
    "Stability Ball Crunch": ("2297", "A", "Exact match: stability ball crunch"),
    "Plank Shoulder Tap": ("3699", "A", "Exact match: shoulder tap"),
    "Copenhagen Plank": ("1775", "A", "Exact match: side plank hip adduction"),
    "Turkish Get-Up (Core)": ("0551", "A", "Exact match: kettlebell turkish get up"),
    "Cable Chop (High to Low)": ("0862", "A", "Exact match: cable twist (up-down)"),
    "Cable Chop (Low to High)": ("0243", "A", "Exact match: cable twist"),

    # --- Full Body ---
    "Conventional Deadlift": ("0032", "A", "Exact match: barbell deadlift"),
    "Hang Clean": ("0648", "B", "Close variant: power clean"),
    "Push Press": ("1700", "B", "Close variant: dumbbell push press"),
    "Turkish Get-Up": ("0551", "A", "Exact match: kettlebell turkish get up (squat style)"),
    "Clean and Press": ("0028", "A", "Exact match: barbell clean and press"),
    "Farmer's Walk": ("2133", "A", "Exact match: farmers walk"),
    "Dumbbell Snatch": ("3888", "A", "Exact match: dumbbell one arm snatch"),
    "Overhead Squat": ("0069", "A", "Exact match: barbell overhead squat"),
    "Kettlebell Clean": ("0535", "A", "Exact match: kettlebell hang clean"),
    "Kettlebell Snatch": ("0542", "A", "Exact match: kettlebell one arm snatch"),
    "Kettlebell Clean and Press": ("0537", "B", "Close variant: kettlebell one arm clean and jerk"),
    "Kettlebell Turkish Get-Up": ("0551", "A", "Exact match: kettlebell turkish get up (squat style)"),
    "Barbell Snatch": ("0067", "B", "Close variant: barbell one arm snatch"),
    "Barbell Clean and Jerk": ("0028", "B", "Close variant: barbell clean and press"),
    "Hang Snatch": ("0776", "B", "Close variant: snatch pull"),
    "Dumbbell Clean and Press": ("0295", "B", "Close variant: dumbbell clean"),
    "Battle Rope Slam": ("0128", "A", "Exact match: battling ropes"),
    "Battle Rope Wave": ("0128", "A", "Exact match: battling ropes"),
    "Battle Rope Alternating Wave": ("0128", "A", "Exact match: battling ropes"),
    "Box Jump": ("1374", "B", "Close variant: box jump down with one leg stabilization"),
    "Broad Jump": ("1472", "A", "Exact match: forward jump"),
    "Medicine Ball Slam": ("1354", "A", "Exact match: medicine ball overhead slam"),
    "Dumbbell Renegade Row": ("0521", "B", "Close variant: kettlebell alternating renegade row"),
    "Barbell Hang Clean": ("0648", "B", "Close variant: power clean"),
    "Dumbbell Step-Up to Press": ("0431", "B", "Close variant: dumbbell step-up"),
    "Single-Arm Dumbbell Snatch": ("3888", "A", "Exact match: dumbbell one arm snatch"),
    "Jump Lunge": ("3582", "A", "Exact match: lunge with jump"),
}

# Anatomically compatible cross-group overrides where upstream body_part taxonomy
# differs from VitalStride's muscleGroup (e.g., flutter kicks tagged upper legs,
# spider push-up tagged upper legs, neutral grip bench tagged triceps).
ALLOWED_CROSS_GROUP_PAIRS: set[tuple[str, str]] = {
    ("chest", "arms"),       # dumbbell neutral grip bench press (triceps) / close grip press
    ("chest", "legs"),       # spider crawl push up (glutes in upstream)
    ("core", "legs"),        # flutter kicks / side plank hip adduction / turkish get-up
}


def load_json(path: Path) -> Any:
    return json.loads(path.read_text(encoding="utf-8"))


def load_verified_upstream(source_override: str | None) -> tuple[list[dict[str, Any]], dict[str, Any]]:
    provenance = load_json(PROVENANCE_PATH)
    if source_override:
        raw = Path(source_override).read_bytes()
    else:
        req = urllib.request.Request(
            provenance["url"],
            headers={"User-Agent": "VitalStride-catalog-v8/1.0"},
        )
        with urllib.request.urlopen(req, timeout=60) as resp:
            raw = resp.read()
    actual_sha = hashlib.sha256(raw).hexdigest()
    expected_sha = provenance["sha256"]
    if actual_sha != expected_sha:
        raise ValueError(f"SHA-256 mismatch: expected {expected_sha}, got {actual_sha}")
    rows = json.loads(raw.decode("utf-8"))
    if not isinstance(rows, list):
        raise ValueError("Pinned upstream JSON must be a list")
    return rows, provenance


def media_key_from_upstream(row: dict[str, Any]) -> str:
    image_rel = row.get("image", "")
    if not image_rel.startswith("images/") or not image_rel.endswith(".jpg"):
        raise ValueError(f"Unexpected upstream image path for {row.get('id')}: {image_rel!r}")
    return Path(image_rel).stem


def validate_anatomy_compatibility(vital_row: dict[str, Any], up_row: dict[str, Any]) -> None:
    v_group = vital_row["muscleGroup"]
    u_group = UPSTREAM_BODY_PART_TO_GROUP.get(up_row["body_part"], "fullBody")
    if v_group == "fullBody" or u_group == v_group:
        return
    if (v_group, u_group) in ALLOWED_CROSS_GROUP_PAIRS:
        return
    raise ValueError(
        f"Muscle group mismatch for {vital_row['nameEn']!r} ({v_group}) -> "
        f"{up_row['id']}:{up_row['name']!r} ({up_row['body_part']} -> {u_group})"
    )


def build_v8_catalog(
    current_catalog: dict[str, Any],
    source_data_by_id: dict[str, Any],
    upstream_rows: list[dict[str, Any]],
    provenance: dict[str, Any],
) -> tuple[dict[str, Any], dict[str, Any], dict[str, Any], dict[str, str]]:
    upstream_by_id = {row["id"]: row for row in upstream_rows}
    exercises = current_catalog["exercises"]
    if len(exercises) != 340:
        raise ValueError(f"Expected 340 exercises, found {len(exercises)}")

    vital_names = {
        row["nameEn"] for row in exercises if row.get("source") == VITALSTRIDE_SOURCE
    }
    unknown_curated = sorted(set(VITALSTRIDE_CURATED_MAP) - vital_names)
    if unknown_curated:
        raise ValueError(f"Curated mapping references unknown vitalstride exercises: {unknown_curated}")

    new_exercises: list[dict[str, Any]] = []
    media_key_to_image_rel: dict[str, str] = {}
    audit_entries: list[dict[str, Any]] = []
    counts = {"upstream82": 0, "classA": 0, "classB": 0, "classC": 0}

    for row in exercises:
        out_row = {
            k: v
            for k, v in row.items()
            if k not in OPTIONAL_NULL_OMIT_KEYS or v is not None
        }
        source = row.get("source")
        if source == UPSTREAM_SOURCE:
            sd = source_data_by_id.get(row["id"])
            if sd is None:
                raise ValueError(f"Missing source_data for upstream exercise {row['id']}")
            up_row = upstream_by_id.get(sd["id"])
            if up_row is None:
                raise ValueError(f"Upstream id {sd['id']} not found in pinned dataset")
            media_key = media_key_from_upstream(up_row)
            out_row["mediaKey"] = media_key
            media_key_to_image_rel[media_key] = up_row["image"]
            counts["upstream82"] += 1
        elif source == VITALSTRIDE_SOURCE:
            match = VITALSTRIDE_CURATED_MAP.get(row["nameEn"])
            if match is not None:
                up_id, match_class, rationale = match
                up_row = upstream_by_id.get(up_id)
                if up_row is None:
                    raise ValueError(f"Unknown upstream id {up_id} for {row['nameEn']}")
                validate_anatomy_compatibility(row, up_row)
                media_key = media_key_from_upstream(up_row)
                out_row["mediaKey"] = media_key
                media_key_to_image_rel[media_key] = up_row["image"]
                counts[f"class{match_class}"] += 1
                audit_entries.append(
                    {
                        "id": row["id"],
                        "nameEn": row["nameEn"],
                        "nameZh": row["nameZh"],
                        "muscleGroup": row["muscleGroup"],
                        "equipment": row["equipment"],
                        "matchClass": match_class,
                        "upstreamId": up_id,
                        "upstreamName": up_row["name"],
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
                        "id": row["id"],
                        "nameEn": row["nameEn"],
                        "nameZh": row["nameZh"],
                        "muscleGroup": row["muscleGroup"],
                        "equipment": row["equipment"],
                        "matchClass": "C",
                        "upstreamId": None,
                        "mediaKey": None,
                        "rationale": "No reliable upstream equivalent",
                    }
                )
        else:
            raise ValueError(f"Unexpected source {source!r} for {row['id']}")

        new_exercises.append(out_row)

    v8_catalog = {
        "version": TARGET_VERSION,
        "exercises": new_exercises,
    }

    aliases_source = current_catalog
    if "equipmentKeywords" not in aliases_source and ALIASES_PATH.exists():
        aliases_source = load_json(ALIASES_PATH)

    v8_aliases = {
        "version": TARGET_VERSION,
        "equipmentKeywords": aliases_source["equipmentKeywords"],
        "searchSynonymGroups": aliases_source["searchSynonymGroups"],
        "keywordsByPresetID": {
            row["id"]: row["searchKeywords"]
            for row in new_exercises
            if row.get("searchKeywords")
        },
    }

    covered = counts["upstream82"] + counts["classA"] + counts["classB"]
    audit_report = {
        "catalogVersion": TARGET_VERSION,
        "upstreamCommit": provenance["commit"],
        "upstreamSha256": provenance["sha256"],
        "summary": {
            "totalExercises": len(new_exercises),
            "coveredExercises": covered,
            "coverageRate": round(covered / len(new_exercises), 4),
            "upstream82Count": counts["upstream82"],
            "classACount": counts["classA"],
            "classBCount": counts["classB"],
            "classCCount": counts["classC"],
            "uniqueMediaKeys": len(media_key_to_image_rel),
        },
        "vitalstrideMappings": audit_entries,
    }
    return v8_catalog, v8_aliases, audit_report, media_key_to_image_rel


def download_and_convert_one(
    commit: str,
    media_key: str,
    image_rel: str,
    media_dir: Path,
    tmp_dir: Path,
) -> tuple[str, int]:
    heic_path = media_dir / f"{media_key}.heic"
    if heic_path.exists() and heic_path.stat().st_size > 0:
        return media_key, heic_path.stat().st_size

    url = f"https://raw.githubusercontent.com/hasaneyldrm/exercises-dataset/{commit}/{image_rel}"
    req = urllib.request.Request(url, headers={"User-Agent": "VitalStride-media-v8/1.0"})
    with urllib.request.urlopen(req, timeout=60) as resp:
        jpg_bytes = resp.read()
    if len(jpg_bytes) < 500:
        raise ValueError(f"Downloaded image too small for {media_key}: {len(jpg_bytes)} bytes")

    jpg_path = tmp_dir / f"{media_key}.jpg"
    jpg_path.write_bytes(jpg_bytes)

    cmd = [
        "sips",
        "-s", "format", "heic",
        "-s", "formatOptions", HEIC_QUALITY,
        str(jpg_path),
        "--out", str(heic_path),
    ]
    res = subprocess.run(cmd, capture_output=True, text=True, check=False)
    if res.returncode != 0 or not heic_path.exists():
        raise RuntimeError(f"sips failed for {media_key}: {res.stderr.strip()}")
    return media_key, heic_path.stat().st_size


def verify_heic_dimensions(heic_path: Path) -> tuple[int, int]:
    res = subprocess.run(
        ["sips", "-g", "pixelWidth", "-g", "pixelHeight", str(heic_path)],
        capture_output=True,
        text=True,
        check=True,
    )
    width = height = 0
    for line in res.stdout.splitlines():
        if "pixelWidth:" in line:
            width = int(line.split(":")[1].strip())
        elif "pixelHeight:" in line:
            height = int(line.split(":")[1].strip())
    return width, height


def sync_media_directory(
    commit: str,
    media_key_to_image_rel: dict[str, str],
    *,
    skip_download: bool = False,
) -> dict[str, Any]:
    MEDIA_DIR.mkdir(parents=True, exist_ok=True)
    expected_files = {f"{key}.heic" for key in media_key_to_image_rel}

    for existing in list(MEDIA_DIR.iterdir()):
        if existing.name not in expected_files:
            existing.unlink()

    if not skip_download:
        with tempfile.TemporaryDirectory(prefix="vitalstride_media_") as tmp:
            tmp_dir = Path(tmp)
            with concurrent.futures.ThreadPoolExecutor(max_workers=12) as pool:
                futures = [
                    pool.submit(
                        download_and_convert_one,
                        commit,
                        key,
                        image_rel,
                        MEDIA_DIR,
                        tmp_dir,
                    )
                    for key, image_rel in sorted(media_key_to_image_rel.items())
                ]
                for fut in concurrent.futures.as_completed(futures):
                    fut.result()

    total_bytes = 0
    bad_dims: list[str] = []
    missing: list[str] = []
    for key in sorted(media_key_to_image_rel):
        path = MEDIA_DIR / f"{key}.heic"
        if not path.exists():
            missing.append(key)
            continue
        total_bytes += path.stat().st_size
        dims = verify_heic_dimensions(path)
        if dims != THUMBNAIL_DIMENSIONS:
            bad_dims.append(f"{key}:{dims}")

    if missing:
        raise RuntimeError(f"Missing {len(missing)} HEIC files: {missing[:5]}")
    if bad_dims:
        raise RuntimeError(f"Unexpected HEIC dimensions: {bad_dims[:5]}")

    actual_files = {p.name for p in MEDIA_DIR.iterdir() if p.is_file()}
    if actual_files != expected_files:
        raise RuntimeError(
            f"Media directory mismatch: extra={sorted(actual_files - expected_files)}, "
            f"missing={sorted(expected_files - actual_files)}"
        )

    return {
        "fileCount": len(actual_files),
        "totalBytes": total_bytes,
    }


def write_minified_json(path: Path, data: Any) -> int:
    path.parent.mkdir(parents=True, exist_ok=True)
    rendered = json.dumps(data, ensure_ascii=False, separators=(",", ":"))
    path.write_text(rendered, encoding="utf-8")
    return path.stat().st_size


def main(argv: list[str] | None = None) -> int:
    parser = argparse.ArgumentParser(description="Build VitalStride catalog v8 + HEIC media")
    parser.add_argument("--source", default=None, help="Optional local path to pinned upstream exercises.json")
    parser.add_argument("--skip-download", action="store_true", help="Validate existing HEIC files without downloading")
    args = parser.parse_args(argv)

    if not SOURCE_DATA_PATH.exists():
        if LEGACY_BUNDLE_SOURCE_DATA_PATH.exists():
            SOURCE_DATA_PATH.parent.mkdir(parents=True, exist_ok=True)
            SOURCE_DATA_PATH.write_bytes(LEGACY_BUNDLE_SOURCE_DATA_PATH.read_bytes())
        else:
            raise FileNotFoundError(f"Missing {SOURCE_DATA_PATH}")

    upstream_rows, provenance = load_verified_upstream(args.source)
    current_catalog = load_json(CATALOG_PATH)
    source_data_by_id = load_json(SOURCE_DATA_PATH)

    v8_catalog, v8_aliases, audit_report, media_map = build_v8_catalog(
        current_catalog,
        source_data_by_id,
        upstream_rows,
        provenance,
    )

    media_stats = sync_media_directory(
        provenance["commit"],
        media_map,
        skip_download=args.skip_download,
    )

    catalog_bytes = write_minified_json(CATALOG_PATH, v8_catalog)
    aliases_bytes = write_minified_json(ALIASES_PATH, v8_aliases)

    MAPPING_AUDIT_PATH.parent.mkdir(parents=True, exist_ok=True)
    MAPPING_AUDIT_PATH.write_text(
        json.dumps(audit_report, ensure_ascii=False, indent=2) + "\n",
        encoding="utf-8",
    )

    summary = audit_report["summary"]
    print(
        f"Catalog v{TARGET_VERSION} built successfully:\n"
        f"  Exercises: {summary['totalExercises']} total | "
        f"{summary['coveredExercises']} covered ({summary['coverageRate']*100:.1f}%) "
        f"[upstream82={summary['upstream82Count']}, A={summary['classACount']}, "
        f"B={summary['classBCount']}, C={summary['classCCount']}]\n"
        f"  Media: {media_stats['fileCount']} unique .heic files, "
        f"{media_stats['totalBytes']} bytes ({media_stats['totalBytes']/1024:.1f} KB / "
        f"{media_stats['totalBytes']/(1024*1024):.2f} MB)\n"
        f"  exercises-catalog.json: {catalog_bytes} bytes\n"
        f"  exercises-search-aliases.json: {aliases_bytes} bytes"
    )
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
