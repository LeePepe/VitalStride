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
    anmf_subchunks: bytes | None = None,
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

    default_vp8l_stub = b"VP8L" + struct.pack("<I", 4) + b"\x2f\x00\x00\x00"
    subchunk_bytes = default_vp8l_stub if anmf_subchunks is None else anmf_subchunks

    for _ in range(frame_count):
        anmf_header = (
            (0).to_bytes(3, "little")
            + (0).to_bytes(3, "little")
            + (frame_size[0] - 1).to_bytes(3, "little")
            + (frame_size[1] - 1).to_bytes(3, "little")
            + duration_ms.to_bytes(3, "little")
            + bytes([0x02])
        )
        anmf_payload = anmf_header + subchunk_bytes
        chunks += b"ANMF" + struct.pack("<I", len(anmf_payload)) + anmf_payload
        if len(anmf_payload) & 1:
            chunks += b"\x00"

    riff_size = 4 + len(chunks)
    return b"RIFF" + struct.pack("<I", riff_size) + b"WEBP" + bytes(chunks)


REQUIRED_APP_TARGETS: tuple[str, ...] = (
    "VitalStride",
    "VitalStrideMac",
    "VitalStrideWatch Watch App",
    "VitalStrideWidgets",
)


def _tokenize_openstep_plist(src: str) -> list[str]:
    """Tokenize an Xcode OpenStep plist while stripping all /* ... */ and // comments."""
    tokens: list[str] = []
    idx, length = 0, len(src)
    while idx < length:
        ch = src[idx]
        if ch.isspace():
            idx += 1
        elif src[idx : idx + 2] == "/*":
            end = src.find("*/", idx + 2)
            if end == -1:
                raise ValueError("Unterminated /* block comment in pbxproj")
            idx = end + 2
        elif src[idx : idx + 2] == "//":
            end = src.find("\n", idx + 2)
            idx = length if end == -1 else end + 1
        elif ch in "{}()=;,":
            tokens.append(ch)
            idx += 1
        elif ch == '"':
            idx += 1
            buf: list[str] = []
            while idx < length and src[idx] != '"':
                if src[idx] == "\\" and idx + 1 < length:
                    buf.append(src[idx + 1])
                    idx += 2
                else:
                    buf.append(src[idx])
                    idx += 1
            if idx >= length:
                raise ValueError("Unterminated quoted string in pbxproj")
            idx += 1
            tokens.append("".join(buf))
        else:
            start = idx
            while idx < length and not src[idx].isspace() and src[idx] not in '{}()=;,"':
                if src[idx : idx + 2] in ("/*", "//"):
                    break
                idx += 1
            tokens.append(src[start:idx])
    return tokens


def _parse_openstep_plist(src: str) -> dict[str, object]:
    tokens = _tokenize_openstep_plist(src)
    if not tokens:
        raise ValueError("Empty pbxproj document")
    pos = 0

    def parse_value() -> object:
        nonlocal pos
        if pos >= len(tokens):
            raise ValueError("Unexpected EOF while parsing pbxproj")
        tok = tokens[pos]
        if tok == "{":
            pos += 1
            mapping: dict[str, object] = {}
            while pos < len(tokens) and tokens[pos] != "}":
                key = tokens[pos]
                pos += 1
                if pos >= len(tokens) or tokens[pos] != "=":
                    raise ValueError(f"Expected '=' after key {key!r}")
                pos += 1
                val = parse_value()
                if pos >= len(tokens) or tokens[pos] != ";":
                    raise ValueError(f"Expected ';' after value for key {key!r}")
                pos += 1
                mapping[key] = val
            if pos >= len(tokens) or tokens[pos] != "}":
                raise ValueError("Unterminated '{' dictionary in pbxproj")
            pos += 1
            return mapping
        if tok == "(":
            pos += 1
            items: list[object] = []
            while pos < len(tokens) and tokens[pos] != ")":
                items.append(parse_value())
                if pos < len(tokens) and tokens[pos] == ",":
                    pos += 1
            if pos >= len(tokens) or tokens[pos] != ")":
                raise ValueError("Unterminated '(' list in pbxproj")
            pos += 1
            return items
        pos += 1
        return tok

    root = parse_value()
    if pos != len(tokens) or not isinstance(root, dict):
        raise ValueError("Malformed top-level pbxproj dictionary")
    return root


