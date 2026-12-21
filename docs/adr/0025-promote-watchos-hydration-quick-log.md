# ADR-0025: Promote watchOS Hydration Quick-Log (narrow exception to ADR-0002)

**Status**: Accepted
**Date**: 2026-12-21
**Deciders**: tianpli (project owner)
**Amends**: [ADR-0002](0002-defer-watchos-macos-feature-work.md) — narrow, feature-scoped promotion (does NOT reverse it)
**Related**: Constitution §VII (watchOS/macOS 是 companion), §I (健康数据隐私零妥协), [ADR-0010](0010-promote-watchos-live-heart-rate.md)

## Context

Hydration tracking (Item 25) is a high-frequency, micro-interaction habit: users typically log a cup of water (150–500 mL) right after drinking, often without pulling out their iPhone. While iOS remains the primary experience (Overview card, full hydration detail view, 7-day history, and goal configuration), requiring the user to unlock an iPhone for every glass of water introduces significant friction and lowers logging consistency.

Under Constitution §VII and [ADR-0002](0002-defer-watchos-macos-feature-work.md), watchOS is a companion target and dedicated watchOS features remain frozen unless explicitly promoted via a narrow ADR (as established by [ADR-0010](0010-promote-watchos-live-heart-rate.md) for live heart-rate workout sessions).

Crucially, Apple HealthKit already provides native `HKQuantityType(.dietaryWater)` storage on both iOS and watchOS, with system-managed iCloud / Health sync between paired devices. A watchOS quick-log screen can read and write local Watch HealthKit `dietaryWater` samples directly without introducing any custom cross-device transport, SwiftData/CloudKit schema changes, or App Group storage.

## Decision

**Promote a single, narrowly-scoped watchOS feature: one-handed hydration quick-logging with a liquid-level cup view, Digital Crown volume wheel, and same-device undo.** ADR-0002 otherwise stands — this is a per-feature exception, not a reversal.

### In scope (this promoted feature only)
1. **Watch App hydration quick-log screen**: a single-handed liquid-level cup display with Digital Crown volume selection, quick-add confirmation, and same-device `↺ Undo` for the latest entry authored by the Watch app itself on the current local calendar day.
2. **Direct Watch-local HealthKit read/write**: reads and writes `HKQuantityType(.dietaryWater)` directly via Watch-local `HKHealthStore` using feature-scoped authorization (`requestHydrationAuthorization()`), UUID-idempotent writes (`HKMetadataKeySyncIdentifier` + `HKMetadataKeySyncVersion`), and strict `HKSource` bundle-ID ownership checks before deletion (`deleteOwnedWaterSample`).
3. **Honest platform boundaries**:
   - No custom cross-device App Group or `WatchConnectivity` hydration relay is introduced.
   - The UI does **not** claim instant cross-device sync (cross-device reconciliation relies solely on Apple Health's native sync cadence).
   - Undo/deletion is strictly scoped to samples owned by the current bundle identifier (`sample.sourceRevision.source.bundleIdentifier == Bundle.main.bundleIdentifier`); no cross-bundle deletion is attempted or promised.

### Explicitly out of scope (deferred / conditional)
- **Watch Complications (watchOS WidgetKit extension)**: **not** included in this initial promotion. Watch Complications remain a separate, conditionally approved follow-up item gated on provisioning readiness (specifically, once the 4th Apple Developer Portal App ID and Provisioning Profile for a watchOS WidgetKit extension are provisioned and wired into signing/TestFlight).
- Any other watchOS-only product workflows, independent watch analytics/history views, or macOS-specific hydration write flows (macOS HealthKit remains read-only).

## Constitution Alignment

- **§VII (Scope Restraint)**: Amended alongside ADR-0010 to record this second narrow watchOS exception. Companion-first posture and the ADR-required-to-promote gate remain unchanged. Constitution version bump: **MINOR** (`3.2.0` → `3.3.0`).
- **§I (Privacy, NON-NEGOTIABLE)**: Unchanged and fully binding. Hydration amounts (milliliters) MUST NEVER be logged via `OSLog`, `print`, or telemetry. `HealthDataPoint` L2 caching stays `cloudKitDatabase: .none`. No SwiftData/CloudKit training schema changes are introduced.
- **§II (Swift 6 Strict Concurrency)**: All new hydration service and calculator types are strictly `Sendable` without `@unchecked Sendable` or `nonisolated(unsafe)`.

## Consequences

### Good
- Delivers near-zero-friction wrist logging via Digital Crown + one-tap confirmation without pulling out an iPhone.
- Zero custom sync infrastructure or schema migration risk — relies purely on native HealthKit `dietaryWater` samples with idempotent `HKMetadataKeySyncIdentifier` keys.
- Feature-scoped hydration authorization keeps existing workout/read-only HealthKit authorization flows untouched.

### Bad / Trade-offs
- Cross-device visibility between Watch and iPhone depends on Apple Health's background sync timing rather than instant real-time push.
- Undo is intentionally same-device / same-bundle only; a sample logged on Watch cannot be deleted from iPhone (and vice versa) due to HealthKit's per-source deletion rules.
- Watch Complications are deferred until the dedicated watchOS WidgetKit App ID / Provisioning Profile is ready, avoiding TestFlight signing breakage in the interim.

## Implementation References

- `Packages/HealthKitService/Sources/HealthKitService/HealthDataPoint.swift` — backward-compatible `sourceBundleIdentifier`.
- `Packages/HealthKitService/Sources/HealthKitService/HealthKitService.swift` — feature-scoped `requestHydrationAuthorization()`, `hydrationWriteAuthorizationStatus()`, idempotent `saveWaterIntake(...)`, and `HKSource`-verified `deleteOwnedWaterSample(...)`.
- `Packages/HealthKitService/Sources/HealthKitService/HydrationAnalyticsCalculator.swift` — pure `Sendable` 7-day hydration analytics and `lastOwnedTodayEntry` computation.
- Constitution §VII + §I; [ADR-0002](0002-defer-watchos-macos-feature-work.md); [ADR-0010](0010-promote-watchos-live-heart-rate.md).

## Revisit Triggers

- Provisioning of the 4th Apple Developer Portal App ID + Provisioning Profile for a watchOS WidgetKit extension (unblocks the conditionally approved Watch Complication follow-up).
- User feedback indicating Apple Health's native Watch↔iPhone `dietaryWater` sync latency is unacceptable in daily use (would require a new ADR before adding any `WatchConnectivity` transport).
