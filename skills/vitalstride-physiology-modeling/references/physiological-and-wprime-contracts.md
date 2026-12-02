# VitalStride Physiological & Critical Power / W′ Balance Contracts (`KA1..KA34` + `KB1..KB17`)

Authoritative Layer-1 specification for `Packages/HealthKitService` (`AerobicEfficiencyCalculator`, `TrainingLoadCalculator`, `SleepArchitectureAnalyzer`, `HRVBaselineService`) and `Packages/VitalModels` (`PhysiologicalMetrics`, `CriticalPowerWPrimeModel`).

---

## 1. Part A — Physiological Time-Window & Baseline Contracts (`KA1..KA34`, `PHYS-001..008`)

### 1.1 Architecture, Deduplication & Named Policy Constants (`KA1, KA27..KA34`, `PHYS-001`, `PHYS-008`)
- **Pure-Function / Actor Boundary (`KA1, KA31`)**: Implement calculators as `Sendable` value types (`AerobicEfficiencyCalculator`, `TrainingLoadCalculator`, `SleepArchitectureAnalyzer`) or isolated `actor` services (`HRVBaselineService`). Never compute physiological baselines inline in SwiftUI `View.body`.
- **Preprocessing & Multi-Source Deduplication (`KA30, KA34`)**: HealthKit inputs arrive at heterogeneous sampling granularities. Establish continuous session windows and deduplicate mirrored workouts (`StrengthWorkoutSummaryInput.healthKitUUID` match or `>= 50%` window overlap / `<= 300 s` start delta with `>= 25%` overlap) and overlapping sleep stage intervals (`asleepDeep > asleepREM > asleepCore > asleepUnspecified`, subtracting `awake`) **before** deriving efficiency or load.
- **Centralized Domain Policy Constants (`KA29`)**: Keep all temporal and physiological thresholds as named constants—never scatter magic numbers across UI or query layers:
  - `maximumInterSampleSessionGap = 20 * 60` (`1200 s` / `20 min`)
  - `heartRateAlignmentTolerance = 60` (`±60 s`)
  - `strengthEffectiveDurationMinutes = 5.0...180.0` (`5–180 min`)
  - `defaultTargetSleepDuration = 8 * 3600` (`8 h`) and sleep night cutoff `18:00` local time
  - `HRVBaselineService.defaultWindowDays = 30` (`30 d`) and `defaultMinimumSampleDays = 14` (`14 d`)
- **Explicit No-Conclusion & Non-Medical Boundary (`KA27, KA28, KA32, KA33`)**: Represent insufficient data, sparse baselines, and missing sensors as `nil` or `isAvailable = false` (never `0` or a fake healthy default). Cover `20 min` gaps, midpoint crossings, non-finite values, negative durations, and missing samples in Swift Testing characterization suites (`KA28, KA32`). Any health recommendation threshold requires product/medical owner sign-off (`KA33`) and zero raw HealthKit values in logs (Constitution Principle I).

### 1.2 Locomotion Segmentation, HR Alignment & Midpoint Conservation (`KA2..KA10`, `PHYS-001..004`)
- **`20 min` Inter-Sample Session Split (`KA2`, `PHYS-001`)**: When clustering `.distanceWalkingRunning` samples without an enclosing cardio `HealthWorkoutRecord`, split into a new `LocomotionSession` whenever `nextSample.startDate.timeIntervalSince(currentClusterEnd) > 1200`. Bridging lunch breaks or overnight gaps inflates speed and dilutes heart rate (`KA30`).
- **`±60 s` Heart-Rate Window & Overlap-Weighted Mean (`KA3, KA4, KA5`, `PHYS-002`)**:
  - Select `.heartRate` (`25...260 bpm`, finite) intersecting `[session.start - 60s, session.end + 60s]`.
  - For interval HR samples (`sampleDuration = endDate - startDate > 0`), weight each sample by its overlap duration `w_i = max(0, min(sample.end, window.end) - max(sample.start, window.start))`: `HR_avg = sum(hr_i * w_i) / sum(w_i)`.
  - Fall back to the unweighted arithmetic mean `sum(hr_i) / N` **only** when all matched samples are instantaneous points (`sampleDuration == 0`).
- **Aerobic Efficiency Factor (`KA6, KA7`, `PHYS-003`)**:
  - `speed_kmh = (distanceMeters / 1000.0) * (3600.0 / durationSeconds)` and `EF = speed_kmh / averageHeartRate`.
  - Guard `distanceMeters.isFinite && duration.isFinite && averageHeartRate.isFinite && distanceMeters > 0 && duration > 0 && averageHeartRate > 0`; otherwise return `nil` (never `0`).
