import hashlib
import importlib.util
import json
import re
import tempfile
import unittest
from pathlib import Path


REPO_ROOT = Path(__file__).resolve().parents[2]
SCRIPT_PATH = REPO_ROOT / "scripts" / "import_mit_exercises.py"
CATALOG_PATH = REPO_ROOT / "VitalStride" / "Resources" / "exercises-catalog.json"
ALIASES_PATH = REPO_ROOT / "VitalStride" / "Resources" / "exercises-search-aliases.json"
XCSTRINGS_PATH = REPO_ROOT / "VitalStride" / "Resources" / "Exercises.xcstrings"
MEDIA_DIR = REPO_ROOT / "VitalStride" / "Resources" / "ExerciseMedia"
SOURCE_DATA_PATH = REPO_ROOT / "docs" / "data" / "exercises-source-data.json"
LEGACY_BUNDLE_SOURCE_DATA_PATH = REPO_ROOT / "VitalStride" / "Resources" / "exercises-source-data.json"
NOTICE_PATH = REPO_ROOT / "docs" / "licenses" / "hasaneyldrm-exercises-dataset-NOTICE.md"
PROVENANCE_PATH = REPO_ROOT / "scripts" / "exercises_dataset_provenance.json"
REPORT_PATH = REPO_ROOT / "docs" / "data" / "exercise-catalog-reconciliation.json"

LANGUAGES = ("en", "es", "fr", "hi", "it", "ko", "pl", "ru", "tr", "zh")
EXPECTED_EQUIPMENT_MAP = {
    "assisted": "assisted",
    "band": "band",
    "barbell": "barbell",
    "body weight": "bodyweight",
    "bosu ball": "bosu_ball",
    "cable": "cable",
    "dumbbell": "dumbbell",
    "elliptical machine": "elliptical_machine",
    "ez barbell": "ez_barbell",
    "hammer": "hammer",
    "kettlebell": "kettlebell",
    "leverage machine": "leverage_machine",
    "medicine ball": "medicine_ball",
    "olympic barbell": "olympic_barbell",
    "resistance band": "resistance_band",
    "roller": "roller",
    "rope": "rope",
    "skierg machine": "skierg_machine",
    "sled machine": "sled_machine",
    "smith machine": "smith_machine",
    "stability ball": "stability_ball",
    "stationary bike": "stationary_bike",
    "stepmill machine": "stepmill_machine",
    "tire": "tire",
    "trap bar": "trap_bar",
    "upper body ergometer": "upper_body_ergometer",
    "weighted": "weighted",
    "wheel roller": "wheel_roller",
}
EXPECTED_SOURCE_EQUIPMENT_VALUES = set(EXPECTED_EQUIPMENT_MAP)
APP_EQUIPMENT_VALUES = set(EXPECTED_EQUIPMENT_MAP.values())
EXPECTED_DUPLICATE_GROUPS = {
    "barbell seated calf raise": ["0088", "1371"],
    "dumbbell close grip press": ["0296", "1731"],
    "dumbbell standing one arm curl over incline bench": ["0422", "1680"],
    "ez barbell spider curl": ["0454", "1628"],
    "lever chest press": ["0576", "0577"],
    "push up on stability ball": ["0655", "0656"],
    "self assisted inverse leg curl": ["0697", "1766"],
    "smith reverse calf raises": ["0763", "1394"],
}


def load_module():
    spec = importlib.util.spec_from_file_location("import_mit_exercises", SCRIPT_PATH)
    module = importlib.util.module_from_spec(spec)
    assert spec.loader is not None
    spec.loader.exec_module(module)
    return module


def make_source_row(
    source_id: str,
    name: str,
    *,
    body_part: str = "back",
    category: str | None = None,
    equipment: str = "cable",
    target: str = "lats",
    muscle_group: str = "biceps",
    secondary_muscles: list[str] | None = None,
) -> dict[str, object]:
    category = category or body_part
    secondary_muscles = secondary_muscles or ["biceps", "forearms"]
    instructions = {lang: f"{name} instructions {lang}" for lang in LANGUAGES}
    instruction_steps = {
        lang: [f"{name} step 1 {lang}", f"{name} step 2 {lang}"] for lang in LANGUAGES
    }
    return {
        "id": source_id,
        "name": name,
        "category": category,
        "body_part": body_part,
        "equipment": equipment,
        "target": target,
        "muscle_group": muscle_group,
        "secondary_muscles": secondary_muscles,
        "instructions": instructions,
        "instruction_steps": instruction_steps,
        "media_id": f"media-{source_id}",
        "image": f"images/{source_id}.jpg",
        "gif_url": f"videos/{source_id}.gif",
        "attribution": "© Gym visual — https://gymvisual.com/",
        "created_at": "2026-03-18T12:31:32.875385+00:00",
    }


