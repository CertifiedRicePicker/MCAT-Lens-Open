# Native application source preview — unaccepted staging candidate

The portable package on main remains independent. The Mac application uses AppKit, SwiftUI, PDFKit and GRDB. This branch is a source proposal; it has not been compiled, run or independently accepted.

## Development provenance

This is a student-directed, predominantly AI-generated project initiated without a programming background. Multiple AI systems generated and revised much of the source, tests and documentation. The maintainer does not claim personal code authorship or professional software engineering credentials. This candidate has not been independently professionally audited. See the current main README and contribution guide for the full AI-development disclosure; older branch documentation predates those updates. Reconcile the current main documentation before any native promotion.

## Intent and scope

Preserve original source and native tests except for the narrow public-preview adaptation. The manifest omits the QA seeder. The launcher uses bundle ID `local.mcatlens.open.preview` and declared mode `development`; legacy acceptance/personal flags are compile-time errors. The supported preview requires `LENS_OPEN_PREVIEW_ROOT`, a private direct child of the preview bundle's own build directory named `lens-open-preview-...`, containing the marker `.lens-disposable` with text `open-preview\n`. Reuse the existing directory lock, SQLite identity and receipt checks. No Application Support fallback. Real clock, synthetic planner, sample PDF restriction. This is intended isolation in the supported build, not a sandbox for arbitrary modified source. Existing generic personal-mode reference code/tests do not authorize using that mode.

## Remaining native preparation

The two sample PDF binaries were not transferred. Inspect their actual content and metadata and confirm redistribution rights before any inclusion. Verify exact hashes and sizes listed in SyntheticPDFs.swift; do not weaken checks or substitute undocumented fixtures. If necessary, generate reviewed new fixtures and adjust only dependent test expectations with independent review.

GRDB.swift is external, not vendored. The native manifest expects a clean checkout in Vendor/GRDB.swift at v7.12.1, commit ba709ef3c4976c5bde0eea7e997d6a7e31ac1c8d; preserve its upstream MIT notice. Swift tools 6.1 / declared macOS 14 minimum. No implicit downloads or installations. Prepare a narrow preview-only packaging helper based on the established build script, with distinct identity, marker, signature, verified sample hashes, exact dependency pin, no personal flags, no overwrite of existing bundles and no implicit launch. Review workspace confinement for explicit backup selection and incompatible restore before GUI use. No personal data access; generated data only.

## Acceptance

Verify exact source diff and full reachable history for publication, including this branch. Independently review the workspace/launcher adaptation and test it with synthetic folders: old fixture/pilot/personal names and markers rejected; missing/invalid roots, competing owner and mismatched receipt rejected; successful fresh and reopened preview; no unintended private store access. Retain existing regression tests; add focused tests for the new preview namespace. Run native full default-parallel suite and the portable tests when relevant, verify artifact and perform a bounded synthetic GUI walkthrough of Reader, session and record totals, local Tutor, planner, compatible backup/restore and normal quit. Do not launch any actual personal app. No claims of verified compatibility, privacy guarantees, notarization or installability before evidence and separate owner release approval.

The unaccepted timer feature, account-specific QA seeder/activation scripts, private logs and operational history remain excluded. No license or public publication authorized by this branch.

## Source-review findings — December 14, 2026

Native release remains blocked. These findings are from source inspection, not executed macOS tests.

1. **Restore confinement gap.** `AppState.restore` checks `DisposableWorkspace.contains` only when `pdfSource.pilotFolder` is non-nil. Open Preview uses `pilot: false`, so that check is skipped. Its `DisposableWorkspace.openStore` constructs an ordinary `StudyStore` with no `verificationWorkspace`; `StudyStore.restore` can then inspect and open an externally selected standalone database read-only before compatibility validation. This contradicts the intended synthetic-workspace boundary. No real external database was accessed during this review. Require a preview-specific restore input scope independent of PDF mode and planner eligibility, before external-file inspection or database opening. Retain valid in-workspace restore, safety backup and original store validation; do not enable pilot mode just to reuse its guard.
2. **Startup diagnostics regression.** The new `AppDelegate.loadWorkspace` guard returns nil when no lease was acquired, before setting the store failure diagnostic. Existing `DiagnosticTests.corruptDatabaseUsesStartupFallbackWithoutLeakingErrorOrChangingFile` invokes this method on a fresh delegate and expects the store-failure code and unavailable database state. The source paths contradict those assertions; execution is pending. Adapt the test to exercise an admitted disposable preview and real store failure without weakening its redaction and preservation assertions. Separately verify refusal without a lease, including truthful diagnostic state.
3. **Missing build inputs.** The two required PDF fixtures and pinned GRDB checkout are not included. The manifest alone cannot produce an independently reproducible native preview. Review fixture content, metadata and redistribution rights, provide a documented exact dependency acquisition procedure and add a narrowly scoped preview packager before native verification.

For the restore regression use fabricated in-workspace and external sentinels, including a symlink and a valid compatible external backup. Verify refusal before database inspection, unchanged sentinel bytes and live state, and successful in-workspace restore. Review the actual producer/consumer path, not only a path predicate. Preserve the existing parallel native test suite and portable tests. No personal application launch, license decision, publication or automatic merge is implied.

## Ongoing source promotion

Keep the portable main branch stable while this candidate is repaired. Transfer only useful accepted source, tests and necessary sanitized documentation as explicit file-level changes into this repository's independent history. Reuse identical files; do not mirror private branches, commit history, operational records, credentials, user data or generated personal artifacts. Public-facing examples must be fabricated and dependencies and fixtures must have redistribution rights. Check changed blobs, every reachable branch/history before initial visibility change, and exact candidate verification before promotion. Do not claim native execution from earlier tests of a different launcher.
