# Historical RMR IV contribution for review

This is a newly reconstructed source contribution, not the original Git history.
Historical source reference: 86af7026ff6230e9ec7ccbe84780d09f3373fc67.
Original upstream baseline: 0c11a3a5ce3f2e6dd565304c4606b0e41c8c5614 (0.29.2).
The contribution is replayed onto upstream e01d3fc195debb04a76e2abc27c2cd364ac2cb56.
Original AGPL licensing and existing copyright notices are retained. No inherited
artwork, prebuilt executables, dependency caches, private Git history or Classic IV
implementation are included as changes.

## Integration caveats

Finder and desktop entry-point changes were three-way merged with current
upstream. Finder prioritizes upstream bundle handling before the additional
directory hook. The two bundle implementations still need integration testing.
Old architecture and benchmark notes are historical, not current test results.
Raw logs, personal-path evidence, generated measurements and the archived
agent-specific instructions are omitted from this review branch; references to
them in historical docs refer to the original handover package.

The original handover records both successes and outstanding failures: managed
RMR ERT 14/14 and native scheduler 6 tests/33 checks passed; full kernel and IPC
listener tests were blocked by EPERM; native transport, legacy window and legacy
SDK tests had failures. Physical GUI acceptance and extended stability were not
established. This contribution is for review, not a stable release or a request
to bypass the maintainer's review process. No claim of fresh macOS qualification
is made.

## Review boundaries

The new commits group the changes by subsystem, not original chronological
implementation order. Dependencies cross commit boundaries. Review the complete
series before attempting installation. Keep tests in disposable profiles.