def make_existing_row(
    row_id: str,
    name_en: str,
    *,
    name_zh: str,
    muscle_group: str = "back",
    equipment: str = "cable",
    primary_muscles: list[str] | None = None,
    secondary_muscles: list[str] | None = None,
    weights: tuple[float | None, float | None, float | None] = (60.0, 45.0, 30.0),
    media_key: str | None = None,
) -> dict[str, object]:
    primary_muscles = primary_muscles or ["lats"]
    secondary_muscles = secondary_muscles or ["biceps", "forearms"]
    row = {
        "id": row_id,
        "nameEn": name_en,
        "nameZh": name_zh,
        "muscleGroup": muscle_group,
        "equipment": equipment,
        "primaryMuscles": primary_muscles,
        "secondaryMuscles": secondary_muscles,
        "defaultWeightLow": weights[0],
        "defaultWeightMid": weights[1],
        "defaultWeightHigh": weights[2],
    }
    if media_key is not None:
        row["mediaKey"] = media_key
    return row


def app_fields(row: dict[str, object]) -> dict[str, object]:
    return {
        k: v
        for k, v in row.items()
        if k not in {"source", "sourceData", "legacyNames"}
    }


class ImportMITExercisesTests(unittest.TestCase):
    @classmethod
    def setUpClass(cls) -> None:
        cls.module = load_module()

    def test_verify_source_bytes_rejects_checksum_mismatch(self) -> None:
        provenance = {"sha256": "0" * 64}
        with self.assertRaisesRegex(ValueError, "SHA-256"):
            self.module.verify_source_bytes(b"[]", provenance)

    def test_derive_muscles_rejects_whitespace_only_target(self) -> None:
        source_row = make_source_row(
            "missing-target",
            "invalid primary fallback",
            target="   ",
            muscle_group="biceps",
        )

        with self.assertRaisesRegex(ValueError, "missing target"):
            self.module.derive_muscles(source_row)

    def test_derive_muscles_preserves_ordered_non_primary_duplicates(self) -> None:
        source_row = make_source_row(
            "duplicate-secondaries",
            "duplicate secondary muscles",
            target="lats",
            secondary_muscles=["biceps", "biceps", "lats", "forearms", "biceps"],
        )

        _, primary, secondary = self.module.derive_muscles(source_row)

        self.assertEqual(primary, ["lats"])
        self.assertEqual(secondary, ["biceps", "biceps", "forearms", "biceps"])

    def test_equipment_map_covers_all_28_upstream_values(self) -> None:
        self.assertEqual(self.module.EQUIPMENT_MAP, EXPECTED_EQUIPMENT_MAP)
        self.assertEqual(set(self.module.EQUIPMENT_MAP.values()), APP_EQUIPMENT_VALUES)

    def test_reconcile_catalog_preserves_duplicates_and_is_byte_stable(self) -> None:
        source_existing = make_source_row("1001", "cable pulldown")
        source_name_match = make_source_row(
            "2001",
            "tire flip",
            body_part="upper legs",
            category="upper legs",
            equipment="tire",
            target="glutes",
            muscle_group="quads",
            secondary_muscles=["quads", "hamstrings"],
        )
        source_duplicate = make_source_row(
            "2002",
            "tire flip",
            body_part="upper legs",
            category="upper legs",
            equipment="tire",
            target="glutes",
            muscle_group="quads",
            secondary_muscles=["quads", "hamstrings"],
        )
        source_new = make_source_row(
            "3001",
            "band face pull",
            body_part="shoulders",
            category="shoulders",
            equipment="band",
            target="rear delts",
            muscle_group="traps",
            secondary_muscles=["traps", "upper back"],
        )
        verified_rows = [source_existing, source_name_match, source_duplicate, source_new]

        existing_catalog = {
            "version": "4",
            "exercises": [
                make_existing_row(
                    self.module.new_preset_id("1001"),
                    "Legacy Cable Pulldown",
                    name_zh="高位下拉",
                    muscle_group="arms",
                    equipment="machine",
                    primary_muscles=["biceps"],
                    secondary_muscles=["forearms"],
                    weights=(70.0, 55.0, 40.0),
                    media_key="legacy-cable",
                ),
                make_existing_row(
                    "550e8400-e29b-41d4-a716-446655440285",
                    "Tire Flip",
                    name_zh="轮胎翻转",
                    muscle_group="fullBody",
                    equipment="barbell",
                    primary_muscles=["legs"],
                    secondary_muscles=["back"],
                    weights=(110.0, 90.0, 70.0),
                    media_key="legacy-tire",
                ),
                make_existing_row(
                    "550e8400-e29b-41d4-a716-446655440999",
                    "VitalStride Original",
                    name_zh="VitalStride 原创动作",
                    muscle_group="core",
                    equipment="bodyweight",
                    primary_muscles=["abs"],
                    secondary_muscles=["obliques"],
                    weights=(None, None, None),
                    media_key="vital-only",
                ),
            ],
        }
        provenance = {
            "sha256": hashlib.sha256(json.dumps(verified_rows, ensure_ascii=False).encode("utf-8")).hexdigest(),
            "legacyImportedSourceIds": ["1001"],
        }

        catalog_one, report_one = self.module.reconcile_catalog(existing_catalog, verified_rows, provenance)
        catalog_two, report_two = self.module.reconcile_catalog(catalog_one, verified_rows, provenance)

        self.assertEqual(catalog_one["version"], "5")
        self.assertEqual(
            json.dumps(catalog_one, ensure_ascii=False, indent=2),
            json.dumps(catalog_two, ensure_ascii=False, indent=2),
        )
        self.assertEqual(
            json.dumps(report_one, ensure_ascii=False, indent=2),
            json.dumps(report_two, ensure_ascii=False, indent=2),
        )

        summary = report_one["summary"]
        self.assertEqual(summary["catalogExerciseCount"], 5)
        self.assertEqual(summary["upstreamBackedCount"], 4)
        self.assertEqual(summary["vitalStrideOnlyCount"], 1)
        self.assertEqual(summary["matchedByExistingUUIDCount"], 1)
        self.assertEqual(summary["matchedByOriginalNameCount"], 1)
        self.assertEqual(summary["newUpstreamCount"], 2)
        self.assertEqual(summary["ambiguityCount"], 0)
        self.assertEqual(summary["collisionCount"], 0)

        rows_by_source_id = {
            row["sourceData"]["id"]: row
            for row in catalog_one["exercises"]
            if row["source"] == "hasaneyldrm/exercises-dataset"
        }
        self.assertEqual(set(rows_by_source_id), {"1001", "2001", "2002", "3001"})

        cable = rows_by_source_id["1001"]
        self.assertEqual(cable["id"], self.module.new_preset_id("1001"))
        self.assertEqual(cable["nameEn"], "Cable Pulldown")
        self.assertEqual(cable["legacyNames"], ["Legacy Cable Pulldown"])
        self.assertEqual(cable["nameZh"], "高位下拉")
        self.assertEqual(cable["mediaKey"], "legacy-cable")
        self.assertEqual(cable["defaultWeightLow"], 70.0)
        self.assertEqual(cable["defaultWeightMid"], 55.0)
        self.assertEqual(cable["defaultWeightHigh"], 40.0)
        self.assertEqual(cable["muscleGroup"], "back")
        self.assertEqual(cable["equipment"], "cable")
        self.assertEqual(cable["primaryMuscles"], ["lats"])
        self.assertEqual(cable["secondaryMuscles"], ["biceps", "forearms"])
        self.assertEqual(cable["sourceData"], source_existing)
        self.assertEqual(set(cable["sourceData"]["instructions"].keys()), set(LANGUAGES))
        self.assertEqual(set(cable["sourceData"]["instruction_steps"].keys()), set(LANGUAGES))

        inherited = rows_by_source_id["2001"]
        self.assertEqual(inherited["id"], "550e8400-e29b-41d4-a716-446655440285")
        self.assertEqual(inherited["nameZh"], "轮胎翻转")
        self.assertEqual(inherited["mediaKey"], "legacy-tire")
        self.assertEqual(inherited["equipment"], "tire")
        self.assertEqual(inherited["sourceData"], source_name_match)
        self.assertNotIn("legacyNames", inherited)
        duplicate = rows_by_source_id["2002"]
        self.assertEqual(duplicate["id"], self.module.new_preset_id("2002"))
        self.assertEqual(duplicate["nameZh"], "Tire Flip")
        self.assertEqual(duplicate["equipment"], "tire")
        self.assertEqual(duplicate["sourceData"], source_duplicate)
        self.assertIsNone(duplicate["defaultWeightLow"])
        self.assertIsNone(duplicate["defaultWeightMid"])
        self.assertIsNone(duplicate["defaultWeightHigh"])
        self.assertNotIn("mediaKey", duplicate)

        band = rows_by_source_id["3001"]
        self.assertEqual(band["equipment"], "band")
        self.assertEqual(band["sourceData"], source_new)
        self.assertNotIn("legacyNames", band)

        vital_only = next(
            row for row in catalog_one["exercises"] if row["source"] == "vitalstride"
        )
        self.assertEqual(vital_only["id"], "550e8400-e29b-41d4-a716-446655440999")
        self.assertEqual(app_fields(vital_only), app_fields(existing_catalog["exercises"][2]))
        self.assertNotIn("sourceData", vital_only)
        self.assertNotIn("legacyNames", vital_only)

        self.assertEqual(
            report_one["legacyAliases"],
            [
                {
                    "sourceId": "1001",
                    "catalogId": self.module.new_preset_id("1001"),
                    "legacyNames": ["Legacy Cable Pulldown"],
                }
            ],
        )

        duplicate_groups = {
            group["normalizedName"]: group["sourceIds"]
            for group in report_one["duplicateNameGroups"]
        }
        self.assertEqual(duplicate_groups, {"tire flip": ["2001", "2002"]})

    def test_reconcile_catalog_rejects_ambiguous_name_matches(self) -> None:
        source_row = make_source_row("4001", "close grip push up", body_part="chest", category="chest", equipment="body weight", target="pectorals")
        existing_catalog = {
            "version": "4",
            "exercises": [
                make_existing_row("legacy-1", "Close-Grip Push-Up", name_zh="窄距俯卧撑 A", muscle_group="chest", equipment="bodyweight"),
                make_existing_row("legacy-2", "Close Grip Push Up", name_zh="窄距俯卧撑 B", muscle_group="chest", equipment="bodyweight"),
            ],
        }
        provenance = {"sha256": "irrelevant", "legacyImportedSourceIds": []}
        with self.assertRaisesRegex(ValueError, "ambiguous"):
            self.module.reconcile_catalog(existing_catalog, [source_row], provenance)

    def test_reconcile_catalog_rejects_catalog_id_collisions(self) -> None:
        existing_catalog = {
            "version": "4",
            "exercises": [
                make_existing_row("duplicate-id", "Legacy A", name_zh="旧动作 A"),
                make_existing_row("duplicate-id", "Legacy B", name_zh="旧动作 B"),
            ],
        }
        provenance = {"sha256": "irrelevant", "legacyImportedSourceIds": []}
        with self.assertRaisesRegex(ValueError, "collision"):
            self.module.reconcile_catalog(existing_catalog, [make_source_row("5001", "row")], provenance)


