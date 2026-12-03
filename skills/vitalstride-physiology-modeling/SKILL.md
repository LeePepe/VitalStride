---
name: vitalstride-physiology-modeling
description: "Audit and verify VitalStride HealthKit physiological calculators (20m gap, ±60s HR, EF/Pa:Hr midpoint distance conservation, TRIMP vs RPE load, ACWR zero-fill, 7d/14d sleep debt, 30d/14d HRV nil baseline) and Critical Power (CP)/W′ balance/τ models. Not for SwiftUI layout, SwiftData migrations, or medical diagnosis."
---

# vitalstride-physiology-modeling

Repo-bound modeling contract and deterministic oracle verifier for `LeePepe/VitalStride`, uniting **34 physiological time-window & baseline rules (`KA1..KA34`, `PHYS-001..PHYS-008`)** and **17 Critical Power (`CP`) & `W′ balance` differential energy rules (`KB1..KB17`, `CPW-001..CPW-006`)**.

## `/howto` P7 Global 5-Tuple

| Dimension | Contract |
|---|---|
| **Inbound** | Changes or audits touching `Packages/HealthKitService` (`AerobicEfficiencyCalculator`, `TrainingLoadCalculator`, `SleepArchitectureAnalyzer`, `HRVBaselineService`), `Packages/VitalModels` (`PhysiologicalMetrics`, `CriticalPowerWPrimeModel`), workout power engines, or physiological chart summaries. |
| **Internal** | `scripts/audit_physiology_modeling.py`: zero-token numerical oracle (`self-test`, `verify-oracle`), 51-point coverage gate (`check-contract-coverage`), and Swift source scanner (`audit-source`) enforcing `PHYS-001..008` + `CPW-001..006`. |
| **Calls** | Invoked before/after editing physiological or power-modeling Swift code; pairs with `swift test --package-path Packages/HealthKitService` and `Packages/VitalModels`. |
| **PointsTo** | Pure-function / isolated-actor calculators, explicit `nil` / inconclusive states on sparse baselines, distance-conserving midpoint splits, rest-day zero-filled `ACWR`, 9-field versioned `CP`/`W′`/`τ` provenance, and dropout-safe `W′ balance` trajectories. |
| **Trigger & Notify** | Exits `2` under `--strict` on formula, window, `nil`-coercion (`power ?? 0`, `hrv ?? 0`), universal `W′` default (`20_000 J`), instant `W′` reset, or Constitution Principle I HealthKit logging violations. |

## Rule Catalog (`PHYS-001..PHYS-008` & `CPW-001..CPW-006`)

