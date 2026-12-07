import DocKit

/// Conceptual architecture of Tarwin observability: production sites,
/// canonical shared evidence rings, service consumption and failure rules.
@DocPage(title: "Tarwin observability architecture", path: "tarwin/trace/architecture")
enum TraceArchitecture {
  static let content: [DocNode] = DocContentBuilder.build {
    DocText(#"""
    Tarwin observability is an evidence pipeline, not a collection of convenient log statements. A kernel or user producer publishes canonical bytes once; a service validates those bytes before consuming them; export preserves ordering, backpressure and loss accounting end to end. Swift object layout is never part of a shared contract, malformed evidence is never partially interpreted, and a disabled fast path is part of the kernel's performance contract.
    """#)

    DocText("Production boundaries").docHeading(1).tocID("production-boundaries")

    DocText(#"""
    Kernel trace events are produced by `KernelObserver` in `tarwin-trace/observe`. One function exists for each section 28.2 event family: context switch, wake, interrupt, system call, page fault, block I/O, network I/O, fence signal and power state. Scheduler, block, power, security, boot and diagnostic packages adapt their own semantic outcomes through `TarwinObserveSites`; they do not independently invent payloads or categories. A path nobody observes pays the documented compare-only cost where the format permits it.
    """#)

    DocText(#"""
    Kernel log entries are fixed 288-byte records in one self-describing ring shared with the logger service. Per-CPU kernel trace entries are fixed 32-byte records in self-describing page-aligned rings. Both kernel rings carry a service sleeping indication at byte 256: a service stores it before its final empty scan, and the detailed kernel write/emit operation atomically consumes it only for a stored publication, returning exactly one `wakeReader` fact for the composition's `wakeLogReader` or `wakeTraceReader` call. Filtered, disabled, busy, malformed or full publication never consumes that indication. User trace entries are fixed 256-byte records in canonical TUTR per-thread rings. A thread without its own ring uses the kernel-produced fallback rings of the six Trace syscalls: one attributed ring per CPU, where each 272-byte slot carries process and thread KOIDs before the same canonical 256-byte record. The kernel creates the whole fallback Memory object through one canonical initializer, serializes nested writers on each CPU ring with a bounded atomic, validates the exact shared slot before publishing head, and turns the directory's waiting indication into exactly one reader wake across CPUs. In every ring the producer side and service side are separate types: the shared tail is untrusted input to the producer, the shared head is untrusted input to the consumer, and counted loss is evidence rather than a hidden statistic.
    """#)

    DocText(#"""
    Per-thread user tracing is object-owned before it is shared-memory fast. A ring Memory object must carry enough maximum rights for the exact constrained grants: the owning process receives read/write/map/inspect, while the trace service receives read/map/inspect and never write. The category-enable Memory object uses the inverse boundary: processes receive read/map/inspect, while the trace service receives read/write/map/inspect. It is one service-controlled shared bitmap rather than a control plane replicated per process. `UserTraceEnableObjectLifecycle` allocates and validates that object, zeroes and initializes its backing while private, installs the service's writable mapping and verifies the fresh zero bitmap before service use. Admitting a process installs its read-only mapping and then publishes a fixed process-slot association validated by boot-unique process and Memory-object KOIDs; process exit withdraws that generation-exact association before unmapping. A process admitted while recording is active sees the bits already published, while the shared object itself closes only after every process association has left, followed by service unmapping and exact-once object release. `UserTraceRingObjectLifecycle` is the canonical thread-lifecycle order: allocate and validate the object, canonicalize its private backing, install the writable process mapping and read-only service mapping, validate that both expose the same empty TUTR ring, publish the fixed association, and only then let the thread runtime learn its mapping. Every installation failure unwinds mappings and the object reference exactly once; withdrawal first makes the association invisible, then unmaps service and process views and releases the object. `UserTraceEnableReader` is the process-side category probe: one folded hash bit calculation, one acquire atomic word load and one compare, with no syscall or mutation of shared memory. `UserTraceThreadRing(bindingInitialized:)` is the corresponding producer binding: it validates the already initialized ring and never zeroes evidence after publication. `UserTraceRingObjectSpace` indexes the ring association directly by the thread object's fixed slot, validates the boot-unique thread KOID and retires generation-checked ownership exactly once at withdrawal. The memory manager still chooses backing, addresses and mapping mechanisms; the trace package owns object shape, initialization order, rollback and association evidence so no composition can accidentally publish stale backing or service-writable producer memory.
    """#)

    DocText(#"""
    Performance evidence has the same object-owned shape. A sampling `PerformanceSession` creation returns both the session handle and a read/mappable `TPSR` Memory handle. The session object owns the kernel producer and Memory reference; counter hardware owns only a token, reverse-associated with the object before adoption and withdrawn at stop or destruction. Architecture overflow code therefore never scans sessions or manufactures a side channel: it resolves the token, validates the session and writes canonical sample bytes into the owner-visible ring.
    """#)

    DocText(#"""
    User-crash evidence is machine-wide rather than session-owned. The exception path publishes one complete untruncated report at a time into a kernel-backed circular `TCRR` byte ring shared with the crash handler. A bounded atomic writer admits concurrent CPUs without a queue; full or writer-busy transport counts one lost report; transient occupancy never changes a report into a truncated one. The report format itself carries the §18.5 cause/page relation: a memory-error crash validates only with the nonzero physical base of the retired page, while ordinary exception evidence cannot smuggle one in. Publication carries the same sleep/wake discipline as the other kernel-backed observability rings: only a stored report consumes the handler's waiting word, and `CrashReportRingWrite.wakeReader` is the exception composition's exact once-only wake fact rather than a poll or a second inspection of shared memory. The crash handler consumes through the canonical `CrashReportHandlerRing` pump: one pinned maximum-report scratch region, cumulative transport-loss output before report output, structured validation paired with stable bytes, exact backpressure retry and resumption at the shared tail after replacement.
    """#)

    DocText(#"""
    Trace recording control joins two independent enablement mechanisms as one exact selection. `TraceRecordingControl` owns caller-pinned fixed slots and reference counts: each recording selects distinct kernel event classes and user-category hashes, publishes user categories through the shared bitmap and kernel classes through `KernelTraceGate`, and withdraws either mechanism only when its last overlapping recording stops. Generation-checked tokens prevent a stale stop from replacing active evidence control. `PerfettoTraceRecordingObjects` then joins that control to the service's canonical ring-object directory: the first active recording adopts every published ring into export, overlapping recordings share one attachment per thread, a ring published during a recording attaches before publication succeeds or is refused as a whole, and the last stop withdraws export attachments without destroying the objects. Its kernel-object boundary reads back the generation-exact `UserTraceRingObjectLifecycle` association, publishes the nonzero Memory-object identity and exact service mapping, rolls the whole kernel installation back if export cannot attach, and on teardown validates agreement before detaching export first and only then unmapping and releasing the object. Adoption failure rolls the recording back rather than leaving categories enabled for evidence nobody drains. This is deliberately not a session IPC or output policy; it is the exact shared-state mutation and object bookkeeping every trace service composition must make when recordings overlap.
    """#)

    DocText("Evidence and backpressure").docHeading(1).tocID("evidence-and-backpressure")

    DocText(#"""
    A record is consumed only after the complete output derived from it has been accepted. This rule applies to the kernel log ring, per-CPU kernel trace rings, per-thread user rings, kernel fallback user rings, per-session performance-sample byte rings and the machine-wide crash-report ring. If a Perfetto sink or crash-handler archival sink applies backpressure, the shared consumer tail does not move; a later retry revalidates the same stable snapshot. Conversely, once output is accepted the tail moves exactly once. This is what makes export replay-free without making the producer trust writable service memory. Kernel log control input follows the same boundary: canonical TKLL bytes are copied out of sender-writable memory before validation and installation.
    """#)

    DocText(#"""
    Rings left without a reader can be marked unattended. An unattended ring keeps its newest evidence by overwriting the oldest record, because boot-failure diagnosis needs the events nearest a panic more than it needs the first events of boot. An attended ring never overwrites unconsumed evidence: a full ring loses the new record and counts that loss. The mode is explicit composition state, not a heuristic.
    """#)


    DocText(#"""
    Fallback user export is attribution-aware rather than CPU-shaped. The trace service validates the kernel-stamped process and thread identities, interns one bounded Perfetto track by thread KOID across all fallback rings of the export, annotates events with both identities, and emits thread or counter declarations exactly once before accepted use. This preserves begin/end slice ownership when threads migrate between CPUs; exporting the interleaved fallback ring as one CPU track would let unrelated threads corrupt one another's slices.
    """#)

    DocText("Diagnostics").docHeading(1).tocID("diagnostics")

    DocText(#"""
    Section 35 diagnostics are semantic outcomes, not strings printed near a failure. `TarwinDiagnosticReport` carries the exact area and number, a subject and a detail. Its log payload is one fixed parseable spelling under the diagnostic's own category and at the level derived from its mandated response. Build-time-only errors cannot be reported as run-time diagnostics. A consumer accepts a log entry as diagnostic evidence only when category, level and exact payload agree.
    """#)

    DocText(#"""
    Panic evidence follows the same discipline at larger scale. Capture freezes every CPU before reading snapshots, writes registers, backtraces, the kernel-log tail and per-CPU trace tails in canonical order, commits the record in RAM and only then mirrors or resets through platform mechanisms. Validation is streaming and whole-record: malformed tails are absent evidence, not exportable fragments. The newest complete log-tail record must be the untruncated panic-cause record before recovery may export or clear the evidence.
    """#)

    DocText("What is deliberately absent").docHeading(1).tocID("deliberately-absent")

    DocText(#"""
    The package does not contain a global mutable logger, a printf channel, a speculative service process or a policy that silently drops malformed input. Kernel composition supplies clocks, CPUs, pinned storage, memory mappings, interrupt routing and call-table dispatch. Those integration points are explicit precisely because a host-model convenience implementation would not be evidence on a stopped or booting machine.
    """#)
  }
}
