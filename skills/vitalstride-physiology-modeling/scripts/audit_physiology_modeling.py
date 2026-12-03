#!/usr/bin/env python3
"""Deterministic numerical oracle and Swift AST/regex auditor for VitalStride physiology & CP/W' modeling."""
from __future__ import annotations

import argparse
import json
import math
from pathlib import Path
import re
import sys
from typing import Any

SKILL_DIR = Path(__file__).resolve().parents[1]

# Named domain policy constants (KA29 / PHYS-008)
POLICY_CONSTANTS: dict[str, Any] = {
    "maximum_inter_sample_session_gap_seconds": 20 * 60,
    "heart_rate_alignment_tolerance_seconds": 60,
    "hrv_rolling_window_days": 30,
    "hrv_minimum_sample_days": 14,
    "strength_duration_min_minutes": 5.0,
    "strength_duration_max_minutes": 180.0,
    "default_sleep_target_hours": 8.0,
    "sleep_windows_days": [7, 14],
    "cp_wprime_provenance_fields": [
        "sourceSessionID", "estimatedAt", "fittingProtocol", "cpWatts", "wPrimeJoules",
        "tauSeconds", "sampleRateHz", "missingSampleRatio", "modelVersion",
    ],
    "wprime_characterization_buckets": [
        "above_cp_depletion", "below_cp_tau_recovery",
        "missing_power_dropout", "long_duration_boundary_clipping",
    ],
}

RULES: tuple[dict[str, Any], ...] = (
    {"id": "PHYS-001", "title": "Aerobic distance sample gap segmentation (>20 min splits sessions) & preprocessing before EF", "points": ["KA1", "KA2", "KA30", "KA34"]},
    {"id": "PHYS-002", "title": "Heart-rate alignment (±60 s window, overlap-duration weighted mean vs point arithmetic mean)", "points": ["KA3", "KA4", "KA5"]},
    {"id": "PHYS-003", "title": "Aerobic Efficiency Factor EF = speed_kmh / average_HR (nil on non-finite or <=0; never 0)", "points": ["KA6", "KA7"]},
    {"id": "PHYS-004", "title": "Duration-midpoint split EF1 vs EF2 (Pa:Hr) with proportional overlap & distance conservation d1+d2==d_total", "points": ["KA8", "KA9", "KA10"]},
    {"id": "PHYS-005", "title": "Dual training load separation: Banister TRIMP (HRmax > HRrest) vs Strength RPE load (5-180 min clamp)", "points": ["KA11", "KA12", "KA13", "KA14", "KA15", "KA16"]},
    {"id": "PHYS-006", "title": "Calendar-window ACWR with explicit 0-load rest-day zero-fill across complete calendar days", "points": ["KA17", "KA18"]},
    {"id": "PHYS-007", "title": "Sleep debt (8h target, max(0, target - nightlySleep), 7d/14d horizons + missingNightCount)", "points": ["KA19", "KA20", "KA21", "KA22", "KA23"]},
    {"id": "PHYS-008", "title": "HRV 30d rolling baseline (>=14 distinct sample days, <14 returns nil), named policy constants & zero raw HK logs", "points": ["KA24", "KA25", "KA26", "KA27", "KA28", "KA29", "KA31", "KA32", "KA33"]},
    {"id": "CPW-001", "title": "Per-athlete fitted CP (W), W' (J/kJ) & tau (s); ban universal hardcoded default W' constants (20_000 J)", "points": ["KB1", "KB2", "KB3"]},
    {"id": "CPW-002", "title": "Versioned 9-field CP/W' provenance DTO (sourceSessionID, estimatedAt, fittingProtocol, cpWatts, wPrimeJoules, tauSeconds, sampleRateHz, missingSampleRatio, modelVersion)", "points": ["KB8", "KB15"]},
    {"id": "CPW-003", "title": "Differential W' depletion dW'/dt = -(P-CP) when P>CP & progressive tau reconstitution when P<CP (ban instant reset)", "points": ["KB4", "KB5", "KB10", "KB11"]},
    {"id": "CPW-004", "title": "Missing power sample (nil) dropout guard: explicit skip/hold/interpolate/invalid; ban power ?? 0 zero-watt recharge", "points": ["KB12"]},
    {"id": "CPW-005", "title": "Multi-segment stitching invariants (monotonic timestamps, unit/rate parity) & single-source W' zone summary (>2 kJ, 50-75%, >75%)", "points": ["KB6", "KB7", "KB13", "KB14"]},
    {"id": "CPW-006", "title": "4 mandatory W' characterization test buckets + UI '估计值'/confidence-bound non-medical disclosure", "points": ["KB9", "KB16", "KB17"]},
)


# ---------------------------------------------------------------------------
# Reference Numerical Calculators (Oracle Implementations)
# ---------------------------------------------------------------------------

