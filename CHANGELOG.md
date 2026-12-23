# Changelog

## 0.1.0-alpha.1 — public developer alpha (December 23, 2026)

Source visibility opened on December 14, 2026, following a bounded independent AI publication review. The [first versioned prerelease](https://github.com/CertifiedRicePicker/MCAT-Lens-Open/releases/tag/0.1.0-alpha.1) was published December 23, 2026 at commit `71351a6ce6fb10b28a6300462e5d4800d6c3ac8c`. It is a portable LensCore developer alpha, not an installable macOS application.

- Dependency-free Swift planning, validation, preview and descriptive analytics library with a CLI example and regression tests.
- Historical verification: Swift 6.2.1 on x86_64 Linux; root and nested test suites and a local consumer passed on the recorded source snapshot. See [verification](docs/VERIFICATION.md) for precise scope.
- Explicit AI-generated provenance, MIT license selection, contribution and security policies, known-issues index and developer instructions.
- CORE-01: return `nil` rather than a nonfinite relative-change result, preserving existing input checks and arithmetic order. CORE-02: allow empty schedules in validation while preserving task conservation, protected commitments and the preview's existing-day requirement. Four new test methods cover both repairs.
- December 15 verification: exact seven package inputs matched the selected source; root and nested suites passed 23/23 each on Swift 6.2.1 Linux and the CLI demo ran. Matching nested source passed 23/23 on Swift 6.4.3 Linux in the laboratory. See [verification](docs/VERIFICATION.md).
- CORE-05: exclude eligible same-ID/day records with conflicting totals instead of selecting a score by input order; preserve the latest usable day per ID, existing eligibility and minimum sample rules. Correct the synthetic exam fixture and test all 57 legal totals.
- December 15 follow-up: exact public source inputs passed 27/27 root tests on Swift 6.2.1 Linux; hosted Swift 6.4.3 passed 27/27 root and matching laboratory nested tests, ran the demo, and resolved/built/ran a separate remote SwiftPM consumer pinned to the verified revision. See [verification](docs/VERIFICATION.md).
- Duration estimates retain existing input validation and weighted update, with the result bounded by the two positive finite inputs even at subnormal magnitudes. Three new regression tests. Exact public candidate passed 30/30 root tests and the synthetic demo on hosted Swift 6.4.3 Linux; see [verification](docs/VERIFICATION.md).
- Portable analytics, priority, and reliability expansion (promoted from public Lab `b753e90`, preserving all existing Open fixes and unmodified `plan(days:tasks:)` behavior):
  - Added scoped period-over-period practice trends (`PracticeTrend.swift`, 20 tests) with no pooled accuracy across scopes.
  - Added categorical study-priority ordering (`StudyPriorities.swift`, 12 tests) with explicit heuristic and namespace documentation.
  - Added component-level intervention explanations (`ComponentEvidence`, `InterventionAssessment`, `interventionAssessment` in `Core.swift`, 2 tests); `intervention(...)` delegates directly with identical boundary classifications.
  - Added explicit non-failable public memberwise initializers for `Allocation`, `Remainder`, and `Plan` while keeping `Benchmark` and output-only result structs internally initialized.
  - Added seeded planner/preview property tests (`PlannerReliabilityPropertyTests.swift`, 3 test declarations covering 850 deterministic seeded scenarios).
  - Replaced commercial brand labels in synthetic examples (`LensDemo`, `StudyPrioritiesTests`, docs/site) with neutral `"Circuit review"`.
  - Local macOS Swift 6.4.4 verification (default `MacOSX.sdk` / `MacOSX27.3.sdk` with writable scratch module caches): 70/70 root and nested tests, `LensDemo`, external non-`@testable` consumer (21 intervention parity checks), and negative internal-init compile checks passed. Hosted Linux CI for this batch remains pending in this verification record; the tag was subsequently published.
- Greedy scheduling remains a documented limitation. Version-tag consumption verification remains open. The prerelease does not imply stable API, verified tagged consumption, or native acceptance.

Future releases should identify the exact revision, compatibility, meaningful changes, known limitations and verification. A 0.x release does not promise stable API or production readiness.
