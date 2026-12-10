---
layer: MicroRSIKit
role: pure-value adaptive instinct ledger, prompt formatting, attribution sanitization, safety clamps, intent routing, and JevArena shadow racing
paths: [Packages/MicroRSIKit]
test_paths: [Packages/MicroRSIKit/Tests]
gate_tier: local-fast
build: swift build --package-path Packages/MicroRSIKit
depends_on: []
depended_by: [AIService, AppUI]
red_lines:
  - MicroRSIKit is a portable pinned mirror of LeePepe/shared-swift-kits@f8cc358a3e594369e3a66833673a99414d3f05df and must not depend on VitalStride app code or another local package
  - Zero SwiftData @Model, network request implementation, PII plaintext telemetry, or fabricated zero-valued sensor input
  - Keep ledger reducers pure and JevArena shadow work cooperatively cancellable and owned by the arena
  - Swift 6 strict concurrency; public contracts are Sendable
roles:
  Types: [InstinctLedger, InstinctFormatting, IntentRouting, SafetyAndAttribution]
  Service: [JevArena]
test: swift test --package-path Packages/MicroRSIKit
owns: [InstinctRecord, InstinctSnapshot, InstinctReducer, PromptInstinctFormatter, FetchUserInstinctsTool, AppliedRuleSanitizer, AttributionPill, SafetyClamp, IntentTruthTable, JevArena, JevShadowLedger]
---

# MicroRSIKit Context

## 职责

`MicroRSIKit` is a local SPM package mirrored from `LeePepe/shared-swift-kits`
at pinned commit `f8cc358a3e594369e3a66833673a99414d3f05df`. It provides a
pure `Sendable` instinct preference ledger, 3-of-4 observation reduction, reset
tombstones, bounded prompt formatting, attribution sanitization, safety clamps,
intent routing, and the `JevArena` zero-wait primary / concurrent shadow runner.

## 依赖

`MicroRSIKit` has zero local or external dependencies (`depends_on: []`) and is
consumed by `AIService` and `AppUI`.
