# Verification

## Executed: December 14, 2026 — portable export

Tested source snapshot: `6381e35cf75290b9ce7d5048806ef74b23350eac`. Environment: x86_64 Linux, Swift 6.2.1, Swift Testing 6.2.1. The seven build inputs (two manifests, two library sources, demo and two test sources) were reconstructed in an isolated directory from retrieved repository content; every input's Git blob hash matched the staged tree before execution. This was not a direct clone of the whole repository, a macOS build or a separately staffed independent review. Both manifests reference the same source and test files.

| Check | Actual result |
|---|---|
| `swift package describe` | Correct root products and targets, zero external dependencies |
| `swift test --disable-xctest -j 4` | 19/19 passed in two suites (test execution 0.056 s) |
| `swift run -j 4 LensDemo` | Exit 0; fabricated analytics and allocations printed |
| `swift test --package-path prototype --scratch-path <separate-build-dir> --disable-xctest -j 4` | 19/19 passed in two suites (test execution 0.047 s) |
| Separate consumer `swift run -j 4 Consumer` | Exit 0, public library import and both planning examples passed |

The first root and nested compilation attempts reached the execution environment's 45-second timeout before tests ran; each was resumed once using its partial build state, then completed with exit 0. No failed tests were retried or weakened. Subsequent nested and consumer builds reused a compiler module cache; the nested package had a separate scratch build directory. These are correctness checks, not build-time benchmarks.

The external consumer used a local path dependency, imported `LensCore` (not `@testable`), and asserted allocation day indices [0, 1], minutes [90, 30], no remainder, then preview original 40 minutes, proposed 15, remainder 25 and unchanged original. Remote URL/version resolution is untested until the repository is licensed and published.

## Reproduce

Use an installed Swift 6 toolchain with Swift Testing support. From a fresh checkout run:

```sh
swift --version
swift package describe
swift test --disable-xctest -j 4
swift run LensDemo
swift test --package-path prototype --disable-xctest -j 4
```

For a consumer, create a separate executable Swift package with a local package dependency pointing to this checkout and a target dependency on its library product `LensCore`. The dependency's package identity is the checkout directory name (for example, `mcat-lens-open` for a normal clone). Run the examples in the README and [planning contracts](LENSCORE.md). Do not import internal APIs merely to get an example compiling.

Before public release, review the exact candidate tree and full reachable history for private data, secrets, provenance and license rights; record independent source-review findings. Fresh macOS evidence and toolchain-specific instructions are still needed before claiming verified Mac compatibility. Report genuine blockers without weakening tests or installing tools unnecessarily.

The native application, GRDB, binaries, user data, personal launchers and operational QA are outside this snapshot.

## Follow-up source and provenance review — December 14, 2026

Scope before these documentation updates: main `c5360a93a1952173b2cb1ccfb927e778e8259bdf`, native staging `08866d09fcdf5585ed82b27e61a90a2c6978a172`. An AI coordinator inspected the portable implementation and selected native paths; this was not a separate human or comprehensive security audit.

- Both known branch histories (seven unique commits, 61 distinct tracked text blobs) were enumerated and screened for the maintainer's account handle in file content, common home-directory paths, email-like strings and common credential patterns; no matches found. Blob identifiers returned by the connector matched the inventories. No symlinks or submodules were listed. Commit author/committer emails used GitHub no-reply addresses; account attribution is visible. No tags, releases or Actions artifacts were listed. Pattern screening is not proof of privacy, absence of secrets or rights to redistribute; it does not inspect inaccessible objects, external caches, account metadata or all possible forms of sensitive data. This is not a license clearance.
- Portable source review found an arithmetic edge case: `relativeChange(previous:current:)` checks that inputs are finite but its result can overflow to positive infinity. An isolated Swift 6.2.1 Linux expression probe using the exact function body returned `Optional(inf)` for `Double.leastNormalMagnitude` and `Double.greatestFiniteMagnitude`. This is not an executed package regression test. Restrict callers to realistic positive baselines and check output finiteness until a tested upstream repair is available.
- `plan(days:tasks:)` accepts an empty day list and reports outstanding work as unplaced, whereas `validateStudyPlan` rejects empty days. Clarify this intentional-or-unintentional boundary before promising a universal allocator/validator round trip; use at least one valid day for the combined API. Source observation only.
- The allocator sorts tasks/days, then scans days for each task. It is a simple greedy baseline with worst-case task-by-day scanning, not a demonstrated large-scale optimization. No comparative performance benchmark was executed in this review.
- Native staging has unresolved isolation, diagnostic regression and missing-build-input issues; see its `docs/NATIVE_PREVIEW.md`. The earlier portable results do not validate this native launcher. The owner has not approved a reuse license or public visibility.

Documentation-only follow-up does not change the portable build inputs. No fresh full suite or Mac tests were executed in this review. The project was created through multi-AI development and review, not professionally audited human-authored engineering. See the README for the maintainer's role.
