# MCAT Lens Open

MCAT Lens is a student-directed, predominantly AI-generated project for offline-first, local-first study software. Its goal is to help learners plan work, track study sessions and evaluate progress using transparent, deterministic calculations rather than opaque AI-generated scores. The project also aims to make useful components reusable in unrelated productivity, scheduling and education applications.

This initial source-preview candidate contains **LensCore**, a dependency-free Swift package for constraint-based task scheduling, plan validation and descriptive study analytics, plus a command-line demo and regression tests. The native macOS application is not included on main. The separately named `staging/native-preview` branch is an unfinished source reference only, not a second release, an installable application or a validated workspace. Do not run it with real data. Its [native preparation notes](https://github.com/CertifiedRicePicker/MCAT-Lens-Open/blob/staging/native-preview/docs/NATIVE_PREVIEW.md) document the release blockers.

**Status: public experimental developer-alpha source ([LensCore 0.1.0-alpha.1](https://github.com/CertifiedRicePicker/MCAT-Lens-Open/releases/tag/0.1.0-alpha.1), a prerelease published December 23, 2026).** The portable source is intended for experimentation and selective reuse, not production deployment or real-data native use. The application itself is not publicly released. Expect bugs, incomplete verification and possible breaking API changes. MIT has been selected for material the contributors have rights to license; see [LICENSE](LICENSE) and the provenance limits below. A separate AI publication review approved source visibility; it did not approve native execution, real-data use or production readiness.

## How this project was made

The project was initiated by a student with no programming background, as a multi-AI "vibe coding" experiment. Multiple AI systems generated and revised much of the source code, tests and documentation and helped inspect and coordinate the work. The human maintainer directs the project, makes decisions and provides feedback; they do not claim to have personally written the code or to be a professional software engineer. Git commit attribution identifies the account recording a change, not necessarily the person or AI that authored its contents. Exact per-line or per-model attribution is not available.

AI-generated code and AI review can contain errors, including errors shared between contributors and their tests. This is not a professionally audited or production-certified product. Evaluate the implementation, evidence, license status and suitability for your use rather than relying on AI agreement, commit counts or the maintainer's credentials. Corrections and reproducible criticism are welcome.

This disclosure concerns development provenance, not runtime behavior: the portable package performs deterministic local calculations without an AI model or service.

## What LensCore does

- Allocate outstanding work against daily capacity, reservations, deadlines, priorities, rest and split/atomic constraints.
- Validate plans, construct `Allocation`/`Remainder`/`Plan` values externally, and preview changes without mutating the accepted plan.
- Calculate weighted accuracy, percentage-point changes, Wilson intervals and duration estimates.
- Compare scoped practice trends across equal, nonoverlapping periods without pooling across providers, topics, attempt kinds or timing.
- Provide descriptive exam summaries, component-level intervention explanations and categorical study-priority ordering.

These are deterministic Swift functions, not an AI service. No API keys, external packages, databases or personal information are needed for the library or demo.

## Try the package

Use an installed Swift 6 toolchain with Swift Testing support. The manifest declares macOS 14 as the minimum Apple platform; the core has historically been exercised on Linux with Swift 6.2.1 and Swift 6.4.3. On December 14, the exported root and nested packages passed 19/19 tests each on x86_64 Linux (Swift 6.2.1). Subsequent December 15 promotions passed 23/23 (CORE-01/02), 27/27 (CORE-05 plus a revision-pinned remote SwiftPM consumer on hosted Swift 6.4.3 Ubuntu 24.04), and 30/30 (duration-estimator bounds on hosted Swift 6.4.3 Linux). On December 23, adding scoped practice trends, intervention explanations, categorical study priorities, explicit `Allocation`/`Remainder`/`Plan` initializers, and the seeded planner/preview property suite passed 70/70 test declarations in 5 suites on both root and nested manifests on arm64 macOS (Swift 6.4.4, default `MacOSX.sdk` / `MacOSX27.3.sdk` with writable scratch module caches), along with `LensDemo`, a local non-`@testable` consumer (21 intervention boundary parity cases), and compile-time checks confirming `Benchmark` and output-only structs stay internally initialized. See [verification](docs/VERIFICATION.md). Hosted Linux CI for this batch and version-tag consumption remain pending.

From the repository root:

```sh
swift --version
swift test --disable-xctest -j 4
swift run LensDemo
```

Use `swift test -j 4` if the installed toolchain supports Swift Testing without the explicit XCTest switch. See [verification](docs/VERIFICATION.md). To integrate the library without copying source, see the [revision-pinned SwiftPM consumer example](docs/LENSCORE.md#using-lenscore-from-another-swift-package). Revision-pinned remote consumption was verified on Linux; the [0.1.0-alpha.1 prerelease](https://github.com/CertifiedRicePicker/MCAT-Lens-Open/releases/tag/0.1.0-alpha.1) now exists, but version-tag consumption remains unverified. The package-list submission was [merged into Swift Package Index](https://github.com/SwiftPackageIndex/PackageList/pull/16939); listing and compatibility results are not yet independently verified.

## Reuse outside the MCAT

```swift
import LensCore

let days = [
    Day(index: 0, capacity: 120, reserved: 30),
    Day(index: 1, capacity: 90)
]
let tasks = [
    LensCore.Task(id: "project-research", minutes: 120,
                  earliest: 0, deadline: 1, priority: 2)
]
let result = try plan(days: days, tasks: tasks)
print(result.allocations) // 90 minutes on day 0, 30 on day 1
print(result.unplaced)    // no remainder
```

The qualified name `LensCore.Task` distinguishes it from Swift concurrency's Task. See [planning contracts](docs/LENSCORE.md) for a preview example. The root manifest uses the original source/test directories under `prototype/`; the nested manifest remains for application compatibility. No source duplication.

## Component map for developers and AI coding agents

Start with the relevant source and tests instead of copying an entire application. The following APIs are present in the portable package on main.

| Problem | Entry point | Source |
| --- | --- | --- |
| Deadline-aware task scheduling with capacity, priorities, protected commitments and atomic/splittable tasks | `Day`, `Task`, `Allocation`, `Remainder`, `Plan`, `plan(days:tasks:)` | [Core.swift](prototype/Sources/LensCore/Core.swift) |
| Validate an accepted allocation; preview a capacity or rest-day edit without mutating it | `validateStudyPlan`, `previewStudyDayChange` | [StudyDayPreview.swift](prototype/Sources/LensCore/StudyDayPreview.swift) |
| Seeded property tests for planner legality, warning propagation, invalid-input rejection and determinism | `PlannerReliabilityPropertyTests` (850 seeded cases) | [PlannerReliabilityPropertyTests.swift](prototype/Tests/LensCoreTests/PlannerReliabilityPropertyTests.swift) |
| Weighted accuracy, Wilson intervals, percentage-point and relative changes | `Counts`, `percentagePointChange`, `relativeChange` | [Core.swift](prototype/Sources/LensCore/Core.swift) |
| Scoped practice trend comparison across equal, nonoverlapping periods (no pooled accuracy) | `PracticeScope`, `PracticeRecord`, `PracticePeriod`, `practiceTrend` | [PracticeTrend.swift](prototype/Sources/LensCore/PracticeTrend.swift) |
| Simple duration estimates, descriptive exam benchmarks and explained intervention heuristics | `nextDurationEstimate`, `benchmark`, `intervention`, `interventionAssessment` | [Core.swift](prototype/Sources/LensCore/Core.swift) |
| Categorical study-priority ordering from intervention evidence and unplaced work | `StudyArea`, `StudyPriorityKind`, `StudyPriority`, `studyPriorities` | [StudyPriorities.swift](prototype/Sources/LensCore/StudyPriorities.swift) |

Read the [API contracts and examples](docs/LENSCORE.md), [regression tests](prototype/Tests/LensCoreTests) and [verification evidence](docs/VERIFICATION.md). Inspect the implementation and run the relevant tests against your own requirements before adapting it. The planner is a heuristic, not an optimal constraint solver; analytics are descriptive, not calibrated predictions. Retain the MIT copyright and permission notices where required, check provenance and pin the revision you use.

**Examples of intended reuse:** personal task planning, weekly capacity allocation, project deadlines, work/study schedules, transparent learning analytics and deterministic validation. The planned native source preview also covers SwiftUI/AppKit interfaces, PDFKit reading progress, SQLite/GRDB persistence and backup/restore, and study-session tracking with interruption recovery. These native components are not part of the portable package and are not yet accepted for public release.

## Roadmap and known issues

The priority is useful, reliable software rather than feature count or rapid AI-generated code. The current order is:

1. Improve the primary study application based on meaningful learning and usability feedback.
2. Maintain the reviewed portable source, address meaningful [open issues](https://github.com/CertifiedRicePicker/MCAT-Lens-Open/issues) and preserve MIT/provenance disclosures.
3. Preserve the versioned portable developer alpha and verify version-tag consumption before stronger compatibility claims, without waiting for the native application.
4. Prepare the isolated native source preview: resolve workspace, diagnostics and packaging blockers; verify on macOS.
5. Use actual feedback to guide reusable component extraction, bug fixes and measured performance improvements.

This is an intended sequence, not a release-date promise. See [current known issues and release readiness](docs/VERIFICATION.md#current-known-issues-and-release-readiness--december-14-2026) and [verification evidence](docs/VERIFICATION.md) for what passed, what remains unresolved and how findings should be checked.

## Release and update policy

The project uses incremental, reviewed source promotion rather than an automatic mirror of development history. Only useful accepted changes, necessary tests, dependency notices and sanitized documentation are candidates for transfer. Compare component source, retain public-compatible adaptations, check rights and privacy, run proportionate verification, and publish clear release notes and limitations. Keep experimental work separate from accepted releases. Do not copy personal data, operational records, secrets, or private commit history. A stable portable package should not be held back by unfinished native features.

External contributions should follow the [contribution guide](CONTRIBUTING.md), [agent instructions](AGENTS.md) and [community conduct](CODE_OF_CONDUCT.md), and be evaluated on their merits before integration.

## License, dependencies and feedback

[MIT](LICENSE) applies to material the contributors have rights to license. The notice identifies project contributors, not an assertion that the human maintainer manually authored the code or that every AI output is copyrightable. Third-party material remains subject to its own rights and notices; provenance review is ongoing. The portable package declares no external Swift package dependencies; Swift/Foundation and the toolchain have their own terms. The unaccepted native preview uses external GRDB and fixtures whose content, metadata and redistribution-rights review is still pending. Neither GRDB source nor the PDF fixtures are included in this repository.

If a component helps your project, a voluntary GitHub star, non-sensitive issue, link or example of reuse is welcome, but not required by the license. No runtime tracking or telemetry is included in the portable package. Support is best effort; no response or long-term maintenance guarantee. See [security reporting](SECURITY.md) and [release history](CHANGELOG.md).

## Limitations

The allocator is a deadline-aware greedy baseline, not an optimal solver. Unplaced work is not proof of infeasibility. Day indices are caller-provided. Statistical intervals assume suitable comparable trials; exam summaries are descriptive rather than predictions, and intervention thresholds are illustrative and unvalidated.

Known edge cases and the scope of the latest source review are recorded in [verification](docs/VERIFICATION.md). No runtime performance superiority, comprehensive security audit or educational effectiveness has been established. No MCAT score improvement is promised. This independent project is not affiliated with or endorsed by exam or study-material providers. Demo/test values are fabricated; no commercial study materials are distributed.

See [CONTRIBUTING.md](CONTRIBUTING.md). The native application will be evaluated separately; this package does not require it.
