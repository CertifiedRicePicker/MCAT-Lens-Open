# LensCore contracts

## Planning

Day indices must be unique nonnegative integers. Capacity and reservations are nonnegative minutes. A full-rest day has zero flexible capacity. Reservations above capacity or on rest days produce warnings/conflicts; the allocator does not remove protected commitments.

Task IDs must be unique and nonempty. Supply positive outstanding minutes, inclusive earliest/deadline indices, priority and splittability. Earlier deadlines first; higher numeric priority breaks deadline ties; atomic tasks precede splittable tasks at equal deadline and priority; IDs break remaining ties. Placement proceeds by ascending day index. Atomic tasks must fit in one day. Outstanding unplaced minutes are reported explicitly.

When calling `validateStudyPlan` or `previewStudyDayChange`, provide unique protected commitment IDs distinct from flexible task IDs, exactly accounting for daily reserved minutes. Accepted allocations and remainders must reconcile to each flexible task. An empty day list is valid for `plan` and `validateStudyPlan`: no allocations or commitments can be present, and all outstanding task minutes must be reported as unplaced. `previewStudyDayChange` still requires an existing day to change. For a split task, use a separate stable ID for its outstanding portion.

### External construction of plan snapshots

`Allocation`, `Remainder`, and `Plan` expose explicit non-failable public memberwise initializers so external SwiftPM consumers (without `@testable import`) can construct accepted snapshots for `validateStudyPlan` and `previewStudyDayChange` or unplaced remainders for `studyPriorities`. Validation happens inside those functions rather than inside the struct initializers. By contrast, output-only result structs (`Benchmark`, `InterventionAssessment`, `PracticeScopeTrend`, `StudyPriority`, and `StudyDayPreview`) intentionally keep `internal` initializers so callers receive them only through the library functions that enforce their invariants.

## Preview example

```swift
import LensCore
let days = [Day(index: 0, capacity: 100, reserved: 60)]
let commitments = [
    StudyCommitment(id: "fixed-meeting", day: 0, minutes: 60, kind: .locked)
]
let tasks = [
    LensCore.Task(id: "research", minutes: 40, earliest: 0, deadline: 0, priority: 1)
]
let accepted = try plan(days: days, tasks: tasks)
let preview = try previewStudyDayChange(
    days: days, tasks: tasks, accepted: accepted,
    commitments: commitments,
    change: StudyDayChange(day: 0, capacity: 75)
)
print(preview.original.allocations) // research: 40 minutes
print(preview.proposed.allocations) // research: 15 minutes
print(preview.proposed.unplaced)    // research: 25 minutes
```

The original remains unchanged. The caller owns review, approval, persistence and rejection. Suppress unchanged effective edits at the application boundary if a no-op should not trigger reallocation. Greedy placement may leave work unplaced when another ordering fits. This is a day-total model, not a calendar, dependency solver or proof of feasibility. It does not model time zones or real study records.

## Descriptive analytics

Combine eligible counts, not averaged percentages. Empty rates are unknown. Wilson intervals apply only when binomial assumptions are appropriate; correlated or mixed-condition study observations require caution. Percentage-point change and relative change are distinct. `relativeChange` returns `nil` for nonfinite inputs, a nonpositive baseline, a negative current value or a nonfinite calculated result. Duration estimates are simple exponential updates, not calibrated forecasts. `nextDurationEstimate` rejects nonfinite or nonpositive durations and alpha outside the finite interval 0...1; its positive finite result is bounded by the input durations. Exam benchmarks use two to three recent eligible first-attempt exams under standard conditions; the range is observed, not predicted. For eligible records with the same exam ID and day, identical totals do not count as additional exams; if totals disagree, that day is excluded rather than choosing a favorable score. An older eligible, unambiguous day for that ID may still be selected. Fewer than two usable exam IDs returns `nil`. Callers remain responsible for reconciling underlying records. Intervention rules are examples, not validated thresholds.

### Explained intervention assessments

`interventionAssessment(recall:practice:minimumRecall:minimumPractice:recallTarget:practiceTarget:)` returns an `InterventionAssessment` containing the `Intervention` category, per-component `ComponentEvidence` (`.insufficientSample`, `.belowTarget`, `.atOrAboveTarget`, `.uncertain`, or `.notEvaluated` for invalid policy settings), and deterministic `reasons` strings formatted to match the displayed Wilson 95% intervals and targets. `intervention(...)` delegates directly to `interventionAssessment(...).intervention`, preserving existing classifications.

### Scoped practice trend comparison

