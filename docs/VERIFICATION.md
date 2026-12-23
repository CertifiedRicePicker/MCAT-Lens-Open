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
- Portable source review found an arithmetic edge case: `relativeChange(previous:current:)` checks that inputs are finite but its result can overflow to positive infinity. An isolated Swift 6.2.1 x86_64 Linux expression probe executed during the subsequent known-issues update returned `Optional(inf)` for `Double.leastNormalMagnitude` and `Double.greatestFiniteMagnitude` (`isFinite` false). The earlier source-review record stated execution without retained execution evidence; this follow-up supplies actual execution evidence and corrects that distinction. This is not an executed package regression test. Restrict callers to realistic positive baselines and check output finiteness until a tested upstream repair is available.
- `plan(days:tasks:)` accepts an empty day list and reports outstanding work as unplaced, whereas `validateStudyPlan` rejects empty days. Clarify this intentional-or-unintentional boundary before promising a universal allocator/validator round trip; use at least one valid day for the combined API. Source observation only.
- The allocator sorts tasks/days, then scans days for each task. It is a simple greedy baseline with worst-case task-by-day scanning, not a demonstrated large-scale optimization. No comparative performance benchmark was executed in this review.
- Native staging has unresolved isolation, diagnostic regression and missing-build-input issues; see its `docs/NATIVE_PREVIEW.md`. The earlier portable results do not validate this native launcher. At that historical checkpoint, license selection and public visibility were pending. MIT has since been selected; publication review remains open.

Documentation-only follow-up does not change the portable build inputs. No fresh full suite or Mac tests were executed in this review. The project was created through multi-AI development and review, not professionally audited human-authored engineering. See the README for the maintainer's role.

## Current known issues and release readiness — December 14, 2026

Index refreshed December 15, 2026. This is the concise current index; the preceding sections retain evidence and limitations. Distinguish a reproduced defect, source-observed discrepancy, missing verification and an intentional design limitation. No item is closed merely because a proposed fix exists.

