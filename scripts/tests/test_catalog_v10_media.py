import importlib.util
import json
import unittest
from pathlib import Path


REPO_ROOT = Path(__file__).resolve().parents[2]
CATALOG_PATH = REPO_ROOT / "VitalStride" / "Resources" / "exercises-catalog.json"
V8_FIXTURE_PATH = REPO_ROOT / "VitalStrideTests" / "Fixtures" / "exercises-catalog-v8.json"
MEDIA_DIR = REPO_ROOT / "VitalStride" / "Resources" / "ExerciseMedia"
ANIMATED_MEDIA_DIR = REPO_ROOT / "VitalStride" / "Resources" / "ExerciseMediaAnimated"
PROJECT_YML_PATH = REPO_ROOT / "project.yml"

EXPECTED_REPLACEMENTS = {
    "550e8400-e29b-41d4-a716-446655440076": "2143-RSOsp5d",
    "550e8400-e29b-41d4-a716-446655440090": "0705-RKjH6Lt",
    "550e8400-e29b-41d4-a716-446655440114": "0296-RxayqAZ",
    "550e8400-e29b-41d4-a716-446655440127": "1719-gx7s7uF",
    "550e8400-e29b-41d4-a716-446655440130": "2616-4c9BhzB",
    "550e8400-e29b-41d4-a716-446655440131": "0245-xBYcQHj",
    "550e8400-e29b-41d4-a716-446655440146": "3542-jgbvVJ0",
    "550e8400-e29b-41d4-a716-446655440153": "0118-SzX3uzM",
    "550e8400-e29b-41d4-a716-446655440166": "0553-blBXysN",
    "550e8400-e29b-41d4-a716-446655440171": "0348-53Ttlck",
    "550e8400-e29b-41d4-a716-446655440172": "0311-AQ0mC4Y",
    "550e8400-e29b-41d4-a716-446655440215": "0374-mwpPcr1",
    "550e8400-e29b-41d4-a716-446655440231": "1748-6CKUx7o",
    "550e8400-e29b-41d4-a716-446655440242": "1764-VEcJRo2",
    "550e8400-e29b-41d4-a716-446655440303": "0180-hvV79Si",
    "550e8400-e29b-41d4-a716-446655440306": "1318-yaMIo4D",
    "550e8400-e29b-41d4-a716-446655440307": "0158-7saC5zz",
}

EXPECTED_NULLED_IDS = {
    "1298bc08-d1f2-5836-a923-81f4c2e019fa",
    "f1b2e5c0-a086-5231-9dcd-828ded8ec72d",
    "550e8400-e29b-41d4-a716-446655440017",
    "550e8400-e29b-41d4-a716-446655440093",
    "550e8400-e29b-41d4-a716-446655440095",
    "550e8400-e29b-41d4-a716-446655440112",
    "550e8400-e29b-41d4-a716-446655440113",
    "550e8400-e29b-41d4-a716-446655440118",
    "550e8400-e29b-41d4-a716-446655440135",
    "550e8400-e29b-41d4-a716-446655440152",
    "550e8400-e29b-41d4-a716-446655440164",
    "550e8400-e29b-41d4-a716-446655440165",
    "550e8400-e29b-41d4-a716-446655440168",
    "550e8400-e29b-41d4-a716-446655440181",
    "550e8400-e29b-41d4-a716-446655440186",
    "550e8400-e29b-41d4-a716-446655440196",
    "550e8400-e29b-41d4-a716-446655440208",
    "550e8400-e29b-41d4-a716-446655440213",
    "550e8400-e29b-41d4-a716-446655440217",
    "550e8400-e29b-41d4-a716-446655440241",
    "550e8400-e29b-41d4-a716-446655440262",
    "550e8400-e29b-41d4-a716-446655440272",
    "550e8400-e29b-41d4-a716-446655440273",
    "550e8400-e29b-41d4-a716-446655440292",
    "550e8400-e29b-41d4-a716-446655440308",
    "550e8400-e29b-41d4-a716-446655440309",
    "550e8400-e29b-41d4-a716-446655440316",
    "550e8400-e29b-41d4-a716-446655440317",
}

