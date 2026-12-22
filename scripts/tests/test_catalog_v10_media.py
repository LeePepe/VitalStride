import importlib.util
import json
import re
import struct
import sys
import unittest
from unittest import mock
from pathlib import Path


REPO_ROOT = Path(__file__).resolve().parents[2]
CATALOG_PATH = REPO_ROOT / "VitalStride" / "Resources" / "exercises-catalog.json"
V8_FIXTURE_PATH = REPO_ROOT / "VitalStrideTests" / "Fixtures" / "exercises-catalog-v8.json"
MAPPING_AUDIT_PATH = REPO_ROOT / "docs" / "data" / "exercise-media-mapping.json"
MEDIA_DIR = REPO_ROOT / "VitalStride" / "Resources" / "ExerciseMedia"
ANIMATED_MEDIA_DIR = REPO_ROOT / "VitalStride" / "Resources" / "ExerciseMediaAnimated"
PROJECT_YML_PATH = REPO_ROOT / "project.yml"
PBXPROJ_PATH = REPO_ROOT / "VitalStride.xcodeproj" / "project.pbxproj"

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


def build_synthetic_animated_webp(
    *,
    canvas_size: tuple[int, int] = (180, 180),
    animation_flag: bool = True,
    loop_count: int = 0,
    frame_count: int = 2,
    frame_size: tuple[int, int] = (180, 180),
    duration_ms: int = 120,
) -> bytes:
    chunks = bytearray()
    flags = 0x02 if animation_flag else 0x00
    vp8x_payload = (
        bytes([flags, 0, 0, 0])
        + (canvas_size[0] - 1).to_bytes(3, "little")
        + (canvas_size[1] - 1).to_bytes(3, "little")
    )
    chunks += b"VP8X" + struct.pack("<I", len(vp8x_payload)) + vp8x_payload

    if animation_flag:
        anim_payload = b"\xff\xff\xff\x00" + struct.pack("<H", loop_count)
        chunks += b"ANIM" + struct.pack("<I", len(anim_payload)) + anim_payload

    for _ in range(frame_count):
        anmf_header = (
            (0).to_bytes(3, "little")
            + (0).to_bytes(3, "little")
            + (frame_size[0] - 1).to_bytes(3, "little")
            + (frame_size[1] - 1).to_bytes(3, "little")
            + duration_ms.to_bytes(3, "little")
            + bytes([0x02])
        )
        vp8l_stub = b"VP8L" + struct.pack("<I", 4) + b"\x2f\x00\x00\x00"
        anmf_payload = anmf_header + vp8l_stub
        chunks += b"ANMF" + struct.pack("<I", len(anmf_payload)) + anmf_payload

    riff_size = 4 + len(chunks)
    return b"RIFF" + struct.pack("<I", riff_size) + b"WEBP" + bytes(chunks)