| ID / scope | Status and evidence | Impact / next acceptance check |
| --- | --- | --- |
| [CORE-01 — relative percentage change](https://github.com/CertifiedRicePicker/MCAT-Lens-Open/issues/1) | Repair verified in selected source | Nonfinite computed results return `nil`; ordinary and overflow regression cases passed. See December 15 verification below. |
| [CORE-02 — empty schedule](https://github.com/CertifiedRicePicker/MCAT-Lens-Open/issues/2) | Repair verified in selected source | Allocator and validator agree on empty schedules; task conservation and invalid-snapshot regression cases passed. Preview still needs an existing day. |
| CORE-03 — greedy scheduler | Intentional limitation; documented, not an open defect | Unplaced work does not establish infeasibility; no large-scale performance superiority demonstrated. Optimize only for measured workloads. |
| [CORE-04 — portability and distribution](https://github.com/CertifiedRicePicker/MCAT-Lens-Open/issues/4) | Revision-pinned remote consumer verified on Linux | Hosted Swift 6.4.3 resolved the actual public URL and exact revision, built and ran the documented example. Version-tag consumption and fresh macOS verification remain open. |
| [CORE-05 — conflicting benchmark duplicates](https://github.com/CertifiedRicePicker/MCAT-Lens-Open/issues/3) | Deterministic repair verified in selected source | Exclude conflicting eligible same-ID/day totals; older unambiguous eligible days may be used. Permutation and fixture tests passed. Callers retain reconciliation responsibility. |
| NATIVE-01 — workspace/restore isolation | Open; source-observed release blocker | Intended synthetic isolation is not yet established. Review data inspection before fixture acceptance as well as restore scope. Independently verify refusal at the intended boundary and valid in-workspace restore using fabricated data. See native staging evidence. |
| NATIVE-02 — startup diagnostics | Open; source-observed regression risk | Existing diagnostic test expectations conflict with the adapted launcher; preserve redaction and integrity checks and run the affected tests on macOS. |
| NATIVE-03 — build inputs and packaging | Open; missing prerequisites | Review synthetic fixture redistribution rights, document pinned dependency setup and reproducible preview packaging; execute full native suite and synthetic GUI checks before claiming installability. |
| RELEASE-01 — source visibility and provenance | Source visibility accepted; residual provenance risk | Separate AI review found no confirmed source-publication blocker; owner published both branches on Dec 14, 2026. MIT applies to rights held; screening is not exhaustive privacy/legal clearance. Native execution and installable release remain blocked. |
| EVIDENCE-01 — educational benefit and performance | Unverified claims, not confirmed defects | No demonstrated score benefit or comparative performance advantage. Collect real feedback and measure bottlenecks before making claims. |

Native entries describe an unaccepted source preview, not the portable library or an installed release. The native branch's `docs/NATIVE_PREVIEW.md` on staging/native-preview contains further detail. Do not use the native preview with real data. Report sensitive security findings privately rather than publishing credentials, personal data or exploit details.

Maintain this index at accepted release checkpoints, adding an evidence link or revision when an issue is opened or resolved. Use GitHub Issues for actionable community reports and fixes; link an issue here instead of duplicating its full discussion. Preserve historical verification results, but do not describe previously passing tests as fresh execution on changed code.

## Developer-alpha preparation follow-up — December 14, 2026

MIT selected by the maintainer; this does not establish redistribution rights for material not owned or controlled by contributors. Public visibility and native acceptance remain pending. Community policies, templates, AI-agent guidance and an unreleased changelog are documentation-only additions. The extreme relative-change result was independently rechecked in an isolated Swift 6.2.1 x86_64 Linux expression (same function body; Optional(inf), Optional(false) for finiteness). No fresh full regression suite or native build is claimed for this documentation update.

## Publication-scope and provenance follow-up — December 14, 2026

The maintainer reports no recollection of intentionally incorporating third-party licensed application code, but is uncertain because development was predominantly AI-generated. This is not a provenance warranty. The MIT grant applies to rights the contributors hold; it neither grants third-party rights nor asserts copyright in every AI-generated line. The portable package declares no external package dependencies. The native source references GRDB.swift v7.12.1 (ba709ef3c4976c5bde0eea7e997d6a7e31ac1c8d); the upstream LICENSE was retrieved at that exact revision (blob 550890c8912ca08ff000249777b9eeb46411f189, MIT notice, Gwendal Roué). GRDB source and PDF fixtures are not included in this export. Platform frameworks and external services retain their own terms.

At native staging 485e8c90b5a430018286ad0f13f1d4dbc389df15, all 42 native Swift files were retrieved with matching connector blob identifiers and screened for imports, explicit attribution/source/license references and selected credential, account-handle, email and home-path patterns. The screen identified GRDB, platform/toolchain modules, internal modules and public AI-service links, with no selected privacy-pattern matches or copied-source attribution indicators. This is not a similarity search, a comprehensive privacy audit or a legal determination. Report credible third-party provenance concerns through the contribution/security process as appropriate. Do not copy questionable material merely because AI supplied it.

A fresh local container execution of Swift 6.2.1 (x86_64 Linux) actually returned Optional(inf) and Optional(false) for the isolated relativeChange expression on extreme finite inputs; this is retained observed execution, not a package regression or native test. Earlier claims of repeated execution are not counted as independent corroboration where execution records are unavailable. No new package-suite or macOS execution is claimed here.

The intended first release is portable LensCore only; the separately labeled native branch, if publicly visible, is an unaccepted source reference, not an application release. Final separate review and visibility decision remain pending. Known native isolation/diagnostic/build blockers remain unchanged. No new code or dependency is introduced by this documentation update.

## Public source visibility — December 14, 2026

Separate AI reviewer OSS-FINAL-REV-01 reported GO for source visibility at main `db41e1c5229fad240608e2f4703ee94a348d7ce5` and native staging `c03891bb553ca40d45978adbeea9043875d8673f`: 16 reachable commits, 82 distinct historical tracked blobs screened, no confirmed publication blockers, seven portable build inputs identical to the earlier test snapshot, MIT/GRDB notices checked. The review was not a comprehensive semantic, forensic or legal audit. It reported an isolated Swift expression execution, not a full package or Mac rerun. The maintainer authorized and changed visibility; subsequent repository metadata confirmed public visibility with both reviewed branch heads unchanged. Native remains an unaccepted source reference. No version tag or packaged release is implied.

Follow-up execution in an isolated x86_64 Linux container: Swift 6.2.1 `swift package dump-package` successfully parsed the revision-pinned consumer manifest in the API guide; `git ls-remote` failed with `Could not resolve host: github.com` before any remote fetch. Actual remote package consumption remains open (#4). A direct Swift expression with the exact current `relativeChange` function body printed `Optional(inf)` / `Optional(false)` for the extreme result, `Optional(19.999999999999996)` for 100 to 120, and `nil` for a zero baseline. This is an observed isolated probe, not another full test-suite run. No new Mac execution or performance benchmark. Earlier historical claims of repeated probe execution without retained command output are not counted as additional corroboration. Four focused public issues now link from the current index; no code repair is claimed.

## Portable repair verification — December 15, 2026

Selective promotion of the AI-assisted CORE-01 and CORE-02 repairs from the public [laboratory PR #1](https://github.com/CertifiedRicePicker/MCAT-Lens-Lab/pull/1) and [PR #3](https://github.com/CertifiedRicePicker/MCAT-Lens-Lab/pull/3). Laboratory source: `d4478ddd63c0ace34bb1b3dd254bd3d94a81e7a0`, tree `71ab19b75bf7b9563fb22f8dabcb7eec62a9a4bb`; public pre-promotion base `57eb1ac2fcd5b1d5f64c2337235670493ebb6d69`. Only the four relevant library/test files and public documentation are transferred. Neither package manifest, demo, license nor native branch changes.

Independent AI coordinator inspected the source and diffs and reconstructed seven package inputs (both manifests, two sources, demo, two tests) in isolated Linux scratch storage. Each Git blob hash matched the selected source before testing. This is not a full checkout, professional audit or Mac-native build.

| Command | Observed result |
| --- | --- |
| `swift --version` | Swift 6.2.1, x86_64-unknown-linux-gnu |
| `swift test --package-path <root> --disable-xctest -j 2` | 23/23 passed |
| `swift test --package-path <root>/prototype --disable-xctest -j 2` | 23/23 passed |
| `swift run --package-path <root> -j 2 LensDemo` | Exit 0; synthetic output printed |

The matching nested source independently passed 23/23 on Swift 6.4.3, Ubuntu 24.04 in [laboratory CI run 49485504258](https://github.com/CertifiedRicePicker/MCAT-Lens-Lab/actions/runs/49485504258); the earlier CORE-01-only [run 49484526940](https://github.com/CertifiedRicePicker/MCAT-Lens-Lab/actions/runs/49484526940) passed 21/21. Earlier CORE-01 scratch test artifacts were recovered during this follow-up, including logs showing both overflow expectations failing before the repair and 21/21 passing afterward; the fresh combined suite above does not depend on those historical logs.

Remote SwiftPM resolution remains blocked in the coordinator environment (GitHub DNS lookup failed again). CORE-04, CORE-05, native-preview blockers and educational/performance limitations remain open. No new dependencies, runtime AI, private data, release tag or production-readiness claim.

## Benchmark robustness and actual remote SwiftPM verification — December 15, 2026

AI-assisted CORE-05 source came from [laboratory PR #4](https://github.com/CertifiedRicePicker/MCAT-Lens-Lab/pull/4). Its first compilation failed (tuple dictionary keys did not conform to Hashable); the author repaired it with nested grouping, and [run 49489341226](https://github.com/CertifiedRicePicker/MCAT-Lens-Lab/actions/runs/49489341226) passed 26/26. The coordinator identified a test-only synthetic-score constructor defect: a separate Swift 6.2.1 probe covered totals 472–528, with 43/57 correct originally and 57/57 after correction. [Laboratory PR #5](https://github.com/CertifiedRicePicker/MCAT-Lens-Lab/pull/5) added that correction and exhaustive fixture check; [run 49490791703](https://github.com/CertifiedRicePicker/MCAT-Lens-Lab/actions/runs/49490791703) passed 27/27. The accepted lab source is `2edcf3fdd1ef3209e73cc7941b28b89542471141`, tree `bd08a7034249e1c750707a8b0484e0416c9999df`.

Independent source probe with Swift 6.2.1 tested all 24 permutations of four synthetic records (conflicting totals 508/512 for one ID/day, other IDs 500/496). Original output had two different observed ranges; repaired output was consistently median 498, range 496–500, count 2. Swift sorting is stable; ties retained input order in the old implementation. This probe is not proof that all real-world duplicate records are reconcilable. The policy excludes conflicting eligible same-day totals and can fall back to an older eligible unambiguous day. See [contracts](LENSCORE.md).

Public source candidate `aa5e445e61c79b0ee8055a2c7a3ca9c344ec85bb`, tree `cb94f84763ef8378bb0efdbb11dd63a11a02fd0f`, based on `d342be113c6a9d2f3ddcdca8596df9ec67519a40`. Only two library/test source files transferred byte-identically from the accepted laboratory. All seven build-input hashes matched the selected public source in an isolated Swift 6.2.1 x86_64 Linux scratch reconstruction. The actual hosted runner then fetched this public revision, ran its root package and tested a separate remote consumer. The one-time [verification-only laboratory PR #6](https://github.com/CertifiedRicePicker/MCAT-Lens-Lab/pull/6) is not an accepted workflow change; its [run 49491116447](https://github.com/CertifiedRicePicker/MCAT-Lens-Lab/actions/runs/49491116447) provides direct logs. Existing public standard Ubuntu runner, read-only contents, 10-minute timeout; no secrets, paid runners or installed tools.

| Verification | Actual result |
| --- | --- |
| Reconstructed public root, Swift 6.2.1, `swift test --package-path <root> --disable-xctest -j 2` | 27/27 passed, exit 0 |
| Laboratory nested package, Swift 6.4.3 Ubuntu 24.04, `swift test --package-path prototype -j 2` | 27/27 passed |
| Exact public root fetched by Git SHA on Swift 6.4.3, `swift test --package-path <checkout> -j 2` | 27/27 passed |
| `swift run --package-path <checkout> -j 2 LensDemo` | Successful synthetic demo |
| Separate `LensConsumer` package using public HTTPS URL and pinned revision; `swift package --package-path <consumer> resolve` | Fetch succeeded; resolved pin exactly `aa5e445e61c79b0ee8055a2c7a3ca9c344ec85bb` |
| `swift run --package-path <consumer> -j 2 LensConsumer` | Successful import and executable; asserted allocations 90 + 30 and no remainder |

Hosted logs showed nonfatal `safeExec` signal 32/33 warnings on executable launches; both finished successfully. The final documentation-only commits do not alter any of the seven verified build inputs. Direct remote access from the isolated coordinator environment remains DNS-blocked, but the separate hosted consumer resolved and ran the actual public dependency. No fresh Mac-native tests, version tag, educational effectiveness or performance superiority are claimed. This is portable source verification only.

## Duration-estimator bounds — December 15, 2026

Selective reuse of AI-assisted [laboratory PR #7](https://github.com/CertifiedRicePicker/MCAT-Lens-Lab/pull/7), preserving existing input validation and the weighted update while bounding the result to the two positive finite durations. Regression tests cover ordinary values, endpoints, invalid inputs and extreme/subnormal values. The laboratory nested suite passed 30/30 in [run 49495698209](https://github.com/CertifiedRicePicker/MCAT-Lens-Lab/actions/runs/49495698209). The exact two accepted source/test blobs are reused in public candidate `badf21e69d670b793d7cca5785682543fa4700d3` (tree `17afeeb6c0232b211172c2355eb77880c25adefe`); the other five package inputs are unchanged.

The one-time verification-only [laboratory PR #9](https://github.com/CertifiedRicePicker/MCAT-Lens-Lab/pull/9) [run 49505322784](https://github.com/CertifiedRicePicker/MCAT-Lens-Lab/actions/runs/49505322784) fetched that exact public revision, verified its SHA and executed on the standard Ubuntu 24.04 runner with Swift 6.4.3. Actual logs show 30/30 public root tests passed and the synthetic LensDemo ran successfully (nonfatal safeExec signal warnings). The laboratory's separate 35/35 run in the same job includes additional planner changes not transferred here. This documentation-only follow-up preserves all seven tested package input blobs. No fresh Mac execution, version-tag consumption, calibrated forecast, performance advantage or native release acceptance is claimed.

## Portable analytics, priorities, and property-test promotion — December 23, 2026

Base commit: `7422a9444d3d1216b627108d04dbf074ae537e53` (`MCAT-Lens-Open` `main`). Public laboratory source: `b753e90448a1643ee5098f0506d7ed9c66d38692` (`MCAT-Lens-Lab` `main`). Zero new dependencies, no changes to `Package.swift` or `prototype/Package.swift`, no Anki modules, and no planner optimization or atomic relocation repair transferred.

Promoted scope:
- Reused verbatim from Lab: `PracticeTrend.swift`, `PracticeTrendTests.swift`, `StudyPriorities.swift`, and `PlannerReliabilityPropertyTests.swift`.
- Reused with neutral label edit (`"Circuit review"` replacing a commercial brand label in synthetic examples): `StudyPrioritiesTests.swift` and `LensDemo/main.swift`.
- Selectively merged into `Core.swift` (preserving existing exact Wilson endpoints, `nextDurationEstimate` bounds, `plan(days:tasks:)` behavior, and `Benchmark` construction restriction): `ComponentEvidence`, `InterventionAssessment`, `interventionAssessment`, supporting explanation helpers, `intervention(...)` delegation, and explicit non-failable `public init`s for `Allocation`, `Remainder`, and `Plan`.
- Added the two `interventionAssessment` regression tests to `CoreTests.swift`. Left `StudyDayPreview.swift` and `StudyDayPreviewTests.swift` untouched (preserving `proposedWarningsKeepEarlierDaysInOrderWithoutDuplicates`).

### Correction to earlier local macOS SDK failure attribution

An earlier December 23 local macOS note attributed a default-SDK build failure (`MacOSX.sdk` symlinked to `MacOSX27.3.sdk`) to an incompatible Command Line Tools compiler/SDK version pair (`swiftlang-6.4.4.3.15` vs `swiftlang-6.4.4.3.6`). Reproducing the default-SDK build without overriding `SDKROOT` showed the actual root error occurs first:

```text
error: unable to open output file '.../C/clang/ModuleCache/.../SwiftShims-34Y7EFZUGK4CR.pcm': 'Operation not permitted'
error: could not build Objective-C module 'SwiftShims'
error: failed to build module 'Swift'; this SDK is not supported by the compiler ...
```

The secondary Swift interface diagnostic is a misleading cascade triggered by the blocked default clang module cache. Providing writable scratch directories via `CLANG_MODULE_CACHE_PATH`, `SWIFTPM_MODULECACHE_OVERRIDE`, `TMPDIR`, `--scratch-path`, `--cache-path`, `--config-path`, and `--disable-sandbox` allowed the **default `MacOSX.sdk` (`MacOSX27.3.sdk`)** on Swift 6.4.4 (`arm64-apple-macosx27.4.0`) to build and pass cleanly with no `SDKROOT` override (first baseline check: 33/33 in 2 suites, 0.009 s).

### Executed checks (arm64 macOS, Swift 6.4.4, default `MacOSX27.3.sdk`, writable scratch caches)

| Check | Actual result |
| --- | --- |
| Root `swift test --package-path . --disable-sandbox -j 2` (with scratch cache env) | **70/70 test declarations in 5 suites passed** (0.036 s) |
| Nested `swift test --package-path prototype --disable-sandbox -j 2` (with scratch cache env) | **70/70 test declarations in 5 suites passed** (0.036 s) |
| `swift run --package-path . --disable-sandbox -j 2 LensDemo` | Exit 0; synthetic output with `"Circuit review"` |
| External non-`@testable` `LensConsumer` (`swift run ... LensConsumer`) | Exit 0; README quick-start, preview example, explicit `Allocation`/`Remainder`/`Plan` construction, `validateStudyPlan`, `previewStudyDayChange`, `practiceTrend`, `studyPriorities`, existing analytics, and **21 representative `intervention` boundary parity cases** |
| Negative `swiftc -typecheck` against `LensCore.swiftmodule` | Confirmed `Benchmark`, `InterventionAssessment`, `PracticeScopeTrend`, and `StudyPriority` fail to compile externally with `initializer is inaccessible due to 'internal' protection level` |

Test declaration vs seeded scenario counts: the 70 executed `@Test` declarations comprise 24 in `CoreTests`, 11 in `StudyDayPreviewTests`, 20 in `PracticeTrendTests`, 12 in `StudyPrioritiesTests`, and 3 in `PlannerReliabilityPropertyTests`. Those 3 property test declarations execute **850 deterministic seeded scenarios** (500 planner legality/determinism cases, 100 mutated invalid-input cases, and 250 study-day preview cases). Zero planner defects were exposed against Open's unmodified greedy baseline.

Limitations and pending checks: hosted `ubuntu-24.04` CI has not yet been executed on this promoted batch; semantic version tagging and post-`aa5e445` remote SwiftPM consumer verification remain open. Nonfatal macOS Command Line Tools warnings (`ld: warning: search path ... not found` and unwritable user-level SwiftPM security cache in sandbox) did not affect exit status. No calibrated prediction, educational efficacy, or performance superiority is claimed.

### Distribution status follow-up — December 23, 2026

The existing [0.1.0-alpha.1 developer prerelease](https://github.com/CertifiedRicePicker/MCAT-Lens-Open/releases/tag/0.1.0-alpha.1) and annotated Git tag resolve to commit `71351a6ce6fb10b28a6300462e5d4800d6c3ac8c`, tree `7f5b75bdd1f070c418c7d033765711fe2f429521`. The [Swift Package Index package-list PR #16939](https://github.com/SwiftPackageIndex/PackageList/pull/16939) was merged. This supersedes earlier pending-tag status only; no new release, package execution, compatibility result, tagged-consumer test, Mac-native acceptance, or production-readiness claim is made. All existing limitations remain in effect.