- **Duration-Midpoint Split & Distance Conservation (`KA8, KA9, KA10`, `PHYS-004`)**:
  - Split `[session.start, session.end]` at temporal midpoint `t_mid = session.start + duration / 2.0` (not by sample count or half-distance).
  - Any distance sample `[s, e]` (`e > s`) crossing `t_mid` is apportioned by overlap ratio: `d_half = d_sample * clamp((min(e, w_end) - max(s, w_start)) / (e - s), 0, 1)`.
  - **Conservation Invariant (`KA9`)**: `d_first_half + d_second_half == d_total` (within floating-point `1e-9`).
  - Compute `EF1` and `EF2` independently over `duration / 2.0` and aligned half-window HR, then `aerobicDecouplingPercentage = (EF1 - EF2) / EF1 * 100.0`. Positive decoupling indicates cardiovascular drift (heat, dehydration, fatigue, or pacing drift, `KA10`).

### 1.3 Dual Training Load & Calendar-Window `ACWR` (`KA11..KA18`, `PHYS-005`, `PHYS-006`)
- **Banister `TRIMP` (`KA11, KA12, KA13`, `PHYS-005`)**:
  - Requires continuous heart rate and `maximumHeartRate > restingHeartRate` (`validRHR` in `30...120`, `validMaxHR > validRHR + 15`); return `0` when invalid.
  - `hrReserve = clamp((avgHR - HRrest) / (HRmax - HRrest), 0.0, 1.0)`
  - `TRIMP = (durationSeconds / 60.0) * hrReserve * 0.64 * exp(1.92 * hrReserve)`
- **Strength Session-RPE & Density Load (`KA14, KA15, KA16`, `PHYS-005`)**:
  - Strength training lacks continuous aerobic HR curves; never feed strength sets into Banister `TRIMP` or merge inputs into a single unvalidated formula (`KA16`).
  - Clamp effective duration to **`[5.0, 180.0]` minutes** (`durationHours = effectiveMinutes / 60.0`) with set-count floor `min(setCount * 2.0, 90.0)` so corrupted timestamps cannot explode load (`KA15`).
  - `baseTSS = durationHours * (clamp(RPE, 1, 10) / 10.0)^2 * 100.0`, scaled by `densityFactor = 0.75 + 0.25 * min(setCount / 15.0, 1.5) + 0.15 * min(workingVolume / 10_000.0, 1.5)` (capped at `200.0`).
- **Calendar-Window `ACWR` with Rest-Day Zero-Fill (`KA17, KA18`, `PHYS-006`)**:
  - Iterate every calendar day `day = firstDay ... lastDay` (`calendar.startOfDay`), inserting explicit `dailyLoad = 0.0` on rest days. Never average only over workout days.
  - Update `ATL` (7-day EWMA, `alpha = 2 / 8`) and `CTL` (42-day EWMA, `alpha = 2 / 43`), or acute `7d` / chronic `28d` coupled windows; `TSB = CTL - ATL`, and `ACWR = ctl > 0.001 ? atl / ctl : nil`.

### 1.4 Sleep Debt (`7d / 14d`) & HRV `30d / >=14d` Rolling Baseline (`KA19..KA26`, `PHYS-007`, `PHYS-008`)
- **Sleep Debt & Missing-Night Accounting (`KA19..KA23`, `PHYS-007`)**:
  - Default target `targetSleepDuration = 8 * 3600` (`8 h`, `KA20`). Single-night deficit is `max(0.0, effectiveTarget - night.totalSleepDuration)` (`KA19`; oversleep never creates negative single-night debt).
  - Report both **`sevenDayDebt`** (`7d` acute deficit) and **`fourteenDayDebt`** (`14d` persistent pattern) alongside `baselineSleepDuration` (mean of observed nights in the 14d pool, `KA21, KA23`).
  - Explicitly report `observedNightCount7d`, `missingNightCount7d = max(0, 7 - observed7)`, `observedNightCount14d`, and `missingNightCount14d = max(0, 14 - observed14)` (`KA22`). Unrecorded nights are never treated as `0`-debt restful nights; when `0` nights are observed, `isAvailable = false` (`missingNightCount7d = 7`, `missingNightCount14d = 14`).
- **HRV `30d` Rolling Window & `>=14` Distinct Sampled Days (`KA24, KA25, KA26`, `PHYS-008`)**:
  - `HRVBaselineService` queries `[todayStart - 30d, todayStart)` (`KA24`) and buckets `.heartRateVariabilitySDNN` by `calendar.startOfDay(for: point.startDate)` (`dailyMeans`).
  - Multiple readings on the same calendar day average into **1** daily mean (`14` readings on `1` day = `1` sampled day, `KA25`).
  - Require `dailyMeans.count >= 14`; when `< 14`, return `nil` (`KA26`) so noisy sparse denominators never trigger false recovery alerts.

---

## 2. Part B — Critical Power (`CP`) & `W′ Balance` Contracts (`KB1..KB17`, `CPW-001..006`)

