# Hosted conformance execution

The kernel conformance suites of Tarwin.md section 34.1 executed natively:
every case boots its own `TarwinArchHostedMachine` and drives the kernel
packages' own production code on the machine's virtual CPUs, through the
port conformances of `../kernel-ports` — so scheduler selections are the
production run queue's, object enforcement is TarwinObject's own handle
table, and machine state (frames, accounting, interrupt masking) behaves as
it does in the kernel rather than in a bare host test.

TarwinHosted.md HS-017: hosted runs are extra evidence, never a substitute
for the aarch64, x64 and rv64 acceptance of section 1.4. The evidence
envelope is shaped so it can never be upgraded into native acceptance: the
headers (`tarwin-hosted-conformance`, `tarwin-hosted-case`) seal nothing the
acceptance controller knows, and the index rows name the system
`tarwin-hosted`. Inside the envelope the case rows use the exact acceptance
outcome vocabularies, so a capture diffs row-for-row against the on-target
run of the same key.

```sh
swift run --package-path tarwin-arch-hosted/conformance tarwin-hosted-conformance --list
swift run --package-path tarwin-arch-hosted/conformance tarwin-hosted-conformance \
  --output /new/output-dir [--build <id>] [--suite scheduling] [--case objects.handle-lifetime]
```

`--list` emits the machine-readable wiring (key, suite, CPU count, title).
A run executes the selected cases sequentially, each on a freshly booted
machine with a manual counter, writes `<key>.log` captures plus the
`hosted-conformance.tsv` index into the output directory (which must not
already exist) and exits 0 only when every executed case passed.

Implemented suites so far:

| Key | Content |
| --- | --- |
| `objects.types-rights-signals` | The sealed object type, generic right and signal population through production allocation, enforcement and observer paths |
| `objects.handle-lifetime` | Install, duplicate-right enforcement, attenuation, close invalidation, double-close refusal |
| `ipc.port` | Per-object completion order, post provenance, repeating credits, deferred-work process ownership, completion-ring backpressure and close invalidation |
| `ipc.ring` | Shared-ring ordering and payload integrity at multiple strides, capacity and idle-notification edges, wrong-side refusal, geometry capture and permanent hostile-peer failure |
| `ipc.call` | Service-wire routing, transaction matching, service-call state, direct switch and caller-context accounting |
| `ipc.cancel` | Asynchronous Channel.call cancellation and deadline completion ownership exactly once, including response matching |
| `ipc.peer-death` | Peer close consumes every outstanding asynchronous channel call exactly once as PeerClosed and leaves no transaction reusable |
| `ipc.channel` | Bounded channel FIFO, byte quota, exact handle transfer, admission validation, peer-close draining, signals and copy-on-write snapshots |
| `sched.precedence-starvation` | Class precedence both directions, idle class last, no lockout of ready work |
| `sched.fairness` | Within-class fairness over a hundred yielded dispatches, cross-checked against machine accounting |
| `sched.kernel-floating-point` | Bracket nesting, no switch inside a bracket, exact user-state restoration, bounded depth |
| `sched.lazy-extended-vector` | One first-use trap per thread and unit, mask admission, state travelling across switches, no cross-thread leak |
| `sched.inheritance-donation` | QoS donation through every wait channel, transitive propagation, exact ending, reclassification and malformed-edge refusal |
| `sched.work-interval` | Owner-only interval control, membership capacity, epoch-bound charging and completion, deadline-risk boost and capacity-scaled accounting |
| `sched.heterogeneous-placement` | Background/utility core confinement, ISA feature and sibling-isolation filters, energy-aware wake selection and thermal frequency ceilings |
| `sched.preemption-critical-section` | Exact 20 µs preemption-off boundary, nested windows as one outermost section, invalid exits and permanent clock-failure closure |
| `time.clock-page` | Shared-page architectural addresses, frame validation, seqlocked publication, suspended-clock refusal and monotonic/boot split across sleep |
| `time.timer-deadlines` | Upward comparator conversion, exact deadline ordering, generation-checked cancellation, periodic phase accounting, CPU-clock identity binding and monotonic wake sleep refusal |
| `sched.deadline-admission-budget` | Feasible admission, overcommit refusal, unentitled refusal, deadline precedence |

Supplemental hosted development evidence (deliberately not acceptance-catalog
keys, because the catalog's syscall coverage cases require the full valid and
invalid call populations):

| Key | Content |
| --- | --- |
| `hosted.syscall.dispatch-origin-arguments` | LibTessera origin enforcement, assigned-number and signature refusals, x64 argument tails, observer pairing, process-exit handoff and ISA result discipline |
| `hosted.syscall.user-copy-fault-isolation` | Byte-granular copies, argument-word alignment and endianness, range preflight, failed-input zeroing and primitive-backed dispatcher composition |

Build and test with the usual capped commands, for example
`nice -n 10 swift test -j 2 --filter RunnerTests` from this directory.