`practiceTrend(records:previous:current:)` ([PracticeTrend.swift](prototype/Sources/LensCore/PracticeTrend.swift)) compares observed accuracy per `PracticeScope` (`provider`, optional `topic`, `attempt`, `timing`) across two equal-length, nonoverlapping `PracticePeriod` windows. It intentionally never pools accuracy across scopes because mixing providers, topics, attempt types or timing conditions can reverse the apparent direction. Unspecified topics (`nil`) and `.unknown` timing remain distinct scopes; `.unknown` attempt records return `.notComparable` and `.notEvaluated`. Identical duplicate record IDs count once, while conflicting duplicates, invalid metadata, unequal/overlapping/reversed periods and integer overflow throw `PracticeTrendError`. Wilson interval descriptors (`.separatedIntervals`, `.overlappingIntervals`, `.notEvaluated`) are descriptive only—overlap does not prove absence of change and separation is not a formal hypothesis test.

```swift
import LensCore

let scope = PracticeScope(provider: "SourceA", topic: "topic-1",
                          attempt: .first, timing: .timed)
let prev = PracticePeriod(firstDay: 0, lastDay: 6)!
let curr = PracticePeriod(firstDay: 7, lastDay: 13)!
let trends = try practiceTrend(
    records: [
        PracticeRecord(id: "r1", day: 1, scope: scope, counts: Counts(10, 100)!),
        PracticeRecord(id: "r2", day: 8, scope: scope, counts: Counts(90, 100)!)
    ],
    previous: prev,
    current: curr
)
// trends[0].outcome == .increased, trends[0].evidence == .separatedIntervals
```

### Categorical study priorities

`studyPriorities(areas:unplaced:)` ([StudyPriorities.swift](prototype/Sources/LensCore/StudyPriorities.swift)) orders actions categorically using `StudyPriorityKind` (`unplacedWork`, `reviewWeakArea`, `gatherEvidence`, `reviewMixedEvidence`, `maintain`)—never a weighted score. Within `gatherEvidence` and `reviewMixedEvidence`, areas with one component entirely below its example target precede areas without one, followed by lexicographical `id`. Area and task identifiers occupy separate namespaces and may share values; within one returned list, `(kind, id)` distinguishes entries. Duplicate/empty area IDs, empty task IDs, non-positive unplaced minutes and integer overflow throw `StudyPriorityError.invalidInput`. This is an illustrative heuristic, not a validated educational ranking or deadline-aware optimizer. Missing evidence is not treated as weakness, and unplaced work does not prove infeasibility. Callers must supply comparable, appropriately scoped counts per area.

```swift
import LensCore

let priorities = try studyPriorities(
    areas: [
        StudyArea(id: "topic-a", recall: Counts(470, 500)!, practice: Counts(26, 50)!),
        StudyArea(id: "topic-b", recall: Counts(0, 0)!, practice: Counts(0, 0)!)
    ],
    unplaced: [Remainder(task: "project-draft", minutes: 30)]
)
// Ordering: unplacedWork ("project-draft"), reviewWeakArea ("topic-a"), gatherEvidence ("topic-b")
```

There is no persistence, network access, UI or background process in this package. The caller owns provenance, external input validation and application state.

## Using LensCore from another Swift package

Use a separate consumer with Swift tools 6.0 or later and pin the source revision rather than tracking a moving branch. This is an experimental source-alpha example verified with a remote SwiftPM consumer on Linux, not a versioned release or native compatibility guarantee. Create a consumer directory with the following `Package.swift`:

```swift
// swift-tools-version: 6.0
import PackageDescription
let package = Package(
    name: "LensConsumer",
    platforms: [.macOS(.v14)],
    dependencies: [
        .package(url: "https://github.com/CertifiedRicePicker/MCAT-Lens-Open.git",
                 revision: "aa5e445e61c79b0ee8055a2c7a3ca9c344ec85bb")
    ],
    targets: [
        .executableTarget(name: "LensConsumer", dependencies: [
            .product(name: "LensCore", package: "MCAT-Lens-Open")
        ])
    ]
)
```

Put the planning example from [README](../README.md#reuse-outside-the-mcat) in `Sources/LensConsumer/main.swift` and run `swift run LensConsumer` with an installed network-capable Swift toolchain. The earlier isolated Linux environment could not resolve GitHub DNS. On December 15 a standard hosted Ubuntu 24.04 runner with Swift 6.4.3 successfully resolved this exact remote URL and revision in a separate package, imported `LensCore`, and asserted the documented 90 + 30 minute allocation and empty remainder ([verification run](https://github.com/CertifiedRicePicker/MCAT-Lens-Lab/actions/runs/49491116447)). Version-tag consumption and fresh macOS verification are still pending. For already checked-out source, the documented local path dependency is an alternative. Preserve the MIT notice where required and evaluate the [known limitations](VERIFICATION.md#current-known-issues-and-release-readiness--december-14-2026).
