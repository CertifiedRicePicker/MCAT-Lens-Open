# MCAT Lens Open

A student-led, AI-assisted project for transparent, local-first study tools. This initial source-preview candidate contains **LensCore**, a dependency-free Swift library for planning and descriptive study analytics, plus a command-line demo and tests. The native macOS application is not yet included.

**Status:** preparation / unreleased. The reuse license has not yet been approved. Do not treat this as a stable API, an installable app, or an open-source release until licensing and verification are complete.

## What LensCore does

- Allocate outstanding work against daily capacity, reservations, deadlines, priorities, rest and split/atomic constraints.
- Validate plans and preview changes without mutating the accepted plan.
- Calculate weighted accuracy, percentage-point changes, Wilson intervals and duration estimates.
- Provide descriptive exam summaries and experimental study-intervention rules.

These are deterministic Swift functions, not an AI service. No API keys, external packages, databases or personal information are needed for the library or demo.

## Try the package

Use an installed Swift 6 toolchain with Swift Testing support. The manifest declares macOS 14 as the minimum Apple platform; the core has historically been exercised on Linux with Swift 6.2.1. The exported root and nested packages were verified on x86_64 Linux with Swift 6.2.1: 19/19 tests each, demo and an external local-package consumer passed. Fresh macOS verification and compatibility with other toolchain versions remain open.

From the repository root:

```sh
swift --version
swift test --disable-xctest -j 4
swift run LensDemo
```

Use `swift test -j 4` if the installed toolchain supports Swift Testing without the explicit XCTest switch. See [verification](docs/VERIFICATION.md).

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

## Limitations

The allocator is a deadline-aware greedy baseline, not an optimal solver. Unplaced work is not proof of infeasibility. Day indices are caller-provided. Statistical intervals assume suitable comparable trials; exam summaries are descriptive rather than predictions, and intervention thresholds are illustrative and unvalidated.

No MCAT score improvement is promised. This independent project is not affiliated with or endorsed by exam or study-material providers. Demo/test values are fabricated; no commercial study materials are distributed.

See [CONTRIBUTING.md](CONTRIBUTING.md). The native application will be evaluated separately; this package does not require it.
