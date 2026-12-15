# LensCore contracts

## Planning

Day indices must be unique nonnegative integers. Capacity and reservations are nonnegative minutes. A full-rest day has zero flexible capacity. Reservations above capacity or on rest days produce warnings/conflicts; the allocator does not remove protected commitments.

Task IDs must be unique and nonempty. Supply positive outstanding minutes, inclusive earliest/deadline indices, priority and splittability. Earlier deadlines first; higher numeric priority breaks deadline ties; atomic tasks precede splittable tasks at equal deadline and priority; IDs break remaining ties. Placement proceeds by ascending day index. Atomic tasks must fit in one day. Outstanding unplaced minutes are reported explicitly.

When calling `validateStudyPlan` or `previewStudyDayChange`, provide unique protected commitment IDs distinct from flexible task IDs, exactly accounting for daily reserved minutes. Accepted allocations and remainders must reconcile to each flexible task. An empty day list is valid for `plan` and `validateStudyPlan`: no allocations or commitments can be present, and all outstanding task minutes must be reported as unplaced. `previewStudyDayChange` still requires an existing day to change. For a split task, use a separate stable ID for its outstanding portion.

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

Combine eligible counts, not averaged percentages. Empty rates are unknown. Wilson intervals apply only when binomial assumptions are appropriate; correlated or mixed-condition study observations require caution. Percentage-point change and relative change are distinct. `relativeChange` returns `nil` for nonfinite inputs, a nonpositive baseline, a negative current value or a nonfinite calculated result. Duration estimates are simple exponential updates, not calibrated forecasts. Exam benchmarks use two to three recent eligible first-attempt exams under standard conditions; the range is observed, not predicted. For eligible records with the same exam ID and day, identical totals do not count as additional exams; if totals disagree, that day is excluded rather than choosing a favorable score. An older eligible, unambiguous day for that ID may still be selected. Fewer than two usable exam IDs returns `nil`. Callers remain responsible for reconciling underlying records. Intervention rules are examples, not validated thresholds.

There is no persistence, network access, UI or background process in this package. The caller owns provenance, external input validation and application state.

## Using LensCore from another Swift package

Use a separate consumer with Swift tools 6.0 or later and pin the source revision rather than tracking a moving branch. This is an experimental source-alpha example, not a verified remote installation or a versioned release. Create a consumer directory with the following `Package.swift`:

```swift
// swift-tools-version: 6.0
import PackageDescription
let package = Package(
    name: "LensConsumer",
    platforms: [.macOS(.v14)],
    dependencies: [
        .package(url: "https://github.com/CertifiedRicePicker/MCAT-Lens-Open.git",
                 revision: "db41e1c5229fad240608e2f4703ee94a348d7ce5")
    ],
    targets: [
        .executableTarget(name: "LensConsumer", dependencies: [
            .product(name: "LensCore", package: "MCAT-Lens-Open")
        ])
    ]
)
```

Put the planning example from [README](../README.md#reuse-outside-the-mcat) in `Sources/LensConsumer/main.swift` and run `swift run LensConsumer` with an installed network-capable Swift toolchain. The manifest parsed with Swift 6.2.1 on Linux; remote Git access was unavailable in the verification environment, so actual URL resolution/build/run remains open ([issue #4](https://github.com/CertifiedRicePicker/MCAT-Lens-Open/issues/4)). For already checked-out source, the documented local path dependency is an alternative. Preserve the MIT notice where required and evaluate the [known limitations](VERIFICATION.md#current-known-issues-and-release-readiness--december-14-2026).
