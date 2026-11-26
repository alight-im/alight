# Contributor Guide

These are the rules for code in this repository, for people and coding
agents alike. A project folder may add rules of its own in its own
`AGENTS.md`; where both speak, the project's rule wins for its code.

## Every program logs and answers properly

No app, server, daemon, CLI or tool may skip logging or give a vague
response. This holds for new code and for any code a change touches.

- **Logging.** Every failure, refusal, retry, restart and state change is
  logged through KwiftLog (`#log`) with the context needed to act on it:
  what was attempted, on what, by whom and why it failed. Never swallow an
  error, and never log only "failed" or a status code.
- **Responses.** Every response case a program can meet has its own
  specific, localized message, in the program's string catalog and never a
  hard-coded English string. That covers each server error code, each
  status, each local failure (network, file, credential, cancellation) and
  the unexpected case. The message says what happened and what to do next,
  and carries the server's own reason when there is one. A bare "HTTP 403
  forbidden", "request failed", "something went wrong" or a raw error dump
  is a bug.
- **No catch-all errors.** Error types, codes and responses name each
  distinct cause. A case such as `unavailable(String)`, `failed`, `unknown`
  or `other`, a bare `unauthorized` or `forbidden` without a reason, or
  mapping several causes onto one generic case or message is forbidden.
  Each cause gets its own typed case, carried end to end from where it
  happens to what the person sees, never dropped or re-wrapped into
  something vaguer on the way.
- **Servers** answer every failure with a stable error code and a reason a
  person can act on, and add a client message for each new code in the same
  change.
- **Errors are handled, never forced or dropped.** No `try!` and no
  `try?`, anywhere, tests included: use `try` and let it throw (tests are
  `throws` and use `#expect(throws:)` or `try #require`), or `do`/`catch`
  and handle it. No empty `catch`. A package missing the
  `swallowed-error-check` plugin is a gap to fix, never permission.

Logs and messages show the names of credentials and personal data, never
their values.

## No hard-coded paths

Hard-coding a machine's paths is forbidden: no `/Users/…`, `/home/…`,
`/root/…`, toolchain install locations or other absolute paths of one
machine in code, manifests, scripts or configs. Code has to build and run on
every machine: macOS, Linux, servers and CI. Find things relative to the
package (`#filePath`, `Context.packageDirectory`), through a dependency,
from the environment, or by looking them up (`PATH`, `xcrun`, the
toolchain's own reporting). A hard-coded fallback behind an environment
variable is still a hard-coded path.

## Serialization: Kten, not JSON

JSON is forbidden anywhere it is not strictly required. An existing wire
contract or external API requires it; a new file format, config, store or
protocol of ours does not. Serialize with Kten (`swift-packages/kten`,
Codable to typed binary) instead.

## No compatibility shims

Do not introduce a migration or a compatibility mechanism unless the
maintainers ask for it or a database needs it. This includes redirects,
aliases for retired APIs or routes, shims, fallback readers and parallel
legacy formats.

## Build artefacts and tooling

Build artefacts never enter the repository. Write compiled products,
intermediate files, caches, generated documentation, symbol graphs and
search indexes to a build or export directory outside the source tree.

Every script and build tool we write is a Swift package. Do not add shell or
Python scripts, standalone or embedded; replace any you find with Swift.

## Portability

Code supports Wasm unless the browser genuinely lacks the API it needs, and
Windows, Android, Linux and every current Apple platform as well. An API
that cannot exist off one platform may be skipped there; GPU support and
every other API a platform can provide are kept. Use unified `.anyAppleOS`
deployment declarations instead of per-platform ones wherever the toolchain
supports them.

## Testing

**Tests are Swift Testing, never XCTest:** `import Testing`, `@Test`,
`#expect` and `#require`, with suites as `@Suite` or plain structs. No
`import XCTest`, no `XCTestCase`, no `XCTAssert*`. A package whose tests are
still XCTest is converted; a change never adds an XCTest test, not even to
an existing XCTest file. The one exception is a UI test bundle driven
through XCUITest (`XCUIApplication`), which only XCTest can run. A skipped
test uses `try Test.cancel(...)`, so a host that lacks a feature reports the
test as skipped, not failed.

Locally, run only the tests for what you changed: `swift test --filter
<Suite or Test>`, or `--skip-build --filter` after a targeted `swift build
--build-tests --target <TestTarget>`. Never run a package's whole suite
locally; full runs belong to CI.

**Tests check behavior, never constants that may change.** A test asserts
what the code does: given these inputs, this observable outcome (a file is
written, a request is refused, two implementations agree). Behavioral tests
and parity tests (ours against a reference: a platform framework, an
original implementation, a specification's worked example) are the only
kinds allowed. Never assert a value someone may tune later: prompt or UI
wording, default limits, timeouts, sizes, colors, version strings, copy in
error messages, the exact shape of a log line. Such a test breaks on every
legitimate change and proves nothing. Where a value is part of a contract (a
wire format, a protocol field), test the behavior that depends on it,
through the contract, not the literal. When you find a test that only
restates a constant, delete it or rewrite it to test behavior.

## Documentation

When you change public API surface (types, methods, enums, system calls),
write or update the inline `///` documentation on the declarations you touch
in the same change, never as a follow-up.

Documentation is only for long-lived API, behavior, format and architecture
contracts. Never document temporary work, session notes, progress logs,
measurements or benchmark results; those are not repository documentation.
Never write manual or generated API dumps, declaration listings or
line-numbered source inventories in documentation: public API reference
comes from inline `///` comments and symbol graphs.

## Naming says what a thing is

Name each file for its contents or function. Only folders describe
hierarchy. Prefixing a filename with its area, package, framework, chapter
or any other ancestor is forbidden, including in generated files. Use a
subfolder when a group of subjects belongs together. Where a build target
requires unique basenames, choose the specific subject that distinguishes
the files.

Titles, file names, folder names, type names, function names and page
titles say what the thing is or does. Never put work bookkeeping in them:
no lane, round, batch, pass, backlog, wave or task numbers, no agent names,
no dates of the work. `MetricSessionsRound10Lane08.swift` is wrong;
`MetricSessions.swift` is right. When you find such a name, rename it to
what it holds.

## Performance comes first

Every operation, on every surface (a request, a query, a sync, a page, a CLI
command, a background job), must stay fast at massive scale: millions of
rows, years of history, thousands of clients at once. Nothing may cost more
as history, data or the number of other things grows: an operation reads
what it answers, through an index, a page or a stored summary, never by
scanning everything and filtering.

Every operation has a benchmark that proves it at scale, and the benchmark
lands in the same change as the code. A new operation without one is
unfinished; a change that makes one slower does not land. When something
feels slow, measure it first, then fix the cost at its source.

## Fix the root cause

Every bug is fixed where it comes from, never patched where it showed up.
Before changing code, find why it happened (the shared design, API, tool,
data or process that let it happen), then fix that once, so the whole class
of bug goes away. A workaround on one screen, a retry around a failure, a
special case for one input or a post-processing step that hides the symptom
is not a fix. When the root cause is unclear, investigate (read the code and
the logs) before writing anything; when it is still unclear, say what you
found and ask.

## Do the whole change

When the right fix needs a wire-format change, a new query, a change across
many packages or a large rewrite, make that change rather than settling for
a workaround or a partial fix. Size is not a reason to hold back.
