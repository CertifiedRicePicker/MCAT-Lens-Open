# Changelog

## Unreleased — public developer-alpha source

Source visibility opened on December 14, 2026, following a bounded independent AI publication review. No version tag or packaged release has been created yet. The first planned release is a portable LensCore developer alpha, not an installable macOS application.

- Dependency-free Swift planning, validation, preview and descriptive analytics library with a CLI example and regression tests.
- Historical verification: Swift 6.2.1 on x86_64 Linux; root and nested test suites and a local consumer passed on the recorded source snapshot. See [verification](docs/VERIFICATION.md) for precise scope.
- Explicit AI-generated provenance, MIT license selection, contribution and security policies, known-issues index and developer instructions.
- CORE-01: return `nil` rather than a nonfinite relative-change result, preserving existing input checks and arithmetic order. CORE-02: allow empty schedules in validation while preserving task conservation, protected commitments and the preview's existing-day requirement. Four new test methods cover both repairs.
- December 15 verification: exact seven package inputs matched the selected source; root and nested suites passed 23/23 each on Swift 6.2.1 Linux and the CLI demo ran. Matching nested source passed 23/23 on Swift 6.4.3 Linux in the laboratory. See [verification](docs/VERIFICATION.md).
- CORE-05: exclude eligible same-ID/day records with conflicting totals instead of selecting a score by input order; preserve the latest usable day per ID, existing eligibility and minimum sample rules. Correct the synthetic exam fixture and test all 57 legal totals.
- December 15 follow-up: exact public source inputs passed 27/27 root tests on Swift 6.2.1 Linux; hosted Swift 6.4.3 passed 27/27 root and matching laboratory nested tests, ran the demo, and resolved/built/ran a separate remote SwiftPM consumer pinned to the verified revision. See [verification](docs/VERIFICATION.md).
- Duration estimates retain existing input validation and weighted update, with the result bounded by the two positive finite inputs even at subnormal magnitudes. Three new regression tests. Exact public candidate passed 30/30 root tests and the synthetic demo on hosted Swift 6.4.3 Linux; see [verification](docs/VERIFICATION.md).
- Greedy scheduling remains a documented limitation. Fresh macOS and version-tag consumption verification remain open. No versioned release or native acceptance is implied.

Future releases should identify the exact revision, compatibility, meaningful changes, known limitations and verification. A 0.x release does not promise stable API or production readiness.