### 2.1 Bioenergetic Battery Essence & Parameter Provenance (`KB1, KB2, KB3, KB8, KB15`, `CPW-001`, `CPW-002`)
- **Essence (`KB1`)**: Surge sustainability above Critical Power (`CP`, in `W`) is governed by finite anaerobic work capacity `W′` (`J` / `kJ`) that depletes when `P(t) > CP` and reconstitutes via time constant `τ` (`TAU`, in `s`) when `P(t) < CP`.
- **Ban Universal Default `W′` (`KB2, KB3`, `CPW-001`)**: `CP` (`W`), `W′` (`J`), and `τ` (`s`) vary across athletes, protocols, and fatigue states. Strictly forbid cross-person hardcoded constants (`let defaultWPrime = 20_000` / `20 kJ`).
- **9-Field Versioned Provenance DTO (`KB8, KB15`, `CPW-002`)**: Every `CriticalPowerWPrimeModel` in `Packages/VitalModels` must record all 9 provenance fields and bind each workout evaluation to `sourceSessionID` and `modelVersion`:

```swift
public struct CriticalPowerWPrimeModel: Codable, Sendable, Equatable {
    public let sourceSessionID: String
    public let estimatedAt: Date
    public let fittingProtocol: String
    public let cpWatts: Double
    public let wPrimeJoules: Double
    public let tauSeconds: Double
    public let sampleRateHz: Double
    public let missingSampleRatio: Double
    public let modelVersion: String
}
```

### 2.2 Differential Expenditure, `τ` Reconstitution & Dropout Guard (`KB4..KB7, KB10..KB14`, `CPW-003..005`)
- **Above-CP Expenditure (`P(t) > CP`, `KB4, KB10`, `CPW-003`)**:
  - Discharge rate `dW′/dt = -(P(t) - CP)` over step `Δt`: `W′_bal(t) = max(0.0, W′_bal(t - Δt) - (P(t) - CP) * Δt)` (clamp at `0.0` to prevent negative balance penetration while optionally tracking `maxDeficitBelowZeroJoules` for model diagnostics).
- **Below-CP Progressive `τ` Reconstitution (`P(t) < CP`, `KB5, KB11`, `CPW-003`)**:
  - Grounded in GoldenCheetah `src/Metrics/WPrime.cpp` and Skiba et al. (*"Modeling the Expenditure and Reconstitution of Work Capacity above Critical Power"*, `KB17`).
  - Reconstitute exponentially toward initial capacity `W′_0`: `W′_bal(t) = min(W′_0, W′_0 - (W′_0 - W′_bal(t - Δt)) * exp(-Δt / τ))` (where `τ` is explicit `tauSeconds` or Skiba dynamic `τ(D_CP) = 546.0 * exp(-0.01 * (CP - P(t))) + 316.0`).
  - **Strict Ban (`KB11`)**: Never reset `wPrimeBalance = wPrimeJoules` instantaneously when `P(t) <= CP`.
- **Missing Power Sample (`nil`) Dropout Policy (`KB12`, `CPW-004`)**:
  - When a power sample is `nil`, apply an explicit `MissingPowerPolicy` (`.holdBalance` skip, `.boundedLinearInterpolate(maxGapSeconds:)`, or `.markInvalid`).
  - **Strict Ban**: Never write `let p = sample.powerWatts ?? 0` inside `W′ balance` loops—coercing `nil` to `0 W` simulates maximal sub-CP rest (`CP - 0 = CP`) and fabricates rapid `W′` battery recharge during sensor dropouts.
- **Cross-Segment Stitching & Single-Pipeline Zone Summary (`KB6, KB7, KB13, KB14`, `CPW-005`)**:
  - Verify strictly monotonic timestamps (`t_i > t_{i-1}`), consistent power units (`W`), and matching `sampleRateHz` across segments; flag mismatches as `.uncertain` (`KB13`).
  - Compute derived depletion zones—`> 2 kJ` expenditure (`wPrime0 - balance > 2000`), moderate `50–75%` depletion (`0.25 <= balance / wPrime0 < 0.50`), and severe `> 75%` depletion (`balance / wPrime0 < 0.25`)—from the **exact same canonical `W′ balance` sequence** used by the chart (`KB7, KB14`).

### 2.3 4 Characterization Test Buckets & UI Disclosure (`KB9, KB16, KB17`, `CPW-006`)
1. **Bucket 1 (`above_cp_depletion`)**: Constant `P > CP` over fixed `Δt` depletes `W′` by `(P - CP) * Δt` and clamps at `0 J` without negative penetration (`KB10`).
2. **Bucket 2 (`below_cp_tau_recovery`)**: Sub-CP recovery increases `W′ balance` monotonically with rest duration according to `τ` without jumping to `100% W′_0` (`KB11`).
3. **Bucket 3 (`missing_power_dropout`)**: `nil` power samples under `.holdBalance` / `.markInvalid` never recharge `W′ balance` as if `P == 0 W` (`KB12`).
4. **Bucket 4 (`long_duration_boundary_clipping`)**: Multi-hour / multi-interval series stay bounded within `[0, W′_0]` and preserve segment timestamp/sample-rate invariants (`KB13, KB16`).
5. **UI Non-Medical Disclosure (`KB9, KB17`)**: Annotate `W′ balance` charts with `"估计值"` (estimated value) and confidence/data-quality bounds; never present `W′ balance` or depletion zones as a medical diagnosis.