def segment_distance_samples(
    samples: list[dict[str, float]],
    max_gap_sec: float = 1200.0,
) -> list[list[dict[str, float]]]:
    """PHYS-001: Split distance samples when inter-sample gap exceeds 20 minutes (1200 s)."""
    valid = [
        s for s in samples
        if math.isfinite(s.get("distance_m", 0.0)) and s.get("distance_m", 0.0) > 0
        and s.get("end", 0.0) >= s.get("start", 0.0)
    ]
    valid.sort(key=lambda x: (x["start"], x["end"]))
    if not valid:
        return []
    sessions: list[list[dict[str, float]]] = []
    cluster: list[dict[str, float]] = [valid[0]]
    cluster_end = valid[0]["end"] if valid[0]["end"] > valid[0]["start"] else valid[0]["start"] + 60.0
    for sample in valid[1:]:
        sample_end = sample["end"] if sample["end"] > sample["start"] else sample["start"] + 60.0
        gap = sample["start"] - cluster_end
        if gap <= max_gap_sec:
            cluster.append(sample)
            cluster_end = max(cluster_end, sample_end)
        else:
            sessions.append(cluster)
            cluster = [sample]
            cluster_end = sample_end
    sessions.append(cluster)
    return sessions


def align_heart_rate(
    hr_samples: list[dict[str, float]],
    window_start: float,
    window_end: float,
    tolerance_sec: float = 60.0,
) -> float | None:
    """PHYS-002: ±60s window match; overlap-weighted mean for intervals, arithmetic mean for points."""
    candidates = [
        s for s in hr_samples
        if math.isfinite(s.get("bpm", 0.0)) and 25.0 <= s["bpm"] <= 260.0
        and max(s["start"], s["end"]) >= window_start - tolerance_sec
        and s["start"] <= window_end + tolerance_sec
    ]
    if not candidates:
        return None
    matching: list[dict[str, float]] = []
    for s in candidates:
        dur = s["end"] - s["start"]
        if dur <= 0:
            if window_start <= s["start"] <= window_end:
                matching.append(s)
        else:
            ov_start = max(s["start"], window_start)
            ov_end = min(s["end"], window_end)
            if ov_end > ov_start or (window_start <= s["start"] <= window_end):
                matching.append(s)
    if not matching:
        return None
    weighted_sum = 0.0
    total_weight = 0.0
    for s in matching:
        dur = s["end"] - s["start"]
        if dur > 0:
            ov = max(0.0, min(s["end"], window_end) - max(s["start"], window_start))
            if ov > 0:
                weighted_sum += s["bpm"] * ov
                total_weight += ov
    if total_weight > 0:
        return weighted_sum / total_weight
    return sum(s["bpm"] for s in matching) / float(len(matching))


def compute_efficiency_factor(distance_m: float, duration_sec: float, avg_hr: float) -> float | None:
    """PHYS-003: EF = speed_kmh / avg_hr; nil on non-finite or <= 0."""
    if not (math.isfinite(distance_m) and math.isfinite(duration_sec) and math.isfinite(avg_hr)):
        return None
    if distance_m <= 0 or duration_sec <= 0 or avg_hr <= 0:
        return None
    speed_kmh = (distance_m / 1000.0) * (3600.0 / duration_sec)
    return speed_kmh / avg_hr


def split_session_midpoint(
    samples: list[dict[str, float]],
    session_start: float,
    session_end: float,
) -> dict[str, float]:
    """PHYS-004: Proportionally split distance samples at duration midpoint preserving d1 + d2 == d_total."""
    duration = session_end - session_start
    midpoint = session_start + duration / 2.0

    def clipped_distance(w_start: float, w_end: float) -> float:
        total = 0.0
        for s in samples:
            dist = s.get("distance_m", 0.0)
            if not math.isfinite(dist) or dist <= 0:
                continue
            dur = s["end"] - s["start"]
            if dur <= 0:
                if w_start <= s["start"] <= w_end:
                    total += dist
            else:
                ov = max(0.0, min(s["end"], w_end) - max(s["start"], w_start))
                if ov > 0:
                    prop = min(max(ov / dur, 0.0), 1.0)
                    total += dist * prop
        return total

    d1 = clipped_distance(session_start, midpoint)
    d2 = clipped_distance(midpoint, session_end)
    d_total = clipped_distance(session_start, session_end)
    return {"first_half_m": d1, "second_half_m": d2, "total_m": d_total}


def compute_banister_trimp(
    duration_sec: float,
    avg_hr: float,
    rest_hr: float = 60.0,
    max_hr: float = 190.0,
) -> float:
    """PHYS-005: Banister TRIMP requiring HRmax > HRrest."""
    if not all(math.isfinite(x) for x in (duration_sec, avg_hr, rest_hr, max_hr)):
        return 0.0
    if duration_sec <= 0 or max_hr <= rest_hr:
        return 0.0
    hrr = min(max((avg_hr - rest_hr) / (max_hr - rest_hr), 0.0), 1.0)
    return (duration_sec / 60.0) * hrr * (0.64 * math.exp(1.92 * hrr))


