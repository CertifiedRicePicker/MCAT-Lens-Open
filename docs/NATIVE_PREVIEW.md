# Native application source preview — unaccepted staging candidate

The portable package on main remains independent. The Mac application uses AppKit, SwiftUI, PDFKit and GRDB. This branch is a source proposal; it has not been compiled, run or independently accepted.

## Intent and scope

Preserve original source and native tests except for the narrow public-preview adaptation. The manifest omits the QA seeder. The launcher uses bundle ID `local.mcatlens.open.preview` and declared mode `development`; legacy acceptance/personal flags are compile-time errors. The supported preview requires `LENS_OPEN_PREVIEW_ROOT`, a private direct child of the preview bundle's own build directory named `lens-open-preview-...`, containing the marker `.lens-disposable` with text `open-preview\n`. Reuse the existing directory lock, SQLite identity and receipt checks. No Application Support fallback. Real clock, synthetic planner, sample PDF restriction. This is intended isolation in the supported build, not a sandbox for arbitrary modified source. Existing generic personal-mode reference code/tests do not authorize using that mode.

## Remaining native preparation

The two sample PDF binaries were not transferred. Inspect their actual content and metadata and confirm redistribution rights before any inclusion. Verify exact hashes and sizes listed in SyntheticPDFs.swift; do not weaken checks or substitute undocumented fixtures. If necessary, generate reviewed new fixtures and adjust only dependent test expectations with independent review.

GRDB.swift is external, not vendored. The native manifest expects a clean checkout in Vendor/GRDB.swift at v7.12.1, commit ba709ef3c4976c5bde0eea7e997d6a7e31ac1c8d; preserve its upstream MIT notice. Swift tools 6.1 / declared macOS 14 minimum. No implicit downloads or installations. Prepare a narrow preview-only packaging helper based on the established build script, with distinct identity, marker, signature, verified sample hashes, exact dependency pin, no personal flags, no overwrite of existing bundles and no implicit launch. Review workspace confinement for explicit backup selection and incompatible restore before GUI use. No personal data access; generated data only.

## Acceptance

Verify exact source diff and full reachable history for publication, including this branch. Independently review the workspace/launcher adaptation and test it with synthetic folders: old fixture/pilot/personal names and markers rejected; missing/invalid roots, competing owner and mismatched receipt rejected; successful fresh and reopened preview; no unintended private store access. Retain existing regression tests; add focused tests for the new preview namespace. Run native full default-parallel suite and the portable tests when relevant, verify artifact and perform a bounded synthetic GUI walkthrough of Reader, session and record totals, local Tutor, planner, compatible backup/restore and normal quit. Do not launch any actual personal app. No claims of verified compatibility, privacy guarantees, notarization or installability before evidence and separate owner release approval.

The unaccepted timer feature, account-specific QA seeder/activation scripts, private logs and operational history remain excluded. No license or public publication authorized by this branch.
