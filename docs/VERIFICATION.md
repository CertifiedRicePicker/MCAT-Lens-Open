# Verification

The original six portable package files are intended to remain byte-identical; the root manifest maps to their existing paths. Historical project evidence reports 19 portable tests passing on Linux Swift 6.2.1. This is not a fresh result for the exported package.

Before publication, independently check a clean checkout:

1. Confirm the exact revision, inventory and history; inspect for private data, unexpected code and secrets.
2. Record Swift version and platform. Run `swift package describe`, `swift test --disable-xctest -j 4` and `swift run LensDemo` at root.
3. Run `swift test --package-path prototype --disable-xctest -j 4` to verify the nested package remains independently usable.
4. Verify a separate consumer package imports the LensCore library product as a local package dependency and runs the README planning example with expected allocation totals. No @testable import.
5. Record actual commands, exit statuses, counts and limitations. Report toolchain blockers rather than installing tools or weakening tests.

The application, GRDB, binaries, user data, personal launchers and operational QA are outside this snapshot.