def compute_strength_rpe_load(
    raw_minutes: float,
    rpe: float,
    set_count: int,
    working_volume_kg: float,
) -> float:
    """PHYS-005: Strength RPE load with 5-180 min clamp and density factor."""
    if not math.isfinite(raw_minutes) or raw_minutes <= 0 or (set_count <= 0 and working_volume_kg <= 0):
        return 0.0
    set_floor = min(max(set_count, 0), 40) * 2.0
    effective_min = min(max(raw_minutes, min(set_floor, 90.0), 5.0), 180.0)
    duration_h = effective_min / 60.0
    clamped_rpe = min(max(rpe if (math.isfinite(rpe) and rpe > 0) else 7.0, 1.0), 10.0)
    intensity = clamped_rpe / 10.0
    base_tss = duration_h * intensity * intensity * 100.0
    set_factor = min(max(set_count, 0) / 15.0, 1.5)
    vol_factor = min(max(working_volume_kg, 0.0) / 10000.0, 1.5)
    density = 0.75 + 0.25 * set_factor + 0.15 * vol_factor
    return min(base_tss * density, 200.0)


def compute_calendar_acwr(daily_loads_by_day_index: dict[int, float], start_day: int, end_day: int) -> dict[str, Any]:
    """PHYS-006: Calendar-window ACWR with explicit 0-load rest-day zero-fill."""
    atl = 0.0
    ctl = 0.0
    acute_window: list[float] = []
    chronic_window: list[float] = []
    for day in range(start_day, end_day + 1):
        load = float(daily_loads_by_day_index.get(day, 0.0))
        atl = atl + (2.0 / 8.0) * (load - atl)
        ctl = ctl + (2.0 / 43.0) * (load - ctl)
        acute_window.append(load)
        chronic_window.append(load)
    acute_7d_mean = sum(acute_window[-7:]) / 7.0 if len(acute_window) >= 7 else sum(acute_window) / max(1, len(acute_window))
    chronic_28d_mean = sum(chronic_window[-28:]) / 28.0 if len(chronic_window) >= 28 else sum(chronic_window) / max(1, len(chronic_window))
    return {
        "atl_ewma": atl,
        "ctl_ewma": ctl,
        "acwr_ewma": (atl / ctl) if ctl > 0.001 else None,
        "acwr_7_28_zero_filled": (acute_7d_mean / chronic_28d_mean) if chronic_28d_mean > 0.001 else None,
        "calendar_days_evaluated": end_day - start_day + 1,
    }


def compute_sleep_debt_window(
    observed_nights_by_day: dict[int, float],
    reference_day: int,
    target_hours: float = 8.0,
) -> dict[str, Any]:
    """PHYS-007: 7d and 14d sleep debt with max(0, target - sleep) floor and missingNightCount."""
    nights_7d = [observed_nights_by_day[d] for d in range(reference_day - 6, reference_day + 1) if d in observed_nights_by_day]
    nights_14d = [observed_nights_by_day[d] for d in range(reference_day - 13, reference_day + 1) if d in observed_nights_by_day]
    if not nights_14d:
        return {
            "seven_day_debt_h": 0.0,
            "fourteen_day_debt_h": 0.0,
            "missing_nights_7d": 7,
            "missing_nights_14d": 14,
            "personal_baseline_h": 0.0,
            "is_available": False,
        }
    debt_7d = sum(max(0.0, target_hours - h) for h in nights_7d)
    debt_14d = sum(max(0.0, target_hours - h) for h in nights_14d)
    baseline = sum(nights_14d) / float(len(nights_14d))
    return {
        "seven_day_debt_h": debt_7d,
        "fourteen_day_debt_h": debt_14d,
        "missing_nights_7d": max(0, 7 - len(nights_7d)),
        "missing_nights_14d": max(0, 14 - len(nights_14d)),
        "personal_baseline_h": baseline,
        "is_available": True,
    }


def compute_hrv_baseline(
    samples: list[dict[str, float]],
    reference_day: int,
    window_days: int = 30,
    min_sample_days: int = 14,
) -> dict[str, Any] | None:
    """PHYS-008: 30d rolling HRV baseline requiring >=14 distinct calendar sample days."""
    by_day: dict[int, list[float]] = {}
    start_day = reference_day - window_days
    for s in samples:
        day = int(s["day"])
        val = float(s["sdnn_ms"])
        if start_day <= day < reference_day and math.isfinite(val) and val > 0:
            by_day.setdefault(day, []).append(val)
    if len(by_day) < min_sample_days:
        return None
    daily_means = [sum(vals) / len(vals) for _, vals in sorted(by_day.items())]
    mean = sum(daily_means) / len(daily_means)
    variance = sum((x - mean) ** 2 for x in daily_means) / len(daily_means)
    return {
        "rolling_mean": mean,
        "rolling_std_dev": math.sqrt(variance),
        "sample_days": len(daily_means),
    }