class CheckedInExerciseCatalogTests(unittest.TestCase):
    def test_provenance_manifest_is_pinned(self) -> None:
        manifest = json.loads(PROVENANCE_PATH.read_text(encoding="utf-8"))
        self.assertEqual(manifest["commit"], "7455efae41b330c265e7cd4b78dfa848e7ce5ebd")
        self.assertEqual(
            manifest["sha256"],
            "656634224b8977b99a6d765470ee123260d4979715eaa4e7c0b7c8bb0d79f93d",
        )
        self.assertEqual(
            manifest["sourceSnapshotTimestamp"],
            "2026-07-16T06:50:40Z",
        )
        self.assertTrue(manifest["url"].endswith("/7455efae41b330c265e7cd4b78dfa848e7ce5ebd/data/exercises.json"))
        self.assertEqual(len(manifest["legacyImportedSourceIds"]), 1135)
        self.assertEqual(
            manifest["legacyNamesBySourceId"],
            {
                "0027": ["Barbell Bent-Over Row"],
                "0238": ["Cable Straight-Arm Pulldown"],
                "0438": ["Dumbbell W Press"],
                "0631": ["Muscle-Up"],
                "1273": ["Clap Push-Up"],
                "1429": ["Wide-Grip Pull-Up"],
                "3294": ["Archer Push-Up"],
            },
        )

    def test_checked_in_v9_catalog_and_source_data_are_consistent(self) -> None:
        catalog = json.loads(CATALOG_PATH.read_text(encoding="utf-8"))
        aliases = json.loads(ALIASES_PATH.read_text(encoding="utf-8"))
        xcstrings = json.loads(XCSTRINGS_PATH.read_text(encoding="utf-8"))
        source_data = json.loads(SOURCE_DATA_PATH.read_text(encoding="utf-8"))
        report = json.loads(REPORT_PATH.read_text(encoding="utf-8"))

        self.assertEqual(catalog["version"], "10")
        self.assertEqual(aliases["version"], "10")
        self.assertEqual(len(catalog["exercises"]), 340)
        self.assertLess(CATALOG_PATH.stat().st_size, 120_000)
        self.assertNotIn("equipmentKeywords", catalog)
        self.assertNotIn("searchSynonymGroups", catalog)
        self.assertIn("equipmentKeywords", aliases)
        self.assertIn("searchSynonymGroups", aliases)
        self.assertIn("keywordsByPresetID", aliases)
        self.assertEqual(len(aliases["keywordsByPresetID"]), 66)
        self.assertFalse((REPO_ROOT / "VitalStride" / "Resources" / "exercises.json").exists())
        self.assertFalse(LEGACY_BUNDLE_SOURCE_DATA_PATH.exists())
        self.assertTrue(SOURCE_DATA_PATH.exists())
        self.assertTrue(XCSTRINGS_PATH.exists())

        upstream_rows = [row for row in catalog["exercises"] if row["source"] == "hasaneyldrm/exercises-dataset"]
        vital_rows = [row for row in catalog["exercises"] if row["source"] == "vitalstride"]
        self.assertEqual(len(upstream_rows), 82)
        self.assertEqual(len(vital_rows), 258)
        self.assertEqual(len(source_data), 82)
        self.assertEqual({row["id"] for row in upstream_rows}, set(source_data.keys()))

        covered = [row for row in catalog["exercises"] if row.get("mediaKey")]
        self.assertGreaterEqual(len(covered) / len(catalog["exercises"]), 0.70)
        upstream_nulled_ids = {
            "1298bc08-d1f2-5836-a923-81f4c2e019fa",
            "f1b2e5c0-a086-5231-9dcd-828ded8ec72d",
        }
        for row in upstream_rows:
            if row["id"] in upstream_nulled_ids:
                self.assertIsNone(row.get("mediaKey"))
            else:
                self.assertTrue(row.get("mediaKey"))

        source_ids = [source_data[row["id"]]["id"] for row in upstream_rows]
        self.assertEqual(len(source_ids), 82)
        self.assertEqual(len(set(source_ids)), 82)

        xcstrings_strings = xcstrings["strings"]
        for row in catalog["exercises"]:
            self.assertNotIn("sourceData", row)
            self.assertNotIn("nameEn", row)
            self.assertNotIn("nameZh", row)
            self.assertNotIn("searchKeywords", row)
            name_key = row["nameKey"]
            entry = xcstrings_strings[name_key]["localizations"]
            name_en = entry["en"]["stringUnit"]["value"]
            name_zh = entry["zh-Hans"]["stringUnit"]["value"]
            self.assertNotEqual(name_zh, name_en)
            self.assertNotIn("в°", name_en)
            self.assertNotIn("в°", name_zh)

        for row in upstream_rows:
            sd = source_data[row["id"]]
            self.assertIn(row["equipment"], APP_EQUIPMENT_VALUES)
            self.assertEqual(set(sd["instructions"].keys()), set(LANGUAGES))
            self.assertEqual(set(sd["instruction_steps"].keys()), set(LANGUAGES))
            self.assertEqual(
                set(sd.keys()),
                {
                    "id",
                    "name",
                    "category",
                    "body_part",
                    "equipment",
                    "target",
                    "muscle_group",
                    "secondary_muscles",
                    "instructions",
                    "instruction_steps",
                    "media_id",
                    "image",
                    "gif_url",
                    "attribution",
                    "created_at",
                },
            )

        duplicate_groups = {
            group["normalizedName"]: sorted(group["sourceIds"])
            for group in report["duplicateNameGroups"]
        }
        self.assertEqual(duplicate_groups, EXPECTED_DUPLICATE_GROUPS)

        self.assertEqual(
            report["summary"],
            {
                "catalogExerciseCount": 1558,
                "upstreamBackedCount": 1324,
                "vitalStrideOnlyCount": 234,
                "matchedByExistingUUIDCount": 1135,
                "matchedByOriginalNameCount": 66,
                "newUpstreamCount": 123,
                "ambiguityCount": 0,
                "collisionCount": 0,
            },
        )

    def test_no_media_binaries_are_vendored(self) -> None:
        forbidden = []
        for root in [REPO_ROOT / "docs", REPO_ROOT / "scripts", REPO_ROOT / "VitalStride" / "Resources"]:
            forbidden.extend(root.rglob("*.jpg"))
            forbidden.extend(root.rglob("*.gif"))
            forbidden.extend(p for p in root.rglob("videos") if p.is_dir())
        self.assertEqual(forbidden, [])

    def test_exercise_media_heic_contract_and_notice(self) -> None:
        catalog = json.loads(CATALOG_PATH.read_text(encoding="utf-8"))
        media_keys = {row["mediaKey"] for row in catalog["exercises"] if row.get("mediaKey")}
        self.assertTrue(MEDIA_DIR.is_dir())

        actual_files = sorted(p for p in MEDIA_DIR.iterdir() if p.is_file())
        self.assertTrue(all(p.suffix == ".heic" for p in actual_files))
        actual_stems = {p.stem for p in actual_files}
        self.assertEqual(actual_stems, media_keys)

        total_bytes = sum(p.stat().st_size for p in actual_files)
        self.assertLess(total_bytes, 2 * 1024 * 1024)
        self.assertTrue(all(p.stat().st_size > 0 for p in actual_files))

        notice = NOTICE_PATH.read_text(encoding="utf-8")
        self.assertIn("© Gym visual — https://gymvisual.com/", notice)
        self.assertIn("App Store", notice)
        self.assertIn("docs/data/exercises-source-data.json", notice)

    def test_importer_dual_file_load_reconcile_guard_and_split(self) -> None:
        module = load_module()
        hydrated = module.load_existing_catalog()
        self.assertEqual(hydrated["version"], "10")
        self.assertEqual(len(hydrated["exercises"]), 340)
        self.assertTrue(all(row.get("nameEn") and row.get("nameZh") for row in hydrated["exercises"]))
        upstream_with_sd = [
            row for row in hydrated["exercises"]
            if row.get("source") == "hasaneyldrm/exercises-dataset" and "sourceData" in row
        ]
        self.assertEqual(len(upstream_with_sd), 82)

        # Guard: legacy v5 full-dataset importer must refuse to overwrite curated v10 catalog by default.
        with self.assertRaisesRegex(ValueError, "Refusing to overwrite localized catalog v10"):
            module.ensure_writable_target_version(hydrated)
        with self.assertRaisesRegex(ValueError, "Refusing to overwrite localized catalog v10"):
            module.ensure_writable_target_version(hydrated, allow_overwrite=True)

        # Reconcile + split preserves searchKeywords on upstream rows and keeps version accurate ("5").
        sample_upstream = upstream_with_sd[0]
        source_row = sample_upstream["sourceData"]
        aliases = json.loads(ALIASES_PATH.read_text(encoding="utf-8"))
        existing_subset = {
            "version": "9",
            "equipmentKeywords": aliases["equipmentKeywords"],
            "searchSynonymGroups": aliases["searchSynonymGroups"],
            "exercises": [
                {
                    **sample_upstream,
                    "searchKeywords": ["龙门架", "cable"],
                }
            ],
        }
        provenance = {
            "sha256": hashlib.sha256(json.dumps([source_row], ensure_ascii=False).encode("utf-8")).hexdigest(),
            "legacyImportedSourceIds": [source_row["id"]],
        }
        reconciled, _ = module.reconcile_catalog(existing_subset, [source_row], provenance)
        lightweight, source_data = module.split_catalog_for_storage(
            reconciled,
            preserve_from=existing_subset,
        )
        self.assertEqual(lightweight["version"], "5")
        self.assertEqual(len(lightweight["exercises"]), 1)
        self.assertEqual(lightweight["exercises"][0].get("searchKeywords"), ["龙门架", "cable"])
        self.assertNotIn("sourceData", lightweight["exercises"][0])
        self.assertEqual(set(source_data.keys()), {sample_upstream["id"]})
        self.assertIn("equipmentKeywords", lightweight)
        self.assertIn("searchSynonymGroups", lightweight)

    def test_importer_cli_blocks_allow_uncurated_overwrite_on_v9(self) -> None:
        module = load_module()
        with tempfile.TemporaryDirectory() as tmp:
            tmp_path = Path(tmp)
            catalog_copy = tmp_path / "exercises-catalog.json"
            aliases_copy = tmp_path / "exercises-search-aliases.json"
            xcstrings_copy = tmp_path / "Exercises.xcstrings"
            source_data_copy = tmp_path / "exercises-source-data.json"
            report_copy = tmp_path / "mit-reconciliation-report.json"
            source_fixture = tmp_path / "source.json"

            catalog_bytes = CATALOG_PATH.read_bytes()
            aliases_bytes = ALIASES_PATH.read_bytes()
            xcstrings_bytes = (REPO_ROOT / "VitalStride" / "Resources" / "Exercises.xcstrings").read_bytes()
            source_data_bytes = SOURCE_DATA_PATH.read_bytes()
            report_bytes = b'{"sentinel": true}\n'

            catalog_copy.write_bytes(catalog_bytes)
            aliases_copy.write_bytes(aliases_bytes)
            xcstrings_copy.write_bytes(xcstrings_bytes)
            source_data_copy.write_bytes(source_data_bytes)
            report_copy.write_bytes(report_bytes)

            sample_source = next(iter(json.loads(source_data_bytes.decode("utf-8")).values()))
            source_bytes = json.dumps([sample_source], ensure_ascii=False).encode("utf-8")
            source_fixture.write_bytes(source_bytes)
            provenance_copy = tmp_path / "provenance.json"
            provenance_copy.write_text(
                json.dumps(
                    {
                        "url": "https://example.invalid/source.json",
                        "sha256": hashlib.sha256(source_bytes).hexdigest(),
                        "legacyImportedSourceIds": [sample_source["id"]],
                    }
                ),
                encoding="utf-8",
            )

            original_paths = (
                module.JSON_PATH,
                module.SOURCE_DATA_PATH,
                module.REPORT_PATH,
                module.PROVENANCE_PATH,
                module.XCSTRINGS_PATH,
            )
            try:
                module.JSON_PATH = catalog_copy
                module.SOURCE_DATA_PATH = source_data_copy
                module.REPORT_PATH = report_copy
                module.PROVENANCE_PATH = provenance_copy
                module.XCSTRINGS_PATH = xcstrings_copy

                for cli_args in (
                    ["--source", str(source_fixture), "--allow-uncurated-overwrite"],
                    ["--source", str(source_fixture), "--dry-run", "--allow-uncurated-overwrite"],
                ):
                    exit_code = module.main(cli_args)
                    self.assertEqual(exit_code, 1, f"Expected exit 1 for {cli_args}")
                    self.assertEqual(catalog_copy.read_bytes(), catalog_bytes)
                    self.assertEqual(aliases_copy.read_bytes(), aliases_bytes)
                    self.assertEqual(xcstrings_copy.read_bytes(), xcstrings_bytes)
                    self.assertEqual(source_data_copy.read_bytes(), source_data_bytes)
                    self.assertEqual(report_copy.read_bytes(), report_bytes)

                # Pure --dry-run remains strictly read-only and exits 0 without touching any file.
                self.assertEqual(module.main(["--source", str(source_fixture), "--dry-run"]), 0)
                self.assertEqual(catalog_copy.read_bytes(), catalog_bytes)
                self.assertEqual(aliases_copy.read_bytes(), aliases_bytes)
                self.assertEqual(xcstrings_copy.read_bytes(), xcstrings_bytes)
                self.assertEqual(source_data_copy.read_bytes(), source_data_bytes)
                self.assertEqual(report_copy.read_bytes(), report_bytes)
            finally:
                (
                    module.JSON_PATH,
                    module.SOURCE_DATA_PATH,
                    module.REPORT_PATH,
                    module.PROVENANCE_PATH,
                    module.XCSTRINGS_PATH,
                ) = original_paths


if __name__ == "__main__":
    unittest.main()