def parse_pbxproj_target_resources(
    pbxproj_text: str,
    *,
    required_targets: tuple[str, ...] = REQUIRED_APP_TARGETS,
) -> dict[str, set[str]]:
    """Fail-closed object-graph resolver: PBXNativeTarget -> PBXResourcesBuildPhase -> PBXBuildFile -> fileRef."""
    plist = _parse_openstep_plist(pbxproj_text)
    objects = plist.get("objects")
    if not isinstance(objects, dict) or not objects:
        raise ValueError("Missing or empty 'objects' graph in pbxproj")

    native_targets: dict[str, dict[str, object]] = {}
    for obj_id, obj in objects.items():
        if isinstance(obj, dict) and obj.get("isa") == "PBXNativeTarget":
            name = obj.get("name")
            if not isinstance(name, str) or not name.strip():
                raise ValueError(f"PBXNativeTarget {obj_id} missing valid 'name'")
            if name in native_targets:
                raise ValueError(f"Duplicate PBXNativeTarget name {name!r}")
            native_targets[name] = obj

    missing_targets = [t for t in required_targets if t not in native_targets]
    if missing_targets:
        raise ValueError(f"Missing required PBXNativeTarget(s): {missing_targets}")

    target_resources: dict[str, set[str]] = {}
    for target_name in required_targets:
        target_obj = native_targets[target_name]
        build_phases = target_obj.get("buildPhases")
        if not isinstance(build_phases, list):
            raise ValueError(f"Target {target_name!r} missing 'buildPhases' list")

        resource_phases: list[dict[str, object]] = []
        for phase_id in build_phases:
            if not isinstance(phase_id, str) or phase_id not in objects:
                raise ValueError(f"Target {target_name!r} references missing buildPhase {phase_id!r}")
            phase_obj = objects[phase_id]
            if not isinstance(phase_obj, dict):
                raise ValueError(f"Build phase {phase_id!r} is not a dictionary")
            if phase_obj.get("isa") == "PBXResourcesBuildPhase":
                resource_phases.append(phase_obj)

        if not resource_phases:
            raise ValueError(f"Target {target_name!r} has no PBXResourcesBuildPhase")

        resolved_names: set[str] = set()
        for res_phase in resource_phases:
            files = res_phase.get("files")
            if not isinstance(files, list):
                raise ValueError(f"PBXResourcesBuildPhase in {target_name!r} missing 'files' list")
            for build_file_id in files:
                if not isinstance(build_file_id, str) or build_file_id not in objects:
                    raise ValueError(
                        f"PBXResourcesBuildPhase in {target_name!r} references missing PBXBuildFile {build_file_id!r}"
                    )
                build_file = objects[build_file_id]
                if not isinstance(build_file, dict) or build_file.get("isa") != "PBXBuildFile":
                    raise ValueError(f"Invalid PBXBuildFile object {build_file_id!r} in {target_name!r}")
                ref_id = build_file.get("fileRef") or build_file.get("productRef")
                if not isinstance(ref_id, str) or ref_id not in objects:
                    raise ValueError(f"PBXBuildFile {build_file_id!r} in {target_name!r} missing valid fileRef")
                ref_obj = objects[ref_id]
                if not isinstance(ref_obj, dict):
                    raise ValueError(f"Referenced file object {ref_id!r} is not a dictionary")
                ref_name = ref_obj.get("name")
                ref_path = ref_obj.get("path")
                if isinstance(ref_name, str) and ref_name:
                    resolved_names.add(ref_name)
                if isinstance(ref_path, str) and ref_path:
                    resolved_names.add(Path(ref_path).name)
                if not (isinstance(ref_name, str) and ref_name) and not (isinstance(ref_path, str) and ref_path):
                    raise ValueError(f"File reference {ref_id!r} in {target_name!r} has neither 'name' nor 'path'")

        target_resources[target_name] = resolved_names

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
        authoritative_names = self.builder.load_authoritative_upstream_names()
        self.assertEqual(len(authoritative_names), 1324)

        by_name = {entry["nameEn"]: entry for entry in entries}
        self.assertEqual(by_name["Kettlebell Press"]["upstreamId"], "0553")
        self.assertEqual(by_name["Kettlebell Press"]["upstreamName"], "kettlebell two arm military press")
        self.assertEqual(by_name["Kettlebell Press"]["rationale"], "Exact match: kettlebell two arm military press")
        self.assertEqual(by_name["Lu Raise"]["upstreamId"], "2143")
        self.assertEqual(by_name["Lu Raise"]["upstreamName"], "dumbbell standing around world")
        self.assertEqual(by_name["Lu Raise"]["rationale"], "Exact match: dumbbell standing around world")

        for entry in entries:
            if entry["matchClass"] in ("A", "B"):
                up_id = entry["upstreamId"]
                self.assertIn(up_id, authoritative_names)
                self.assertEqual(entry["upstreamName"], authoritative_names[up_id])
                self.builder.validate_rationale_matches_upstream(
                    entry["nameEn"],
                    entry["matchClass"],
                    entry["rationale"],
                    authoritative_names[up_id],
                )

        with self.assertRaises(ValueError):
            self.builder.validate_rationale_matches_upstream(
                "Lu Raise",
                "A",
                "Exact match: dumbbell full can lateral raise",
                "dumbbell standing around world",
            )
        # Exact normalized match required: extra trailing prose must not pass via substring matching.
        with self.assertRaises(ValueError):
            self.builder.validate_rationale_matches_upstream(
                "Kettlebell Press",
                "A",
                "Exact match: kettlebell two arm military press (single arm)",
                "kettlebell two arm military press",
            )
        # Self-consistent tampered mapping (where mapping.upstreamName & rationale agree with each other
        # but contradict locked repository upstream data) must fail check_offline().
        tampered_mapping = json.loads(MAPPING_AUDIT_PATH.read_text(encoding="utf-8"))
        for item in tampered_mapping["vitalstrideMappings"]:
            if item["nameEn"] == "Lu Raise":
                item["upstreamName"] = "dumbbell full can lateral raise"
                item["rationale"] = "Exact match: dumbbell full can lateral raise"
                break
        with mock.patch.dict(
            self.builder.VITALSTRIDE_CURATED_MAP,
            {"Lu Raise": ("2143", "A", "Exact match: dumbbell full can lateral raise")},
        ), mock.patch.object(
            self.builder,
            "load_json",
            side_effect=lambda p: tampered_mapping if p == MAPPING_AUDIT_PATH else json.loads(p.read_text(encoding="utf-8")),
        ):
            self.assertEqual(self.builder.check_offline(), 1)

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
        # Empty ANMF frame (16-byte header only, no VP8/VP8L bitstream sub-chunk) must fail closed.
        with self.assertRaises(ValueError):
            self.builder.inspect_animated_webp_bytes(build_synthetic_animated_webp(anmf_subchunks=b""))
        # ANMF frame with ALPH only (no VP8/VP8L image bitstream) must fail closed.
        with self.assertRaises(ValueError):
            self.builder.inspect_animated_webp_bytes(
                build_synthetic_animated_webp(anmf_subchunks=b"ALPH" + struct.pack("<I", 4) + b"\x00\x00\x00\x00")
            )
        # ANMF frame with 0-byte VP8L sub-chunk must fail closed.
        with self.assertRaises(ValueError):
            self.builder.inspect_animated_webp_bytes(
                build_synthetic_animated_webp(anmf_subchunks=b"VP8L" + struct.pack("<I", 0))
            )
        # ANMF frame with truncated out-of-bounds VP8 bitstream sub-chunk must fail closed.
        with self.assertRaises(ValueError):
            self.builder.inspect_animated_webp_bytes(
                build_synthetic_animated_webp(anmf_subchunks=b"VP8 " + struct.pack("<I", 32) + b"\x00\x00")
            )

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

        # Stripping every /* ... */ comment from pbxproj must produce identical resolved target resources.
        pbxproj_raw = PBXPROJ_PATH.read_text(encoding="utf-8")
        comment_stripped = re.sub(r"/\*.*?\*/", "", pbxproj_raw, flags=re.DOTALL)
        self.assertEqual(parse_pbxproj_target_resources(comment_stripped), target_resources)

        # Missing Watch target or missing PBXResourcesBuildPhase must fail closed instead of returning empty set.
        missing_watch_target = pbxproj_raw.replace(
            'name = "VitalStrideWatch Watch App";',
            'name = "RenamedUnexpectedWatchTarget";',
            1,
        )
        with self.assertRaises(ValueError):
            parse_pbxproj_target_resources(missing_watch_target)

        missing_all_resource_phases = pbxproj_raw.replace(
            "isa = PBXResourcesBuildPhase;",
            "isa = PBXCopyFilesBuildPhase;",
        )
        with self.assertRaises(ValueError):
            parse_pbxproj_target_resources(missing_all_resource_phases)

        dangling_file_ref = re.sub(
            r"fileRef = [0-9A-F]{24}",
            "fileRef = DEADBEEFDEADBEEFDEADBEEF",
            pbxproj_raw,
        )
        with self.assertRaises(ValueError):
            parse_pbxproj_target_resources(dangling_file_ref)


if __name__ == "__main__":
    unittest.main()