def simulate_wprime_balance(
    power_samples: list[float | None],
    cp_watts: float,
    wprime_joules: float,
    tau_seconds: float,
    dt_seconds: float = 1.0,
    missing_policy: str = "hold",
) -> dict[str, Any]:
    """CPW-003..005: Differential W' expenditure (P>CP) & tau exponential reconstitution (P<CP) with nil-power guard."""
    if cp_watts <= 0 or wprime_joules <= 0 or tau_seconds <= 0 or dt_seconds <= 0:
        raise ValueError("CP, W', tau, and dt must be positive finite numbers")
    balance = wprime_joules
    series: list[float] = []
    missing_count = 0
    invalid = False
    for p in power_samples:
        if p is None or not math.isfinite(p):
            missing_count += 1
            if missing_policy == "invalid":
                invalid = True
                break
            # "hold": do NOT treat nil as 0 W (which would recharge W' at maximum speed!)
            series.append(balance)
            continue
        if p > cp_watts:
            balance = max(0.0, balance - (p - cp_watts) * dt_seconds)
        elif p < cp_watts:
            balance = min(
                wprime_joules,
                wprime_joules - (wprime_joules - balance) * math.exp(-dt_seconds / tau_seconds),
            )
        series.append(balance)

    # Single-source-of-truth derived zone summary from `series` (CPW-005 / KB7 / KB14)
    expended_over_2kj = sum(1 for b in series if (wprime_joules - b) > 2000.0)
    depletion_50_75 = sum(1 for b in series if 0.25 <= (b / wprime_joules) < 0.50)
    depletion_over_75 = sum(1 for b in series if (b / wprime_joules) < 0.25)
    return {
        "invalid": invalid,
        "final_balance_j": series[-1] if series else wprime_joules,
        "min_balance_j": min(series) if series else wprime_joules,
        "max_balance_j": max(series) if series else wprime_joules,
        "missing_count": missing_count,
        "zones": {
            "expended_over_2kj_samples": expended_over_2kj,
            "depletion_50_to_75_pct_samples": depletion_50_75,
            "depletion_over_75_pct_samples": depletion_over_75,
        },
        "series": series,
    }


ORACLE_CASES: dict[str, dict[str, Any]] = {
    "ef-valid": {"rule_id": "PHYS-003", "expected": {"ef": round(compute_efficiency_factor(10000.0, 3600.0, 150.0) or 0.0, 8)}, "tolerance": 1e-6},
    "ef-midpoint-conservation": {"rule_id": "PHYS-004", "expected": {"first_half_m": 300.0, "second_half_m": 300.0, "total_m": 600.0, "ef": 0.08}, "tolerance": 1e-6},
    "trimp-60min-hrr50": {"rule_id": "PHYS-005", "expected": {"trimp": round(compute_banister_trimp(3600.0, 125.0, 60.0, 190.0), 6)}, "tolerance": 1e-5},
    "acwr-rest-day-zero-fill": {"rule_id": "PHYS-006", "expected": {"acwr_7_28_zero_filled": 1.0, "calendar_days_evaluated": 28}, "tolerance": 1e-6},
    "hrv-under-14d-nil": {"rule_id": "PHYS-008", "expected": {"baseline": None}, "tolerance": 0.0},
    "wprime-supra-cp-depletion": {"rule_id": "CPW-003", "expected": {"final_balance_j": 14000.0, "min_balance_j": 14000.0}, "tolerance": 1e-6},
    "wprime-nil-dropout-hold": {"rule_id": "CPW-004", "expected": {"final_balance_j": 14000.0, "missing_count": 30}, "tolerance": 1e-6},
}


# ---------------------------------------------------------------------------
# Swift Source AST / Regex Scanner (`audit-source`)
# ---------------------------------------------------------------------------

