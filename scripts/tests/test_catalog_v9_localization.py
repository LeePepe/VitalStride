import importlib.util
import json
import tempfile
import unittest
from pathlib import Path


REPO_ROOT = Path(__file__).resolve().parents[2]
CATALOG_PATH = REPO_ROOT / "VitalStride" / "Resources" / "exercises-catalog.json"
ALIASES_PATH = REPO_ROOT / "VitalStride" / "Resources" / "exercises-search-aliases.json"
XCSTRINGS_PATH = REPO_ROOT / "VitalStride" / "Resources" / "Exercises.xcstrings"


def load_script(name: str, filename: str):
    path = REPO_ROOT / "scripts" / filename
    spec = importlib.util.spec_from_file_location(name, path)
    module = importlib.util.module_from_spec(spec)
    assert spec.loader is not None
    spec.loader.exec_module(module)
    return module


class CatalogV9LocalizationTests(unittest.TestCase):
    @classmethod
    def setUpClass(cls) -> None:
        cls.builder = load_script("build_catalog_v9_localization", "build_catalog_v9_localization.py")
        cls.validator = load_script("validate_exercise_muscles", "validate_exercise_muscles.py")
        cls.v8_builder = load_script("build_catalog_v8_media", "build_catalog_v8_media.py")
        cls.backfill = load_script("backfill_exercise_defaults", "backfill_exercise_defaults.py")
        cls.importer = load_script("import_mit_exercises", "import_mit_exercises.py")

    def test_xcstrings_and_v9_catalog_parity(self) -> None:
        catalog = json.loads(CATALOG_PATH.read_text(encoding="utf-8"))
        aliases = json.loads(ALIASES_PATH.read_text(encoding="utf-8"))
        xcstrings = json.loads(XCSTRINGS_PATH.read_text(encoding="utf-8"))

        self.assertGreaterEqual(int(catalog["version"]), 9)
        self.assertEqual(aliases["version"], catalog["version"])
        self.assertEqual(xcstrings["sourceLanguage"], "en")
        self.assertEqual(xcstrings["version"], "1.0")

        exercises = catalog["exercises"]
        self.assertEqual(len(exercises), 340)

        catalog_keys = [row["nameKey"] for row in exercises]
        self.assertEqual(len(set(catalog_keys)), 340)
        for row in exercises:
            self.assertNotIn("nameEn", row)
            self.assertNotIn("nameZh", row)
            self.assertNotIn("searchKeywords", row)
            self.assertRegex(row["nameKey"], r"^exercise\.[a-z0-9]+(?:_[a-z0-9]+)*$")

        strings = xcstrings["strings"]
        self.assertEqual(set(strings.keys()), set(catalog_keys))
        for key, entry in strings.items():
            self.assertEqual(entry.get("extractionState"), "manual")
            locs = entry["localizations"]
            for lang in ("en", "zh-Hans"):
                unit = locs[lang]["stringUnit"]
                self.assertEqual(unit["state"], "translated")
                self.assertTrue(isinstance(unit["value"], str) and unit["value"].strip())

        self.assertEqual(self.builder.main(["--check"]), 0)

    def test_validate_exercise_muscles_passes_on_v9_and_fails_fast_on_missing_key(self) -> None:
        self.assertEqual(self.validator.main(), 0)

        with tempfile.TemporaryDirectory() as tmp:
            tmp_dir = Path(tmp)
            bad_catalog = tmp_dir / "catalog.json"
            bad_xcstrings = tmp_dir / "Exercises.xcstrings"

            # Case 1: missing nameKey
            bad_catalog.write_text(
                json.dumps({"version": "9", "exercises": [{"id": "ex-1", "muscleGroup": "back"}]}),
                encoding="utf-8",
            )
            bad_xcstrings.write_text(
                json.dumps({"sourceLanguage": "en", "version": "1.0", "strings": {}}),
                encoding="utf-8",
            )
            with self.assertRaisesRegex(ValueError, "missing required nameKey"):
                self.validator.load_catalog(bad_catalog, bad_xcstrings)

            # Case 2: nameKey absent from Exercises.xcstrings
            bad_catalog.write_text(
                json.dumps(
                    {
                        "version": "9",
                        "exercises": [{"id": "ex-1", "nameKey": "exercise.nonexistent", "muscleGroup": "back"}],
                    }
                ),
                encoding="utf-8",
            )
            with self.assertRaisesRegex(ValueError, "missing en/zh-Hans entry"):
                self.validator.load_catalog(bad_catalog, bad_xcstrings)

            # Case 3: nameKey present in en only, missing zh-Hans
            bad_xcstrings.write_text(
                json.dumps(
                    {
                        "sourceLanguage": "en",
                        "version": "1.0",
                        "strings": {
                            "exercise.nonexistent": {
                                "extractionState": "manual",
                                "localizations": {
                                    "en": {"stringUnit": {"state": "translated", "value": "Test"}}
                                },
                            }
                        },
                    }
                ),
                encoding="utf-8",
            )
            with self.assertRaisesRegex(ValueError, "missing en/zh-Hans entry"):
                self.validator.load_catalog(bad_catalog, bad_xcstrings)

    def test_legacy_writers_refuse_to_overwrite_v9(self) -> None:
        v9_catalog = json.loads(CATALOG_PATH.read_text(encoding="utf-8"))
        ver = v9_catalog["version"]

        # build_catalog_v8_media.py must reject v9+ both via helper and CLI entrypoint.
        with self.assertRaisesRegex(ValueError, f"Refusing to overwrite catalog v{ver}"):
            self.v8_builder.ensure_writable_target_version(v9_catalog)
        self.assertEqual(self.v8_builder.main(["--skip-download"]), 1)

        # backfill_exercise_defaults.py must reject v9+ both via helper and CLI entrypoint.
        with self.assertRaisesRegex(ValueError, f"Refusing to run legacy defaults backfill on catalog v{ver}"):
            self.backfill.ensure_writable_legacy_catalog(v9_catalog)
        self.assertEqual(self.backfill.main(), 1)

        # import_mit_exercises.py must refuse to overwrite v9+.
        with self.assertRaisesRegex(ValueError, f"Refusing to overwrite localized catalog v{ver}"):
            self.importer.ensure_writable_target_version(v9_catalog)
        with self.assertRaisesRegex(ValueError, f"Refusing to overwrite localized catalog v{ver}"):
            self.importer.ensure_writable_target_version(v9_catalog, allow_overwrite=True)


if __name__ == "__main__":
    unittest.main()