| Rule ID | Traceability (`KA` / `KB`) | Contract & Invariant Summary |
|---|---|---|
| `PHYS-001` | `KA1, KA2, KA30, KA34` | **Locomotion Session Segmentation & Preprocessing**: Preprocess multi-source HealthKit samples in pure functions/isolated actors before computing efficiency; split contiguous distance samples when inter-sample gap `> 20 min` (`1200 s`, `maximumInterSampleSessionGap`) so rest/overnight gaps never inflate speed or dilute HR. |
| `PHYS-002` | `KA3, KA4, KA5` | **Heart-Rate Window Alignment (`±60 s`)**: Match HR samples within `[session.start - 60s, session.end + 60s]` (`heartRateAlignmentTolerance`); weight interval samples (`endDate > startDate`) by overlap duration with the target window and fall back to arithmetic mean only for instantaneous point samples. |
| `PHYS-003` | `KA6, KA7` | **Aerobic Efficiency Factor (`EF`) Validity**: `EF = speed_kmh / average_HR` where `speed_kmh = (distance_m / 1000) * (3600 / duration_s)`; return `nil` (never `0` or `NaN`) when distance, duration, or HR is non-finite or `<= 0`. |
| `PHYS-004` | `KA8, KA9, KA10` | **Midpoint Decoupling (`EF1 vs EF2`) & Distance Conservation**: Split session at temporal midpoint `start + duration / 2`; proportionally allocate any distance sample crossing the midpoint by overlap duration so `d_first_half + d_second_half == d_total` holds identically; compute `Pa:Hr = (EF1 - EF2) / EF1 * 100` to quantify cardiovascular drift. |
| `PHYS-005` | `KA11..KA16` | **Dual Training Load Estimator Separation**: Keep Banister `TRIMP = duration_min * hrReserve * 0.64 * exp(1.92 * hrReserve)` (requiring continuous HR and `HRmax > HRrest`) strictly separate from Strength RPE load `duration_h * (RPE / 10)^2 * 100 * densityFactor` (effective duration clamped to `5–180 min`); never silently substitute one formula for the other. |
| `PHYS-006` | `KA17, KA18` | **Calendar-Window `ACWR` with Rest-Day Zero-Fill**: Step day-by-day across complete calendar windows (`startOfDay`) with explicit `0` load on rest days (`ATL` 7d vs `CTL` 42d EWMA or acute `7d` / chronic `28d` ratio); never average only over active workout days. |
| `PHYS-007` | `KA19..KA23` | **Sleep Debt (`8h` Target, `7d/14d` Horizons & Missing Nights)**: Daily sleep debt is `max(0, target - nightlySleep)` with default target `8 h` (`28_800 s`, oversleep yields `0` single-night debt); report both `7d` (acute) and `14d` (persistent) debt, personal baseline, and explicit `missingNightCount7d` / `missingNightCount14d` (missing sleep records never count as `0`-debt well-slept nights). |
| `PHYS-008` | `KA24..KA29, KA31..KA33` | **HRV `30d / >=14d` Baseline, Named Constants & Privacy/Medical Guard**: Compute `HRVBaselineService` rolling mean over `30` calendar days requiring `>= 14` distinct sampled days (`14` readings on `1` day = `1` sample day); return `nil` when `< 14` days; centralize named policy constants (`20 min, 60 s, 30 d, 14 d, 5–180 min, 8 h`); ban raw HealthKit values in logs (`Logger`/`print`/`os_log`); require product/medical owner sign-off for health advice. |
| `CPW-001` | `KB1, KB2, KB3` | **Per-Athlete `CP` (`W`), `W′` (`J/kJ`) & `τ` (`s`) — No Universal Default `W′`**: Critical Power (`CP`) and finite work capacity above CP (`W′`) must carry athlete-specific fitting provenance in `VitalModels`; strictly forbid cross-athlete hardcoded defaults (`defaultWPrime = 20_000` / `20 kJ`). |
| `CPW-002` | `KB8, KB15` | **9-Field Versioned `CP/W′` Provenance DTO**: Every `CriticalPowerWPrimeModel` evaluation must persist 9 fields: `sourceSessionID`, `estimatedAt`, `fittingProtocol`, `cpWatts`, `wPrimeJoules`, `tauSeconds`, `sampleRateHz`, `missingSampleRatio`, and `modelVersion`. |
| `CPW-003` | `KB4, KB5, KB10, KB11` | **Differential Depletion (`P > CP`) & Progressive `τ` Reconstitution (`P < CP`)**: Discharge `dW′/dt = -(P(t) - CP)` when `P(t) > CP` (clamped/tracked against unphysical negative penetration); when `P(t) < CP`, reconstitute progressively toward `W′_0` via exponential time constant `τ` (`TAU` in GoldenCheetah `WPrime.cpp`: `W′_bal(t) = W′_0 - (W′_0 - W′_bal(t-Δt)) * exp(-Δt / τ)`), strictly banning instant full reset `balance = wPrime`. |
| `CPW-004` | `KB12` | **Missing Power Sample (`nil`) Dropout Guard**: Missing power samples (`nil`) must be explicitly skipped (`hold`), bounded-interpolated, or marked `invalid`; **strictly ban `power ?? 0` / `powerWatts ?? 0.0`**, which treats sensor dropouts as `0 W < CP` maximum-rate `W′` battery recharge. |
| `CPW-005` | `KB6, KB7, KB13, KB14` | **Multi-Segment Stitching & Single-Source Zone Summary**: Enforce monotonic timestamps, unit parity (`W`/`J`/`kJ`), and `sampleRateHz` consistency across stitched segments; derive `>2 kJ` expenditure, `50–75%` depletion, and `>75%` severe depletion zones from the exact same `W′ balance` series rendered by the chart. |
| `CPW-006` | `KB9, KB16, KB17` | **4 Mandatory Characterization Buckets & UI `"估计值"` Non-Medical Disclosure**: Ship 4 characterization test buckets (`above_cp_depletion`, `below_cp_tau_recovery`, `missing_power_dropout`, `long_duration_boundary_clipping`) grounded in GoldenCheetah `WPrime.cpp` / Skiba et al.; annotate UI charts with `"估计值"` and confidence/data-quality bounds (training analysis only, never medical diagnosis). |