def audit_swift_source(source: str, label: str = "<snippet>") -> list[dict[str, Any]]:
    lines = source.splitlines()
    findings: list[dict[str, Any]] = []

    def add(rule_id: str, line_no: int, code: str, title: str, remediation: str) -> None:
        findings.append(
            {
                "file": label,
                "line": line_no,
                "rule_id": rule_id,
                "code": code,
                "severity": "high",
                "title": title,
                "remediation": remediation,
            }
        )

    uncommented_lines: list[str] = []
    for raw in lines:
        stripped = raw.strip()
        if stripped.startswith("//") or stripped.startswith("///"):
            uncommented_lines.append("")
        else:
            uncommented_lines.append(raw.split("//", 1)[0])
    uncommented = "\n".join(uncommented_lines)

    is_wprime_context = bool(
        re.search(r"\b(?:wPrime\w*|WPrime\w*|cpWatts|CriticalPower\w*|tauSeconds)\b", uncommented)
    )

    for idx, line in enumerate(uncommented_lines, start=1):
        if not line.strip():
            continue

        # CPW-004: Ban `power ?? 0` / `powerWatts ?? 0.0` in W'/CP context
        if re.search(r"\b(?:power\w*|watts\w*|sample\.power\w*)\s*\?\?\s*0(?:\.0+)?\b", line):
            add(
                "CPW-004",
                idx,
                "silent_zero_power_on_missing_sample",
                "Coalescing optional power sample to 0 W (`power ?? 0`) fabricates rapid sub-CP W' recharge during sensor dropouts",
                "Handle `nil` power samples via explicit `MissingPowerPolicy` (`.holdBalance`, bounded interpolation, or `.markInvalid`); never substitute `0 W`.",
            )

        # CPW-001: Ban hardcoded universal default W' constants (e.g. 20000 / 20_000)
        if re.search(
            r"\b(?:defaultWPrime\w*|universalWPrime\w*|wPrimeDefault\w*)\b.*=\s*(?:20_?000(?:\.0+)?|20(?:\.0+)?\s*\*\s*1_?000)",
            line,
            re.IGNORECASE,
        ) or (
            is_wprime_context
            and re.search(r"\b(?:let|var)\s+wPrime(?:Joules)?\s*(?::\s*Double)?\s*=\s*20_?000(?:\.0+)?\b", line)
        ):
            add(
                "CPW-001",
                idx,
                "universal_default_wprime_constant",
                "Hardcoded cross-athlete default W' constant (`20_000 J`) violates per-athlete fitted CP/W'/tau contract",
                "Require athlete-specific fitted `cpWatts`, `wPrimeJoules`, and `tauSeconds` backed by a 9-field provenance DTO.",
            )

        # CPW-003: Ban instant full reset (`balance = wPrime` / `return wPrime` / `return defaultWPrime`) when P < CP
        if is_wprime_context and re.search(
            r"(?:\b(?:balance|wPrimeBalance)\s*=\s*(?:wPrime(?:Joules)?|defaultWPrime\w*|initialWPrime\w*)\b|\breturn\s+(?:defaultWPrime\w*|wPrime(?:Joules)?|initialWPrime\w*)\b)",
            line,
        ):
            window_ctx = "\n".join(uncommented_lines[max(0, idx - 6) : min(len(uncommented_lines), idx + 2)])
            if not re.search(r"\bexp\s*\(", window_ctx) and re.search(r"(?:<|<=|\belse\b)", window_ctx):
                add(
                    "CPW-003",
                    idx,
                    "instant_wprime_reset_below_cp",
                    "Instantaneously resetting W' balance to full capacity when P <= CP bypasses progressive tau (TAU) reconstitution",
                    "Reconstitute W' balance exponentially via `tauSeconds` (`wPrime - (wPrime - balance) * exp(-dt / tauSeconds)`).",
                )

        # PHYS-008 / KA26-KA27: Ban `hrv ?? 0` / `baseline ?? 0` / `sdnn ?? 0` baseline fabrication
        if re.search(r"\b(?:hrv\w*|sdnn\w*|baseline\w*|efficiencyFactor\w*)\s*\?\?\s*0(?:\.0+)?\b", line, re.IGNORECASE):
            add(
                "PHYS-008",
                idx,
                "fabricated_zero_physiological_baseline",
                "Coalescing missing HRV baseline or Efficiency Factor to `0` fabricates a numerical health reading from insufficient data",
                "Preserve `nil` / explicit `.inconclusive` state when `< 14` HRV sample days exist or when EF inputs are non-finite / `<= 0`.",
            )

        # PHYS-008 / Constitution Principle I: Ban raw HealthKit physiological values in Logger / os_log / print
        if re.search(r"\b(?:logger\.\w+|os_log|print)\s*\(", line):
            if re.search(
                r"\\\(\s*(?:[A-Za-z0-9_.]*\b(?:heartRate|bpm|sdnn|hrvValue|rollingMean|todayMean|sleepDuration|bodyMass|stepCount|vo2Max|powerWatts)\b)",
                line,
            ):
                add(
                    "PHYS-008",
                    idx,
                    "healthkit_raw_value_in_log",
                    "Logging raw HealthKit / physiological measurement values violates VitalStride Constitution Principle I",
                    "Log only sample type, sample_days/count, or severity enum keys; strip raw HR, HRV, sleep, weight, step, or power values.",
                )

    # CPW-002: Check 9-field provenance when defining a CP/W' model struct
    for struct_match in re.finditer(
        r"\bstruct\s+(CriticalPower\w*|WPrime\w*Model\w*|CPWPrime\w*)\b[^{]*\{([^}]*)\}",
        uncommented,
        re.DOTALL,
    ):
        struct_name = struct_match.group(1)
        struct_body = struct_match.group(2)
        line_no = uncommented[: struct_match.start()].count("\n") + 1
        required_fields = POLICY_CONSTANTS["cp_wprime_provenance_fields"]
        missing = [f for f in required_fields if not re.search(rf"\b{re.escape(f)}\b", struct_body)]
        if missing:
            add(
                "CPW-002",
                line_no,
                "missing_cp_wprime_provenance_fields",
                f"`{struct_name}` is missing required 9-field CP/W' provenance properties: {', '.join(missing)}",
                "Include all 9 provenance fields: `sourceSessionID`, `estimatedAt`, `fittingProtocol`, `cpWatts`, `wPrimeJoules`, `tauSeconds`, `sampleRateHz`, `missingSampleRatio`, `modelVersion`.",
            )

    return findings


# ---------------------------------------------------------------------------
# Subcommand Handlers
# ---------------------------------------------------------------------------