EXPECTED_EQUIPMENT_FIXES = {
    "550e8400-e29b-41d4-a716-446655440057": "wheel_roller",
    "550e8400-e29b-41d4-a716-446655440119": "weighted",
    "550e8400-e29b-41d4-a716-446655440254": "stability_ball",
    "550e8400-e29b-41d4-a716-446655440290": "medicine_ball",
}


def load_v10_builder():
    path = REPO_ROOT / "scripts" / "build_catalog_v10_media.py"
    spec = importlib.util.spec_from_file_location("build_catalog_v10_media", path)
    module = importlib.util.module_from_spec(spec)
    assert spec.loader is not None
    spec.loader.exec_module(module)
    return module


class CatalogV10MediaTests(unittest.TestCase):
    @classmethod
    def setUpClass(cls) -> None:
        cls.builder = load_v10_builder()

    def test_v10_offline_check_and_one_to_one_asset_parity(self) -> None:
        self.assertEqual(self.builder.main(["--check"]), 0)

        catalog = json.loads(CATALOG_PATH.read_text(encoding="utf-8"))
        v8_catalog = json.loads(V8_FIXTURE_PATH.read_text(encoding="utf-8"))
        self.assertEqual(catalog["version"], "10")
        self.assertEqual(
            [row["id"] for row in catalog["exercises"]],
            [row["id"] for row in v8_catalog["exercises"]],
        )

        by_id = {row["id"]: row for row in catalog["exercises"]}
        v8_by_id = {row["id"]: row for row in v8_catalog["exercises"]}

        self.assertEqual(len(EXPECTED_REPLACEMENTS), 17)
        self.assertEqual(len(EXPECTED_NULLED_IDS), 28)
        for ex_id, expected_key in EXPECTED_REPLACEMENTS.items():
            self.assertEqual(by_id[ex_id].get("mediaKey"), expected_key)
            self.assertNotEqual(v8_by_id[ex_id].get("mediaKey"), expected_key)

        for ex_id in EXPECTED_NULLED_IDS:
            self.assertIsNone(by_id[ex_id].get("mediaKey"))
            self.assertIsNotNone(v8_by_id[ex_id].get("mediaKey"))

        for ex_id, expected_eq in EXPECTED_EQUIPMENT_FIXES.items():
            self.assertEqual(by_id[ex_id]["equipment"], expected_eq)

        media_keys = {row["mediaKey"] for row in catalog["exercises"] if row.get("mediaKey")}
        heic_stems = {p.stem for p in MEDIA_DIR.iterdir() if p.is_file() and p.suffix == ".heic"}
        webp_stems = {p.stem for p in ANIMATED_MEDIA_DIR.iterdir() if p.is_file() and p.suffix == ".webp"}
        self.assertEqual(len(media_keys), 222)
        self.assertEqual(heic_stems, media_keys)
        self.assertEqual(webp_stems, media_keys)

        animated_bytes = sum(p.stat().st_size for p in ANIMATED_MEDIA_DIR.glob("*.webp"))
        self.assertLessEqual(animated_bytes, 10 * 1024 * 1024)

    def test_project_yml_excludes_animated_media_from_watch_and_widgets(self) -> None:
        project_yml = PROJECT_YML_PATH.read_text(encoding="utf-8")
        watch_block = project_yml.split("VitalStrideWatch Watch App:\n", 1)[1].split("  VitalStrideWidgets:\n", 1)[0]
        widgets_block = project_yml.split("  VitalStrideWidgets:\n", 1)[1].split("  VitalStrideWatchTests:\n", 1)[0]

        self.assertIn('- "ExerciseMedia"', watch_block)
        self.assertIn('- "ExerciseMediaAnimated"', watch_block)
        self.assertNotIn("VitalStride/Resources/ExerciseMediaAnimated", watch_block)
        self.assertNotIn("ExerciseMedia", widgets_block)
        self.assertNotIn("ExerciseMediaAnimated", widgets_block)


if __name__ == "__main__":
    unittest.main()
