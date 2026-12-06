# Tessera Workspace Instructions

## No hard-coded paths

Hard-coding a machine's paths is forbidden: no `/Users/…`, `/home/…`,
`/root/…`, toolchain install locations (`…/swiftly/toolchains/6.4.3/…`,
`/Applications/Xcode.app/…`) or other absolute paths of one machine in code,
manifests, scripts or configs. Code has to build and run on every machine,
macOS, Asahi Linux, servers and CI. Find things relative to the package
(`#filePath`, `Context.packageDirectory`), through a dependency (a vendored
package instead of a toolchain's private modules), from the environment, or
by looking them up (`PATH`, `xcrun`, the toolchain's own reporting). A
hard-coded fallback behind an environment variable is still a hard-coded path.
On 2026-11-29 KwiftData's macro linked swift-syntax from one Linux box's
toolchain directory, so KiOS could not build anywhere else.

## Production access

Agents may shell into production boxes (the Lightsail server, hosts serving
`sunday-cloud.com`) when the task requires it — ssh as `ubuntu` with
`~/.ssh/lightsail-default.pem`. No human does the agent's job: diagnostics,
deploys, restarts and migrations are agent work. What is forbidden is
destructive improvisation: never hand-delete database internals, never
bypass application-level tooling with shell surgery on live data, and never
run irreversible operations without explicit user direction. On 2026-11-24
an agent cleaning "orphaned" database tables by hand destroyed the entire
11 GB blob store — the failure was destructive shell surgery, not access.
Read-only first: prove the root cause before changing anything.

A database directory (KwiftDB: `MANIFEST`, numbered `.log` and `.table`
files) is copied, backed up and restored only through KwiftDB:
`Database.checkpoint(into:)` (or `Store.checkpoint(closedDirectory:into:)`
for a stopped database) and `Store.restoreCheckpoint`, which synchronize
every file and write `MANIFEST` last. Never `cp`, `rsync`, `tar` or
snapshot a live store directory, and never assemble one from such copies:
on 2026-11-27 a restored table held 156 KB of never-written pages, which
took `harmonyd` down until it was salvaged with `harmony-database-repair`.
Check a copy with `harmony-database-repair damage` before relying on it.

- The Tessera workspace is `~/Dev/tessera` (`/Users/priamc/Dev/tessera`).
- Run local shell commands from that workspace using `/bin/bash`.
- Do not assume `/Users/priamc/Cairn/tessera` is the workspace path.
- Never ask a human to run a command. Every command — builds, logins,
  deploys, restarts, diagnostics — is agent work. If something looks like it
  needs a human (interactive logins, passwords, tokens), find the agent path:
  use stored credentials, refresh tokens programmatically, request the secret
  through the proper tooling, or automate the flow. Asking the human to open
  a terminal is a failure of the agent, not a step in the process. The one
  exception: interactive browser sessions (SSO login, OAuth consent, CAPTCHA)
  may be requested of the human — the browser is theirs.
- Never call Desktop Commander tools.
- `MAP-INTERNAL.md` at the top, and one in each top-level folder, says where
  every project lives; read it before searching the tree. `MAP.md` beside it
  is the public subset the GitHub mirror publishes (only folders on
  `GITHUB_MIRROR_ALLOW_LIST.txt`); a private folder has only
  `MAP-INTERNAL.md`. When you add, remove, rename or repurpose a project,
  update both maps in the same request, and never name a private project
  in a `MAP.md`.
- JSON is forbidden anywhere it is not strictly required — an existing wire
  contract or external API is required; a new file format, config, store or
  protocol of ours is not. Serialize with Kten
  (`swift-packages/kten`, Codable → typed binary) instead.

## Scripts and build systems

Shell scripts and Python scripts are forbidden in the repository. Every
script and every build-system tool is a Swift package. Massive codebases such
as Tarwin use a proper Swift-package build system, never ad-hoc shell or
Python build orchestration.

## Portability and KCode

Everything supports Wasm as a hard constraint unless the browser API is truly
missing. ML-only impossible APIs may be skipped, but GPU and every other
capable API must be kept. Support Windows, Android, Linux, and every Apple
OS 26 target as well. KCode is the natural build path because vanilla Swift
is useless for this portability work. Use unified `.anyAppleOS` deployment
declarations instead of per-Apple-platform declarations wherever the toolchain
supports them. `.anyAppleOS` is documented in SwiftPM main/999.0 but is not in
the installed Xcode 27 RC Swift 6.4 PackageDescription interface, so current
Xcode 27 RC packages cannot yet use it.

## K-framework boundary

Nothing outside `kios/` may reference a Kios K-framework. Packages under
`swift-packages/` (and anywhere else outside `kios/`) must never
`import K*` (KCompression, KwiftUI, KNetwork, …), never write
`#if canImport(K…)`, and never take a package dependency on a `kios/` path
or a K product in `Package.swift`. They `import` the Apple module name
(`import Compression`, `import SwiftUI`, …). KCode builds inject
`-module-alias` flags mapping each Apple module onto its Kios counterpart,
so the same source binds to K frameworks under the KiOS toolchain and to
Apple's frameworks under plain SwiftPM — builds go through `kcode`
(`apps/kcode`), never around it.

## Internal and external targets

For packages outside `kios/` that will be open source, use
`ExternalFramework`, `ExternalUI`, and `ExternalApp` as applicable.
Use `InternalFramework`, `InternalUI`, and `InternalApp` for the
internal equivalents. Keep the project name before the role in globally
named Swift modules.

Give the external variant its own `<project>-external` package root.
Include its build manifests, sources, tests, and resources there. Publish
only that root and the approved public dependencies it needs. Internal
targets can import internal and external modules. External targets can
import platform modules, approved open-source dependencies, and external
modules. Validate that build from a checkout containing only the public
source and dependencies.

For apps with both variants, use separate app targets and entry points.
Put shared implementation that can be published in the external framework
or UI target. Keep private resources and configuration in the internal
target. GitHub builds the Cairn client on Linux; build its macOS extension
locally.

## Documentation in DocKit

All documentation lives in DocKit, never in markdown files. When you change public API surface — types, methods, enums, syscalls — write or update the inline `///` documentation on the declarations you touch as part of the same change, never as a follow-up. Conceptual, architecture and guide documentation is written as DocKit `@DocPage` Swift files (one file per page, sharded by subsystem) under the subsystem's documentation tree, using the flat `[DocNode]` builder and the chainable modifiers; never author new `.md` documentation. DocKit itself lives in `swift-packages/dokit` and stays zero-dependency and decoupled so KiOS can adopt it.

## Building and testing through the queue

On a shared build machine every compile and test run goes through the
swiftq queue (`tools/swiftq`, the `swiftq-using-the-queue` skill), never
directly. `swiftq run swift build …` is a drop-in for `swift build …`:
same output, same exit code. The daemon caps how many compilations run at
once machine-wide, so fifty agents do not thrash one box. The swiftly shim
on a queue machine already routes `swift`/`swiftc` through it, but an
agent's own top-level build or test invocation must be submitted
explicitly with `swiftq run` (or `swiftq submit` when the agent polls the
log instead of blocking).

The working discipline this creates: **write code until you truly cannot
do anything else; compiling or testing is never a reason to pause
writing.** Testing is long, building is long, and fixing the small build
and test issues they surface is fast — while waiting on a queue slot is
not. So an agent writes everything it can write — the feature, the fix,
the tests, the docs — and only submits a build or test run when it is
genuinely blocked with nothing else to write. Never stop writing to watch
a build; submit it through the queue, keep writing whatever remains
unblocked, and read the result when there is truly nothing else to do.
Never write-then-build-then-write in a loop: batch the writing, build
once when blocked, fix fast, repeat.

## Testing

Running a package's whole test suite locally is forbidden: never run a bare
`swift test` (or `swift build --build-tests` followed by an unfiltered
`swift test --skip-build`). Run only the tests for what you changed:
`swift test --filter <Suite or Test>`, or `--skip-build --filter` after a
targeted `swift build --build-tests --target <TestTarget>`. Full test runs
belong to CI.

**Tests check behavior, never constants that may change.** A test asserts
what the code does: given these inputs, this observable outcome (a file is
written, a request is refused, two implementations agree). Behavioral tests
and parity tests (ours against a reference: Apple's framework, the Rust
original, a spec's worked example) are the only kinds allowed. Never assert
a value someone may tune later: prompt or UI wording, default limits,
timeouts, sizes, colors, version strings, copy in error messages, the exact
shape of a log line. Such a test breaks on every legitimate change and
proves nothing. Where a value is part of a contract (a wire format, a
protocol field), test the behavior that depends on it, through the
contract, not the literal. When you find a test that only restates a
constant, delete it or rewrite it to test behavior.

## Shared-machine stability

Ordinary KiOS fleet agents must not boot or indirectly spawn the iOS
Simulator runtime, run booted-simulator tests, run `xcrun simctl`, or use
`xcrun -sdk iphonesimulator` compile or test probes. Runtime simulator
validation is orchestrator-owned positive-priority KCode validation only.
Static inspection and extraction of Apple reference artifacts remains
allowed. This rule overrides any interpretation of parity-evidence guidance
that would otherwise encourage simulator booting on fleet lanes.

ABI, runtime, Objective-C, and dyld-cache inspection must be bounded: use
streaming reads, explicit byte/page/object budgets, and targeted
class/protocol/method extraction. Never recursively materialize object
graphs or whole caches, and never use ad-hoc shell or Python tooling for
this inspection. When tooling is needed, implement it as a small Swift
package or tool.

Any validation or inspection process whose memory use grows without bound
must be stopped, and the underlying memory complexity fixed, before it is
retried.

## Apple reference material

Before implementing or updating a KiOS framework spec, agents must read the
relevant `apple-decompile/Inputs/<AppleFramework>` reference material.
Extract only the targeted files and records needed for the API or behavior
being verified; never bulk-copy the corpus into every fleet workspace. On
the shared fleet machine, `/Users/devin/apple-reference` is the central
path-limited materialized workspace for machine-local reference access.
This operational location is instruction-only: repository code, manifests,
scripts and configs must still not hard-code it. Verified behavior learned
from the reference material must be documented in the package's `SPEC.md`
or `Specs/` as part of the same work.

## Agent area workspaces

`WORKSPACES.md` assigns long-lived area workspaces under `/Users/priamc/Dev`.
When a task belongs to one of those areas, work in that workspace rather than
`/Users/priamc/Dev/tessera`; never copy the shared workspace's unpushed
overlay into an area wholesale.

Full downloads are forbidden. Never mount with `cairn mount --full` or
`--dangerous-full-download`, never run a bare `cairn fetch` (or `cairn fetch .`
at a workspace root), and never enable `cairn keep-downloaded`.

In a workspace on the Cairn file system (macOS 27, once its extension is on;
Harmony makes such workspaces with `cairn mount --fskit` and converts plain
ones with `cairn convert --fskit`) there is nothing to fetch and no fetched
folders: every path is there, a file downloads when something reads it, and
the daemon prefetches a folder in batches when it is read in bulk. Never run
`cairn fetch` there.
`cairn pin <folder>` only keeps a folder local for offline work; nothing needs
it. A plain-folder workspace not yet converted still shows unfetched files as
zero-filled placeholders: there, download the folders a task needs with
`cairn fetch <folder>...`. `cairn cache` reports this machine's Cairn cache
and `cairn cache trim` trims it (see
`infrastructure/cairn-swift/docs/MACHINE-CACHE-AND-FSKIT.md`).

## Cairn requests

The workspace is a Cairn workspace (repository `tessera`). Work reaches main
only through changeset requests, never by sitting in the workspace. Human
approvers are not expected to be available.

Harmony review is not ready yet. Until it is, the owning agent reviews its own
request with `cairn review tessera <id>`, fixes what it finds, and approves it
with `cairn approve tessera <id>` so it lands. Once Harmony review is live,
this changes: Harmony reviews every revision independently, its approval gates
landing, and the owning agent fixes requested changes but never approves its
own request. The CLI is
`~/Applications/Cairn.app/Contents/Helpers/cairn`
(`cairn status`, `cairn diff`, `cairn push -m <title>`, `cairn changesets
tessera`, `cairn review tessera <id>`, `cairn approve tessera <id>`).

- Once something is done, either keep going in the same request (push more
  revisions to it with `cairn push --to <id>`) or land it. Never leave
  finished work only in the workspace.
- Iterative work where the human asks for many revisions is one request:
  each round is a new push to that request.
- Automatic work, sub-agent work and work that is not UI-related goes through
  its own requests, which Harmony reviews. Split large work into several
  requests by subject (`cairn push --new --path …`, `--on <id>` to stack one
  on another), each titled by what it holds.

## Nothing holds an agent back

NOTHING holds back an agent's task. When the right fix needs a database
migration, a server change and deploy, a new query or wire field, a change
across many packages or a very large rewrite, the agent does it, in the
same task, through the normal requests and the migration framework. Never
settle for a workaround, a partial fix or a "follow-up" because the real
change is big, crosses areas or touches production data; never stop to ask
whether a large change is allowed. Size is not a reason to hold back; only
the production rules above (no destructive improvisation, migrations
through the framework) shape how it is done.

## Performance comes first

Performance is the major thing to focus on. Every operation, on every
surface (a request, a query, a sync, a page, a CLI command, a background
job), must stay snappy at massive scale: millions of rows, years of
history, thousands of open requests and clients at once. Nothing may cost
more as history, data or the number of other things grows: an operation
reads what it answers, through an index, a page or a stored summary, never
by scanning everything and filtering.

Every operation has a benchmark that proves it at scale, and the benchmark
lands in the same request as the code. A new operation without one is
unfinished; a change that makes one slower does not land. When something
feels slow, measure it first, then fix the cost at its source. On
2026-11-30 Cairn's server timed out for every agent because its repository
summary, changeset list and lander reread all 1,400 changesets and every
revision on each request; nothing had measured it at that size.

## Fix the root cause

Every bug is fixed where it comes from, never patched where it showed up.
Before changing code, find why it happened (the shared design, API, prompt,
tool, data or process that let it happen), then fix that once, so the whole
class of bug goes away. A workaround on one screen, a retry around a
failure, a special case for one input or a post-processing step that hides
the symptom is not a fix. When the root cause is unclear, investigate (read
the code, the logs, the transcript) before writing anything; when it is
still unclear, say what you found and ask.

## Steering, never restarting

Once a task, agent or delegate is running, never stop it and start a new
one for the same work. Corrections, added context and changed requirements
are continuations of the running task, not new tasks: ALWAYS steer the
running one — send it the correction and let it adjust. Starting over throws
away everything it has learned and rebuilt it blind. The one exception is
work that is genuinely brand new and unrelated: that is a new task. When in
doubt, it is not.