def run_self_test(strict: bool = False) -> tuple[int, dict[str, Any]]:
    checks: list[dict[str, Any]] = []

    def record(rule_id: str, name: str, ok: bool, detail: Any) -> None:
        checks.append({"rule_id": rule_id, "name": name, "ok": bool(ok), "detail": detail})

    # PHYS-001: >20 min (1200s) gap splits into 2 sessions; <=20 min stays 1 session
    segs_split = segment_distance_samples(
        [{"start": 0.0, "end": 600.0, "distance_m": 1500.0}, {"start": 1801.0, "end": 2400.0, "distance_m": 1500.0}]
    )
    segs_joined = segment_distance_samples(
        [{"start": 0.0, "end": 600.0, "distance_m": 1500.0}, {"start": 1800.0, "end": 2400.0, "distance_m": 1500.0}]
    )
    record("PHYS-001", "gap_20min_segmentation", len(segs_split) == 2 and len(segs_joined) == 1, {"split": len(segs_split), "joined": len(segs_joined)})

    # PHYS-002: Overlap-weighted HR (10s @ 100bpm + 50s @ 160bpm = 150bpm) vs instantaneous point mean (130bpm)
    hr_weighted = align_heart_rate(
        [{"start": 0.0, "end": 10.0, "bpm": 100.0}, {"start": 10.0, "end": 60.0, "bpm": 160.0}],
        0.0,
        60.0,
    )
    hr_points = align_heart_rate(
        [{"start": 10.0, "end": 10.0, "bpm": 100.0}, {"start": 50.0, "end": 50.0, "bpm": 160.0}],
        0.0,
        60.0,
    )
    record(
        "PHYS-002",
        "hr_overlap_vs_point_mean",
        hr_weighted is not None and abs(hr_weighted - 150.0) < 1e-6 and hr_points is not None and abs(hr_points - 130.0) < 1e-6,
        {"weighted_bpm": hr_weighted, "point_mean_bpm": hr_points},
    )

    # PHYS-003: EF valid vs non-finite / <=0 returning None
    ef_ok = compute_efficiency_factor(10000.0, 3600.0, 150.0)
    ef_zero_hr = compute_efficiency_factor(10000.0, 3600.0, 0.0)
    ef_nan = compute_efficiency_factor(float("nan"), 3600.0, 150.0)
    record(
        "PHYS-003",
        "ef_validity_and_nil_guard",
        ef_ok is not None and abs(ef_ok - (10.0 / 150.0)) < 1e-9 and ef_zero_hr is None and ef_nan is None,
        {"ef_ok": ef_ok, "ef_zero_hr": ef_zero_hr, "ef_nan": ef_nan},
    )

    # PHYS-004: Midpoint split distance conservation d1 + d2 == d_total
    split_res = split_session_midpoint([{"start": 300.0, "end": 900.0, "distance_m": 600.0}], 0.0, 1200.0)
    conserved = (
        abs(split_res["first_half_m"] - 300.0) < 1e-9
        and abs(split_res["second_half_m"] - 300.0) < 1e-9
        and abs((split_res["first_half_m"] + split_res["second_half_m"]) - split_res["total_m"]) < 1e-9
    )
    record("PHYS-004", "midpoint_distance_conservation", conserved, split_res)

    # PHYS-005: Banister TRIMP vs Strength RPE load separation & 5-180 min clamp
    trimp_val = compute_banister_trimp(3600.0, 125.0, 60.0, 190.0)
    trimp_bad_hr = compute_banister_trimp(3600.0, 125.0, 190.0, 180.0)
    strength_normal = compute_strength_rpe_load(60.0, 8.0, 15, 10000.0)
    strength_clamped_high = compute_strength_rpe_load(600.0, 8.0, 15, 10000.0)
    strength_at_180 = compute_strength_rpe_load(180.0, 8.0, 15, 10000.0)
    record(
        "PHYS-005",
        "trimp_vs_strength_rpe_and_clamp",
        abs(trimp_val - 50.1445722897) < 1e-6
        and trimp_bad_hr == 0.0
        and strength_normal > 0
        and abs(strength_clamped_high - strength_at_180) < 1e-9,
        {"trimp": trimp_val, "strength_60m": strength_normal, "strength_180m_clamped": strength_clamped_high},
    )

    # PHYS-006: Calendar-window ACWR rest-day zero-fill
    sparse_workouts = {d: 100.0 for d in (1, 8, 15, 22, 28)}
    acwr_res = compute_calendar_acwr(sparse_workouts, 1, 28)
    record(
        "PHYS-006",
        "acwr_calendar_rest_day_zero_fill",
        acwr_res["calendar_days_evaluated"] == 28 and acwr_res["acwr_ewma"] is not None,
        acwr_res,
    )

    # PHYS-007: Sleep debt 8h target, oversleep 0 floor, 7d/14d missing nights
    sleep_res = compute_sleep_debt_window({10: 6.0, 11: 9.5, 12: 7.0, 14: 8.0}, reference_day=14, target_hours=8.0)
    record(
        "PHYS-007",
        "sleep_debt_7d_14d_and_missing_nights",
        abs(sleep_res["seven_day_debt_h"] - 3.0) < 1e-9
        and sleep_res["missing_nights_7d"] == 3
        and sleep_res["missing_nights_14d"] == 10,
        sleep_res,
    )

    # PHYS-008: HRV <14 distinct days returns None; 14 readings on 1 day returns None; >=14 distinct days returns baseline
    same_day_14 = [{"day": 5, "sdnn_ms": 50.0 + i} for i in range(14)]
    distinct_13 = [{"day": d, "sdnn_ms": 50.0} for d in range(1, 14)]
    distinct_14 = [{"day": d, "sdnn_ms": 50.0} for d in range(1, 15)]
    hrv_same_day = compute_hrv_baseline(same_day_14, reference_day=20)
    hrv_13 = compute_hrv_baseline(distinct_13, reference_day=20)
    hrv_14 = compute_hrv_baseline(distinct_14, reference_day=20)
    record(
        "PHYS-008",
        "hrv_30d_14_distinct_sample_days",
        hrv_same_day is None and hrv_13 is None and hrv_14 is not None and hrv_14["sample_days"] == 14,
        {"same_day_14": hrv_same_day, "distinct_13": hrv_13, "distinct_14": hrv_14},
    )

    # CPW-001..006: W' depletion, progressive tau recovery, nil dropout non-recharge, boundary clamping, and AST probes
    depletion = simulate_wprime_balance([350.0] * 60, cp_watts=250.0, wprime_joules=20000.0, tau_seconds=300.0)
    recovery_short = simulate_wprime_balance([350.0] * 60 + [150.0] * 30, cp_watts=250.0, wprime_joules=20000.0, tau_seconds=300.0)
    recovery_long = simulate_wprime_balance([350.0] * 60 + [150.0] * 120, cp_watts=250.0, wprime_joules=20000.0, tau_seconds=300.0)
    dropout_hold = simulate_wprime_balance([350.0] * 60 + [None] * 30, cp_watts=250.0, wprime_joules=20000.0, tau_seconds=300.0)
    clamped_zero = simulate_wprime_balance([500.0] * 120, cp_watts=250.0, wprime_joules=20000.0, tau_seconds=300.0)

    record(
        "CPW-003",
        "wprime_depletion_and_progressive_tau_recovery",
        abs(depletion["final_balance_j"] - 14000.0) < 1e-6
        and 14000.0 < recovery_short["final_balance_j"] < recovery_long["final_balance_j"] < 20000.0,
        {
            "after_depletion_j": depletion["final_balance_j"],
            "after_30s_recovery_j": recovery_short["final_balance_j"],
            "after_120s_recovery_j": recovery_long["final_balance_j"],
        },
    )
    record(
        "CPW-004",
        "wprime_nil_power_dropout_does_not_recharge",
        abs(dropout_hold["final_balance_j"] - 14000.0) < 1e-6 and dropout_hold["missing_count"] == 30,
        {"after_dropout_j": dropout_hold["final_balance_j"], "missing_count": dropout_hold["missing_count"]},
    )
    record(
        "CPW-006",
        "wprime_long_duration_boundary_clamping",
        clamped_zero["min_balance_j"] == 0.0 and clamped_zero["max_balance_j"] <= 20000.0,
        {"min_balance_j": clamped_zero["min_balance_j"], "zones": clamped_zero["zones"]},
    )

    bad_swift = """
    struct CriticalPowerPartialModel {
        let cpWatts: Double
        let defaultWPrime: Double = 20_000
    }
    func stepWPrime(powerWatts: Double?, cpWatts: Double, wPrimeJoules: Double, hrvBaseline: Double?) -> Double {
        let p = powerWatts ?? 0.0
        let hrv = hrvBaseline ?? 0
        logger.info("hrv=\\(todayMean) power=\\(powerWatts)")
        if p <= cpWatts { return wPrimeJoules }
        return wPrimeJoules - (p - cpWatts) + hrv
    }
    """
    detected_rules = {f["rule_id"] for f in audit_swift_source(bad_swift, label="self-test-bad.swift")}
    expected_bad_rules = {"CPW-001", "CPW-002", "CPW-003", "CPW-004", "PHYS-008"}
    record(
        "CPW-001..004+PHYS-008",
        "ast_scanner_detects_all_violation_classes",
        expected_bad_rules.issubset(detected_rules),
        {"detected_rules": sorted(detected_rules)},
    )

    all_ok = all(c["ok"] for c in checks)
    payload = {
        "ok": all_ok,
        "checks_run": len(checks),
        "passed": sum(1 for c in checks if c["ok"]),
        "policy_constants": POLICY_CONSTANTS,
        "checks": checks,
    }
    return (0 if all_ok or not strict else 2), payload


