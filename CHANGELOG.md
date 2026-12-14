# Changelog

## Unreleased — public developer-alpha source

Source visibility opened on December 14, 2026, following a bounded independent AI publication review. No version tag or packaged release has been created yet. The first planned release is a portable LensCore developer alpha, not an installable macOS application.

- Dependency-free Swift planning, validation, preview and descriptive analytics library with a CLI example and regression tests.
- Historical verification: Swift 6.2.1 on x86_64 Linux; root and nested test suites and a local consumer passed on the recorded source snapshot. See [verification](docs/VERIFICATION.md) for precise scope.
- Explicit AI-generated provenance, MIT license selection, contribution and security policies, known-issues index and developer instructions.
- Known limitations include extreme relative-change arithmetic, empty-schedule contract mismatch, greedy scheduling, and unverified native/remote compatibility. Public issue links and revision-pinned SwiftPM example added; manifest parsing passed, remote resolution remains unverified. No new code fixes or full test run are implied by documentation changes.

Future releases should identify the exact revision, compatibility, meaningful changes, known limitations and verification. A 0.x release does not promise stable API or production readiness.