def parse_pbxproj_target_resources(pbxproj_text: str) -> dict[str, set[str]]:
    native_section = pbxproj_text.split("/* Begin PBXNativeTarget section */", 1)[1].split(
        "/* End PBXNativeTarget section */", 1
    )[0]
    resources_section = pbxproj_text.split("/* Begin PBXResourcesBuildPhase section */", 1)[1].split(
        "/* End PBXResourcesBuildPhase section */", 1
    )[0]

    phase_files: dict[str, set[str]] = {}
    phase_pattern = re.compile(
        r"([0-9A-F]{24})\s*/\*\s*Resources\s*\*/\s*=\s*\{\s*isa\s*=\s*PBXResourcesBuildPhase;.*?files\s*=\s*\((.*?)\);",
        re.DOTALL,
    )
    file_comment_pattern = re.compile(r"/\*\s*(.+?)\s+in\s+Resources\s*\*/")
    for phase_id, files_body in phase_pattern.findall(resources_section):
        phase_files[phase_id] = set(file_comment_pattern.findall(files_body))

    target_resources: dict[str, set[str]] = {}
    target_pattern = re.compile(
        r"[0-9A-F]{24}\s*/\*\s*([^\n*]+?)\s*\*/\s*=\s*\{\s*isa\s*=\s*PBXNativeTarget;.*?buildPhases\s*=\s*\((.*?)\);",
        re.DOTALL,
    )
    res_phase_ref = re.compile(r"([0-9A-F]{24})\s*/\*\s*Resources\s*\*/")
    for target_name, phases_body in target_pattern.findall(native_section):
        match = res_phase_ref.search(phases_body)
        target_resources[target_name] = phase_files.get(match.group(1), set()) if match else set()
    return target_resources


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
        self.assertEqual(len(media_keys), 222)

        self.assertTrue(MEDIA_DIR.is_dir(), f"Missing static directory: {MEDIA_DIR}")
        self.assertTrue(ANIMATED_MEDIA_DIR.is_dir(), f"Missing animated directory: {ANIMATED_MEDIA_DIR}")

        static_entries = list(MEDIA_DIR.iterdir())
        animated_entries = list(ANIMATED_MEDIA_DIR.iterdir())
        self.assertTrue(all(p.is_file() for p in static_entries), "Non-file entry found in ExerciseMedia")
        self.assertTrue(all(p.is_file() for p in animated_entries), "Non-file entry found in ExerciseMediaAnimated")

        expected_heic_names = {f"{k}.heic" for k in media_keys}
        expected_webp_names = {f"{k}.webp" for k in media_keys}
        self.assertEqual({p.name for p in static_entries}, expected_heic_names)
        self.assertEqual({p.name for p in animated_entries}, expected_webp_names)

        animated_bytes = 0
        for key in sorted(media_keys):
            webp_path = ANIMATED_MEDIA_DIR / f"{key}.webp"
            animated_bytes += webp_path.stat().st_size
            dims, frame_count = self.builder.inspect_animated_webp(webp_path)
            self.assertEqual(dims, (180, 180), f"Invalid WebP dimensions for {key}")
            self.assertGreaterEqual(frame_count, 2, f"Expected >=2 animation frames for {key}")

        self.assertLessEqual(animated_bytes, 10 * 1024 * 1024)

    def test_rationale_alignment_and_curated_map_parity(self) -> None:
        mapping_audit = json.loads(MAPPING_AUDIT_PATH.read_text(encoding="utf-8"))
        self.assertEqual(mapping_audit["catalogVersion"], "10")
        entries = mapping_audit["vitalstrideMappings"]
        self.assertEqual(len(entries), 258)

        by_name = {entry["nameEn"]: entry for entry in entries}
        self.assertEqual(by_name["Kettlebell Press"]["upstreamId"], "0553")
        self.assertEqual(by_name["Kettlebell Press"]["upstreamName"], "kettlebell two arm military press")
        self.assertEqual(by_name["Kettlebell Press"]["rationale"], "Exact match: kettlebell two arm military press")
        self.assertEqual(by_name["Lu Raise"]["upstreamId"], "2143")
        self.assertEqual(by_name["Lu Raise"]["upstreamName"], "dumbbell standing around world")
        self.assertEqual(by_name["Lu Raise"]["rationale"], "Exact match: dumbbell standing around world")

        for entry in entries:
            if entry["matchClass"] in ("A", "B"):
                self.builder.validate_rationale_matches_upstream(
                    entry["nameEn"],
                    entry["matchClass"],
                    entry["rationale"],
                    entry["upstreamName"],
                )

        with self.assertRaises(ValueError):
            self.builder.validate_rationale_matches_upstream(
                "Lu Raise",
                "A",
                "Exact match: dumbbell full can lateral raise",
                "dumbbell standing around world",
            )

    def test_webp_inspector_is_fail_closed_and_works_without_pillow(self) -> None:
        valid = build_synthetic_animated_webp()
        self.assertEqual(self.builder.inspect_animated_webp_bytes(valid), ((180, 180), 2))

        with self.assertRaises(ValueError):
            self.builder.inspect_animated_webp_bytes(b"NOT_A_WEBP_HEADER_AT_ALL_0123456789")
        with self.assertRaises(ValueError):
            self.builder.inspect_animated_webp_bytes(valid[:-3])
        with self.assertRaises(ValueError):
            self.builder.inspect_animated_webp_bytes(build_synthetic_animated_webp(animation_flag=False))
        with self.assertRaises(ValueError):
            self.builder.inspect_animated_webp_bytes(build_synthetic_animated_webp(loop_count=1))

        single_frame_dims, single_frame_count = self.builder.inspect_animated_webp_bytes(
            build_synthetic_animated_webp(frame_count=1)
        )
        self.assertEqual(single_frame_dims, (180, 180))
        self.assertEqual(single_frame_count, 1)

        wrong_dims, _ = self.builder.inspect_animated_webp_bytes(
            build_synthetic_animated_webp(canvas_size=(120, 120), frame_size=(120, 120))
        )
        self.assertNotEqual(wrong_dims, (180, 180))

        with mock.patch.dict(
            sys.modules,
            {"PIL": None, "PIL.Image": None, "PIL.ImageChops": None, "PIL.ImageSequence": None},
        ):
            reloaded = load_v10_builder()
            self.assertEqual(reloaded.main(["--check"]), 0)
            with self.assertRaises(RuntimeError):
                reloaded.transcode_gif_bytes_to_webp(b"GIF89a", quality=75)

    def test_project_yml_excludes_animated_media_from_watch_and_widgets(self) -> None:
        project_yml = PROJECT_YML_PATH.read_text(encoding="utf-8")
        targets_section = project_yml.split("\ntargets:\n", 1)[1]
        ios_block = targets_section.split("  VitalStride:\n", 1)[1].split("  VitalStrideMac:\n", 1)[0]
        mac_block = targets_section.split("  VitalStrideMac:\n", 1)[1].split("  VitalStrideTests:\n", 1)[0]
        watch_block = targets_section.split("  VitalStrideWatch Watch App:\n", 1)[1].split("  VitalStrideWidgets:\n", 1)[0]
        widgets_block = targets_section.split("  VitalStrideWidgets:\n", 1)[1].split("  VitalStrideWatchTests:\n", 1)[0]

        for host_block in (ios_block, mac_block):
            self.assertIn("path: VitalStride/Resources/ExerciseMedia\n        type: folder", host_block)
            self.assertIn("path: VitalStride/Resources/ExerciseMediaAnimated\n        type: folder", host_block)

        self.assertIn('- "ExerciseMedia"', watch_block)
        self.assertIn('- "ExerciseMediaAnimated"', watch_block)
        self.assertNotIn("VitalStride/Resources/ExerciseMedia", watch_block)
        self.assertNotIn("VitalStride/Resources/ExerciseMediaAnimated", watch_block)
        self.assertNotIn("ExerciseMedia", widgets_block)
        self.assertNotIn("ExerciseMediaAnimated", widgets_block)

        target_resources = parse_pbxproj_target_resources(PBXPROJ_PATH.read_text(encoding="utf-8"))
        self.assertIn("ExerciseMedia", target_resources["VitalStride"])
        self.assertIn("ExerciseMediaAnimated", target_resources["VitalStride"])
        self.assertIn("ExerciseMedia", target_resources["VitalStrideMac"])
        self.assertIn("ExerciseMediaAnimated", target_resources["VitalStrideMac"])
        self.assertNotIn("ExerciseMedia", target_resources["VitalStrideWatch Watch App"])
        self.assertNotIn("ExerciseMediaAnimated", target_resources["VitalStrideWatch Watch App"])
        self.assertNotIn("ExerciseMedia", target_resources["VitalStrideWidgets"])
        self.assertNotIn("ExerciseMediaAnimated", target_resources["VitalStrideWidgets"])


if __name__ == "__main__":
    unittest.main()