def check_contract_coverage(strict: bool = False) -> tuple[int, dict[str, Any]]:
    expected_ka = {f"KA{i}" for i in range(1, 35)}
    expected_kb = {f"KB{i}" for i in range(1, 18)}
    covered_points: set[str] = set()
    for r in RULES:
        covered_points.update(r["points"])
    missing_ka = sorted(expected_ka - covered_points)
    missing_kb = sorted(expected_kb - covered_points)
    md_files = [SKILL_DIR / "SKILL.md", SKILL_DIR / "references" / "physiological-and-wprime-contracts.md"]
    corpus = "\n".join(p.read_text(encoding="utf-8") for p in md_files if p.is_file())
    missing_rule_ids = [r["id"] for r in RULES if r["id"] not in corpus]
    ok = not missing_ka and not missing_kb and not missing_rule_ids
    payload = {
        "ok": ok,
        "total_points": 51,
        "ka_covered": len(expected_ka - set(missing_ka)),
        "kb_covered": len(expected_kb - set(missing_kb)),
        "rules_count": len(RULES),
        "missing_ka": missing_ka,
        "missing_kb": missing_kb,
        "missing_rule_ids_in_docs": missing_rule_ids,
    }
    return (0 if ok or not strict else 2), payload


def verify_oracle(case_name: str, actual_json_raw: str, strict: bool = False) -> tuple[int, dict[str, Any]]:
    if case_name not in ORACLE_CASES:
        return 2, {"ok": False, "error": f"unknown oracle case: {case_name}", "available_cases": sorted(ORACLE_CASES)}
    try:
        actual = json.loads(actual_json_raw)
    except json.JSONDecodeError as exc:
        return 2, {"ok": False, "case": case_name, "error": f"invalid JSON: {exc}"}
    spec = ORACLE_CASES[case_name]
    expected = spec["expected"]
    tol = float(spec.get("tolerance", 1e-6))
    mismatches: list[str] = []
    if not isinstance(actual, dict):
        mismatches.append("actual JSON payload must be an object")
    else:
        for k, exp_v in expected.items():
            if k not in actual:
                mismatches.append(f"missing key {k!r}")
                continue
            act_v = actual[k]
            if exp_v is None:
                if act_v is not None:
                    mismatches.append(f"{k}: expected null, got {act_v!r}")
            elif isinstance(exp_v, (int, float)):
                if not isinstance(act_v, (int, float)) or isinstance(act_v, bool) or not math.isfinite(act_v):
                    mismatches.append(f"{k}: expected finite number {exp_v}, got {act_v!r}")
                elif abs(float(act_v) - float(exp_v)) > tol:
                    mismatches.append(f"{k}: expected {exp_v} (±{tol}), got {act_v}")
            elif act_v != exp_v:
                mismatches.append(f"{k}: expected {exp_v!r}, got {act_v!r}")
    if case_name == "ef-midpoint-conservation" and isinstance(actual, dict):
        d1 = actual.get("first_half_m")
        d2 = actual.get("second_half_m")
        dt = actual.get("total_m")
        if all(isinstance(v, (int, float)) for v in (d1, d2, dt)):
            if abs((float(d1) + float(d2)) - float(dt)) > tol:
                mismatches.append(f"midpoint distance conservation violated: {d1} + {d2} != {dt}")
    ok = len(mismatches) == 0
    payload = {
        "ok": ok,
        "case": case_name,
        "rule_id": spec["rule_id"],
        "expected": expected,
        "actual": actual,
        "mismatches": mismatches,
    }
    return (0 if ok or not strict else 2), payload