## Guardrails & Orthogonal Boundaries

1. **Constitution Principle I (Non-Negotiable Privacy)**: Never log raw heart rate, HRV, sleep duration, body mass, step count, or power values in `Logger`, `os_log`, or `print`—log only sample types, counts, and status keys.
2. **No Silent Zero Fabrication**: Missing sensor data or `<14` HRV days must produce `nil` or explicit `.inconclusive` / `.invalid` states, never `0` or default healthy readings.
3. **Orthogonal Scope**: For SwiftUI view identity/`@Observable`/Liquid Glass feel use `ios-concurrency-swiftui`; for SwiftData `VersionedSchema` migrations or `NavigationStack` routing use `ios-architecture-testing`; for visual layout hierarchy use `my-designer`.

## CLI Quick Reference

```bash
# Run built-in numerical oracle self-tests for PHYS-001..008 and CPW-001..006
python3 skills/vitalstride-physiology-modeling/scripts/audit_physiology_modeling.py self-test --strict

# Verify 100% KA1..KA34 + KB1..KB17 (51/51) contract coverage
python3 skills/vitalstride-physiology-modeling/scripts/audit_physiology_modeling.py check-contract-coverage --strict

# Scan Swift file, directory, or snippet for physiology / CP / W' / privacy violations
python3 skills/vitalstride-physiology-modeling/scripts/audit_physiology_modeling.py audit-source --path Packages/HealthKitService --strict

# Run deterministic numerical oracle check against observed JSON output
python3 skills/vitalstride-physiology-modeling/scripts/audit_physiology_modeling.py verify-oracle --case ef-midpoint-conservation --actual-json '{"first_half_m":300.0,"second_half_m":300.0,"total_m":600.0,"ef":0.08}' --strict
```

## When-to-Read L1 抽屉 + 必跑 L2 CLI 路由表

| Trigger | Single L1 drawer | Single L2 CLI |
|---|---|---|
| HealthKit windows, `EF`/`Pa:Hr`, `TRIMP` vs RPE, `ACWR`, sleep debt, `HRV` (`KA1..KA34`) | [`references/physiological-and-wprime-contracts.md`](references/physiological-and-wprime-contracts.md) | `python3 skills/vitalstride-physiology-modeling/scripts/audit_physiology_modeling.py self-test --strict` |
| Critical Power (`CP`), `W′ balance`, `τ` (`TAU`) recovery, 9-field DTO, dropout guard (`KB1..KB17`) | [`references/physiological-and-wprime-contracts.md`](references/physiological-and-wprime-contracts.md) | `python3 skills/vitalstride-physiology-modeling/scripts/audit_physiology_modeling.py audit-source --path Packages/VitalModels --strict` |
| Skill regression & adversarial twin verification | [`references/eval-cases.json`](references/eval-cases.json) | `python3 /Users/lee/Development/user-skills/skills/skill-contract/scripts/skill_contract.py eval --target-dir /Users/lee/Development/worktrees/swift-vault-skill-impl-vs/skills --skill vitalstride-physiology-modeling --strict --no-cache` |