def main(argv: list[str] | None = None) -> int:
    parser = argparse.ArgumentParser(
        prog="audit_physiology_modeling.py",
        description="Deterministic numerical oracle and Swift source scanner for VitalStride physiology & CP/W' contracts.",
    )
    sub = parser.add_subparsers(dest="command", required=True)

    p_self = sub.add_parser("self-test", help="Run built-in numerical reference checks for PHYS-001..008 and CPW-001..006")
    p_self.add_argument("--strict", action="store_true")

    p_cov = sub.add_parser("check-contract-coverage", help="Verify 100%% KA1..KA34 and KB1..KB17 coverage")
    p_cov.add_argument("--strict", action="store_true")

    p_audit = sub.add_parser("audit-source", help="Scan Swift files, directories, or inline snippets for contract violations")
    src_group = p_audit.add_mutually_exclusive_group(required=True)
    src_group.add_argument("--path", help="Swift file or directory to scan")
    src_group.add_argument("--snippet", help="Inline Swift code snippet to scan")
    p_audit.add_argument("--strict", action="store_true")

    p_oracle = sub.add_parser("verify-oracle", help="Compare observed JSON output against deterministic physiological oracle")
    p_oracle.add_argument("--case", "--case-id", dest="case_name", required=True, help="Oracle case identifier")
    p_oracle.add_argument("--actual-json", required=True, help="Observed JSON object string")
    p_oracle.add_argument("--strict", action="store_true")

    args = parser.parse_args(argv)

    if args.command == "self-test":
        code, payload = run_self_test(strict=args.strict)
        print(json.dumps(payload, ensure_ascii=False, indent=2))
        return code

    if args.command == "check-contract-coverage":
        code, payload = check_contract_coverage(strict=args.strict)
        print(json.dumps(payload, ensure_ascii=False, indent=2))
        return code

    if args.command == "audit-source":
        findings: list[dict[str, Any]] = []
        if args.snippet is not None:
            findings.extend(audit_swift_source(args.snippet, label="<snippet>"))
        else:
            target = Path(args.path).expanduser()
            if not target.exists():
                print(json.dumps({"ok": False, "error": f"path not found: {args.path}"}, ensure_ascii=False, indent=2))
                return 2
            swift_files = [target] if target.is_file() else sorted(target.rglob("*.swift"))
            for sf in swift_files:
                if "Tests/" in sf.as_posix() or sf.name.endswith("Tests.swift"):
                    continue
                findings.extend(audit_swift_source(sf.read_text(encoding="utf-8", errors="replace"), label=sf.as_posix()))
        ok = len(findings) == 0
        payload = {"ok": ok, "findings_count": len(findings), "findings": findings}
        print(json.dumps(payload, ensure_ascii=False, indent=2))
        return 0 if (ok or not args.strict) else 2

    if args.command == "verify-oracle":
        code, payload = verify_oracle(args.case_name, args.actual_json, strict=args.strict)
        print(json.dumps(payload, ensure_ascii=False, indent=2))
        return code

    return 0


if __name__ == "__main__":
    raise SystemExit(main())
